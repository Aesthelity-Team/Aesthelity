"""Offline tests for the optional recognized-ingredient tier."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from analysis_engine.ai_analysis import analyze_normalized_routine
from Backend.analysis_api import _public_analysis_body
from Backend.ingredient_catalog import load_reference_index
from Backend.agent.matching import apply_no_rule_tier, apply_recognized_tier, explain_gray
from test_anthropic_provider import CANONICAL, REFERENCES

BUNDLED = Path("Aesthelity/Aesthelity/Resources/SampleData/ingredient-aliases.json")


class StubProvider:
    def __init__(self, output):
        self.output = output

    def generate(self, context):
        return self.output


NO_FINDINGS = {"assessment": "no_findings", "findings": []}


def normalization(extra_rows, list_status="complete"):
    def row(i, text, status, name):
        return {"index": i, "originalText": text, "status": status, "canonicalName": name,
                "proposedName": None, "reason": "test"}
    rows = [row(0, "Retinol", "matched", "Retinol")]
    rows += [row(i + 1, text, "unknown", None) for i, text in enumerate(extra_rows)]
    return {
        "contractVersion": 1, "normalizationID": "n1", "promptVersion": "p", "providerStatus": "ok",
        "canonicalDataVersion": 1, "referenceVersion": 1,
        "products": [{"productID": "serum", "listStatus": list_status, "ingredients": rows}],
    }


class RecognizedTierTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def run_flow(self, extra_rows, allergies="known", output=NO_FINDINGS, list_status="complete", recognize=True):
        recorded = {"status": "unknown"} if allergies == "unknown" else {"status": allergies, "ingredientIDs": []}
        routine = {"period": "pm", "recordedAllergies": recorded}
        result = analyze_normalized_routine(
            normalization(extra_rows, list_status), routine, CANONICAL, REFERENCES, StubProvider(output))
        if recognize:
            result = apply_recognized_tier(result, self.reference, allergy_status=allergies)
        return result

    def test_without_the_mode_an_unverified_ingredient_keeps_the_routine_gray(self):
        result = self.run_flow(["Aloe Barbadensis Leaf Juice"], recognize=False)
        self.assertEqual(result["completeness"], "incomplete")

    def test_a_recognized_plain_ingredient_no_longer_blocks_a_result(self):
        result = self.run_flow(["Aloe Barbadensis Leaf Juice"])
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["displayLabel"], "No recorded conflicts")
        self.assertEqual(result["coverage"]["recognizedWithoutRuleCount"], 1)
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 0)
        body = _public_analysis_body(result, catalog_version=1, catalog_source="test", allergy_status="known")
        self.assertEqual(body["outcome"], "noFindings")
        self.assertIn("not covered by any approved rule", body["summary"])
        self.assertIn("not a safety guarantee", body["summary"])

    def test_a_label_with_a_common_name_in_parentheses_is_recognized(self):
        result = self.run_flow(["CI 19140 (Yellow 5)"])
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["coverage"]["recognizedWithoutRuleCount"], 1)

    def test_an_ingredient_cosing_does_not_recognize_stays_gray(self):
        result = self.run_flow(["Zzz Madeup Ingredient 123"])
        self.assertEqual(result["completeness"], "incomplete")
        self.assertTrue(any(f["ruleID"] == "coverage.unresolved-input" for f in result["findings"]))

    def test_a_recognized_active_without_an_approved_class_stays_gray(self):
        for name in ["Retinyl Palmitate", "Lactic Acid", "Zinc Peroxide"]:
            with self.subTest(name=name):
                result = self.run_flow([name])
                self.assertEqual(result["completeness"], "incomplete")
                self.assertNotIn("recognizedWithoutRuleCount", result["coverage"])

    def test_unknown_allergies_and_partial_lists_stay_gray(self):
        self.assertEqual(self.run_flow(["Aloe Barbadensis Leaf Juice"], allergies="unknown")["completeness"], "incomplete")
        partial = self.run_flow(["Aloe Barbadensis Leaf Juice"], list_status="partial")
        self.assertEqual(partial["completeness"], "incomplete")

    def test_the_ai_is_not_asked_when_no_reference_applies(self):
        output = {"assessment": "insufficient_evidence", "findings": []}
        result = self.run_flow(["Aloe Barbadensis Leaf Juice"], output=output)
        self.assertEqual(result["completeness"], "complete")

    def test_mixed_list_keeps_gray_for_the_unrecognized_row_only(self):
        result = self.run_flow(["Aloe Barbadensis Leaf Juice", "Zzz Madeup Ingredient 123"])
        self.assertEqual(result["completeness"], "incomplete")
        texts = [f.get("originalText") for f in result["findings"] if f["ruleID"] == "coverage.unresolved-input"]
        self.assertEqual(texts, ["Zzz Madeup Ingredient 123"])
        self.assertEqual(result["coverage"]["recognizedWithoutRuleCount"], 1)

    def test_explain_gray_names_each_blocker(self):
        result = self.run_flow(["Zzz Madeup Ingredient 123"], allergies="unknown")
        reasons = " | ".join(explain_gray(result, allergy_status="unknown"))
        self.assertIn("allergies not recorded", reasons)
        self.assertIn("Zzz Madeup Ingredient 123", reasons)

    def test_input_result_is_not_mutated(self):
        routine = {"period": "pm", "recordedAllergies": {"status": "known", "ingredientIDs": []}}
        result = analyze_normalized_routine(normalization(["Aloe Barbadensis Leaf Juice"]), routine, CANONICAL,
                                            REFERENCES, StubProvider(NO_FINDINGS))
        before = json.dumps(result, sort_keys=True)
        apply_recognized_tier(result, self.reference, allergy_status="known")
        self.assertEqual(before, json.dumps(result, sort_keys=True))


WATER_CANONICAL = [*CANONICAL, {"id": "water", "canonicalName": "Water", "classes": ["solvent"]}]


class NoRuleTierTests(unittest.TestCase):
    """Ingredients that no approved rule covers (the engine reports no_relevant_references)."""

    def run_flow(self, rows, allergies="known", list_status="complete"):
        def row(i, text, status, name):
            return {"index": i, "originalText": text, "status": status, "canonicalName": name,
                    "proposedName": None, "reason": "test"}
        norm = {
            "contractVersion": 1, "normalizationID": "n2", "promptVersion": "p", "providerStatus": "ok",
            "canonicalDataVersion": 1, "referenceVersion": 1,
            "products": [{"productID": "toner", "listStatus": list_status,
                          "ingredients": [row(i, t, st, n) for i, (t, st, n) in enumerate(rows)]}],
        }
        recorded = {"status": "unknown"} if allergies == "unknown" else {"status": allergies, "ingredientIDs": []}
        result = analyze_normalized_routine(norm, {"period": "am", "recordedAllergies": recorded},
                                            WATER_CANONICAL, REFERENCES, StubProvider(NO_FINDINGS))
        return result, apply_no_rule_tier(result, allergy_status=allergies)

    def test_engine_alone_is_gray_when_no_rule_applies(self):
        before, _ = self.run_flow([("Water", "matched", "Water")])
        self.assertEqual(before["analysisProviderStatus"], "no_relevant_references")
        self.assertEqual(before["completeness"], "incomplete")

    def test_no_rule_applied_is_complete_but_never_green_and_never_safe(self):
        _, after = self.run_flow([("Water", "matched", "Water")])
        self.assertEqual(after["completeness"], "complete")
        self.assertEqual(after["outcome"], "noFindings")
        self.assertEqual(after["findings"], [])
        self.assertNotIn("displayLabel", after)
        self.assertTrue(after["coverage"]["noApplicableRules"])
        body = _public_analysis_body(after, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertEqual(body["outcome"], "noFindings")
        self.assertEqual(body["completeness"], "complete")
        self.assertNotIn("displayLabel", body)
        self.assertIn("None of our saved interaction rules apply", body["summary"])
        self.assertIn("no interactions were checked", body["summary"])
        self.assertIn("not a safety guarantee", body["summary"])

    def test_stays_gray_for_unknown_allergies_or_unverified_ingredients_or_partial_lists(self):
        for kwargs in (
            {"rows": [("Water", "matched", "Water")], "allergies": "unknown"},
            {"rows": [("Water", "matched", "Water"), ("Zzz Madeup 1", "unknown", None)]},
            {"rows": [("Water", "matched", "Water")], "list_status": "partial"},
        ):
            with self.subTest(kwargs=kwargs):
                _, after = self.run_flow(**kwargs)
                self.assertEqual(after["completeness"], "incomplete")

    def test_does_not_apply_when_a_rule_does_apply(self):
        routine = normalization([])
        routine["products"][0]["ingredients"].append(
            {"index": 1, "originalText": "Glycolic Acid", "status": "matched", "canonicalName": "Glycolic Acid",
             "proposedName": None, "reason": "test"})
        result = analyze_normalized_routine(
            routine, {"period": "pm", "recordedAllergies": {"status": "known", "ingredientIDs": []}},
            CANONICAL, REFERENCES, StubProvider(NO_FINDINGS))
        after = apply_no_rule_tier(result, allergy_status="known")
        self.assertEqual(after["outcome"], "findings")
        self.assertNotIn("noApplicableRules", after["coverage"])


if __name__ == "__main__":
    unittest.main()
