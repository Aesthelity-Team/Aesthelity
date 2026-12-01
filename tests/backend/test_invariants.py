"""The last step keeps the promises we make, even if an earlier step broke them."""

from __future__ import annotations

import unittest

from Backend.agent.invariants import enforce_invariants

ALLERGY = {"status": "known", "ingredientIDs": ["linalool"]}
LINALOOL_ROW = {"index": 0, "originalText": "Linalool", "status": "matched", "ingredientID": "linalool"}


def _result(**overrides):
    base = {
        "outcome": "noFindings",
        "completeness": "complete",
        "displayLabel": "No recorded conflicts",
        "findings": [],
        "coverage": {"status": "complete", "unknownIngredientCount": 0, "missingReferenceCount": 0},
        "normalization": {"products": [{"productID": "p1", "ingredients": []}]},
    }
    base.update(overrides)
    return base


class AllergenInvariantTests(unittest.TestCase):
    def test_a_missed_allergen_is_added_and_reported(self):
        result = _result(normalization={"products": [{"productID": "p1", "ingredients": [LINALOOL_ROW]}]})
        out, repairs = enforce_invariants(result, allergies=ALLERGY)
        self.assertEqual([f["outcome"] for f in out["findings"]], ["allergen"])
        self.assertEqual(out["outcome"], "findings")
        self.assertNotIn("displayLabel", out)
        self.assertEqual(repairs[0], "allergen-finding-added:linalool")

    def test_an_allergen_already_flagged_changes_nothing(self):
        result = _result(
            normalization={"products": [{"productID": "p1", "ingredients": [LINALOOL_ROW]}]},
            findings=[{"outcome": "allergen", "ingredientIDs": ["linalool"], "productIDs": ["p1"]}],
            outcome="findings",
        )
        result.pop("displayLabel")
        out, repairs = enforce_invariants(result, allergies=ALLERGY)
        self.assertEqual(repairs, [])
        self.assertEqual(out, result)

    def test_a_flag_for_another_product_does_not_cover_this_one(self):
        result = _result(
            normalization={"products": [{"productID": "p2", "ingredients": [LINALOOL_ROW]}]},
            findings=[{"outcome": "allergen", "ingredientIDs": ["linalool"], "productIDs": ["p1"]}],
            outcome="findings",
        )
        result.pop("displayLabel")
        _, repairs = enforce_invariants(result, allergies=ALLERGY)
        self.assertEqual(repairs[0], "allergen-finding-added:linalool")

    def test_unknown_allergy_status_adds_nothing(self):
        result = _result(normalization={"products": [{"productID": "p1", "ingredients": [LINALOOL_ROW]}]})
        _, repairs = enforce_invariants(result, allergies={"status": "unknown"})
        self.assertNotIn("allergen-finding-added:linalool", repairs)


class CompletenessAndLabelTests(unittest.TestCase):
    def test_complete_with_unknown_ingredients_becomes_incomplete(self):
        result = _result(coverage={"status": "complete", "unknownIngredientCount": 2, "missingReferenceCount": 0})
        out, repairs = enforce_invariants(result, allergies={"status": "unknown"})
        self.assertEqual(out["completeness"], "incomplete")
        self.assertEqual(out["coverage"]["status"], "incomplete")
        self.assertNotIn("displayLabel", out)
        self.assertIn("complete-with-unknown-ingredients", repairs)

    def test_the_green_label_is_removed_when_no_rule_applied(self):
        result = _result(coverage={"status": "complete", "unknownIngredientCount": 0, "noApplicableRules": True})
        out, repairs = enforce_invariants(result, allergies={"status": "unknown"})
        self.assertNotIn("displayLabel", out)
        self.assertEqual(repairs, ["green-label-removed"])

    def test_no_findings_with_a_caution_becomes_findings(self):
        result = _result(findings=[{"outcome": "caution", "ingredientIDs": [], "productIDs": []}])
        out, repairs = enforce_invariants(result, allergies={"status": "unknown"})
        self.assertEqual(out["outcome"], "findings")
        self.assertIn("no-findings-with-findings", repairs)
        self.assertNotIn("displayLabel", out)

    def test_a_clean_result_where_rules_ran_is_untouched(self):
        result = _result()
        out, repairs = enforce_invariants(result, allergies={"status": "unknown"})
        self.assertEqual(repairs, [])
        self.assertEqual(out, result)

    def test_the_input_is_not_changed(self):
        result = _result(coverage={"status": "complete", "unknownIngredientCount": 2})
        before = repr(result)
        enforce_invariants(result, allergies={"status": "unknown"})
        self.assertEqual(repr(result), before)


if __name__ == "__main__":
    unittest.main()
