"""Local lifecycle contract: no production DB or live AI providers."""
import unittest
from unittest.mock import patch

import test_ai_normalization as ai_tests
from test_ai_normalization import APPROVED, FakeProvider, ai_row, reference_index
from Backend.agent.ai_normalization import coverage_for_rows
from Backend.analysis_api import _normalization_for_products, _preserve_matching_gaps
from Backend.analysis_engine_input import canonical_records
from Backend.ingredient_persistence import FakeFirestore
from analysis_engine.ai_analysis import analyze_normalized_routine


class IngredientLifecycleTests(unittest.TestCase):
    def request(self, texts, db, *, persist=False, proposals=None):
        provider = FakeProvider({"ingredients": [
            ai_row(i, "tentative", best_guess=(proposals or {}).get(text), explanation="cautious wording")
            for i, text in enumerate(texts)]})
        # Reuse the endpoint harness to exercise Review and Save identically.
        return ai_tests.EndpointTests().post({"contractVersion": 1, "ingredients": texts,
                                     "productID": "manual-lifecycle", "persist": persist,
                                     "sourceType": "manual", "format": "analysis-input"},
                                    provider=provider, db=db)

    def test_server_catalog_overrides_local_misses_but_not_conflicts_or_review_holds(self):
        from Backend.analysis_api import _row_for_stored_mapping
        from Backend.ingredient_catalog import load_reference_index, resolve_ingredient_texts
        reference = load_reference_index(APPROVED)
        texts = ["SODIUM SULFITE", "PROPYLENE GLYCOL", "FRAGRANCE / PARFUM"]
        expected = ["sodium-sulfite", "propylene-glycol", "fragrance"]
        resolved = resolve_ingredient_texts(texts, APPROVED, reference)
        for text, row, identity in zip(texts, resolved, expected):
            incoming = {"original_text": text, "mapping": "unmatched", "ingredient_id": None}
            self.assertEqual(_row_for_stored_mapping(incoming, row)["ingredientID"], identity)
            hold = _row_for_stored_mapping({**incoming, "review_required": True}, row)
            self.assertIsNone(hold["ingredientID"])
            self.assertEqual(hold["reason"], "explicit-identity-review-required")
            conflict = _row_for_stored_mapping({**incoming, "mapping": "confirmed", "ingredient_id": "retinol"}, row)
            self.assertEqual(conflict["reason"], "conflicting-confirmed-id")
            self.assertIsNone(conflict["ingredientID"])
        incoming = [{"original_text": t, "mapping": "unmatched", "ingredient_id": None,
                     "suggested_id": None, "candidate_ids": [], "formulation": None} for t in texts]
        normalized, _ = _normalization_for_products(
            [{"productID": "old-snapshot", "catalogVersion": 0, "listStatus": "partial", "ingredients": incoming}],
            APPROVED, reference, APPROVED["version"], None)
        self.assertEqual([r["status"] for r in normalized["products"][0]["ingredients"]], ["matched"] * 3)
        self.assertEqual(normalized["canonicalDataVersion"], APPROVED["version"])
        self.assertEqual(normalized["products"][0]["listStatus"], "partial")
        mixed = resolve_ingredient_texts(["Water / Retinol"], APPROVED, reference)[0]
        self.assertEqual(mixed["mapping"], "ambiguous")

    def test_review_save_reopen_analysis_preserves_corrections_and_packaging(self):
        texts = ["water", "glycern", "Questions or comments?", "glycern"]
        db = FakeFirestore()
        proposals = {"water": "Water", "glycern": "Glycerin"}
        with patch('Backend.ingredient_catalog.firestore_alias_lookup', return_value=[]):
            review = self.request(texts, db, proposals=proposals)
            self.assertEqual(db.docs, {})
            saved = self.request(texts, db, persist=True, proposals=proposals)
        self.assertEqual(review["status"], 200)
        self.assertEqual(saved["status"], 200)
        for response in (review, saved):
            body = response["body"]
            self.assertEqual(body["coverage"], "complete")
            self.assertEqual([r["originalText"] for r in body["ingredients"]], texts)
            self.assertEqual([r["ingredientID"] for r in body["ingredients"]], ["water", "glycerin", None, "glycerin"])
            self.assertEqual(body["analysisInput"]["products"][0]["listStatus"], "partial")
        stored = db.docs[("productIngredients", "manual-lifecycle")]
        self.assertEqual([r["masterIngredientID"] for r in stored["ingredients"]], ["water", "glycerin", None, "glycerin"])
        self.assertEqual(stored["ingredients"][1]["correction"]["originalText"], "glycern")
        self.assertEqual(stored["listStatus"], "partial")
        self.assertEqual(db.docs[("ingredients", "glycerin")]["observedTexts"], ["glycern"])
        self.assertNotIn("aliases", db.docs[("ingredients", "glycerin")])
        incoming = [{"original_text": r["originalText"], "mapping": r["mapping"],
                     "ingredient_id": r["ingredientID"], "suggested_id": r["suggestedID"],
                     "candidate_ids": [], "formulation": None} for r in stored["ingredients"]]
        normalization, _ = _normalization_for_products(
            [{"productID": "manual-lifecycle", "catalogVersion": APPROVED["version"],
              "listStatus": "partial", "ingredients": incoming}],
            APPROVED, reference_index(), APPROVED["version"], None)
        rows = normalization["products"][0]["ingredients"]
        self.assertEqual([r["status"] for r in rows], ["matched", "matched", "excluded", "matched"])
        self.assertEqual(rows[1]["canonicalName"], "Glycerin")
        result = analyze_normalized_routine(
            normalization, {"period": "am", "recordedAllergies": {"status": "known", "ingredientIDs": []}},
            canonical_records(APPROVED, reference_index()), [], None)
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 0)
        self.assertEqual(result["completeness"], "incomplete")  # label not attested
        # A client cannot substitute a different canonical ID on later analysis.
        incoming[1]["ingredient_id"] = "retinol"
        wrong, _ = _normalization_for_products(
            [{"productID": "manual-lifecycle", "catalogVersion": APPROVED["version"],
              "listStatus": "partial", "ingredients": incoming}],
            APPROVED, reference_index(), APPROVED["version"], None)
        self.assertEqual(wrong["products"][0]["ingredients"][1]["status"], "unknown")

    def test_ai_correction_survives_review_save_reopen_and_confirmed_snapshot_revalidation(self):
        from Backend.agent.ai_normalization import ProviderError
        texts = ["Water", "niacinamdie", "Questions or comments?", "niacinamdie"]
        db = FakeFirestore()
        proposal = {"ingredients": [ai_row(0, "identified", "Niacinamide")]}
        review_provider, save_provider = FakeProvider(proposal), FakeProvider(error=AssertionError("cache should satisfy Save"))
        payload = {"contractVersion": 1, "ingredients": texts, "productID": "ai-correction", "format": "analysis-input"}
        with patch('Backend.ingredient_catalog.firestore_alias_lookup', return_value=[]):
            review = ai_tests.EndpointTests().post(payload, provider=review_provider, db=db)
            self.assertEqual(review["body"]["coverage"], "complete")
            self.assertFalse(any(collection in {"ingredients", "productIngredients"} for collection, _ in db.docs))
            saved = ai_tests.EndpointTests().post({**payload, "persist": True}, provider=save_provider, db=db)
        self.assertEqual(review_provider.calls, [["niacinamdie"]])
        self.assertEqual(save_provider.calls, [])
        stored = db.docs[("productIngredients", "ai-correction")]
        self.assertEqual(stored["ingredients"][1]["ingredientID"], "niacinamide")
        self.assertEqual(stored["ingredients"][1]["resolutionMethod"], "ai-supported-correction")
        self.assertEqual(stored["ingredients"][1]["correction"]["originalText"], "niacinamdie")
        self.assertTrue(stored["ingredients"][1]["resolutionCatalogVersion"])
        incoming = [{"original_text": row["originalText"], "mapping": row["mapping"],
                     "ingredient_id": row["ingredientID"], "suggested_id": row["suggestedID"],
                     "candidate_ids": [], "formulation": None} for row in stored["ingredients"]]
        provider = FakeProvider(error=ProviderError("provider_unavailable"))
        normalized, _ = _normalization_for_products(
            [{"productID": "saved-step", "catalogVersion": 0, "listStatus": "partial", "ingredients": incoming}],
            APPROVED, reference_index(), APPROVED["version"], None, ai_resolver=provider)
        self.assertEqual(provider.calls, [])
        self.assertEqual([r["status"] for r in normalized["products"][0]["ingredients"]], ["matched", "matched", "excluded", "matched"])
        self.assertEqual(normalized["ingredientVerification"]["products"][0]["productID"], "saved-step")
        feedback = normalized["ingredientVerification"]["products"][0]["ingredients"]
        self.assertEqual([r["originalText"] for r in feedback], texts)
        self.assertEqual([r["index"] for r in feedback], [0, 1, 2, 3])
        self.assertEqual(feedback[1]["ingredientID"], "niacinamide")
        # A forged, unrelated confirmed identity must not use the accepted text as an excuse.
        incoming[1]["ingredient_id"] = "retinol"
        conflict, _ = _normalization_for_products(
            [{"productID": "saved-step", "catalogVersion": 0, "listStatus": "partial", "ingredients": incoming}],
            APPROVED, reference_index(), APPROVED["version"], None, ai_resolver=provider)
        self.assertEqual(conflict["products"][0]["ingredients"][1]["reason"], "unconfirmed-ingredient-id")

    def test_save_revalidates_reviewed_identity_even_when_cache_and_provider_are_unavailable(self):
        from Backend.agent.ai_normalization import ProviderError
        texts = ["Water", "niacinamdie"]
        provider = FakeProvider(error=ProviderError("provider_unavailable"))
        payload = {"contractVersion": 1, "ingredients": texts, "productID": "reviewed-save", "persist": True,
                   "reviewedIngredients": [{"originalText": text, "mapping": "confirmed", "ingredientID": identity}
                                           for text, identity in zip(texts, ["water", "niacinamide"])]}
        with patch('Backend.ingredient_catalog.firestore_alias_lookup', return_value=[]):
            result = ai_tests.EndpointTests().post(payload, provider=provider, db=FakeFirestore())
        self.assertEqual(result["status"], 200)
        self.assertEqual(result["body"]["coverage"], "complete")
        self.assertEqual(provider.calls, [])
        self.assertEqual(result["body"]["ingredients"][1]["ingredientID"], "niacinamide")
        payload["reviewedIngredients"][1]["ingredientID"] = "retinol"
        bad = ai_tests.EndpointTests().post(payload, provider=provider, db=FakeFirestore())
        self.assertIsNone(bad["body"]["ingredients"][1]["ingredientID"])
        self.assertTrue(bad["body"]["ingredients"][1]["reviewRequired"])
        payload["reviewedIngredients"][1]["index"] = 99
        self.assertEqual(ai_tests.EndpointTests().post(payload, provider=provider, db=FakeFirestore())["status"], 400)
        payload["reviewedIngredients"][1].pop("index")
        payload["reviewedIngredients"][1]["originalText"] = "changed text"
        self.assertEqual(ai_tests.EndpointTests().post(payload, provider=provider, db=FakeFirestore())["status"], 400)

    def test_loaded_corrections_and_packaging_need_no_fallback_reads(self):
        from Backend.ingredient_catalog import resolve_ingredient_texts
        with patch('Backend.ingredient_catalog.firestore_alias_lookup', side_effect=AssertionError("unexpected DB read")) as lookup:
            rows = resolve_ingredient_texts(["water", "glycern", "Questions or comments?"],
                                            APPROVED, reference_index(), db=FakeFirestore())
        self.assertEqual(lookup.call_count, 0)
        self.assertEqual(coverage_for_rows(rows), "complete")

    def test_optional_research_cannot_remove_server_identity_list_or_knowledge_gaps(self):
        required = [{"findingID": "identity", "ruleID": "coverage.unresolved-input"},
                    {"findingID": "list", "ruleID": "coverage.unresolved-input"},
                    {"findingID": "knowledge", "ruleID": "coverage.analysis-knowledge-limited"}]
        enriched = {"completeness": "complete", "displayLabel": "No recorded conflicts",
                    "coverage": {"status": "complete", "unknownIngredientCount": 0},
                    "findings": [{"findingID": "supported", "outcome": "caution"}, required[2]]}
        result = _preserve_matching_gaps(enriched, required,
                                        {"unknownIngredientCount": 1, "analysisKnowledgeGapCount": 1})
        self.assertEqual(result["completeness"], "incomplete")
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 1)
        self.assertEqual(result["coverage"]["analysisKnowledgeGapCount"], 1)
        self.assertEqual({f["findingID"] for f in result["findings"]}, {"supported", "identity", "list", "knowledge"})
        self.assertEqual(len(result["findings"]), 4)
        self.assertNotIn("displayLabel", result)

    def test_exclusions_do_not_hide_unknowns_or_make_empty_products_complete(self):
        packaging = ["Questions or comments?", "Made in USA.", "Distributed by Example Inc.",
                     "Keep upright while pumping.", "123456789012", "Lot no: A123", "Formula code: X9",
                     "Example is a registered trademark.", "Manufactured by Example Inc.",
                     "For questions call 555-0100.", "www.example.com", "LOT#A123"]
        with patch('Backend.ingredient_catalog.firestore_alias_lookup', return_value=[]):
            result = self.request(packaging, FakeFirestore())
            mixed = self.request(["water", "Unknown Botanical 9", *packaging], FakeFirestore())
        rows = result["body"]["ingredients"]
        self.assertTrue(all(r.get("excluded") for r in rows))
        self.assertEqual(coverage_for_rows(rows), "unknown")
        product = result["body"]["analysisInput"]["products"][0]
        self.assertEqual(product["listStatus"], "unavailable")
        stored = [{"original_text": r["originalText"], "mapping": "unmatched", "ingredient_id": None,
                   "suggested_id": None, "candidate_ids": [], "formulation": None} for r in rows]
        reopened, _ = _normalization_for_products(
            [{"productID": "packaging-only", "catalogVersion": APPROVED["version"],
              "listStatus": "complete", "ingredients": stored}],
            APPROVED, reference_index(), APPROVED["version"], None)
        self.assertEqual(reopened["products"][0]["listStatus"], "unavailable")
        analysis = analyze_normalized_routine(
            result["body"]["analysisInput"],
            {"period": "am", "recordedAllergies": {"status": "known", "ingredientIDs": []}},
            canonical_records(APPROVED), [], None)
        self.assertEqual(analysis["completeness"], "incomplete")
        self.assertEqual(mixed["body"]["coverage"], "partial")
        self.assertFalse(mixed["body"]["ingredients"][1].get("excluded", False))


if __name__ == '__main__':
    unittest.main()
