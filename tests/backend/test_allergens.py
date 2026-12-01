"""A recorded allergen is always flagged, including on the AI analysis path and for names the AI identified."""

from __future__ import annotations

import unittest

from Backend import analysis_api as api
from Backend.agent.allergens import flag_recorded_allergens
from Backend.agent.matching import apply_no_rule_tier

ALLERGY = {"status": "known", "ingredientIDs": ["linalool"]}


def _clean_result(rows=None):
    """What the AI path returns when it found nothing: no findings and a green label."""
    return {
        "analysisProviderStatus": "no_relevant_references",
        "canonicalDataVersion": 1,
        "completeness": "complete",
        "outcome": "noFindings",
        "displayLabel": "No recorded conflicts",
        "summary": "No evidence-backed findings were returned from the approved references. This is not a safety guarantee.",
        "period": "AM",
        "productIDs": ["p1"],
        "findings": [],
        "coverage": {"status": "complete", "limitations": []},
        "normalization": {
            "providerStatus": "ok",
            "products": [{"productID": "p1", "ingredients": rows or []}],
        },
    }


def _without_allergy_check(result):
    out = {**result, "coverage": {k: v for k, v in result["coverage"].items() if k != "allergyCheck"}}
    return out


def _note(text="LINANOOL", reference="linalool", confidence="high", products=("p1",)):
    return {"originalText": text, "referenceID": reference, "confidence": confidence, "productIDs": list(products)}


class ConfirmedRowTests(unittest.TestCase):
    def test_a_confirmed_row_that_matches_the_recorded_allergy_is_flagged(self):
        rows = [{"index": 0, "originalText": "Linalool", "status": "matched", "ingredientID": "linalool"}]
        out = flag_recorded_allergens(_clean_result(rows), [], allergies=ALLERGY)
        [finding] = out["findings"]
        self.assertEqual(finding["outcome"], "allergen")
        self.assertEqual(finding["ingredientIDs"], ["linalool"])
        self.assertEqual(finding["productIDs"], ["p1"])
        self.assertEqual(finding["ruleStatus"], "approved")
        self.assertEqual(out["outcome"], "findings")
        self.assertNotIn("displayLabel", out)
        self.assertNotIn("No evidence-backed", out["summary"])

    def test_an_ingredient_that_is_not_recorded_changes_nothing(self):
        rows = [{"index": 0, "originalText": "Glycerin", "status": "matched", "ingredientID": "glycerin"}]
        result = _clean_result(rows)
        self.assertEqual(_without_allergy_check(flag_recorded_allergens(result, [], allergies=ALLERGY)), result)

    def test_unknown_or_empty_allergies_add_nothing(self):
        rows = [{"index": 0, "originalText": "Linalool", "status": "matched", "ingredientID": "linalool"}]
        for allergies in ({"status": "unknown"}, {"status": "known", "ingredientIDs": []}):
            result = _clean_result(rows)
            self.assertEqual(flag_recorded_allergens(result, [], allergies=allergies), result)


class AIIdentifiedTests(unittest.TestCase):
    def test_a_misspelled_name_the_ai_read_as_the_recorded_allergen_is_flagged_and_says_so(self):
        out = flag_recorded_allergens(_clean_result(), [_note()], allergies=ALLERGY)
        [finding] = out["findings"]
        self.assertEqual(finding["outcome"], "allergen")
        self.assertEqual(finding["ruleStatus"], "ai-assisted")
        self.assertIn("LINANOOL", finding["explanation"])
        self.assertIn("identified by AI", finding["explanation"])
        self.assertIn("not a verified catalog match", finding["explanation"])
        self.assertEqual(out["outcome"], "findings")

    def test_medium_confidence_is_flagged_too(self):
        out = flag_recorded_allergens(_clean_result(), [_note(confidence="medium")], allergies=ALLERGY)
        self.assertEqual(len(out["findings"]), 1)

    def test_low_confidence_is_not_flagged_but_is_listed_as_not_checked(self):
        out = flag_recorded_allergens(_clean_result(), [_note(confidence="low")], allergies=ALLERGY)
        self.assertEqual(out["findings"], [])
        self.assertIn("LINANOOL", " ".join(out["coverage"]["limitations"]))

    def test_an_ai_name_for_a_different_ingredient_is_ignored(self):
        result = _clean_result()
        out = flag_recorded_allergens(result, [_note(reference="limonene")], allergies=ALLERGY)
        self.assertEqual(_without_allergy_check(out), result)

    def test_the_same_ingredient_in_two_products_is_one_finding_listing_both(self):
        notes = [_note(products=("p1", "p2"))]
        out = flag_recorded_allergens(_clean_result(), notes, allergies=ALLERGY)
        [finding] = out["findings"]
        self.assertEqual(finding["productIDs"], ["p1", "p2"])


class EndToEndTests(unittest.TestCase):
    def test_the_green_label_never_survives_a_recorded_allergen(self):
        rows = [{"index": 0, "originalText": "Linalool", "status": "matched", "ingredientID": "linalool"}]
        result = apply_no_rule_tier(_clean_result(rows), allergy_status="known")
        self.assertNotIn("displayLabel", result)  # "No saved rules apply" has no green label, and an allergen still wins
        result = flag_recorded_allergens(result, [], allergies=ALLERGY)
        body = api._public_analysis_body(result, catalog_version=1, catalog_source="test", allergy_status="known")
        self.assertEqual(body["outcome"], "findings")
        self.assertNotIn("displayLabel", body)
        self.assertIn("allergen", [f["outcome"] for f in body["findings"]])
        self.assertNotIn("noApplicableRules", body["coverage"])  # the allergy check did find something
        self.assertNotIn("None of our saved interaction rules apply", body["summary"])


if __name__ == "__main__":
    unittest.main()


class AllergyCheckCoverageTests(unittest.TestCase):
    def test_a_clean_routine_reports_what_the_allergy_check_covered(self):
        rows = [{"index": 0, "originalText": "Glycerin", "status": "matched", "ingredientID": "glycerin"}]
        out = flag_recorded_allergens(_clean_result(rows), [], allergies=ALLERGY)
        self.assertEqual(
            out["coverage"]["allergyCheck"],
            {"recordedCount": 1, "matchCount": 0, "notFoundIDs": ["linalool"], "allIngredientsIdentified": True},
        )

    def test_a_low_confidence_name_means_not_all_ingredients_were_identified(self):
        out = flag_recorded_allergens(_clean_result(), [_note(confidence="low")], allergies=ALLERGY)
        self.assertFalse(out["coverage"]["allergyCheck"]["allIngredientsIdentified"])

    def test_a_match_is_counted(self):
        rows = [{"index": 0, "originalText": "Linalool", "status": "matched", "ingredientID": "linalool"}]
        out = flag_recorded_allergens(_clean_result(rows), [], allergies=ALLERGY)
        self.assertEqual(out["coverage"]["allergyCheck"]["matchCount"], 1)
        self.assertEqual(out["coverage"]["allergyCheck"]["notFoundIDs"], [])

    def test_no_recorded_allergies_adds_no_allergy_check(self):
        out = flag_recorded_allergens(_clean_result(), [], allergies={"status": "unknown"})
        self.assertNotIn("allergyCheck", out["coverage"])
