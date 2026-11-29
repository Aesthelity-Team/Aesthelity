import copy
import json
import tempfile
import unittest
from pathlib import Path

from Backend.analysis_api import CATALOG_PATH
from Backend.ingredient_catalog import (
    DATA_PATH, ReferenceIndex, build_catalog, load_source, resolve_ingredient_texts,
)
from Backend.ingredient_extra_aliases import EXTRA_ALIASES_PATH, apply_extra_aliases, load_extra_aliases
from analysis_engine.product_input import load_alias_catalog

APPROVED = load_alias_catalog(CATALOG_PATH)


def small_catalog():
    return {
        "ingredients": [
            {"id": "shea", "aliases": [], "aliasKeys": ["shea butter official"], "tier": "reference"},
            {"id": "niacinamide", "aliases": [], "aliasKeys": ["niacinamide"], "tier": "approved"},
            {"id": "xanthan-gum", "aliases": [], "aliasKeys": ["xanthan gum"], "tier": "reference"},
        ],
        "ambiguousTerms": [{"terms": ["Vitamin C"], "candidateIDs": ["a", "b"]}],
    }


def write(folder, rows, reviewed_by):
    path = Path(folder) / "extra.json"
    path.write_text(json.dumps({"reviewedBy": reviewed_by, "aliases": rows}), encoding="utf-8")
    return path


class LoaderTests(unittest.TestCase):
    def apply(self, rows, reviewed_by="Guarav"):
        catalog = small_catalog()
        with tempfile.TemporaryDirectory() as folder:
            result = apply_extra_aliases(catalog, write(folder, rows, reviewed_by))
        return catalog, result

    def test_nothing_is_applied_until_a_person_has_reviewed_it(self):
        catalog, result = self.apply([{"id": "shea", "names": ["Shea Butter"]}], reviewed_by="")
        self.assertEqual(result["applied"], 0)
        self.assertEqual(catalog["ingredients"][0]["aliases"], [])

    def test_reviewed_names_are_added_to_the_ingredient(self):
        catalog, result = self.apply([{"id": "shea", "names": ["Shea Butter", "Karite Butter"]}])
        self.assertEqual(result["applied"], 2)
        shea = catalog["ingredients"][0]
        self.assertEqual(shea["aliases"], ["Shea Butter", "Karite Butter"])
        self.assertIn("shea butter", shea["aliasKeys"])

    def test_approved_ingredients_are_never_changed(self):
        catalog, result = self.apply([{"id": "niacinamide", "names": ["Vitamin B3"]}])
        self.assertEqual(result["applied"], 0)
        self.assertEqual(catalog["ingredients"][1]["aliases"], [])
        self.assertIn("approved", result["skipped"][0][1])

    def test_a_name_in_use_or_ambiguous_is_skipped_not_forced(self):
        catalog, result = self.apply([
            {"id": "shea", "names": ["xanthan gum", "Vitamin C", "Fine New Name"]},
            {"id": "missing", "names": ["Anything"]},
        ])
        self.assertEqual(result["applied"], 1)
        self.assertEqual(catalog["ingredients"][0]["aliases"], ["Fine New Name"])
        self.assertEqual(catalog["ingredients"][2]["aliasKeys"], ["xanthan gum"])
        self.assertEqual(len(result["skipped"]), 3)

    def test_a_name_cannot_be_given_to_two_ingredients(self):
        catalog, result = self.apply([{"id": "shea", "names": ["Dup Name"]}, {"id": "xanthan-gum", "names": ["dup name"]}])
        self.assertEqual(result["applied"], 1)
        self.assertEqual(catalog["ingredients"][2]["aliases"], [])

    def test_missing_or_broken_file_does_nothing(self):
        catalog = small_catalog()
        before = copy.deepcopy(catalog)
        self.assertEqual(apply_extra_aliases(catalog, "/nonexistent/file.json")["applied"], 0)
        with tempfile.TemporaryDirectory() as folder:
            bad = Path(folder) / "bad.json"
            bad.write_text("not json")
            self.assertEqual(apply_extra_aliases(catalog, bad)["applied"], 0)
        self.assertEqual(catalog, before)


@unittest.skipUnless(Path(DATA_PATH).exists(), "full ingredient list not available")
class ShippedFileTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        meta, rows = load_source(DATA_PATH)
        cls.catalog = build_catalog(rows, APPROVED, version="test")
        cls.meta = meta
        cls.before = ReferenceIndex(copy.deepcopy(cls.catalog), meta)
        cls.after_catalog = copy.deepcopy(cls.catalog)
        cls.result = apply_extra_aliases(cls.after_catalog, ignore_review=True)
        cls.after = ReferenceIndex(cls.after_catalog, meta)

    def test_every_row_applies_with_nothing_skipped(self):
        self.assertEqual(self.result["skipped"], [])
        expected = sum(len(row["names"]) for row in load_extra_aliases()["aliases"])
        self.assertEqual(self.result["applied"], expected)

    def test_no_row_targets_an_approved_ingredient(self):
        approved = {item["id"] for item in APPROVED["ingredients"]}
        self.assertFalse(approved & {row["id"] for row in load_extra_aliases()["aliases"]})

    def test_each_name_was_unknown_before_and_resolves_to_its_ingredient_after(self):
        for row in load_extra_aliases()["aliases"]:
            for name in row["names"]:
                self.assertEqual(self.before.lookup(name)[0], "unknown", name)
                kind, ids, _ = self.after.lookup(name)
                self.assertEqual((kind, ids), ("resolved", [row["id"]]), name)

    def test_the_slash_pair_with_a_common_name_now_resolves_in_the_matcher(self):
        rows = resolve_ingredient_texts(["BUTYROSPERMUM PARKII BUTTER / SHEA BUTTER", "Sweet Almond Oil"], APPROVED, self.after)
        self.assertEqual(rows[0]["suggestedID"], "butyrospermum-parkii-butter")
        self.assertEqual(rows[1]["suggestedID"], "prunus-amygdalus-dulcis-oil")

    def test_file_ships_unreviewed_so_nothing_changes_until_it_is_approved(self):
        self.assertTrue(EXTRA_ALIASES_PATH.exists())
        self.assertIn("reviewedBy", load_extra_aliases())


if __name__ == "__main__":
    unittest.main()
