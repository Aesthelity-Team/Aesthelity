"""Offline tests for catalog snapshot serving. No socket or Firebase connection."""
import copy
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

from Backend.analysis_api import APIHandler, _load_product_snapshot

ROW = {
    "id": "example-test-product", "name": "Test Cleanser", "brand": "Test",
    "category": "cleanser", "subtype": "gel", "ingredients": ["Water", "Glycerin"],
    "ingredient_list_status": "complete", "is_fictional": False, "spf": None,
    "source_url": "https://example.com/label", "source_ref": "test:label", "verified_on": "2026-12-08",
    "provenance": {"kind": "manually_verified", "verification_method": "Test stub", "note": ""},
}

def load_snapshot_fixture(rows):
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "catalog.json"
        path.write_text(json.dumps({"contractVersion": 1, "snapshotVersion": "test-v1", "products": rows}))
        return _load_product_snapshot(path)


class SnapshotTests(unittest.TestCase):

    def test_snapshot_list_details_and_unknown_ids_do_not_access_firestore(self):
        snapshot = load_snapshot_fixture([ROW])
        db = Mock()
        db.collection.side_effect = AssertionError("snapshot unexpectedly queried Firestore")
        h = object.__new__(APIHandler)
        h.server = SimpleNamespace(product_snapshot=snapshot, db=db)
        h._send = Mock()
        h._list_products()
        h._list_products()
        h._get_product(ROW["id"])
        h._get_product("unknown")
        statuses = [call.args[0] for call in h._send.call_args_list]
        self.assertEqual(statuses, [200, 200, 200, 404])
        product = h._send.call_args_list[0].args[1]["products"][0]
        self.assertEqual(product["id"], ROW["id"])
        self.assertEqual(product["ingredientListStatus"], "complete")
        self.assertEqual(h._send.call_args_list[2].args[1]["snapshotVersion"], "test-v1")
        db.collection.assert_not_called()

    def test_invalid_snapshot_rows_are_rejected(self):
        unavailable_with_ingredients, fictional, empty = (copy.deepcopy(ROW) for _ in range(3))
        unavailable_with_ingredients["ingredient_list_status"] = "unavailable"
        fictional["is_fictional"] = True
        empty["ingredients"] = []
        for rows in ([], [ROW, ROW], [unavailable_with_ingredients], [fictional], [empty]):
            with self.subTest(rows=rows):
                with self.assertRaises(ValueError):
                    load_snapshot_fixture(rows)

if __name__ == "__main__":
    unittest.main()
