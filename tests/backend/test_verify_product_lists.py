"""Offline tests for the product list verification script."""

from __future__ import annotations

import json
import socket
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from urllib.request import Request

from Backend.agent import verify_product_lists as v

PAGE = "<html><script>x</script><body>Ingredients: Aqua (Water), Glycerin, Niacinamide, Phenoxyethanol.</body></html>"


class FakeDoc:
    def __init__(self, store, doc_id):
        self.store, self.id = store, doc_id

    @property
    def exists(self):
        return self.id in self.store

    def to_dict(self):
        return dict(self.store[self.id]) if self.exists else None

    def get(self):
        return self

    def update(self, values):
        self.store[self.id].update(values)

    @property
    def reference(self):
        return self


class FakeCollection:
    def __init__(self, store):
        self.store = store

    def stream(self):
        return [FakeDoc(self.store, k) for k in sorted(self.store)]

    def document(self, doc_id):
        return FakeDoc(self.store, doc_id)


class FakeDB:
    def __init__(self, products):
        self.products = products

    def collection(self, name):
        assert name == "products"
        return FakeCollection(self.products)


def product(**extra):
    base = {"id": "p1", "brand": "Brand", "name": "Serum", "category": "serum", "ingredients": ["Water", "Glycerin"],
            "ingredient_list_status": "partial", "is_fictional": False}
    return {**base, **extra}


def report(**extra):
    base = {"found": True, "ingredients": ["Aqua (Water)", "Glycerin", "Niacinamide", "Phenoxyethanol"],
            "sourceUrl": "https://brand.example/serum", "sourceKind": "brand", "quote": "Aqua, Glycerin", "notes": None}
    return {**base, **extra}


def fetch(url):
    return PAGE


class CheckTests(unittest.TestCase):
    def test_a_report_the_page_confirms_is_page_verified(self):
        result = v.decide(product(), report(), fetch)
        self.assertEqual(result["verdict"], "page-verified", result["reasons"])

    def test_an_ingredient_missing_from_the_page_needs_review(self):
        result = v.decide(product(), report(ingredients=["Water", "Glycerin", "Niacinamide", "Retinol"]), fetch)
        self.assertEqual(result["verdict"], "needs-review")

    def test_a_stored_ingredient_the_list_lacks_needs_review(self):
        result = v.decide(product(ingredients=["Water", "Tocopherol"]), report(), fetch)
        self.assertEqual(result["verdict"], "needs-review")

    def test_non_https_and_unfetchable_sources_need_review(self):
        def bad(url):
            raise ValueError("source URL must be https")

        self.assertEqual(v.decide(product(), report(sourceUrl="http://x.example"), bad)["verdict"], "needs-review")

    def test_not_found_and_tiny_lists_are_never_verified(self):
        self.assertEqual(v.decide(product(), report(found=False), fetch)["verdict"], "not-found")
        self.assertEqual(v.decide(product(), None, fetch)["verdict"], "not-found")
        self.assertEqual(v.decide(product(), report(ingredients=["Water"]), fetch)["verdict"], "needs-review")

    def test_https_only(self):
        with self.assertRaises(ValueError):
            v.fetch_page_text("http://example.com")


class PageFetchSafetyTests(unittest.TestCase):
    """A source URL comes from a model, so it can never be used to reach our own network."""

    @staticmethod
    def addresses(mapping):
        def lookup(host, port, *args, **kwargs):
            return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (mapping[host], port))]
        return mock.patch("socket.getaddrinfo", side_effect=lookup)

    def test_private_loopback_and_metadata_addresses_are_refused(self):
        for address in ("10.0.0.5", "192.168.1.9", "172.16.0.2", "127.0.0.1", "169.254.169.254", "0.0.0.0", "100.64.0.1"):
            with self.addresses({"evil.example": address}), self.subTest(address=address):
                with self.assertRaises(ValueError):
                    v._public_address("evil.example", 443)

    def test_a_public_address_is_accepted(self):
        with self.addresses({"good.example": "93.184.216.34"}):
            self.assertEqual(v._public_address("good.example", 443), "93.184.216.34")

    def test_a_name_that_resolves_to_one_private_address_among_public_ones_is_refused(self):
        def lookup(host, port, *args, **kwargs):
            return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", port)),
                    (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("10.0.0.5", port))]
        with mock.patch("socket.getaddrinfo", side_effect=lookup):
            with self.assertRaises(ValueError):
                v._public_address("mixed.example", 443)

    def test_fetching_a_private_address_fails_before_any_connection_is_made(self):
        for url in ("https://127.0.0.1/", "https://169.254.169.254/latest/meta-data/", "https://[::1]/"):
            with self.subTest(url=url):
                with self.assertRaises(ValueError):
                    v.fetch_page_text(url)

    def test_redirects_must_stay_https_and_inside_the_allowed_websites(self):
        handler = v._CheckedRedirects(["paulaschoice.com"])
        request = Request("https://www.paulaschoice.com/a")

        def follow(target):
            return handler.redirect_request(request, None, 302, "Found", {}, target)

        self.assertIsNotNone(follow("https://www.paulaschoice.com/b"))
        for target in ("http://www.paulaschoice.com/b", "https://evil.example/b", "https://paulaschoice.com.evil.example/b",
                       "https://user:pw@www.paulaschoice.com/b"):
            with self.subTest(target=target):
                with self.assertRaises(ValueError):
                    follow(target)

    def test_a_page_outside_the_allowed_websites_is_refused_before_it_is_opened(self):
        with self.assertRaises(ValueError):
            v.fetch_page_text("https://evil.example/page", allowed_domains=["paulaschoice.com", "skinsort.com"])

    def test_the_researcher_only_opens_pages_on_its_allowed_websites(self):
        from Backend.agent import research
        with mock.patch.dict("os.environ", {"AESTHELITY_NOTES_DOMAINS": "paulaschoice.com"}):
            with self.assertRaises(ValueError):
                research._fetch_allowed("https://evil.example/page")


class ResearchTests(unittest.TestCase):
    def test_pause_turn_is_continued_and_the_report_is_returned(self):
        calls = []
        answers = [
            {"stop_reason": "pause_turn", "content": [{"type": "server_tool_use", "id": "s1", "name": "web_search", "input": {}}]},
            {"stop_reason": "tool_use", "content": [{"type": "tool_use", "id": "t1", "name": "report_ingredient_list", "input": report()}]},
        ]

        def post(body):
            calls.append(body)
            return answers[len(calls) - 1]

        result = v.research(product(), post)
        self.assertEqual(result["sourceKind"], "brand")
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[1]["messages"][-1]["role"], "assistant")

    def test_no_report_returns_none(self):
        self.assertIsNone(v.research(product(), lambda body: {"stop_reason": "max_tokens", "content": []}))


class WorkflowTests(unittest.TestCase):
    def test_propose_writes_a_file_and_never_touches_firestore(self):
        store = {"p1": product(), "p2": product(id="p2", is_fictional=True), "p3": product(id="p3", ingredient_list_status="complete")}
        before = json.dumps(store, sort_keys=True)
        post = lambda body: {"stop_reason": "tool_use", "content": [{"type": "tool_use", "name": "report_ingredient_list", "input": report()}]}
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "p.json"
            proposals = v.run_propose(FakeDB(store), post, fetch, limit=5, ids=None, out=out)
            self.assertEqual([p["productID"] for p in proposals], ["p1"])
            self.assertTrue(out.exists())
        self.assertEqual(json.dumps(store, sort_keys=True), before)

    def test_targeted_propose_uses_document_gets_and_never_streams(self):
        rows = {"p1": product(), "p2": product(id="p2", is_fictional=True),
                "p3": product(id="p3", ingredient_list_status="complete"),
                "unselected": product(id="unselected")}
        before = json.dumps(rows, sort_keys=True)
        post = mock.Mock(return_value={"stop_reason": "tool_use", "content": [
            {"type": "tool_use", "name": "report_ingredient_list", "input": report()}
        ]})
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(FakeCollection, "stream", side_effect=AssertionError("unexpected stream")):
                original = FakeCollection.document
                with mock.patch.object(FakeCollection, "document", autospec=True, side_effect=original) as get_doc:
                    proposals = v.run_propose(FakeDB(rows), post, fetch, limit=5,
                                              ids={"p1", "p2", "p3", "missing"}, out=Path(tmp) / "p.json")
                self.assertEqual([call.args[1] for call in get_doc.call_args_list], ["missing", "p1", "p2", "p3"])
        self.assertEqual([p["productID"] for p in proposals], ["p1"])
        self.assertEqual(post.call_count, 1)
        self.assertEqual(json.dumps(rows, sort_keys=True), before)

    def test_targeted_selection_rejects_non_document_paths(self):
        with self.assertRaises(ValueError):
            v.incomplete_products(FakeDB({}), {"products/nested"})

    def test_apply_updates_only_approved_page_verified_products_and_backs_up(self):
        store = {"p1": product(), "p2": product(id="p2")}
        good = v.decide(store["p1"], report(), fetch)
        bad = v.decide(store["p2"], report(found=False), fetch)
        with tempfile.TemporaryDirectory() as tmp:
            backup = Path(tmp) / "b.json"
            saved = v.run_apply(FakeDB(store), [good, bad], approve=None, all_verified=True, backup=backup)
            self.assertEqual(saved, ["p1"])
            self.assertEqual(json.loads(backup.read_text())["p1"]["ingredient_list_status"], "partial")
        self.assertEqual(store["p1"]["ingredient_list_status"], "complete")
        self.assertEqual(store["p1"]["source_url"], "https://brand.example/serum")
        self.assertEqual(store["p1"]["provenance"]["kind"], v.VERIFIED_KIND)
        self.assertEqual(store["p2"]["ingredient_list_status"], "partial")

    def test_apply_skips_changed_records_and_does_not_make_empty_backup(self):
        store = {"p1": product()}
        proposed = v.decide(store["p1"], report(), fetch)
        store["p1"]["ingredients"] = ["Water", "An ingredient added during review"]
        with tempfile.TemporaryDirectory() as tmp:
            backup = Path(tmp) / "b"
            saved = v.run_apply(FakeDB(store), [proposed], approve={"p1"}, all_verified=False, backup=backup)
            self.assertEqual(saved, [])
            self.assertFalse(backup.exists())
        self.assertEqual(store["p1"]["ingredient_list_status"], "partial")
        self.assertIn("An ingredient added during review", store["p1"]["ingredients"])

    def test_apply_without_approval_does_nothing(self):
        store = {"p1": product()}
        good = v.decide(store["p1"], report(), fetch)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(v.run_apply(FakeDB(store), [good], approve=None, all_verified=False, backup=Path(tmp) / "b"), [])
        self.assertEqual(store["p1"]["ingredient_list_status"], "partial")


if __name__ == "__main__":
    unittest.main()
