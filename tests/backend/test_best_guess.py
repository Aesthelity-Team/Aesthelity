"""Offline tests for best-guess reading of unclear ingredient text."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from analysis_engine.ai_analysis import analyze_normalized_routine
from Backend.analysis_api import _public_analysis_body
from Backend.best_guess import apply_best_guess_tier, candidates_for
from Backend.ingredient_catalog import load_reference_index
from Backend.recognized_ingredients import apply_no_rule_tier
from test_anthropic_provider import CANONICAL, REFERENCES
from test_recognized_ingredients import NO_FINDINGS, BUNDLED, StubProvider, normalization


class StubGuesser:
    def __init__(self, picker):
        self.picker = picker
        self.seen = None

    def guess(self, items):
        self.seen = items
        return {"guesses": [self.picker(i) for i in items]}


def pick_first(confidence="high"):
    return lambda item: {
        "index": item["index"],
        "candidateID": item["candidates"][0]["id"] if item["candidates"] else None,
        "suggestedName": None,
        "confidence": confidence,
    }


class BestGuessTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def flow(self, texts, guesser, allergies="known"):
        recorded = {"status": "unknown"} if allergies == "unknown" else {"status": allergies, "ingredientIDs": []}
        result = analyze_normalized_routine(
            normalization(texts), {"period": "pm", "recordedAllergies": recorded},
            CANONICAL, REFERENCES, StubProvider(NO_FINDINGS))
        result = apply_best_guess_tier(result, self.reference, guesser, allergy_status=allergies)
        return apply_no_rule_tier(result, allergy_status=allergies)

    def test_a_misspelled_plain_ingredient_is_read_as_a_labeled_guess(self):
        guesser = StubGuesser(pick_first())
        result = self.flow(["Jasminum Officinale Flowr Extract"], guesser)
        self.assertEqual(result["completeness"], "complete")
        coverage = result["coverage"]
        self.assertEqual(coverage["bestGuessCount"], 1)
        self.assertEqual(coverage["bestGuessIngredients"][0]["originalText"], "Jasminum Officinale Flowr Extract")
        body = _public_analysis_body(result, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertIn("Best guess", body["summary"])
        self.assertIn("not verified matches", body["summary"])

    def test_low_confidence_is_accepted_but_labeled_as_low(self):
        result = self.flow(["Jasminum Officinale Flowr Extract"], StubGuesser(pick_first("low")))
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["coverage"]["bestGuessLowConfidenceCount"], 1)
        body = _public_analysis_body(result, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertIn("low confidence", body["summary"])

    def test_the_model_can_suggest_a_name_that_is_then_checked_against_cosing(self):
        guesser = StubGuesser(lambda i: {"index": i["index"], "candidateID": None,
                                         "suggestedName": "Aloe Barbadensis Leaf Juice", "confidence": "medium"})
        result = self.flow(["Aloe Vera Gel"], guesser)
        self.assertEqual(result["completeness"], "complete")
        guess = result["coverage"]["bestGuessIngredients"][0]
        self.assertEqual(guess["basis"], "model-suggested-name")

    def test_a_suggested_name_cosing_does_not_know_stays_a_gap(self):
        guesser = StubGuesser(lambda i: {"index": i["index"], "candidateID": None,
                                         "suggestedName": "Totally Invented Compound", "confidence": "high"})
        result = self.flow(["Aloe Vera Gel"], guesser)
        self.assertEqual(result["completeness"], "incomplete")

    def test_a_suggested_active_stays_a_gap(self):
        guesser = StubGuesser(lambda i: {"index": i["index"], "candidateID": None,
                                         "suggestedName": "Salicylic Acid", "confidence": "high"})
        result = self.flow(["BHA"], guesser)
        self.assertEqual(result["completeness"], "incomplete")

    def test_the_model_cannot_pick_something_that_was_not_offered(self):
        guesser = StubGuesser(lambda i: {"index": i["index"], "candidateID": "made-up-id", "suggestedName": None, "confidence": "high"})
        result = self.flow(["Jasminum Officinale Flowr Extract"], guesser)
        self.assertEqual(result["completeness"], "incomplete")

    def test_a_guess_that_looks_like_an_active_stays_a_gap(self):
        texts = ["Salicylic Acd"]
        self.assertTrue(candidates_for(self.reference, texts[0]))
        result = self.flow(texts, StubGuesser(pick_first()))
        self.assertEqual(result["completeness"], "incomplete")

    def test_no_provider_or_a_provider_error_changes_nothing(self):
        class Boom:
            def guess(self, items):
                raise RuntimeError("down")

        for guesser in (None, Boom()):
            result = self.flow(["Jasminum Officinale Flowr Extract"], guesser)
            self.assertEqual(result["completeness"], "incomplete")

    def test_unknown_allergies_keep_the_result_gray_even_with_a_guess(self):
        result = self.flow(["Jasminum Officinale Flowr Extract"], StubGuesser(pick_first()), allergies="unknown")
        self.assertEqual(result["completeness"], "incomplete")

    def test_text_with_no_close_candidate_is_still_offered_to_the_model(self):
        guesser = StubGuesser(pick_first())
        result = self.flow(["Zzzqx Qqqwv 998"], guesser)
        self.assertIsNotNone(guesser.seen)
        self.assertEqual(result["completeness"], "incomplete")


if __name__ == "__main__":
    unittest.main()
