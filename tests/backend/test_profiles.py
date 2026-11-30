"""Offline tests for web ingredient profiles: description, sourced pore/breakout/dryness notes, and the web second look."""

from __future__ import annotations

import json
import unittest
from datetime import datetime, timedelta, timezone

from Backend.agent import research as r
from Backend.agent.profiles import Profiles, attach_concerns, concern_view, profile_key
from Backend.agent.research import InMemoryStore, Researcher
from Backend.agent.resolve_unmatched import describe_unmatched, resolve_unmatched_rows
from Backend.ingredient_catalog import load_reference_index
from test_matching import BUNDLED
from test_ai_resolve import StubResolver, answer, unmatched

URL = "https://www.incidecoder.com/shea"
QUOTE = "Shea butter is rated 0 to 2 for comedogenicity, and ratings vary"
PAGE = f"Some page text. {QUOTE}. More text. Linalool is a scented compound found in many plants."
SEEN = {URL}


def fetch(url):
    if url == URL:
        return PAGE
    raise OSError("not reachable")


def source(quote=QUOTE, url=URL):
    return {"url": url, "title": "INCIDecoder", "quote": quote}


def raw_profile(**extra):
    base = {
        "canonicalName": "Butyrospermum Parkii Butter", "alsoKnownAs": ["Shea Butter"], "catalogMatch": "",
        "description": "A rich plant fat used to soften and moisturize skin.",
        "identity": [source("Linalool is a scented compound found in many plants")],
        "concerns": [{"type": "pore-clogging", "note": "Some sources say it may clog pores for some people, and ratings vary.",
                      "howCommon": "rated 0 to 2", "confidence": "medium", "source": source()}],
    }
    return {**base, **extra}


CIR = "The CIR Expert Panel concluded that this ingredient is safe as used in cosmetics"
CIR_URL = "https://www.cir-safety.org/ingredients/shea"


def cir_fetch(url):
    return PAGE + " " + CIR + "." if url == CIR_URL else fetch(url)


class AssessmentTests(unittest.TestCase):
    def test_a_verified_reviewer_statement_is_kept_word_for_word_with_a_disclaimer(self):
        raw = raw_profile(assessment={"url": CIR_URL, "title": "CIR", "quote": CIR})
        out = r.validate_profile(raw, [], SEEN | {CIR_URL}, cir_fetch)
        self.assertEqual(out["assessment"]["quote"], CIR)
        view = concern_view(out)["assessment"]
        self.assertEqual(view["quote"], CIR)
        self.assertEqual(view["publisher"], "cir-safety.org")
        self.assertIn("not about your skin", view["disclaimer"])

    def test_a_quote_not_on_the_page_or_an_unopened_page_is_dropped(self):
        raw = raw_profile(assessment={"url": CIR_URL, "title": "CIR", "quote": "Made up: it is totally safe"})
        self.assertNotIn("assessment", r.validate_profile(raw, [], SEEN | {CIR_URL}, cir_fetch))
        real = raw_profile(assessment={"url": CIR_URL, "title": "CIR", "quote": CIR})
        down = r.validate_profile(real, [], SEEN | {CIR_URL}, lambda url: (_ for _ in ()).throw(OSError("x")))
        self.assertNotIn("assessment", down)

    def test_a_url_the_search_never_returned_is_dropped(self):
        raw = raw_profile(assessment={"url": CIR_URL, "title": "CIR", "quote": CIR})
        self.assertNotIn("assessment", r.validate_profile(raw, [], SEEN, cir_fetch))

    def test_profiles_without_one_show_none_and_the_color_logic_is_untouched(self):
        self.assertIsNone(concern_view(r.validate_profile(raw_profile(), [], SEEN, fetch))["assessment"])
        self.assertIsNone(concern_view(r.empty_profile())["assessment"])


class ValidateProfileTests(unittest.TestCase):
    def check(self, raw, offered=()):
        return r.validate_profile(raw, list(offered), SEEN, fetch)

    def test_a_fully_sourced_profile_is_kept(self):
        out = self.check(raw_profile())
        self.assertEqual(out["canonicalName"], "Butyrospermum Parkii Butter")
        self.assertTrue(out["identity"][0]["checked"])
        self.assertEqual(out["concerns"][0]["type"], "pore-clogging")
        self.assertEqual(out["concerns"][0]["confidence"], "medium")

    def test_without_an_identity_source_the_name_and_description_are_dropped(self):
        out = self.check(raw_profile(identity=[]))
        self.assertEqual((out["canonicalName"], out["description"]), ("", ""))

    def test_a_quote_that_is_not_on_the_page_is_dropped(self):
        out = self.check(raw_profile(identity=[source("This sentence is not on the page")]))
        self.assertEqual(out["identity"], [])

    def test_a_concern_whose_quote_is_not_on_the_page_is_dropped(self):
        bad = raw_profile()
        bad["concerns"][0]["source"] = source("Invented claim about breakouts")
        self.assertEqual(self.check(bad)["concerns"], [])

    def test_a_url_the_search_never_returned_is_dropped(self):
        bad = raw_profile()
        bad["concerns"][0]["source"] = source(url="https://example.org/made-up")
        self.assertEqual(self.check(bad)["concerns"], [])

    def test_an_unreachable_page_keeps_the_link_but_only_with_low_confidence(self):
        out = r.validate_profile(raw_profile(), [], SEEN, lambda url: (_ for _ in ()).throw(OSError("x")))
        self.assertFalse(out["concerns"][0]["source"]["checked"])
        self.assertEqual(out["concerns"][0]["confidence"], "low")

    def test_banned_wording_and_two_sentence_descriptions_are_dropped(self):
        self.assertEqual(self.check(raw_profile(description="It is safe for everyone."))["description"], "")
        self.assertEqual(self.check(raw_profile(description="First one. Second one."))["description"], "")
        bad = raw_profile()
        bad["concerns"][0]["note"] = "This will cure breakouts."
        self.assertEqual(self.check(bad)["concerns"], [])

    def test_the_catalog_match_must_be_one_of_the_names_offered(self):
        self.assertEqual(self.check(raw_profile(catalogMatch="Retinol"), ["Retinol"])["catalogMatch"], "Retinol")
        self.assertEqual(self.check(raw_profile(catalogMatch="Retinol"), ["Glycerin"])["catalogMatch"], "")

    def test_how_common_is_kept_only_when_its_numbers_are_in_the_quote(self):
        self.assertEqual(self.check(raw_profile())["concerns"][0]["howCommon"], "rated 0 to 2")
        bad = raw_profile()
        bad["concerns"][0]["howCommon"] = "rated 4 out of 5"
        self.assertEqual(self.check(bad)["concerns"][0]["howCommon"], "")
        words = raw_profile()
        words["concerns"][0]["howCommon"] = "in some people"
        self.assertEqual(self.check(words)["concerns"][0]["howCommon"], "in some people")

    def test_only_known_concern_types_and_one_per_type(self):
        raw = raw_profile()
        raw["concerns"] = [raw["concerns"][0], {**raw["concerns"][0]}, {**raw["concerns"][0], "type": "wrinkles"}]
        self.assertEqual(len(self.check(raw)["concerns"]), 1)


class FakeResearcher(Researcher):
    def __init__(self, raw_by_name=None, fail=False):
        super().__init__(post=lambda body: {}, fetch=fetch)
        self.raw_by_name, self.fail, self.calls = raw_by_name or {}, fail, []

    def _run(self, system, user, tool):
        self.calls.append(user)
        if self.fail:
            raise r.ResearchError("unavailable")
        return self.raw_by_name.get(user["ingredient"], raw_profile()), SEEN


class ProfilesTests(unittest.TestCase):
    def item(self, name="Shea Butter"):
        return {"key": profile_key(None, name), "name": name, "aliases": [], "catalogNames": ["Retinol"]}

    def test_a_profile_is_researched_once_and_then_reused(self):
        store, researcher = InMemoryStore(), FakeResearcher()
        profiles = Profiles(store, researcher)
        profiles.ensure([self.item()])
        found, stats = profiles.ensure([self.item()])
        self.assertEqual(len(researcher.calls), 1)
        self.assertEqual(stats["reused"], 1)
        self.assertIn(self.item()["key"], found)

    def test_only_a_limited_number_are_researched_per_call(self):
        researcher = FakeResearcher()
        _, stats = Profiles(InMemoryStore(), researcher).ensure([self.item(f"Name {i}") for i in range(6)], limit=2)
        self.assertEqual((stats["researched"], stats["skipped"]), (2, 4))

    def test_a_failed_lookup_is_not_stored_so_it_is_tried_again(self):
        store = InMemoryStore()
        _, stats = Profiles(store, FakeResearcher(fail=True)).ensure([self.item()])
        self.assertEqual(stats["failed"], 1)
        self.assertEqual(store.items, {})

    def test_the_view_says_what_was_found_and_never_claims_more(self):
        view = concern_view(r.validate_profile(raw_profile(), [], SEEN, fetch))
        self.assertEqual(view["status"], "found")
        self.assertEqual(view["items"][0]["label"], "May clog pores")
        self.assertEqual(view["items"][0]["howCommon"], "rated 0 to 2")
        self.assertEqual(view["items"][0]["source"]["publisher"], "incidecoder.com")
        quiet = concern_view(r.validate_profile(raw_profile(concerns=[]), [], SEEN, fetch))
        self.assertEqual(quiet["status"], "none-found")
        self.assertIn("in the sources we checked", quiet["message"])
        self.assertEqual(concern_view(None)["status"], "not-checked")
        self.assertEqual(concern_view(r.empty_profile())["status"], "not-checked")


class SavedProfilesLastTests(unittest.TestCase):
    def doc(self, days_old):
        stamp = (datetime.now(timezone.utc) - timedelta(days=days_old)).isoformat(timespec="seconds")
        return {"version": "profile-v2", "researchedAt": stamp, "profile": r.empty_profile()}

    def test_a_saved_profile_is_reused_for_a_year_not_a_month(self):
        store = InMemoryStore()
        store.put("profile-ref-a", self.doc(200))
        store.put("profile-ref-b", self.doc(400))
        found = Profiles(store, None).load(["profile-ref-a", "profile-ref-b"])
        self.assertEqual(list(found), ["profile-ref-a"])

    def test_profiles_from_the_older_prompt_are_still_used_unless_an_upgrade_is_asked_for(self):
        store = InMemoryStore()
        store.put("profile-ref-a", {**self.doc(1), "version": "profile-v1"})
        profiles = Profiles(store, None)
        self.assertEqual(list(profiles.load(["profile-ref-a"])), ["profile-ref-a"])
        self.assertEqual(profiles.load(["profile-ref-a"], strict=True), {})

    def test_a_different_playbook_version_is_researched_again(self):
        store = InMemoryStore()
        store.put("profile-ref-a", {**self.doc(1), "version": "profile-v0"})
        self.assertEqual(Profiles(store, None).load(["profile-ref-a"]), {})

    def test_remember_saves_under_another_key_only_when_it_is_missing(self):
        store = InMemoryStore()
        profile = r.validate_profile(raw_profile(), [], SEEN, fetch)
        profiles = Profiles(store, None)
        self.assertTrue(profiles.remember("profile-ref-x", "X", profile))
        self.assertFalse(profiles.remember("profile-ref-x", "X", {**profile, "description": "changed"}))
        self.assertNotEqual(profiles.load(["profile-ref-x"])["profile-ref-x"]["description"], "changed")
        self.assertFalse(profiles.remember("profile-ref-y", "Y", r.empty_profile()))


class ReferenceCase(unittest.TestCase):
    def setUp(self):
        self.catalog = json.loads(BUNDLED.read_text())
        self.reference = load_reference_index(self.catalog)
        if self.reference is None:
            self.skipTest("CosIng data file not available")


class ConcernsOnCardsTests(ReferenceCase):
    def test_each_card_gets_a_concerns_block_and_missing_ones_are_researched(self):
        body = {"groups": [{"groupID": "texture", "title": "t", "ingredients": [
            {"id": "glycerin", "name": "Glycerin"}, {"id": "retinol", "name": "Retinol"}]}]}
        store = InMemoryStore()
        store.put(profile_key("glycerin", ""), {"version": "profile-v1", "researchedAt": "2999-01-01T00:00:00+00:00",
                                                "profile": r.validate_profile(raw_profile(concerns=[]), [], SEEN, fetch)})
        researcher = FakeResearcher()
        attach_concerns(body, self.reference, Profiles(store, researcher))
        cards = {c["id"]: c for c in body["groups"][0]["ingredients"]}
        self.assertEqual(cards["glycerin"]["concerns"]["status"], "none-found")
        self.assertEqual(cards["retinol"]["concerns"]["status"], "found")
        self.assertEqual(len(researcher.calls), 1)

    def test_without_profiles_the_cards_say_not_checked(self):
        body = {"groups": [{"groupID": "texture", "title": "t", "ingredients": [{"id": "glycerin", "name": "Glycerin"}]}]}
        attach_concerns(body, self.reference, None)
        self.assertEqual(body["groups"][0]["ingredients"][0]["concerns"]["status"], "not-checked")


class WebSecondLookTests(ReferenceCase):
    def run_rows(self, texts, picker, researcher):
        rows = [unmatched(t) for t in texts]
        notes = resolve_unmatched_rows(
            [("p1", row) for row in rows], catalog=self.catalog, reference=self.reference,
            provider=StubResolver(picker), store=InMemoryStore(), profiles=Profiles(InMemoryStore(), researcher))
        return rows, notes

    def test_a_name_the_quick_step_cannot_place_gets_a_web_lookup_with_description_and_notes(self):
        rows, notes = self.run_rows(["Sheea Buttr Blend"], answer(), FakeResearcher())
        self.assertEqual(notes[0]["kind"], "outside")
        self.assertTrue(notes[0]["webChecked"])
        self.assertEqual(notes[0]["resolvedName"], "Butyrospermum Parkii Butter")
        self.assertIn("soften", notes[0]["description"])
        self.assertEqual(notes[0]["concerns"]["status"], "found")

    def test_a_web_match_to_an_approved_ingredient_is_judged_by_the_rules(self):
        researcher = FakeResearcher({"Retinal Complex X": raw_profile(canonicalName="Retinol", catalogMatch="Retinol")})
        rows, notes = self.run_rows(["Retinal Complex X"], answer(), researcher)
        self.assertEqual(rows[0]["mapping"], "confirmed")
        self.assertEqual(rows[0]["ingredientID"], "retinol")
        self.assertTrue(notes[0]["webChecked"])

    def test_a_web_lookup_that_lands_on_the_catalog_is_also_saved_under_the_catalog_id(self):
        store = InMemoryStore()
        researcher = FakeResearcher({"Retinal Complex X": raw_profile(canonicalName="Retinol", catalogMatch="Retinol")})
        rows = [unmatched("Retinal Complex X")]
        resolve_unmatched_rows([("p1", rows[0])], catalog=self.catalog, reference=self.reference,
                               provider=StubResolver(answer()), store=InMemoryStore(), profiles=Profiles(store, researcher))
        self.assertIn(profile_key("retinol", ""), store.items)
        again = FakeResearcher()
        Profiles(store, again).ensure([{"key": profile_key("retinol", ""), "name": "Retinol", "aliases": [], "catalogNames": []}])
        self.assertEqual(again.calls, [])

    def test_the_web_is_not_used_when_the_quick_step_already_placed_the_name(self):
        researcher = FakeResearcher()
        self.run_rows(["Vitamin A Trade Name"], answer("retinol", confidence="high"), researcher)
        self.assertEqual(researcher.calls, [])

    def test_text_that_cannot_be_an_ingredient_is_not_searched(self):
        researcher = FakeResearcher()
        self.run_rows(["xqzvkpl", "12345"], answer(), researcher)
        self.assertEqual(researcher.calls, [])

    def test_a_failed_web_lookup_leaves_the_quick_answer(self):
        rows, notes = self.run_rows(
            ["Mystery Peptide Complex"], answer(None, "Zorblaxyl Peptide-77", "medium"), FakeResearcher(fail=True))
        self.assertEqual(notes[0]["resolvedName"], "Zorblaxyl Peptide-77")
        self.assertFalse(notes[0]["webChecked"])


class DescribeUnmatchedTests(ReferenceCase):
    def test_a_name_with_a_remembered_answer_and_a_profile_is_described(self):
        store = InMemoryStore()
        out = describe_unmatched(["Sheea Buttr Blend"], catalog=self.catalog, reference=self.reference,
                                 profiles=Profiles(store, FakeResearcher()), store=store)
        item = out["Sheea Buttr Blend"]
        self.assertEqual(item["source"], "web")
        self.assertIn("soften", item["summary"])
        self.assertEqual(item["concerns"]["items"][0]["type"], "pore-clogging")

    def test_with_a_research_limit_of_zero_nothing_is_researched_while_the_app_waits(self):
        store, researcher = InMemoryStore(), FakeResearcher()
        out = describe_unmatched(["Sheea Buttr Blend"], catalog=self.catalog, reference=self.reference,
                                 profiles=Profiles(store, researcher), store=store, research_limit=0)
        self.assertEqual(researcher.calls, [])
        self.assertEqual(out, {})
        describe_unmatched(["Sheea Buttr Blend"], catalog=self.catalog, reference=self.reference,
                           profiles=Profiles(store, researcher), store=store)  # the background pass
        self.assertEqual(len(researcher.calls), 1)

    def test_concerns_with_a_limit_of_zero_use_only_saved_profiles(self):
        researcher = FakeResearcher()
        body = {"groups": [{"ingredients": [{"id": next(iter(self.reference.records)), "name": "X"}]}]}
        attach_concerns(body, self.reference, Profiles(InMemoryStore(), researcher), limit=0)
        self.assertEqual(researcher.calls, [])
        self.assertEqual(body["groups"][0]["ingredients"][0]["concerns"]["status"], "not-checked")

    def test_without_profiles_or_remembered_answers_nothing_is_invented(self):
        self.assertEqual(describe_unmatched(["Sheea Buttr Blend"], catalog=self.catalog, reference=self.reference,
                                            profiles=None, store=InMemoryStore()), {})


if __name__ == "__main__":
    unittest.main()
