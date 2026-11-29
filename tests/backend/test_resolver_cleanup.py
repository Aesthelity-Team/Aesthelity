"""The live matcher reads a few kinds of messy names another way, but never drops part of a name."""

import os
import unittest
from unittest.mock import patch

from Backend.analysis_api import CATALOG_PATH
from Backend.ingredient_catalog import load_reference_index, name_cleanup_enabled, resolve_ingredient_texts
from analysis_engine.product_input import load_alias_catalog

CATALOG = load_alias_catalog(CATALOG_PATH)
REFERENCE = load_reference_index(CATALOG)


def resolve(*texts):
    return {row["originalText"]: row for row in resolve_ingredient_texts(list(texts), CATALOG, REFERENCE)}


@unittest.skipIf(REFERENCE is None, "full ingredient list not available")
class ResolverCleanupTests(unittest.TestCase):
    def test_spelling_cleanups_match_an_official_name(self):
        rows = resolve("2-Hexanediol", "Octisalate 5%", "Phenoxy - ethanol", "Glycérine", "INGRÉDIENTS: Aqua",
                       "BisEthylhexyloxyphenol Methoxyphenyl Triazine")
        for text, row in rows.items():
            self.assertIn(row["mapping"], ("confirmed", "uncertain"), text)
            self.assertTrue(row["matchedOn"].startswith("cleaned:"), text)
        self.assertEqual(rows["Phenoxy - ethanol"]["ingredientID"], "phenoxyethanol")
        self.assertEqual(rows["Glycérine"]["ingredientID"], "glycerin")
        self.assertEqual(rows["INGRÉDIENTS: Aqua"]["ingredientID"], "water")
        self.assertEqual(rows["2-Hexanediol"]["suggestedID"], "1-2-hexanediol")

    def test_original_text_and_order_are_kept(self):
        rows = resolve_ingredient_texts(["Glycérine", "Zzqx Unknown", "Octisalate 5%"], CATALOG, REFERENCE)
        self.assertEqual([r["originalText"] for r in rows], ["Glycérine", "Zzqx Unknown", "Octisalate 5%"])
        self.assertEqual([r["index"] for r in rows], [0, 1, 2])

    def test_slash_only_when_every_part_is_the_same_ingredient(self):
        rows = resolve("TITANIUM DIOXIDE [NANO] / TITANIUM DIOXIDE", "CI 77891/TITANIUM DIOXIDE",
                       "Glycerin / Zzqx Mystery", "Water/Glycerin")
        self.assertEqual(rows["CI 77891/TITANIUM DIOXIDE"]["ingredientID"], "titanium-dioxide")
        self.assertEqual(rows["TITANIUM DIOXIDE [NANO] / TITANIUM DIOXIDE"]["ingredientID"], "titanium-dioxide")
        self.assertEqual(rows["Glycerin / Zzqx Mystery"]["mapping"], "unmatched")  # the unknown half is not ignored
        self.assertEqual(rows["Water/Glycerin"]["mapping"], "unmatched")  # two different ingredients

    def test_text_after_a_full_stop_is_not_dropped(self):
        row = resolve("Dehydroacetic Acid. (konserveringsmedel). pH: 5")["Dehydroacetic Acid. (konserveringsmedel). pH: 5"]
        self.assertEqual(row["mapping"], "unmatched")

    def test_ambiguous_names_stay_ambiguous(self):
        rows = resolve("Vitamin C", "Iron Oxides", "Cera Alba (Beeswax)", "Vitamin-C")
        for text, row in rows.items():
            self.assertNotEqual(row["mapping"], "confirmed", text)
        self.assertEqual(rows["Vitamin C"]["mapping"], "ambiguous")
        self.assertEqual(rows["Vitamin-C"]["mapping"], "ambiguous")

    def test_names_already_matching_are_untouched(self):
        rows = resolve("Water", "Glycerin", "Aqua/Water/Eau")
        self.assertTrue(all(row["mapping"] == "confirmed" for row in rows.values()))
        self.assertFalse(any(str(row["matchedOn"]).startswith("cleaned") for row in rows.values()))

    def test_misspellings_are_not_guessed(self):
        rows = resolve("XANTHAM GUM", "Camosine", "Titanium Dioxyde")
        self.assertTrue(all(row["mapping"] == "unmatched" for row in rows.values()))

    def test_database_is_not_queried_for_cleaned_readings(self):
        calls = []

        def fake_lookup(db, key):
            calls.append(key)
            return []

        with patch("Backend.ingredient_catalog.firestore_alias_lookup", side_effect=fake_lookup):
            resolve_ingredient_texts(["Octisalate 5%"], CATALOG, REFERENCE, db=object())
        self.assertEqual(calls, ["octisalate 5"])  # only the name as written

    def test_off_switch(self):
        with patch.dict(os.environ, {"AESTHELITY_NAME_CLEANUP": "0"}):
            self.assertFalse(name_cleanup_enabled())
            self.assertEqual(resolve("Octisalate 5%")["Octisalate 5%"]["mapping"], "unmatched")
        with patch.dict(os.environ, {}, clear=False):
            os.environ.pop("AESTHELITY_NAME_CLEANUP", None)
            self.assertTrue(name_cleanup_enabled())


if __name__ == "__main__":
    unittest.main()
