"""Offline tests for the product list verification script."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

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

    def test_apply_without_approval_does_nothing(self):
        store = {"p1": product()}
        good = v.decide(store["p1"], report(), fetch)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(v.run_apply(FakeDB(store), [good], approve=None, all_verified=False, backup=Path(tmp) / "b"), [])
        self.assertEqual(store["p1"]["ingredient_list_status"], "partial")


if __name__ == "__main__":
    unittest.main()
