import csv
import tempfile
import unittest
from pathlib import Path

from Backend.agent.unmatched_report import build_report, cleanup_candidates, format_report, prepare, split_parts, write_csv
from Backend.analysis_api import CATALOG_PATH
from Backend.ingredient_catalog import load_reference_index
from analysis_engine.product_input import load_alias_catalog

CATALOG = load_alias_catalog(CATALOG_PATH)
REFERENCE = load_reference_index(CATALOG)

PRODUCTS = [
    {"id": "a", "ingredients": ["Water", "Glycerin", "Vitamin C", "Zzqx Mystery Extract", "Glycol Tallate"]},
    {"id": "b", "ingredients": ["aqua", "GLYCERIN", "Zzqx Mystery Extract", "Another Unknown Blend"]},
    {"id": "c", "ingredients": [{"originalText": "Water"}, "", None, 5]},
]


@unittest.skipIf(REFERENCE is None, "full ingredient list not available")
class UnmatchedReportTests(unittest.TestCase):
    def setUp(self):
        self.report = build_report(PRODUCTS, CATALOG, REFERENCE)
        self.groups = {g: {i["name"].lower(): i for i in items} for g, items in self.report["groups"].items()}

    def test_groups_names_and_ignores_case_and_junk(self):
        self.assertEqual(self.report["distinctNames"], 7)
        self.assertEqual(set(self.groups["confirmed"]), {"water", "aqua", "glycerin"})
        self.assertIn("vitamin c", self.groups["ambiguous"])
        self.assertIn("glycol tallate", self.groups["recognized"])

    def test_unmatched_sorted_by_products_using_them(self):
        names = [item["name"] for item in self.report["groups"]["unmatched"]]
        self.assertEqual(names, ["Zzqx Mystery Extract", "Another Unknown Blend"])
        self.assertEqual(self.report["groups"]["unmatched"][0]["products"], 2)

    def test_counts_products_using_a_name_once(self):
        self.assertEqual(self.groups["confirmed"]["glycerin"]["products"], 2)  # "Glycerin" and "GLYCERIN" are one name

    def test_text_and_csv_output(self):
        text = format_report(self.report, top=1)
        self.assertIn("Distinct ingredient names on products: 7", text)
        self.assertIn("Zzqx Mystery Extract", text)
        self.assertNotIn("Another Unknown Blend", text)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "out.csv"
            write_csv(self.report, path)
            with path.open(encoding="utf-8") as handle:
                rows = list(csv.reader(handle))
        self.assertEqual(rows[0], ["group", "name", "productsUsing", "matchedTo", "cleanedTo", "rule", "suggestion", "similarity", "handledByApp"])
        self.assertEqual(len(rows), 1 + 7)

    def test_empty_input(self):
        report = build_report([], CATALOG, REFERENCE)
        self.assertEqual(report["distinctNames"], 0)
        self.assertIn("Distinct ingredient names on products: 0", format_report(report))


class CleanupRuleTests(unittest.TestCase):
    def rules(self, text):
        return {value: rule for rule, value in cleanup_candidates(text)}

    def test_each_rule(self):
        self.assertIn("1,2-Hexanediol", self.rules("2-Hexanediol"))
        self.assertIn("2,6-Naphthalate", self.rules("6-Naphthalate"))
        self.assertIn("Phenoxyethanol", self.rules("Phenoxy - ethanol"))
        self.assertIn("Octisalate", self.rules("Octisalate 5%"))
        self.assertIn("3-O-Ethyl Ascorbic Acid", self.rules("3-0-Ethyl Ascorbic Acid"))
        self.assertEqual(
            set(self.rules("CI 77891/TITANIUM DIOXIDE")), {"CI 77891", "TITANIUM DIOXIDE"})
        self.assertIn("TITANIUM DIOXIDE", self.rules("TITANIUM DIOXIDE [NANO] / TITANIUM DIOXIDE"))
        self.assertIn("ci 77491", self.rules("iron oxides (ci 77491)"))

    def test_big_leading_numbers_do_not_explode(self):
        import time

        start = time.time()
        self.assertEqual(cleanup_candidates("77891-Hydroxy Thing"), [])
        self.assertLessEqual(len(cleanup_candidates("20-Hydroxy Thing")), 12)
        self.assertLess(time.time() - start, 1)

    def test_zero_for_letter_o_and_and_blends(self):
        self.assertIn("O-CYMEN-5-OL", self.rules("0-CYMEN-5-OL"))
        self.assertIn("O-Cymen-5-OL", self.rules("O-Cymen-5-01"))
        self.assertEqual(split_parts("Glyceryl Stearate (and) PEG-100 Stearate"), ["Glyceryl Stearate", "PEG-100 Stearate"])

    def test_clean_names_get_no_candidates(self):
        self.assertEqual(cleanup_candidates("Glycerin"), [])
        self.assertEqual(cleanup_candidates("1,2-Hexanediol"), [])


@unittest.skipIf(REFERENCE is None, "full ingredient list not available")
class CleanupInReportTests(unittest.TestCase):
    def setUp(self):
        products = [{"id": "a", "ingredients": ["2-Hexanediol", "Phenoxy - ethanol", "Avobenzone 3%", "iron oxides (ci 77491)",
                                              "Iron Oxides", "Cera Alba (Beeswax)", "Suya Dayanikli", "Camosine"]}]
        self.report = build_report(products, CATALOG, REFERENCE)
        self.fixed = {item["name"]: item for item in self.report["groups"]["fixable"]}

    def test_fixable_names_show_the_cleaned_form_and_rule(self):
        self.assertEqual(self.fixed["2-Hexanediol"]["cleanedTo"], "1,2-Hexanediol")
        self.assertEqual(self.fixed["Phenoxy - ethanol"]["cleanedTo"], "Phenoxyethanol")
        self.assertEqual(self.fixed["Avobenzone 3%"]["rule"], "removed a percentage")
        self.assertTrue(self.fixed["2-Hexanediol"]["matchedTo"])

    def test_ci_number_settles_an_ambiguous_name_but_nothing_else_does(self):
        self.assertIn("iron oxides (ci 77491)", self.fixed)
        ambiguous = {item["name"] for item in self.report["groups"]["ambiguous"]}
        self.assertIn("Iron Oxides", ambiguous)
        self.assertIn("Cera Alba (Beeswax)", ambiguous)
        self.assertNotIn("Cera Alba (Beeswax)", self.fixed)

    def test_names_cleanup_cannot_match_stay_unmatched(self):
        unmatched = {item["name"] for item in self.report["groups"]["unmatched"]}
        self.assertEqual(unmatched, {"Suya Dayanikli", "Camosine"})


class RoundTwoTests(unittest.TestCase):
    def test_prepare_removes_accents_headings_and_trailing_sentences(self):
        self.assertEqual(prepare("Glycérine"), ("Glycerine", ["removed accents"]))
        self.assertEqual(prepare("INGRÉDIENTS: Aqua")[0], "Aqua")
        self.assertEqual(prepare("Dehydroacetic Acid. (note). pH: 5")[0], "Dehydroacetic Acid")
        self.assertEqual(prepare("Glycerin"), ("Glycerin", []))

    def test_split_parts(self):
        self.assertEqual(split_parts("Phenoxyethanol and Ethylhexylglycerin"), ["Phenoxyethanol", "Ethylhexylglycerin"])
        self.assertEqual(split_parts("Sodium Hyaluronate + Glycerin"), ["Sodium Hyaluronate", "Glycerin"])
        self.assertEqual(split_parts("Sand Dune Extract"), [])  # no standalone "and" word
        self.assertEqual(split_parts("Glycerin"), [])


@unittest.skipIf(REFERENCE is None, "full ingredient list not available")
class RoundTwoInReportTests(unittest.TestCase):
    def setUp(self):
        names = ["Glycérine", "INGRÉDIENTS: Aqua", "Phenoxyethanol and Ethylhexylglycerin",
                 "BisEthylhexyloxyphenol Methoxyphenyl Triazine", "XANTHAM GUM", "TOCOPHEROL ACETATE",
                 "Totally Unrelated Zzqx Blend", "Phenoxyethanol and Zzqx Blend"]
        self.report = build_report([{"id": "a", "ingredients": names}, {"id": "b", "ingredients": names}], CATALOG, REFERENCE)
        self.fixed = {i["name"]: i for i in self.report["groups"]["fixable"]}
        self.suggested = {i["name"]: i for i in self.report["groups"]["suggested"]}
        self.unmatched = {i["name"] for i in self.report["groups"]["unmatched"]}

    def test_fixable_by_accents_heading_and_spacing(self):
        self.assertEqual(self.fixed["Glycérine"]["cleanedTo"], "Glycerine")
        self.assertEqual(self.fixed["INGRÉDIENTS: Aqua"]["cleanedTo"], "Aqua")
        self.assertIn("different spacing", self.fixed["BisEthylhexyloxyphenol Methoxyphenyl Triazine"]["rule"])

    def test_two_ingredients_in_one_entry_only_when_both_match(self):
        self.assertEqual(self.fixed["Phenoxyethanol and Ethylhexylglycerin"]["cleanedTo"], "Phenoxyethanol + Ethylhexylglycerin")
        self.assertNotIn("Phenoxyethanol and Zzqx Blend", self.fixed)

    def test_misspellings_are_suggestions_with_a_score_and_not_fixes(self):
        self.assertEqual(self.suggested["XANTHAM GUM"]["suggestion"].lower(), "xanthan gum")
        self.assertIn("tocopheryl acetate", self.suggested["TOCOPHEROL ACETATE"]["suggestion"].lower())
        self.assertGreaterEqual(self.suggested["XANTHAM GUM"]["score"], 0.85)
        self.assertNotIn("XANTHAM GUM", self.fixed)

    def test_nothing_close_stays_unmatched(self):
        self.assertIn("Totally Unrelated Zzqx Blend", self.unmatched)

    def test_names_used_by_one_product_get_no_suggestion_by_default(self):
        report = build_report([{"id": "a", "ingredients": ["XANTHAM GUM"]}], CATALOG, REFERENCE)
        self.assertEqual(report["groups"]["suggested"], [])
        again = build_report([{"id": "a", "ingredients": ["XANTHAM GUM"]}], CATALOG, REFERENCE, suggest_min_products=1)
        self.assertEqual(len(again["groups"]["suggested"]), 1)

    def test_report_says_which_fixes_the_app_already_makes(self):
        self.assertTrue(self.fixed["Glycérine"]["handledByApp"])
        self.assertTrue(self.fixed["Phenoxyethanol and Ethylhexylglycerin"]["handledByApp"] is False)
        self.assertIn("already handled by the app", format_report(self.report))

    def test_output_mentions_each_section(self):
        text = format_report(self.report)
        self.assertIn("Close to an official name", text)
        self.assertIn("a person should confirm", text)


if __name__ == "__main__":
    unittest.main()
