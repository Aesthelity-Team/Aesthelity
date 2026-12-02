"""HTTP and storage tests for LB-01 user product library endpoints."""

from __future__ import annotations

import copy
import http.client
import json
import threading
import unittest
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from Backend.analysis_api import AnalysisHTTPServer  # noqa: E402
from Backend.library_store import MAX_LIBRARY_RECORDS  # noqa: E402


class _Doc:
    def __init__(self, db, path):
        self.db = db
        self.path = path
        self.id = path[-1]

    def collection(self, name):
        return _Collection(self.db, self.path + (name,))

    def get(self, transaction=None):
        return _Snapshot(self.id, self.db.rows.get(self.path))

    def set(self, value):
        self.db.rows[self.path] = copy.deepcopy(value)

    def delete(self):
        self.db.rows.pop(self.path, None)


class _Snapshot:
    def __init__(self, id_, value):
        self.id = id_
        self.value = value
        self.exists = value is not None

    def to_dict(self):
        return copy.deepcopy(self.value)


class _Collection:
    def __init__(self, db, path):
        self.db = db
        self.path = path

    def document(self, name):
        return _Doc(self.db, self.path + (name,))

    def limit(self, _count):
        return self

    def get(self, transaction=None):
        return self.stream()

    def stream(self):
        return [
            _Snapshot(p[-1], v)
            for p, v in self.db.rows.items()
            if p[:-1] == self.path
        ]


class _InMemoryDB:
    def __init__(self):
        self.rows = {}

    def collection(self, name):
        return _Collection(self, (name,))


class LibraryHTTPTests(unittest.TestCase):
    def setUp(self):
        self.db = _InMemoryDB()
        self.server = AnalysisHTTPServer(
            ("127.0.0.1", 0),
            db=self.db,
            app=None,
            catalog={"version": 1},
            database_id="test",
            demo_mode=True,
        )

        def verify(token: str) -> dict:
            if token not in {"alice", "bob"}:
                raise ValueError("invalid or revoked token")
            return {"uid": token}

        self.server.token_verifier = verify
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def request(
        self,
        method: str,
        owner: str = "alice",
        product_id: str | None = None,
        token: str | None = "alice",
        data: dict | None = None,
        query: str = "",
    ) -> tuple[int, dict]:
        conn = http.client.HTTPConnection(*self.server.server_address, timeout=3)
        headers = {"Content-Type": "application/json"}
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        body = json.dumps(data) if data is not None else None
        path = f"/api/v1/users/{owner}/library"
        if product_id is not None:
            path += f"/{product_id}"
        if query:
            path += f"?{query}"
        conn.request(method, path, body, headers)
        response = conn.getresponse()
        result = json.loads(response.read())
        self.assertEqual(response.getheader("Cache-Control"), "no-store")
        conn.close()
        return response.status, result

    def _catalog_payload(self, product_id: str = "cleanser_gel", **overrides) -> dict:
        item = {
            "productID": product_id,
            "sourceType": "catalog",
            "productPath": f"products/{product_id}",
            "catalogID": product_id,
            "name": "Gentle Gel Cleanser",
            "brand": "Aesthelity Demo",
            "category": "cleanser",
            "ingredientListStatus": "complete",
            "ingredients": ["Water", "Glycerin"],
        }
        item.update(overrides)
        return {"contractVersion": 1, "data": item}

    def test_save_check_list_and_remove_catalog_product(self):
        # Initially empty & product is not saved
        status, listed = self.request("GET")
        self.assertEqual(status, 200)
        self.assertEqual(listed["records"], [])
        self.assertEqual(listed["count"], 0)
        self.assertEqual(listed["savedProductIDs"], [])

        status, missing = self.request("GET", product_id="cleanser_gel")
        self.assertEqual(status, 404)
        self.assertEqual(missing["error"]["code"], "NOT_FOUND")

        # Save via PUT (Scenario 1)
        status, saved = self.request(
            "PUT", product_id="cleanser_gel", data=self._catalog_payload("cleanser_gel")
        )
        self.assertEqual(status, 200)
        self.assertTrue(saved["created"])
        self.assertFalse(saved["alreadySaved"])
        self.assertTrue(saved["saved"])
        self.assertEqual(saved["record"]["id"], "cleanser_gel")
        self.assertEqual(saved["record"]["ownerUID"], "alice")
        self.assertEqual(saved["record"]["productID"], "cleanser_gel")
        self.assertEqual(saved["record"]["data"]["name"], "Gentle Gel Cleanser")
        self.assertTrue(saved["record"]["savedAt"])

        # Check saved status individually and via list (Scenario 2)
        status, detail = self.request("GET", product_id="cleanser_gel")
        self.assertEqual(status, 200)
        self.assertTrue(detail["saved"])
        self.assertEqual(detail["record"]["id"], "cleanser_gel")

        status, listed = self.request("GET")
        self.assertEqual(status, 200)
        self.assertEqual(listed["count"], 1)
        self.assertEqual(listed["savedProductIDs"], ["cleanser_gel"])

        # Remove product (Scenario 3)
        status, removed = self.request("DELETE", product_id="cleanser_gel")
        self.assertEqual(status, 200)
        self.assertTrue(removed["deleted"])
        self.assertTrue(removed["removed"])
        self.assertFalse(removed["saved"])
        self.assertEqual(removed["id"], "cleanser_gel")

        # No longer displayed in library
        self.assertEqual(self.request("GET", product_id="cleanser_gel")[0], 404)
        status, listed_after = self.request("GET")
        self.assertEqual(status, 200)
        self.assertEqual(listed_after["records"], [])
        self.assertEqual(listed_after["savedProductIDs"], [])

        # Idempotent remove when already deleted
        status, removed_again = self.request("DELETE", product_id="cleanser_gel")
        self.assertEqual(status, 200)
        self.assertTrue(removed_again["deleted"])
        self.assertFalse(removed_again["removed"])

    def test_post_create_and_duplicate_rejection(self):
        payload = self._catalog_payload("serum_retinol", name="Retinol Serum", category="serum")
        status, created = self.request("POST", data=payload)
        self.assertEqual(status, 201)
        self.assertTrue(created["created"])
        self.assertTrue(created["saved"])
        self.assertEqual(created["record"]["id"], "serum_retinol")

        before = copy.deepcopy(self.db.rows)

        # Duplicate POST returns 409 ALREADY_SAVED and does not modify storage
        status, dup = self.request("POST", data=payload)
        self.assertEqual(status, 409)
        self.assertEqual(dup["error"]["code"], "ALREADY_SAVED")
        self.assertEqual(self.db.rows, before)

        # Duplicate POST under case-variant ID also rejected
        case_variant = self._catalog_payload("Serum_Retinol", name="Retinol Serum")
        status, dup_case = self.request("POST", data=case_variant)
        self.assertEqual(status, 409)
        self.assertEqual(dup_case["error"]["code"], "ALREADY_SAVED")
        self.assertEqual(self.db.rows, before)

    def test_put_is_idempotent_and_prevents_cross_id_duplicates(self):
        payload = self._catalog_payload("cleanser_gel")
        status, first = self.request("PUT", product_id="cleanser_gel", data=payload)
        self.assertEqual(status, 200)
        first_saved_at = first["record"]["savedAt"]

        # Re-saving same productID via PUT updates metadata without creating a duplicate
        updated_payload = self._catalog_payload("cleanser_gel", notes="Use AM and PM")
        status, second = self.request("PUT", product_id="cleanser_gel", data=updated_payload)
        self.assertEqual(status, 200)
        self.assertFalse(second["created"])
        self.assertTrue(second["alreadySaved"])
        self.assertTrue(second["saved"])
        self.assertEqual(second["record"]["savedAt"], first_saved_at)
        self.assertEqual(second["record"]["data"]["notes"], "Use AM and PM")
        self.assertEqual(self.request("GET")[1]["count"], 1)

        # Saving the same catalog product under a different document ID is blocked
        different_doc = {
            "contractVersion": 1,
            "data": {
                "productID": "alias-copy-id",
                "sourceType": "catalog",
                "productPath": "products/cleanser_gel",
                "name": "Gentle Gel Cleanser",
            },
        }
        status, conflict = self.request("PUT", product_id="alias-copy-id", data=different_doc)
        self.assertEqual(status, 409)
        self.assertEqual(conflict["error"]["code"], "ALREADY_SAVED")
        self.assertEqual(self.request("GET")[1]["count"], 1)

        # Saving under a case-variant document ID is also blocked
        status, case_conflict = self.request(
            "PUT",
            product_id="Cleanser_Gel",
            data={"contractVersion": 1, "data": {"name": "Gentle Gel Cleanser"}},
        )
        self.assertEqual(status, 409)
        self.assertEqual(case_conflict["error"]["code"], "ALREADY_SAVED")
        self.assertEqual(self.request("GET")[1]["count"], 1)

    def test_resave_after_removal_succeeds(self):
        payload = self._catalog_payload("mask_partial", name="Calming Mask", category="mask")
        self.assertEqual(self.request("POST", data=payload)[0], 201)
        self.assertEqual(self.request("DELETE", product_id="mask_partial")[0], 200)
        status, readded = self.request("POST", data=payload)
        self.assertEqual(status, 201)
        self.assertTrue(readded["created"])
        self.assertEqual(self.request("GET")[1]["count"], 1)

    def test_manual_product_save_and_query_filtering(self):
        manual_id = "A1B2C3D4-E5F6-7890-ABCD-EF1234567890"
        manual_payload = {
            "contractVersion": 1,
            "data": {
                "productID": manual_id,
                "sourceType": "manual",
                "productPath": f"users/alice/products/{manual_id}",
                "name": "Barrier Repair Cream",
                "brand": "User Brand",
                "category": "moisturizer",
                "ingredientListStatus": "partial",
                "ingredients": ["Water", "Ceramide NP"],
            },
        }
        self.assertEqual(self.request("PUT", product_id=manual_id, data=manual_payload)[0], 200)
        self.assertEqual(
            self.request("PUT", product_id="cleanser_gel", data=self._catalog_payload("cleanser_gel"))[0],
            200,
        )

        # Query by productId
        status, by_id = self.request("GET", query=f"productId={manual_id}")
        self.assertEqual(status, 200)
        self.assertEqual(by_id["savedProductIDs"], [manual_id])

        # Query by category
        status, by_cat = self.request("GET", query="category=Moisturizer")
        self.assertEqual(status, 200)
        self.assertEqual(by_cat["savedProductIDs"], [manual_id])

        # Search by q
        status, by_q = self.request("GET", query="q=barrier")
        self.assertEqual(status, 200)
        self.assertEqual(by_q["savedProductIDs"], [manual_id])

    def test_auth_isolation_and_demo_bypass_disabled(self):
        payload = self._catalog_payload("cleanser_gel")
        self.assertEqual(self.request("PUT", product_id="cleanser_gel", data=payload)[0], 200)
        before = copy.deepcopy(self.db.rows)

        # Unauthenticated / invalid tokens cannot access even in demo_mode=True
        for bad_token in (None, "", "expired", "forged"):
            self.assertEqual(self.request("GET", token=bad_token)[0], 401)
            self.assertEqual(self.request("POST", token=bad_token, data=payload)[0], 401)
            self.assertEqual(
                self.request("PUT", product_id="cleanser_gel", token=bad_token, data=payload)[0],
                401,
            )
            self.assertEqual(
                self.request("DELETE", product_id="cleanser_gel", token=bad_token)[0],
                401,
            )

        # Cross-user access denied and alice's data unchanged
        for method, pid, body in (
            ("GET", None, None),
            ("GET", "cleanser_gel", None),
            ("POST", None, payload),
            ("PUT", "cleanser_gel", payload),
            ("DELETE", "cleanser_gel", None),
        ):
            status, resp = self.request(method, owner="alice", product_id=pid, token="bob", data=body)
            self.assertEqual(status, 403)
            self.assertNotIn("Gentle Gel Cleanser", json.dumps(resp))
            self.assertEqual(self.db.rows, before)

        # Bob's own library is independent
        self.assertEqual(self.request("GET", owner="bob", token="bob")[1]["count"], 0)
        self.assertEqual(
            self.request("PUT", owner="bob", product_id="cleanser_gel", token="bob", data=payload)[0],
            200,
        )
        self.assertEqual(self.request("GET", owner="bob", token="bob")[1]["count"], 1)

    def test_validation_and_security_rejections(self):
        # Empty data
        self.assertEqual(
            self.request("PUT", product_id="cleanser_gel", data={"contractVersion": 1, "data": {}})[0],
            400,
        )
        # Mismatched productID in body vs URL
        self.assertEqual(
            self.request(
                "PUT",
                product_id="cleanser_gel",
                data=self._catalog_payload("other_product"),
            )[0],
            400,
        )
        # Missing productID on POST
        self.assertEqual(
            self.request("POST", data={"contractVersion": 1, "data": {"name": "No ID"}})[0],
            400,
        )
        # Spoofing owner/uid inside data
        self.assertEqual(
            self.request(
                "PUT",
                product_id="cleanser_gel",
                data={"contractVersion": 1, "data": {"name": "Test", "uid": "bob"}},
            )[0],
            400,
        )
        # Foreign manual productPath
        self.assertEqual(
            self.request(
                "PUT",
                product_id="p1",
                data={
                    "contractVersion": 1,
                    "data": {
                        "sourceType": "manual",
                        "productPath": "users/bob/products/p1",
                        "name": "Stolen",
                    },
                },
            )[0],
            403,
        )
        # sourceType / productPath mismatch
        self.assertEqual(
            self.request(
                "PUT",
                product_id="p1",
                data={
                    "contractVersion": 1,
                    "data": {
                        "sourceType": "catalog",
                        "productPath": "users/alice/products/p1",
                        "name": "Mismatch",
                    },
                },
            )[0],
            400,
        )
        # Invalid ingredientListStatus, sourceType (including unhashable values),
        # spf, ingredients, whitespace ID
        for bad_data in (
            {"name": "X", "sourceType": ["catalog"]},
            {"name": "X", "sourceType": {"kind": "catalog"}},
            {"name": "X", "sourceType": 123},
            {"name": "X", "sourceType": "invalid"},
            {"name": "X", "ingredientListStatus": "unknown_status"},
            {"name": "X", "ingredientListStatus": ["complete"]},
            {"name": "X", "ingredientListStatus": {"status": "complete"}},
            {"name": "X", "ingredient_list_status": ["partial"]},
            {"name": "X", "ingredientListStatus": "complete", "ingredient_list_status": "partial"},
            {"name": "X", "spf": True},
            {"name": "X", "spf": -5},
            {"name": "X", "ingredients": [""]},
            {"productID": "   ", "name": "X"},
        ):
            status, body = self.request(
                "PUT",
                product_id="cleanser_gel",
                data={"contractVersion": 1, "data": bad_data},
            )
            self.assertEqual(status, 400)
            self.assertEqual(body["error"]["code"], "INVALID_REQUEST")

        # Unsupported collection-level DELETE and item-level POST
        self.assertEqual(self.request("DELETE")[0], 405)
        self.assertEqual(
            self.request("POST", product_id="cleanser_gel", data=self._catalog_payload("cleanser_gel"))[0],
            405,
        )

    def test_library_cap_enforced_and_listing_and_duplicates_complete(self):
        self.assertEqual(MAX_LIBRARY_RECORDS, 500)
        for idx in range(MAX_LIBRARY_RECORDS):
            pid = f"product_{idx:03d}"
            self.db.rows[("users", "alice", "library", pid)] = {
                "ownerUID": "alice",
                "productID": pid,
                "data": {
                    "productID": pid,
                    "sourceType": "catalog",
                    "productPath": f"products/{pid}",
                    "catalogID": pid,
                    "name": f"Product {idx}",
                },
                "savedAt": f"2026-12-01T00:{idx // 60:02d}:{idx % 60:02d}+00:00",
                "updatedAt": "2026-12-01T00:00:00+00:00",
            }

        # All 500 records are returned by GET
        status, listed = self.request("GET")
        self.assertEqual(status, 200)
        self.assertEqual(listed["count"], MAX_LIBRARY_RECORDS)

        # Adding a 501st new product via POST or PUT is rejected with 400 LIBRARY_LIMIT_EXCEEDED
        new_payload = self._catalog_payload("product_500", name="Product 500")
        status, post_over = self.request("POST", data=new_payload)
        self.assertEqual(status, 400)
        self.assertEqual(post_over["error"]["code"], "LIBRARY_LIMIT_EXCEEDED")

        status, put_over = self.request("PUT", product_id="product_500", data=new_payload)
        self.assertEqual(status, 400)
        self.assertEqual(put_over["error"]["code"], "LIBRARY_LIMIT_EXCEEDED")

        # Duplicate detection still runs across all 500 records
        dup_payload = self._catalog_payload("product_499", name="Product 499")
        status, post_dup = self.request("POST", data=dup_payload)
        self.assertEqual(status, 409)
        self.assertEqual(post_dup["error"]["code"], "ALREADY_SAVED")

        cross_id_dup = {
            "contractVersion": 1,
            "data": {
                "productID": "alias_499",
                "sourceType": "catalog",
                "productPath": "products/product_499",
                "name": "Product 499",
            },
        }
        status, put_dup = self.request("PUT", product_id="alias_499", data=cross_id_dup)
        self.assertEqual(status, 409)
        self.assertEqual(put_dup["error"]["code"], "ALREADY_SAVED")

        # Idempotent PUT update on an existing record still succeeds at the cap
        status, updated = self.request(
            "PUT",
            product_id="product_499",
            data=self._catalog_payload("product_499", notes="Updated at cap"),
        )
        self.assertEqual(status, 200)
        self.assertTrue(updated["alreadySaved"])
        self.assertFalse(updated["created"])

        # Removing one item frees space for a new save
        self.assertEqual(self.request("DELETE", product_id="product_000")[0], 200)
        status, created = self.request("POST", data=new_payload)
        self.assertEqual(status, 201)
        self.assertTrue(created["created"])

    def test_database_failure_returns_sanitized_503(self):
        def fail(_name):
            raise RuntimeError("secret-db-connection-string")

        self.db.collection = fail
        status, body = self.request("GET")
        self.assertEqual(status, 503)
        self.assertEqual(body["error"]["code"], "SERVICE_UNAVAILABLE")
        self.assertNotIn("secret-db-connection-string", json.dumps(body))


class _TransactionalTransaction:
    def __init__(self, db):
        self.db = db
        self.ops = []

    def set(self, ref, value):
        self.ops.append(("set", ref, copy.deepcopy(value)))

    def delete(self, ref):
        self.ops.append(("delete", ref, None))

    def commit(self):
        self.db.commits += 1
        for op, ref, value in self.ops:
            if op == "set":
                ref.set(value)
            elif op == "delete":
                ref.delete()
        self.ops.clear()


class _TransactionalDB(_InMemoryDB):
    def __init__(self):
        super().__init__()
        self.commits = 0

    def transaction(self):
        return _TransactionalTransaction(self)


class FakeFirestoreTransactionTests(unittest.TestCase):
    """Verify LibraryStore works with transactional Firestore subcollections."""

    def test_transactional_roundtrip(self):
        from Backend.library_store import LibraryStore
        from Backend.private_data import PrivateDataError

        db = _TransactionalDB()
        store = LibraryStore(db)
        payload = {
            "contractVersion": 1,
            "data": {
                "productID": "cleanser_gel",
                "sourceType": "catalog",
                "productPath": "products/cleanser_gel",
                "name": "Gentle Gel Cleanser",
            },
        }

        created = store.execute("alice", "alice", None, "POST", payload)
        self.assertTrue(created["created"])
        self.assertEqual(created["record"]["id"], "cleanser_gel")
        self.assertEqual(db.commits, 1)

        with self.assertRaises(PrivateDataError) as ctx:
            store.execute("alice", "alice", None, "POST", payload)
        self.assertEqual(ctx.exception.status, 409)
        self.assertEqual(db.commits, 1)

        listed = store.execute("alice", "alice", None, "GET")
        self.assertEqual(listed["savedProductIDs"], ["cleanser_gel"])

        removed = store.execute("alice", "alice", "cleanser_gel", "DELETE")
        self.assertTrue(removed["removed"])
        self.assertEqual(db.commits, 2)
        self.assertEqual(store.execute("alice", "alice", None, "GET")["count"], 0)


if __name__ == "__main__":
    unittest.main()
