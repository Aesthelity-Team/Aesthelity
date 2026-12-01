"""Offline tests for plain-language ingredient explanations."""

from __future__ import annotations

import json
import os
import threading
import unittest
from unittest import mock
from pathlib import Path

from Backend.ingredient_catalog import load_reference_index
from Backend.agent.explanations import (
    PROMPT_VERSION,
    InMemoryExplanationCache,
    clean_skin,
    explain_ingredients,
    skin_key,
    group_for,
    subset_for_product,
    validate_model_output,
)
from test_authenticated_analysis import _make_server, _request

BUNDLED = Path("Aesthelity/Aesthelity/Resources/SampleData/ingredient-aliases.json")


class FakeProvider:
    def __init__(self, output=None, error=None):
        self.output, self.error, self.calls, self.skins = output, error, [], []

    def explain(self, facts, skin=None):
        self.calls.append(facts)
        self.skins.append(skin)
        if self.error:
            raise self.error
        if self.output is not None:
            return self.output
        return {"ingredients": [
            {"id": f["id"], "purpose": f"{f['name']} helps with its job in a product.",
             "skinNote": f"{f['name']} may be relevant to your skin."}
            for f in facts]}


class ExplanationTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")
        self.ids = ["glycerin", "glycolic-acid", "aloe-barbadensis-leaf-juice", "phenoxyethanol"]

    def run_explain(self, provider, cache=None, ids=None, skin=None):
        return explain_ingredients(ids or self.ids, self.reference, provider=provider,
                                   cache=cache if cache is not None else InMemoryExplanationCache(), skin=skin)

    def by_id(self, body):
        return {i["id"]: (g["groupID"], i) for g in body["groups"] for i in g["ingredients"]}

    def test_groups_are_deterministic_and_actives_come_first(self):
        body = self.run_explain(FakeProvider())
        found = self.by_id(body)
        self.assertEqual(found["glycolic-acid"][0], "active")
        self.assertEqual(found["glycerin"][0], "moisturizing")
        self.assertEqual(found["phenoxyethanol"][0], "preservative")
        self.assertEqual(body["groups"][0]["groupID"], "active")
        self.assertIn("1 active ingredient", body["overview"])
        self.assertIn("not medical advice", body["disclaimer"])

    def test_unknown_ids_are_reported_not_invented(self):
        body = self.run_explain(FakeProvider(), ids=["glycerin", "totally-made-up"])
        self.assertEqual(body["unknownIDs"], ["totally-made-up"])
        self.assertEqual(list(self.by_id(body)), ["glycerin"])

    def test_second_request_uses_the_cache_and_makes_no_model_call(self):
        cache, provider = InMemoryExplanationCache(), FakeProvider()
        self.run_explain(provider, cache)
        again = self.run_explain(provider, cache)
        self.assertEqual(len(provider.calls), 1)
        self.assertTrue(all(i["source"] == "cache" for i in self.by_id(again).values() for i in [i[1]]))

    def test_only_uncached_ingredients_are_sent_to_the_model(self):
        cache, provider = InMemoryExplanationCache(), FakeProvider()
        self.run_explain(provider, cache, ids=["glycerin"])
        self.run_explain(provider, cache, ids=["glycerin", "phenoxyethanol"])
        self.assertEqual([f["id"] for f in provider.calls[1]], ["phenoxyethanol"])

    def test_stale_prompt_version_is_regenerated(self):
        cache = InMemoryExplanationCache()
        cache.put_many({"glycerin": {"summary": "old", "skinNotes": {"none": "old"}, "promptVersion": "older"}})
        provider = FakeProvider()
        body = self.run_explain(provider, cache, ids=["glycerin"])
        self.assertEqual(len(provider.calls), 1)
        self.assertEqual(self.by_id(body)["glycerin"][1]["source"], "ai")
        self.assertEqual(cache.items["glycerin"]["promptVersion"], PROMPT_VERSION)
        self.assertNotEqual(cache.items["glycerin"]["summary"], "old")

    def test_model_failure_falls_back_to_database_functions_and_is_not_cached(self):
        cache = InMemoryExplanationCache()
        body = self.run_explain(FakeProvider(error=RuntimeError("boom")), cache, ids=["glycerin"])
        entry = self.by_id(body)["glycerin"][1]
        self.assertEqual(entry["source"], "fallback")
        self.assertIn("Listed in the ingredient database", entry["summary"])
        self.assertEqual(entry["detail"], "")
        self.assertEqual(cache.items, {})

    def test_no_provider_still_returns_the_fallback(self):
        body = self.run_explain(None, ids=["glycerin"])
        self.assertEqual(self.by_id(body)["glycerin"][1]["source"], "fallback")
        self.assertEqual(body["providerStatus"], "unavailable")

    def test_provider_status_says_whether_every_explanation_was_written(self):
        ok = self.run_explain(FakeProvider(), ids=["glycerin", "phenoxyethanol"])
        self.assertEqual(ok["providerStatus"], "ok")
        down = self.run_explain(FakeProvider(error=RuntimeError("down")), ids=["glycerin", "phenoxyethanol"])
        self.assertEqual(down["providerStatus"], "unavailable")
        half = FakeProvider(output={"ingredients": [{
            "id": "glycerin", "purpose": "Helps keep water in skin.", "skinNote": "May help dry skin feel softer."}]})
        partial = self.run_explain(half, ids=["glycerin", "phenoxyethanol"])
        self.assertEqual(partial["providerStatus"], "partial")

    def test_validation_rejects_banned_wording_extra_ids_and_long_text(self):
        good = {"id": "glycerin", "purpose": "Helps keep water in skin.", "skinNote": "May help dry skin feel softer."}
        bad_words = {"id": "glycerin", "purpose": "This is safe for everyone.", "skinNote": "Fine."}
        extra = {"id": "other", "purpose": "ok", "skinNote": "ok"}
        long_row = {"id": "glycerin", "purpose": "x" * 200, "skinNote": "ok"}
        self.assertEqual(list(validate_model_output({"ingredients": [good, extra]}, ["glycerin"])), ["glycerin"])
        for row in (bad_words, long_row):
            self.assertEqual(validate_model_output({"ingredients": [row]}, ["glycerin"]), {})
        for word in ["cures acne", "treats redness", "dermatologist-approved safety", "reverse aging"]:
            row = {"id": "glycerin", "purpose": word, "skinNote": "ok"}
            self.assertEqual(validate_model_output({"ingredients": [row]}, ["glycerin"]), {}, word)

    def test_a_rejected_model_entry_falls_back_for_that_ingredient_only(self):
        output = {"ingredients": [
            {"id": "glycerin", "purpose": "This is safe.", "skinNote": "Fine."},
            {"id": "phenoxyethanol", "purpose": "Keeps the product fresh.", "skinNote": "A supporting ingredient for any skin type."},
        ]}
        body = self.run_explain(FakeProvider(output=output), ids=["glycerin", "phenoxyethanol"])
        found = self.by_id(body)
        self.assertEqual(found["glycerin"][1]["source"], "fallback")
        self.assertEqual(found["phenoxyethanol"][1]["source"], "ai")

    def test_long_lists_are_split_into_parallel_batches_of_at_most_30(self):
        ids = [i for i in self.reference.records if i not in {"water"}][:70]
        provider = FakeProvider()
        body = self.run_explain(provider, ids=ids)
        self.assertEqual(sorted(len(c) for c in provider.calls), [10, 30, 30])
        self.assertEqual(sum(len(g["ingredients"]) for g in body["groups"]), 70)

    def test_only_the_skin_type_reaches_the_model_and_gives_a_second_sentence(self):
        provider = FakeProvider()
        skin = {"skinType": "Dry", "concerns": ["Barrier repair"], "email": "x@y.z"}
        body = self.run_explain(provider, ids=["glycerin"], skin=skin)
        self.assertEqual(provider.skins[0], {"skinType": "dry"})
        entry = self.by_id(body)["glycerin"][1]
        self.assertIn("helps with its job", entry["summary"])
        self.assertIn("your skin", entry["detail"])

    def test_one_entry_per_ingredient_holds_one_skin_sentence_per_skin_type(self):
        cache, provider = InMemoryExplanationCache(), FakeProvider()
        dry, oily = {"skinType": "Dry", "concerns": ["A"]}, {"skinType": "Oily", "concerns": ["B"]}
        self.run_explain(provider, cache, ids=["glycerin"], skin=dry)
        self.run_explain(provider, cache, ids=["glycerin"], skin={"skinType": "dry", "concerns": ["Z"]})
        self.assertEqual(len(provider.calls), 1)  # concerns do not matter
        purpose = cache.items["glycerin"]["summary"]
        self.run_explain(provider, cache, ids=["glycerin"], skin=oily)
        self.assertEqual(len(provider.calls), 2)
        entry = cache.items["glycerin"]
        self.assertEqual(sorted(entry["skinNotes"]), ["dry", "oily"])
        self.assertEqual(entry["summary"], purpose)  # the purpose sentence is kept for everyone
        self.run_explain(provider, cache, ids=["glycerin"], skin=None)
        self.assertEqual(sorted(cache.items["glycerin"]["skinNotes"]), ["dry", "none", "oily"])
        self.assertEqual(len(cache.items), 1)

    def test_skin_key_is_only_the_skin_type(self):
        self.assertEqual(skin_key({"skinType": " Dry ", "concerns": ["B"]}), "dry")
        self.assertEqual(skin_key({"skinType": "Mystery"}), "none")
        self.assertEqual(skin_key(None), "none")
        self.assertEqual(clean_skin({"skinType": "Dry", "name": "Mia"}), {"skinType": "dry"})
        self.assertEqual(clean_skin(None), {"skinType": None})

    def test_focus_mode_writes_only_flagged_and_active_ingredients(self):
        provider = FakeProvider()
        body = explain_ingredients(self.ids, self.reference, provider=provider, cache=InMemoryExplanationCache(),
                                   skin={"skinType": "dry"}, flagged=["phenoxyethanol"])
        self.assertEqual(sorted(f["id"] for f in provider.calls[0]), ["glycolic-acid", "phenoxyethanol"])
        found = {k: v[1] for k, v in self.by_id(body).items()}
        self.assertTrue(found["phenoxyethanol"]["focus"] and found["phenoxyethanol"]["flagged"])
        self.assertTrue(found["phenoxyethanol"]["detail"])  # flagged: both sentences
        self.assertTrue(found["glycolic-acid"]["focus"] and not found["glycolic-acid"]["flagged"])
        self.assertEqual(found["glycolic-acid"]["detail"], "")  # active but not flagged: purpose only
        self.assertTrue(found["glycolic-acid"]["summary"])
        self.assertFalse(found["glycerin"]["focus"])
        self.assertEqual(found["glycerin"]["source"], "database")
        self.assertIn("Listed in the ingredient database", found["glycerin"]["summary"])

    def test_without_the_flagged_list_everything_is_explained_as_before(self):
        provider = FakeProvider()
        body = self.run_explain(provider)
        self.assertEqual(len(provider.calls[0]), 4)
        self.assertTrue(all(i["focus"] for _, i in self.by_id(body).values()))

    def test_an_empty_flagged_list_still_explains_the_actives(self):
        provider = FakeProvider()
        explain_ingredients(self.ids, self.reference, provider=provider, cache=InMemoryExplanationCache(), flagged=[])
        self.assertEqual([f["id"] for f in provider.calls[0]], ["glycolic-acid"])

    def test_subset_for_product_keeps_label_order_and_counts_actives(self):
        body = self.run_explain(FakeProvider())
        product = subset_for_product(body, ["phenoxyethanol", "glycolic-acid", "glycerin", "glycerin"], ["Mystery"])
        self.assertEqual([g["groupID"] for g in product["groups"]], ["active", "moisturizing", "preservative"])
        self.assertEqual(sum(len(g["ingredients"]) for g in product["groups"]), 3)
        self.assertIn("3 ingredients recognized, including 1 active ingredient", product["overview"])
        self.assertEqual(product["unmatchedTexts"], ["Mystery"])

    def test_group_for_is_conservative_about_actives(self):
        record = self.reference.records["glycolic-acid"]
        self.assertEqual(group_for(record), "active")

    def test_common_ingredients_land_in_sensible_groups(self):
        expected = {
            "Water": "texture", "Glycerin": "moisturizing", "Niacinamide": "active",
            "Salicylic Acid": "active", "Retinol": "active", "Phenoxyethanol": "preservative",
            "Limonene": "fragrance", "Linalool": "fragrance", "Xanthan Gum": "texture",
            "Sodium Lauryl Sulfate": "cleansing", "Zinc Oxide": "protective",
            "Aloe Barbadensis Leaf Juice": "conditioning", "Tocopherol": "protective",
        }
        for name, group in expected.items():
            with self.subTest(name=name):
                kind, ids, _ = self.reference.lookup(name)
                self.assertEqual(kind, "resolved")
                self.assertEqual(group_for(self.reference.records[ids[0]]), group)


class ExplanationEndpointTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = _make_server(demo_mode=False)
        cls.server.explanation_provider = FakeProvider()
        cls.server.explanation_cache = InMemoryExplanationCache()
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def post(self, body, token="valid-token"):
        return _request(self.server, "POST", "/api/v1/ingredient-explanations", body=body, token=token)

    def test_requires_a_valid_token(self):
        status, _ = self.post({"contractVersion": 1, "ingredientIDs": ["glycerin"]}, token=None)
        self.assertEqual(status, 401)

    def test_returns_grouped_explanations(self):
        status, body = self.post({"contractVersion": 1, "ingredientIDs": ["glycerin", "glycolic-acid"]})
        self.assertEqual(status, 200)
        self.assertEqual(body["contractVersion"], 1)
        self.assertEqual(body["groups"][0]["groupID"], "active")

    def test_every_ingredient_gets_a_description_unless_focus_mode_is_on(self):
        self.server.explanation_provider = FakeProvider()
        self.server.explanation_cache = InMemoryExplanationCache()
        status, body = self.post({"contractVersion": 1, "ingredientIDs": ["glycerin", "phenoxyethanol"],
                                  "flagged": ["Phenoxyethanol"]})
        self.assertEqual(status, 200)
        found = {i["id"]: i for g in body["groups"] for i in g["ingredients"]}
        self.assertTrue(found["glycerin"]["focus"])
        self.assertFalse(found["glycerin"]["flagged"])

    def test_the_flagged_list_limits_what_is_written_and_marks_the_flagged_ones(self):
        self.server.explanation_provider = FakeProvider()
        self.server.explanation_cache = InMemoryExplanationCache()
        with mock.patch.dict(os.environ, {"AESTHELITY_EXPLAIN_FOCUS": "1"}):
            status, body = self.post({"contractVersion": 1, "ingredientIDs": ["glycerin", "phenoxyethanol"],
                                      "flagged": ["Phenoxyethanol"]})
        self.assertEqual(status, 200)
        found = {i["id"]: i for g in body["groups"] for i in g["ingredients"]}
        self.assertTrue(found["phenoxyethanol"]["flagged"])
        self.assertFalse(found["glycerin"]["focus"])
        status, _ = self.post({"contractVersion": 1, "ingredientIDs": ["glycerin"], "flagged": "nope"})
        self.assertEqual(status, 400)

    def test_rejects_bad_input(self):
        for ids in ([], "glycerin", [1], ["x"] * 81, [""]):
            status, _ = self.post({"contractVersion": 1, "ingredientIDs": ids})
            self.assertEqual(status, 400, ids)
        for texts in ("Water", [1], [""], ["x"] * 201):
            status, _ = self.post({"contractVersion": 1, "ingredientTexts": texts})
            self.assertEqual(status, 400, texts)
        status, _ = self.post({"contractVersion": 1})
        self.assertEqual(status, 400)

    def test_products_are_explained_separately_with_one_shared_lookup(self):
        status, body = self.post({"contractVersion": 1, "products": [
            {"productID": "toner", "ingredientTexts": ["Aqua", "Glycolic Acid", "Zzz Madeup 123"]},
            {"productID": "serum", "ingredientTexts": ["Aqua", "Glycerin"]},
            {"productID": "empty", "ingredientTexts": []},
        ]})
        self.assertEqual(status, 200)
        by_product = {p["productID"]: p for p in body["products"]}
        names = lambda p: [i["name"] for g in p["groups"] for i in g["ingredients"]]  # noqa: E731
        self.assertEqual(sorted(names(by_product["toner"])), ["Glycolic Acid", "Water"])
        self.assertEqual(sorted(names(by_product["serum"])), ["Glycerin", "Water"])
        self.assertEqual(by_product["toner"]["unmatchedTexts"], ["Zzz Madeup 123"])
        self.assertEqual(by_product["empty"]["groups"], [])

    def test_rejects_malformed_products(self):
        for products in ("toner", [{"productID": ""}], [{"productID": "p", "ingredientTexts": "Water"}],
                         [{"ingredientTexts": ["Water"]}], [{"productID": "p"}] * 13):
            status, _ = self.post({"contractVersion": 1, "products": products})
            self.assertEqual(status, 400, products)

    def test_label_texts_are_resolved_to_ingredients_and_unmatched_ones_are_listed(self):
        status, body = self.post({
            "contractVersion": 1,
            "ingredientTexts": ["Aqua", "Aloe Barbadensis Leaf Juice", "Glycolic Acid", "Zzz Madeup 123", "aqua"],
        })
        self.assertEqual(status, 200)
        found = {i["name"]: g["groupID"] for g in body["groups"] for i in g["ingredients"]}
        self.assertEqual(found["Water"], "texture")
        self.assertEqual(found["Glycolic Acid"], "active")
        self.assertIn("Aloe Barbadensis Leaf Juice", found)
        self.assertEqual(body["unmatchedTexts"], ["Zzz Madeup 123"])
        self.assertEqual(len(found), 3)


if __name__ == "__main__":
    unittest.main()
