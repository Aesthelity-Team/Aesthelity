"""Offline tests for the research lane: the ingredient library, reuse, refresh and findings."""

from __future__ import annotations

import json
import threading
import unittest
from datetime import datetime, timedelta, timezone

from analysis_engine.ai_analysis import analyze_normalized_routine
from Backend.agent import research as r
from Backend.agent.manager import AgentTeam
from Backend.agent.matching import apply_no_rule_tier
from Backend.analysis_api import _public_analysis_body
from Backend.ingredient_catalog import load_reference_index
from test_anthropic_provider import CANONICAL, REFERENCES
from test_authenticated_analysis import VALID_NORMAL_PAYLOAD, _make_server, _request
from test_matching import BUNDLED, NO_FINDINGS, StubProvider, normalization

SOURCE = {"url": "https://www.aad.org/x", "title": "AAD page",
          "quote": "Retinol can increase sun sensitivity", "checked": True}


def fact(**extra):
    base = {"kind": "interaction", "emphasis": "caution", "severity": "moderate",
            "title": "Retinol with exfoliating acids", "text": "Using them together may irritate skin.",
            "action": "Use them on different nights.",
            "withIngredients": [], "withClasses": ["aha"], "skinTypes": [], "concerns": [],
            "confidence": "high", "sources": [SOURCE]}
    return {**base, **extra}


def identified(label, name="Tartrazine"):
    return {"labelText": label, "identifiedAs": name, "confidence": "high",
            "source": {"url": "https://ec.europa.eu/y", "title": "EU", "quote": "CI 19140 is tartrazine", "checked": True}}


class FakeResearcher:
    """Stands in for the web agents. `facts` maps an ingredient name (lowercase) to its facts."""

    def __init__(self, facts=None, labels=None, fail=False):
        self.facts, self.labels, self.fail = facts or {}, labels or [], fail
        self.ingredient_calls, self.label_calls = [], []
        self.lock = threading.Lock()

    def research_ingredient(self, name, aliases):
        with self.lock:
            self.ingredient_calls.append((name, list(aliases)))
        if self.fail:
            raise r.ResearchError("unavailable")
        return list(self.facts.get(name.lower(), []))

    def identify_labels(self, labels):
        self.label_calls.append(list(labels))
        if self.fail:
            raise r.ResearchError("unavailable")
        return [row for row in self.labels if row["labelText"] in labels]


def routine(reference, spec):
    """spec: {productID: [ingredient texts]} -> the products payload shape."""
    return [{"productID": pid, "ingredients": [{"originalText": t} for t in texts]} for pid, texts in spec.items()]


class LibraryTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")
        self.clock = [datetime(2026, 11, 28, tzinfo=timezone.utc)]
        self.store = r.InMemoryStore()

    def knowledge(self, researcher):
        return r.Knowledge(self.store, researcher, now=lambda: self.clock[0])

    def ingredients(self, spec, allergens=()):
        return r.routine_ingredients(routine(self.reference, spec), self.reference, list(allergens))

    def test_aliases_share_one_library_entry(self):
        one = self.ingredients({"a": ["Retinol"]})
        two = self.ingredients({"b": ["RETINOL"]})
        self.assertEqual(set(one), set(two))
        self.assertTrue(next(iter(one)).startswith("ref-"))

    def test_a_new_ingredient_is_researched_once_and_then_reused(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        entries = self.ingredients({"a": ["Retinol"], "b": ["Glycolic Acid"]})
        facts, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual(stats["researched"], 2)
        self.assertEqual(len(researcher.ingredient_calls), 2)
        again, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual((stats["researched"], stats["reused"]), (0, 2))
        self.assertEqual(len(researcher.ingredient_calls), 2)  # no new web research
        self.assertEqual(again, facts)

    def test_the_same_ingredient_under_another_name_is_reused(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        self.knowledge(researcher).facts_for(self.ingredients({"a": ["Retinol"]}))
        _, stats = self.knowledge(researcher).facts_for(self.ingredients({"x": ["retinol"], "y": ["Water"]}))
        self.assertEqual((stats["researched"], stats["reused"]), (0, 1))

    def test_a_note_older_than_the_limit_is_researched_again_and_replaced(self):
        researcher = FakeResearcher({"retinol": [fact(title="Old title")]})
        entries = self.ingredients({"a": ["Retinol"]})
        self.knowledge(researcher).facts_for(entries)
        self.clock[0] += timedelta(days=29)
        _, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual(stats["reused"], 1)
        self.clock[0] += timedelta(days=2)
        researcher.facts["retinol"] = [fact(title="New title")]
        facts, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual((stats["researched"], stats["reused"]), (1, 0))
        self.assertEqual(facts[next(iter(entries))][0]["title"], "New title")
        stored = self.store.items[next(iter(entries))]
        self.assertEqual(stored["facts"][0]["title"], "New title")  # replaced, not appended

    def test_a_stale_note_is_still_used_when_the_refresh_fails(self):
        entries = self.ingredients({"a": ["Retinol"]})
        self.knowledge(FakeResearcher({"retinol": [fact()]})).facts_for(entries)
        self.clock[0] += timedelta(days=60)
        facts, stats = self.knowledge(FakeResearcher(fail=True)).facts_for(entries)
        self.assertEqual(stats["failed"], 1)
        self.assertEqual(len(facts[next(iter(entries))]), 1)

    def test_a_changed_playbook_version_forces_new_research(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        entries = self.ingredients({"a": ["Retinol"]})
        self.knowledge(researcher).facts_for(entries)
        self.store.items[next(iter(entries))]["version"] = "research-v0"
        _, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual(stats["researched"], 1)

    def test_only_notable_ingredients_are_researched_and_the_number_is_capped(self):
        researcher = FakeResearcher()
        entries = self.ingredients({"a": ["Water", "Glycerin", "Retinol"]})
        self.knowledge(researcher).facts_for(entries)
        self.assertEqual([name.lower() for name, _ in researcher.ingredient_calls], ["retinol"])

    def test_notes_from_the_previous_playbook_version_are_still_reused(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        entries = self.ingredients({"a": ["Retinol"]})
        self.knowledge(researcher).facts_for(entries)
        self.store.items[next(iter(entries))]["version"] = "research-v1"
        _, stats = self.knowledge(researcher).facts_for(entries)
        self.assertEqual((stats["reused"], stats["researched"]), (1, 0))

    def test_an_old_note_is_used_instead_of_counted_as_a_gap_when_the_limit_is_reached(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        entries = self.ingredients({"a": ["Retinol", "Glycolic Acid"]})
        self.knowledge(researcher).facts_for(entries)
        self.clock[0] += timedelta(days=45)  # both notes are now older than 30 days
        facts, stats = self.knowledge(researcher).facts_for(entries, limit=1)
        self.assertEqual((stats["researched"], stats["stale"], stats["skipped"]), (1, 1, 0))
        self.assertEqual(len(facts), 2)

    def test_labels_are_cached_including_could_not_tell(self):
        researcher = FakeResearcher(labels=[identified("CI 19140 mystery")])
        knowledge = self.knowledge(researcher)
        found, ok = knowledge.identify(["CI 19140 mystery", "Zzz unknown"])
        self.assertTrue(ok)
        self.assertEqual([row["labelText"] for row in found], ["CI 19140 mystery"])
        knowledge.identify(["CI 19140 mystery", "Zzz unknown"])
        self.assertEqual(len(researcher.label_calls), 1)


class SelectionTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def pick(self, spec, facts_by_name, skin=None):
        entries = r.routine_ingredients(routine(self.reference, spec), self.reference, [])
        by_name = {e["name"].lower(): k for k, e in entries.items()}
        facts = {by_name[name]: values for name, values in facts_by_name.items()}
        return r.select_notes(entries, facts, skin or {"skinType": None, "concerns": []}, self.reference)

    def test_an_interaction_needs_both_sides_in_different_products(self):
        facts = {"retinol": [fact()]}
        apart = self.pick({"a": ["Retinol"], "b": ["Glycolic Acid"]}, facts)
        self.assertEqual(len(apart), 1)
        self.assertEqual(apart[0]["productIDs"], ["a", "b"])
        same_product = self.pick({"a": ["Retinol", "Glycolic Acid"]}, facts)
        self.assertEqual(same_product, [])
        no_partner = self.pick({"a": ["Retinol"], "b": ["Glycerin"]}, facts)
        self.assertEqual(no_partner, [])

    def test_info_facts_never_become_findings(self):
        facts = {"retinol": [fact(emphasis="info")]}
        self.assertEqual(self.pick({"a": ["Retinol"], "b": ["Glycolic Acid"]}, facts), [])

    def test_skin_fit_needs_the_persons_skin_type_or_a_concern(self):
        facts = {"retinol": [fact(kind="skin-fit", withClasses=[], skinTypes=["dry"], concerns=["Sensitivity & redness"],
                                   title="Retinol and dry or sensitive skin")]}
        spec = {"a": ["Retinol"]}
        self.assertEqual(self.pick(spec, facts), [])
        self.assertEqual(self.pick(spec, facts, {"skinType": "Oily", "concerns": []}), [])
        self.assertEqual(len(self.pick(spec, facts, {"skinType": "Dry", "concerns": []})), 1)
        self.assertEqual(len(self.pick(spec, facts, {"skinType": None, "concerns": ["Sensitivity & redness"]})), 1)

    def test_a_skin_fit_fact_with_no_skin_tags_is_not_a_caution(self):
        facts = {"retinol": [fact(kind="skin-fit", withClasses=[])]}
        self.assertEqual(self.pick({"a": ["Retinol"]}, facts, {"skinType": "Dry", "concerns": []}), [])

    def test_the_same_pair_reported_from_both_sides_is_one_finding(self):
        facts = {"retinol": [fact()], "glycolic acid": [fact(withClasses=["retinoid"], title="Acid with retinol")]}
        notes = self.pick({"a": ["Retinol"], "b": ["Glycolic Acid"]}, facts)
        self.assertEqual(len(notes), 1)


def flow(reference, rows, output=NO_FINDINGS, list_status="complete", allergies="known"):
    recorded = {"status": "unknown"} if allergies == "unknown" else {"status": allergies, "ingredientIDs": []}
    return analyze_normalized_routine(
        normalization(rows, list_status), {"period": "pm", "recordedAllergies": recorded},
        CANONICAL, REFERENCES, StubProvider(output))


class ManagerTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")
        self.store = r.InMemoryStore()

    def run_team(self, result, spec, researcher, skin=None, allergies="known"):
        payload = {"researchContext": {"productNames": {}, "skin": skin or {"skinType": "Dry", "concerns": []},
                                       "allergenNames": []}}
        team = AgentTeam(guesser=None, researcher=researcher, store=self.store)
        out = team.run(result, payload=payload, products=routine(self.reference, spec),
                       reference=self.reference, allergy_status=allergies)
        return apply_no_rule_tier(out, allergy_status=allergies)

    def body(self, out):
        return _public_analysis_body(out, catalog_version=1, catalog_source="t", allergy_status="known")

    def test_a_routine_with_nothing_specific_to_flag_stays_green(self):
        researcher = FakeResearcher({"retinol": [fact(emphasis="info")]})
        out = self.run_team(flow(self.reference, []), {"a": ["Retinol"], "b": ["Glycerin"]}, researcher)
        body = self.body(out)
        self.assertEqual(body["outcome"], "noFindings")
        self.assertEqual(body["displayLabel"], "No recorded conflicts")
        self.assertIn("not a safety guarantee", body["summary"])

    def test_a_sourced_interaction_becomes_a_yellow_ai_assisted_finding(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        out = self.run_team(flow(self.reference, []), {"a": ["Retinol"], "b": ["Glycolic Acid"]}, researcher)
        finding = next(f for f in out["findings"] if f["ruleStatus"] == "ai-assisted")
        self.assertEqual(finding["outcome"], "caution")
        self.assertEqual(finding["evidence"][0]["source"]["url"], SOURCE["url"])
        self.assertEqual(self.body(out)["outcome"], "findings")
        self.assertNotIn("displayLabel", self.body(out))

    def test_the_second_analysis_reuses_the_library_and_makes_no_research_calls(self):
        researcher = FakeResearcher({"retinol": [fact()]})
        spec = {"a": ["Retinol"], "b": ["Glycolic Acid"]}
        self.run_team(flow(self.reference, []), spec, researcher)
        calls = len(researcher.ingredient_calls)
        out = self.run_team(flow(self.reference, []), spec, researcher)
        self.assertEqual(len(researcher.ingredient_calls), calls)
        self.assertTrue(any(f["ruleStatus"] == "ai-assisted" for f in out["findings"]))

    def test_a_source_backed_label_identification_removes_the_gap(self):
        gap = flow(self.reference, ["CI 19140 mystery"])
        self.assertEqual(gap["completeness"], "incomplete")
        researcher = FakeResearcher(labels=[identified("CI 19140 mystery")])
        out = self.run_team(gap, {"a": ["CI 19140 mystery"]}, researcher)
        self.assertEqual(out["completeness"], "complete")
        self.assertIn("Identified from linked sources", self.body(out)["summary"])

    def test_an_identification_that_looks_like_an_active_stays_a_gap(self):
        researcher = FakeResearcher(labels=[identified("BHA", "Salicylic Acid")])
        out = self.run_team(flow(self.reference, ["BHA"]), {"a": ["BHA"]}, researcher)
        self.assertEqual(out["completeness"], "incomplete")

    def test_partial_lists_and_insufficient_evidence_stop_blocking_only_when_research_completed(self):
        partial = flow(self.reference, [], list_status="partial")
        self.assertEqual(partial["completeness"], "incomplete")
        self.assertEqual(self.run_team(partial, {"a": ["Retinol"]}, FakeResearcher(fail=True))["completeness"], "incomplete")
        ran = self.run_team(partial, {"a": ["Retinol"]}, FakeResearcher())
        self.assertEqual(ran["completeness"], "complete")
        self.assertTrue(ran["coverage"]["listMayBeIncomplete"])
        insufficient = flow(self.reference, [], output={"assessment": "insufficient_evidence", "findings": []})
        self.assertEqual(self.run_team(insufficient, {"a": ["Retinol"]}, FakeResearcher())["completeness"], "complete")

    def test_unknown_allergies_still_keep_it_gray(self):
        out = self.run_team(flow(self.reference, [], allergies="unknown"), {"a": ["Retinol"]},
                            FakeResearcher(), allergies="unknown")
        self.assertEqual(out["completeness"], "incomplete")

    def test_failed_research_leaves_the_gaps_and_says_so(self):
        out = self.run_team(flow(self.reference, ["Zzz Madeup 1"]), {"a": ["Zzz Madeup 1"]}, FakeResearcher(fail=True))
        self.assertEqual(out["completeness"], "incomplete")
        self.assertTrue(any("unavailable" in x or "could not be researched" in x for x in out["coverage"]["limitations"]))

    def test_no_researcher_or_no_context_leaves_the_result_alone(self):
        result = flow(self.reference, [])
        team = AgentTeam(guesser=None, researcher=None, store=self.store)
        out = team.run(result, payload={"researchContext": {}}, products=routine(self.reference, {"a": ["Retinol"]}),
                       reference=self.reference, allergy_status="known")
        self.assertEqual(out, result)
        team = AgentTeam(guesser=None, researcher=FakeResearcher(), store=self.store)
        out = team.run(result, payload={}, products=routine(self.reference, {"a": ["Retinol"]}),
                       reference=self.reference, allergy_status="known")
        self.assertEqual(out, result)


class ActionTests(unittest.TestCase):
    def test_the_suggested_change_reaches_the_finding_and_bad_wording_is_dropped(self):
        seen = {"https://www.aad.org/x"}
        page = "Retinol can increase sun sensitivity in some people."
        out = r.validate_facts({"facts": [
            fact(), fact(title="Second", action="This combination is perfectly safe."),
            fact(title="Third", action="x" * 400)]}, seen, lambda url: page)
        self.assertEqual([f["action"] for f in out], ["Use them on different nights.", "", ""])
        note = {**out[0], "productIDs": ["a", "b"], "ingredients": ["Retinol", "Glycolic Acid"]}
        finding = r._finding_from_note(note, "2026-11-28")
        self.assertEqual(finding["action"], "Use them on different nights.")
        self.assertEqual(finding["outcome"], "caution")

    def test_research_defaults_are_the_cheap_ones(self):
        self.assertEqual(r.DEFAULT_MODEL, "claude-haiku-5-5")
        self.assertEqual(r.DEFAULT_SEARCHES, 3)


class SeedTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")
        from Backend.agent import seed_library as seed_module
        self.seed = seed_module

    def test_seeding_researches_missing_notes_once_and_skips_fresh_ones(self):
        store, researcher = r.InMemoryStore(), FakeResearcher({"retinol": [fact()]})
        names = ("Retinol", "Glycolic Acid", "Totally Made Up Name")
        stats = self.seed.seed(names, self.reference, researcher, store, log=lambda *_: None)
        self.assertEqual((stats["researched"], stats["unknown"]), (2, 1))
        self.assertEqual(len(store.items), 2)
        again = self.seed.seed(names, self.reference, researcher, store, log=lambda *_: None)
        self.assertEqual((again["researched"], again["fresh"]), (0, 2))
        self.assertEqual(len(researcher.ingredient_calls), 2)

    def test_a_dry_run_and_a_limit_cost_nothing_or_less(self):
        store, researcher = r.InMemoryStore(), FakeResearcher()
        self.seed.seed(("Retinol", "Glycolic Acid"), self.reference, researcher, store, dry_run=True, log=lambda *_: None)
        self.assertEqual(researcher.ingredient_calls, [])
        self.seed.seed(("Retinol", "Glycolic Acid"), self.reference, researcher, store, limit=1, log=lambda *_: None)
        self.assertEqual(len(researcher.ingredient_calls), 1)

    def test_the_built_in_list_names_real_ingredients(self):
        entries, unknown = self.seed.plan(self.seed.SEED_NAMES, self.reference)
        self.assertGreater(len(entries), 40)
        self.assertLess(len(unknown), 12, unknown)


class ValidationTests(unittest.TestCase):
    def test_facts_need_a_real_source_a_confirmed_quote_and_clean_wording(self):
        seen = {"https://www.aad.org/x"}
        page = "Retinol can increase sun sensitivity in some people. Use sunscreen."
        raw = {"facts": [
            fact(),
            fact(title="Invented link", sources=[{**SOURCE, "url": "https://evil.example/x"}]),
            fact(title="Wrong quote", sources=[{**SOURCE, "quote": "This sentence is nowhere on the page at all"}]),
            fact(title="Perfectly safe combination"),
            fact(title="No sources", sources=[]),
        ]}
        out = r.validate_facts(raw, seen, lambda url: page)
        self.assertEqual([f["title"] for f in out], ["Retinol with exfoliating acids"])
        self.assertTrue(out[0]["sources"][0]["checked"])

    def test_an_unfetchable_page_keeps_the_link_but_lowers_confidence(self):
        def boom(url):
            raise ValueError("no")

        out = r.validate_facts({"facts": [fact()]}, {"https://www.aad.org/x"}, boom)
        self.assertFalse(out[0]["sources"][0]["checked"])
        self.assertEqual(out[0]["confidence"], "low")

    def test_search_loop_reports_only_urls_the_search_returned(self):
        calls = []

        def post(body):
            calls.append(body)
            if len(calls) == 1:
                return {"stop_reason": "pause_turn", "content": [
                    {"type": "web_search_tool_result", "content": [{"url": "https://www.aad.org/x#top"}]}]}
            return {"stop_reason": "tool_use", "content": [
                {"type": "tool_use", "name": "report_ingredient", "input": {"facts": []}}]}

        result, seen = r.converse(post, system="s", user_text="u", tool=r.INGREDIENT_TOOL)
        self.assertEqual(result, {"facts": []})
        self.assertEqual(seen, {"https://www.aad.org/x"})
        self.assertEqual(calls[0]["tool_choice"], {"type": "auto"})
        self.assertEqual(calls[0]["tools"][0]["max_uses"], 3)
        self.assertIn("aad.org", calls[0]["tools"][0]["allowed_domains"])


class EndpointTests(unittest.TestCase):
    def serve(self, researcher):
        server = _make_server()
        server.researcher = researcher
        server.knowledge_store = r.InMemoryStore()
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close(), thread.join()))
        return server

    def payload(self, **extra):
        return {**VALID_NORMAL_PAYLOAD, "researchContext": {
            "productNames": {"serum_hydrating": "Hydrating serum"},
            "skin": {"skinType": "Dry", "concerns": ["Barrier repair"]}, "allergenNames": [], **extra}}

    def test_without_research_context_nothing_is_researched(self):
        researcher = FakeResearcher()
        status, response = _request(self.serve(researcher), "POST", body=VALID_NORMAL_PAYLOAD)
        self.assertEqual(status, 200)
        self.assertEqual(response["outcome"], "noFindings")
        self.assertNotIn("displayLabel", response)  # no saved rule applied, so no green label
        self.assertTrue(response["coverage"]["noApplicableRules"])
        self.assertEqual(researcher.ingredient_calls, [])

    def test_a_failing_researcher_never_breaks_the_analysis(self):
        status, response = _request(self.serve(FakeResearcher(fail=True)), "POST", body=self.payload())
        self.assertEqual(status, 200)
        self.assertEqual(response["outcome"], "noFindings")
        self.assertNotIn("displayLabel", response)  # no saved rule applied, so no green label

    def test_the_old_ai_notes_route_is_gone(self):
        status, _ = _request(self.serve(FakeResearcher()), "POST", "/api/v1/ai-notes", body={"contractVersion": 1})
        self.assertEqual(status, 404)


if __name__ == "__main__":
    unittest.main()
