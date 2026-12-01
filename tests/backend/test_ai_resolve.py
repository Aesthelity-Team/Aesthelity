"""Offline tests for the AI identity step (unmatched label text, before the rules engine)."""

from __future__ import annotations

import json
import os
import unittest
from unittest import mock

from analysis_engine.ai_analysis import analyze_normalized_routine
from Backend.analysis_api import _normalization_for_products, _public_analysis_body
from Backend.agent.matching import apply_no_rule_tier
from Backend.agent.research import InMemoryStore
from Backend.agent.resolve_unmatched import (
    MAX_RESOLVE, ai_resolve_enabled, ai_resolved_note, apply_ai_resolved, expand_split_rows, resolve_unmatched_rows,
    split_parts,
)
from Backend.ingredient_catalog import load_reference_index
from test_anthropic_provider import CANONICAL, REFERENCES
from test_matching import BUNDLED, NO_FINDINGS, StubProvider, normalization


class StubResolver:
    def __init__(self, picker=None):
        self.picker = picker or (lambda item: {
            "index": item["index"], "candidateID": None, "suggestedName": None, "confidence": "high",
            "alsoContains": []})
        self.calls = 0
        self.seen = None

    def guess(self, request):
        self.calls += 1
        self.seen = request
        return {"guesses": [self.picker(i) for i in request["items"]]}


def answer(candidate=None, name=None, confidence="high", also=()):
    return lambda item: {"index": item["index"], "candidateID": candidate, "suggestedName": name,
                         "confidence": confidence, "alsoContains": list(also)}


def unmatched(text):
    return {"originalText": text, "mapping": "unmatched", "status": "unknown", "ingredientID": None,
            "suggestedID": None, "candidateIDs": [], "canonicalName": None, "analysisEligible": False,
            "tier": None, "reason": "unverified-ingredient"}


class ResolveTests(unittest.TestCase):
    def setUp(self):
        self.catalog = json.loads(BUNDLED.read_text())
        self.reference = load_reference_index(self.catalog)
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def run_rows(self, texts, resolver, store=None):
        rows = [unmatched(t) for t in texts]
        notes = resolve_unmatched_rows(
            [("p1", r) for r in rows], catalog=self.catalog, reference=self.reference, provider=resolver, store=store)
        return rows, notes

    def test_a_trade_name_the_ai_places_on_an_approved_ingredient_is_judged_by_the_rules(self):
        rows, notes = self.run_rows(["Vitamin A Trade Name"], StubResolver(answer("retinol", confidence="high")))
        self.assertEqual(rows[0]["mapping"], "confirmed")
        self.assertEqual(rows[0]["ingredientID"], "retinol")
        self.assertTrue(rows[0]["analysisEligible"])
        self.assertEqual(notes[0]["kind"], "rules")
        self.assertTrue(notes[0]["usedForRules"])

    def test_medium_confidence_on_an_approved_ingredient_is_still_used_for_the_rules(self):
        rows, notes = self.run_rows(["Retnol Complex"], StubResolver(answer("retinol", confidence="medium")))
        self.assertEqual(rows[0]["mapping"], "confirmed")
        self.assertEqual(notes[0]["confidence"], "medium")

    def test_low_confidence_on_an_approved_ingredient_is_shown_but_not_used(self):
        rows, notes = self.run_rows(["Retnol Complex"], StubResolver(answer("retinol", confidence="low")))
        self.assertEqual(rows[0]["mapping"], "unmatched")
        self.assertEqual(notes[0]["kind"], "unsure-rules")
        self.assertFalse(notes[0]["usedForRules"])

    def test_a_misspelling_is_read_as_the_closest_catalog_ingredient(self):
        def first_candidate(item):
            options = item["candidates"]
            return {"index": item["index"], "candidateID": options[0]["id"] if options else None,
                    "suggestedName": None, "confidence": "high", "alsoContains": []}
        rows, notes = self.run_rows(["Jasminum Officinale Flowr Extract"], StubResolver(first_candidate))
        self.assertEqual(notes[0]["kind"], "catalog")
        self.assertEqual(rows[0]["mapping"], "uncertain")
        self.assertEqual(rows[0]["tier"], "reference")
        self.assertFalse(rows[0]["analysisEligible"])

    def test_a_misspelling_that_arrives_as_uncertain_is_resolved_too(self):
        def first_candidate(item):
            options = item["candidates"]
            return {"index": item["index"], "candidateID": options[0]["id"] if options else None,
                    "suggestedName": None, "confidence": "high", "alsoContains": []}
        for mapping in ("uncertain", "ambiguous"):
            row = {**unmatched("LINANOOL"), "mapping": mapping, "status": mapping, "reason": "normalization-uncertain"}
            resolver = StubResolver(first_candidate)
            notes = resolve_unmatched_rows([("p1", row)], catalog=self.catalog, reference=self.reference, provider=resolver)
            self.assertEqual(resolver.calls, 1, mapping)
            self.assertEqual(len(notes), 1, mapping)
            self.assertIn(notes[0]["kind"], {"catalog", "rules"})
            self.assertEqual(row["source"], "ai-resolved")

    def test_a_confirmed_row_is_never_sent_to_the_ai(self):
        row = {**unmatched("LINANOOL"), "mapping": "confirmed", "status": "resolved", "ingredientID": "x"}
        resolver = StubResolver()
        resolve_unmatched_rows([("p1", row)], catalog=self.catalog, reference=self.reference, provider=resolver)
        self.assertEqual(resolver.calls, 0)

    def test_an_ingredient_that_is_not_in_the_catalog_is_still_named_with_its_confidence(self):
        rows, notes = self.run_rows(
            ["Totally New Peptide Complex"], StubResolver(answer(None, "Zorblaxyl Peptide-77", "medium")))
        self.assertEqual(notes[0]["kind"], "outside")
        self.assertEqual(notes[0]["resolvedName"], "Zorblaxyl Peptide-77")
        self.assertEqual(rows[0]["mapping"], "unmatched")

    def test_a_skin_active_outside_the_approved_list_is_flagged_as_not_checked(self):
        _, notes = self.run_rows(
            ["Granactive Retinoid 2%"], StubResolver(answer(None, "Hydroxypinacolone Retinoate", "high")))
        self.assertTrue(notes[0]["activeLooking"])
        self.assertFalse(notes[0]["usedForRules"])

    def test_text_that_is_not_an_ingredient_gets_no_answer(self):
        rows, notes = self.run_rows(["xqzvkpl"], StubResolver())
        self.assertEqual(notes, [])
        self.assertEqual(rows[0]["mapping"], "unmatched")

    def test_the_ai_cannot_pick_an_id_that_was_not_offered(self):
        rows, notes = self.run_rows(["Vitamin A Trade Name"], StubResolver(answer("made-up-id")))
        self.assertEqual(notes, [])
        self.assertEqual(rows[0]["mapping"], "unmatched")

    def test_a_suggested_name_is_checked_against_the_lists(self):
        rows, notes = self.run_rows(["Aloe Vera Gel"], StubResolver(answer(None, "Aloe Barbadensis Leaf Juice", "medium")))
        self.assertEqual(notes[0]["kind"], "catalog")
        self.assertEqual(notes[0]["resolvedName"].lower().startswith("aloe"), True)

    def test_names_our_own_list_already_knows_are_not_sent_to_the_ai(self):
        resolver = StubResolver()
        self.run_rows(["Aloe Barbadensis Leaf Juice", "12", "  "], resolver)
        self.assertEqual(resolver.calls, 0)

    def test_the_request_carries_the_approved_ingredients_for_the_ai_to_choose_from(self):
        resolver = StubResolver()
        self.run_rows(["Vitamin A Trade Name"], resolver)
        ids = {item["id"] for item in resolver.seen["approvedIngredients"]}
        self.assertIn("retinol", ids)

    def test_no_provider_leaves_everything_as_it_was(self):
        rows, notes = self.run_rows(["Vitamin A Trade Name"], None)
        self.assertEqual(notes, [])
        self.assertEqual(rows[0]["mapping"], "unmatched")

    def test_a_failing_provider_never_breaks_the_analysis(self):
        class Broken:
            def guess(self, request):
                raise RuntimeError("provider_rate_limited")
        rows, notes = self.run_rows(["Vitamin A Trade Name"], Broken())
        self.assertEqual(notes, [])
        self.assertEqual(rows[0]["mapping"], "unmatched")

    def test_an_answer_is_remembered_so_the_same_text_is_not_asked_twice(self):
        store = InMemoryStore()
        first = StubResolver(answer("retinol", confidence="high"))
        self.run_rows(["Vitamin A Trade Name"], first, store)
        second = StubResolver()
        rows, notes = self.run_rows(["Vitamin A Trade Name"], second, store)
        self.assertEqual(first.calls, 1)
        self.assertEqual(second.calls, 0)
        self.assertEqual(rows[0]["mapping"], "confirmed")

    def test_only_a_limited_number_of_texts_are_asked_at_once(self):
        resolver = StubResolver()
        self.run_rows([f"Mystery Compound {chr(97 + i)}{chr(97 + i)}x" for i in range(20)], resolver)
        self.assertEqual(len(resolver.seen["items"]), MAX_RESOLVE)

    def test_an_active_the_official_list_knows_exactly_is_identified_without_the_ai(self):
        resolver = StubResolver()
        rows, notes = self.run_rows(["HYDROXYPINACOLONE RETINOATE"], resolver)
        self.assertEqual(resolver.calls, 0)
        self.assertEqual(notes[0]["confidence"], "exact")
        self.assertEqual(notes[0]["kind"], "catalog")
        self.assertTrue(notes[0]["activeLooking"])
        self.assertFalse(notes[0]["quiet"])
        self.assertEqual(rows[0]["mapping"], "uncertain")

    def test_an_entry_with_several_ingredients_is_split_into_one_row_each(self):
        resolver = StubResolver()
        rows, notes = self.run_rows(["Limonene. Linalool"], resolver)
        self.assertEqual(split_parts("Limonene. Linalool"), ["Limonene", "Linalool"])
        expanded = expand_split_rows(rows)
        self.assertEqual([r["originalText"] for r in expanded], ["Limonene", "Linalool"])
        self.assertTrue(all(r["mapping"] == "confirmed" for r in expanded))
        self.assertEqual(resolver.calls, 0)

    def test_a_split_entry_keeps_the_parts_that_cannot_be_identified_as_gaps(self):
        rows, _ = self.run_rows(["Limonene and xqzvkpl"], StubResolver())
        expanded = expand_split_rows(rows)
        self.assertEqual([r["mapping"] for r in expanded], ["confirmed", "unmatched"])
        self.assertEqual(expanded[1]["originalText"], "xqzvkpl")

    def test_the_ai_can_say_that_a_text_has_several_ingredients_run_together(self):
        text = "Mystery Blend Alpha Beta"
        rows, notes = self.run_rows(
            [text], StubResolver(answer(None, "Propanediol", "medium", also=["Caprylic/Capric Triglyceride"])))
        expanded = expand_split_rows(rows)
        self.assertEqual(len(expanded), 2)
        self.assertEqual(expanded[1]["ingredientID"], "caprylic-capric-triglyceride")
        self.assertEqual(expanded[1]["mapping"], "confirmed")

    def test_plain_ingredients_found_inside_a_split_entry_stay_out_of_the_note(self):
        _, notes = self.run_rows(["Aloe Barbadensis Leaf Juice. Glycerin"], StubResolver())
        self.assertTrue(all(n["quiet"] for n in notes))
        coverage = {"aiResolvedIngredients": notes}
        self.assertEqual(ai_resolved_note(coverage), "")

    def test_the_log_always_says_what_the_step_did(self):
        with mock.patch("builtins.print") as printed:
            self.run_rows(["Aloe Barbadensis Leaf Juice"], StubResolver())
            resolve_unmatched_rows([], catalog=self.catalog, reference=self.reference, provider=None)
        lines = " ".join(str(c.args[0]) for c in printed.call_args_list)
        self.assertIn("asked the AI about 0", lines)
        self.assertIn("no unmatched names", lines)

    def test_the_step_can_be_turned_off(self):
        with mock.patch.dict(os.environ, {"AESTHELITY_AI_RESOLVE": "0"}):
            self.assertFalse(ai_resolve_enabled())
        with mock.patch.dict(os.environ, {"AESTHELITY_AI_RESOLVE": "1"}):
            self.assertTrue(ai_resolve_enabled())


class ResultTests(unittest.TestCase):
    def setUp(self):
        self.catalog = json.loads(BUNDLED.read_text())
        self.reference = load_reference_index(self.catalog)
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def flow(self, texts, picker):
        result = analyze_normalized_routine(
            normalization(texts), {"period": "pm", "recordedAllergies": {"status": "known", "ingredientIDs": []}},
            CANONICAL, REFERENCES, StubProvider(NO_FINDINGS))
        rows = [unmatched(t) for t in texts]
        notes = resolve_unmatched_rows(
            [("serum", r) for r in rows], catalog=self.catalog, reference=self.reference,
            provider=StubResolver(picker))
        result = apply_ai_resolved(result, notes, allergy_status="known")
        return apply_no_rule_tier(result, allergy_status="known")

    def test_an_ai_identified_ingredient_no_longer_leaves_a_coverage_gap(self):
        result = self.flow(["Totally New Peptide Complex"], answer(None, "Zorblaxyl Peptide-77", "medium"))
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["coverage"]["aiResolvedCount"], 1)
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 0)
        body = _public_analysis_body(result, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertEqual(body["displayLabel"], "No recorded conflicts")
        self.assertIn("not directly matched to our ingredient catalog", body["summary"])
        self.assertIn("medium confidence", body["summary"])
        self.assertIn("not a safety guarantee", body["summary"])

    def test_an_active_the_rules_do_not_cover_says_so_in_the_note(self):
        result = self.flow(["Granactive Retinoid 2%"], answer(None, "Hydroxypinacolone Retinoate", "high"))
        self.assertEqual(result["completeness"], "complete")
        note = ai_resolved_note(result["coverage"])
        self.assertIn("Granactive Retinoid 2%", note)
        self.assertIn("high confidence", note)
        self.assertIn("interactions were not checked", note)

    def test_a_low_confidence_match_to_an_approved_ingredient_keeps_the_gap(self):
        result = self.flow(["Retnol Complex"], answer("retinol", confidence="low"))
        self.assertEqual(result["completeness"], "incomplete")
        self.assertIn("not used in the rules check", ai_resolved_note(result["coverage"]))

    def test_the_retinoid_ingredient_no_longer_leaves_a_coverage_gap(self):
        result = self.flow(["HYDROXYPINACOLONE RETINOATE"], answer())
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 0)
        note = ai_resolved_note(result["coverage"])
        self.assertIn("exact name in the official ingredient list", note)
        self.assertIn("interactions were not checked", note)

    def test_text_that_is_not_an_ingredient_stays_a_gap(self):
        result = self.flow(["xqzvkpl"], answer(None, None, "high"))
        self.assertEqual(result["completeness"], "incomplete")
        self.assertNotIn("aiResolvedIngredients", result["coverage"])

    def test_no_notes_changes_nothing(self):
        result = self.flow(["xqzvkpl"], answer())
        self.assertEqual(result["completeness"], "incomplete")


class EngineInputTests(unittest.TestCase):
    def setUp(self):
        self.catalog = json.loads(BUNDLED.read_text())
        self.reference = load_reference_index(self.catalog)
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def product(self, texts):
        return {
            "productID": "serum", "catalogVersion": 1, "listStatus": "complete",
            "ingredients": [{"original_text": t, "mapping": "unmatched", "ingredient_id": None,
                             "suggested_id": None, "candidate_ids": [], "formulation": None} for t in texts],
        }

    def test_an_ai_resolved_approved_ingredient_reaches_the_rules_as_a_match(self):
        notes: list = []
        normalization_body, _ = _normalization_for_products(
            [self.product(["Vitamin A Trade Name"])], self.catalog, self.reference, 1, None,
            ai_resolver=StubResolver(answer("retinol", confidence="high")), ai_notes=notes)
        row = normalization_body["products"][0]["ingredients"][0]
        self.assertEqual(row["status"], "matched")
        self.assertEqual(row["canonicalName"], "Retinol")
        self.assertIn("ai-resolved", row["reason"])
        self.assertEqual(notes[0]["kind"], "rules")

    def test_without_a_resolver_the_row_stays_unknown(self):
        normalization_body, _ = _normalization_for_products(
            [self.product(["Vitamin A Trade Name"])], self.catalog, self.reference, 1, None)
        self.assertEqual(normalization_body["products"][0]["ingredients"][0]["status"], "unknown")

    def test_a_stale_catalog_version_is_never_resolved_by_the_ai(self):
        product = self.product(["Vitamin A Trade Name"])
        product["catalogVersion"] = 0
        resolver = StubResolver(answer("retinol"))
        notes: list = []
        _normalization_for_products([product], self.catalog, self.reference, 1, None,
                                    ai_resolver=resolver, ai_notes=notes)
        self.assertEqual(resolver.calls, 0)
        self.assertEqual(notes, [])


if __name__ == "__main__":
    unittest.main()
