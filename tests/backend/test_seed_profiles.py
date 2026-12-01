"""Offline tests for the profile seeding plan."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from Backend.agent.profiles import Profiles
from Backend.agent.research import InMemoryStore
from Backend.agent.seed_profiles import plan, seed
from Backend.ingredient_catalog import load_reference_index, name_key
from test_matching import BUNDLED
from test_profiles import FakeResearcher


class SeedProfilesTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def test_typed_names_not_in_the_official_list_can_be_researched(self):
        items, unknown, _ = plan(("Emulsifying Wax",), self.reference, include_unlisted=True)
        self.assertEqual([i["key"] for i in items], ["profile-txt-" + name_key("Emulsifying Wax")[:100]])
        self.assertEqual(unknown, [])
        _, unknown, _ = plan(("Emulsifying Wax",), self.reference)
        self.assertEqual(unknown, ["Emulsifying Wax"])

    def test_redo_researches_even_fresh_profiles(self):
        profiles = Profiles(InMemoryStore(), FakeResearcher())
        seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, log=lambda *_: None)
        again = seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, log=lambda *_: None)
        self.assertEqual(again["researched"], 0)
        redone = seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, redo=True, log=lambda *_: None)
        self.assertEqual(redone["researched"], 1)

    def test_a_failed_ingredient_is_reported_with_its_reason(self):
        class Broken:
            def profile_ingredient(self, *args):
                from Backend.agent.research import ResearchError
                raise ResearchError("unavailable", "Anthropic API error 400: credit balance too low")

        lines: list[str] = []
        stats = seed(("Retinol",), self.reference, Profiles(InMemoryStore(), Broken()), limit=None, dry_run=False,
                     log=lines.append)
        self.assertEqual(stats["failed"], 1)
        self.assertTrue(any("failed: Retinol (unavailable: Anthropic API error 400: credit balance too low)" in line for line in lines), lines)

    def test_names_resolve_to_one_item_each_and_unknown_names_are_skipped(self):
        items, unknown, skipped = plan(("Retinol", "RETINOL", "Zzz Not An Ingredient"), self.reference)
        self.assertEqual(len(items), 1)
        self.assertEqual(unknown, ["Zzz Not An Ingredient"])
        self.assertEqual(skipped, [])

    def test_basic_fillers_are_skipped_unless_asked_for(self):
        names = ("Water", "Glycerin", "Sodium Chloride", "Disodium EDTA", "CI 42090", "Retinol")
        items, _, skipped = plan(names, self.reference)
        self.assertEqual([i["aliases"][0] for i in items], ["Retinol"])
        self.assertEqual(len(skipped), 5)
        everything, _, none_skipped = plan(names, self.reference, include_basics=True)
        self.assertGreaterEqual(len(everything), 5)
        self.assertEqual(none_skipped, [])

    def test_oils_butters_and_silicones_are_not_treated_as_basic(self):
        items, _, skipped = plan(("Butyrospermum Parkii Butter", "Cocos Nucifera Oil", "Dimethicone", "Parfum"),
                                 self.reference)
        self.assertEqual(skipped, [])
        self.assertEqual(len(items), 4)

    def test_dry_run_costs_nothing_and_a_real_run_researches_only_what_is_missing(self):
        researcher = FakeResearcher()
        profiles = Profiles(InMemoryStore(), researcher)
        lines: list[str] = []
        seed(("Glycerin", "Retinol"), self.reference, profiles, limit=None, dry_run=True, include_basics=True, log=lines.append)
        self.assertEqual(researcher.calls, [])
        stats = seed(("Glycerin", "Retinol"), self.reference, profiles, limit=None, dry_run=False, include_basics=True, log=lines.append)
        self.assertEqual(stats["researched"], 2)
        again = seed(("Glycerin", "Retinol"), self.reference, profiles, limit=None, dry_run=False, include_basics=True, log=lines.append)
        self.assertEqual(again["researched"], 0)

    def test_upgrade_researches_profiles_written_by_the_older_prompt_again(self):
        researcher = FakeResearcher()
        store = InMemoryStore()
        profiles = Profiles(store, researcher)
        seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, log=lambda *_: None)
        for key, doc in list(store.items.items()):
            store.items[key] = {**doc, "version": "profile-v1"}
        quiet = seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, log=lambda *_: None)
        self.assertEqual(quiet["researched"], 0)
        upgraded = seed(("Retinol",), self.reference, profiles, limit=None, dry_run=False, upgrade=True,
                        log=lambda *_: None)
        self.assertEqual(upgraded["researched"], 1)


if __name__ == "__main__":
    unittest.main()
