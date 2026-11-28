"""Offline tests for folding AI research into the analysis."""

from __future__ import annotations

import json
import threading
import unittest

from analysis_engine.ai_analysis import analyze_normalized_routine
from Backend import ai_notes as n
from Backend.analysis_api import _public_analysis_body
from Backend.ingredient_catalog import load_reference_index
from Backend.recognized_ingredients import apply_no_rule_tier
from Backend.research_tier import apply_research_tier, build_research_request
from test_anthropic_provider import CANONICAL, REFERENCES
from test_authenticated_analysis import VALID_NORMAL_PAYLOAD, _make_server, _request
from test_recognized_ingredients import BUNDLED, NO_FINDINGS, StubProvider, normalization

SOURCE = {"url": "https://www.aad.org/x", "title": "AAD page", "quote": "Retinol can increase sun sensitivity", "checked": True}


def note(**extra):
    base = {"kind": "skin-fit", "emphasis": "caution", "severity": "moderate", "title": "Retinol and sensitive skin",
            "text": "Retinol may irritate sensitive skin.", "productIDs": ["serum"], "ingredients": ["Retinol"],
            "confidence": "high", "sources": [SOURCE]}
    return {**base, **extra}


def research(notes=(), identified=()):
    return {"contractVersion": 1, "notes": list(notes), "identified": list(identified)}


def identified(label, name="Tartrazine", **extra):
    return {"labelText": label, "identifiedAs": name, "confidence": "high",
            "source": {"url": "https://ec.europa.eu/y", "title": "EU", "quote": "CI 19140 is tartrazine", "checked": True}, **extra}


class ResearchTierTests(unittest.TestCase):
    def setUp(self):
        self.reference = load_reference_index(json.loads(BUNDLED.read_text()))
        if self.reference is None:
            self.skipTest("CosIng data file not available")

    def flow(self, rows, output=NO_FINDINGS, list_status="complete", allergies="known"):
        recorded = {"status": "unknown"} if allergies == "unknown" else {"status": allergies, "ingredientIDs": []}
        return analyze_normalized_routine(
            normalization(rows, list_status), {"period": "pm", "recordedAllergies": recorded},
            CANONICAL, REFERENCES, StubProvider(output))

    def finish(self, result, found, allergies="known", failed=False):
        result = apply_research_tier(result, found, self.reference, allergy_status=allergies, research_failed=failed)
        return apply_no_rule_tier(result, allergy_status=allergies)

    def test_notes_become_ai_assisted_findings_with_source_evidence(self):
        out = self.finish(self.flow([]), research([note()]))
        finding = next(f for f in out["findings"] if f["ruleID"] == "research.skin-fit")
        self.assertEqual(finding["ruleStatus"], "ai-assisted")
        self.assertEqual(finding["outcome"], "caution")
        self.assertEqual(finding["severity"], "moderate")
        self.assertEqual(finding["evidence"][0]["source"]["url"], SOURCE["url"])
        body = _public_analysis_body(out, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertEqual(body["outcome"], "findings")
        self.assertNotIn("displayLabel", body)
        self.assertIn("AI research", body["summary"])

    def test_research_with_no_notes_keeps_no_recorded_conflicts(self):
        out = self.finish(self.flow([]), research())
        body = _public_analysis_body(out, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertEqual(body["displayLabel"], "No recorded conflicts")

    def test_a_source_backed_identification_removes_the_gap(self):
        gap = self.flow(["CI 19140 mystery"])
        self.assertEqual(gap["completeness"], "incomplete")
        out = self.finish(gap, research(identified=[identified("CI 19140 mystery")]))
        self.assertEqual(out["completeness"], "complete")
        body = _public_analysis_body(out, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertIn("Identified from linked sources", body["summary"])
        self.assertEqual(body["coverage"]["researchIdentified"][0]["identifiedAs"], "Tartrazine")

    def test_an_identification_that_looks_like_an_active_stays_a_gap(self):
        out = self.finish(self.flow(["BHA"]), research(identified=[identified("BHA", "Salicylic Acid")]))
        self.assertEqual(out["completeness"], "incomplete")

    def test_partial_lists_and_insufficient_evidence_stop_blocking_only_when_research_ran(self):
        partial = self.flow([], list_status="partial")
        self.assertEqual(partial["completeness"], "incomplete")
        self.assertEqual(self.finish(partial, None, failed=True)["completeness"], "incomplete")
        ran = self.finish(partial, research())
        self.assertEqual(ran["completeness"], "complete")
        self.assertTrue(ran["coverage"]["listMayBeIncomplete"])
        body = _public_analysis_body(ran, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertIn("may be incomplete", body["summary"])

        insufficient = self.flow([], output={"assessment": "insufficient_evidence", "findings": []})
        self.assertEqual(self.finish(insufficient, research())["completeness"], "complete")

    def test_unknown_allergies_still_keep_it_gray(self):
        out = self.finish(self.flow([], allergies="unknown"), research(), allergies="unknown")
        self.assertEqual(out["completeness"], "incomplete")

    def test_an_unavailable_product_list_is_never_resolved_by_research(self):
        unavailable = normalization([], "unavailable")
        unavailable["products"][0]["ingredients"] = []
        result = analyze_normalized_routine(
            unavailable, {"period": "pm", "recordedAllergies": {"status": "known", "ingredientIDs": []}},
            CANONICAL, REFERENCES, StubProvider(NO_FINDINGS))
        out = self.finish(result, research())
        self.assertEqual(out["completeness"], "incomplete")

    def test_failed_research_leaves_the_gaps_and_says_so(self):
        out = self.finish(self.flow(["Zzz Madeup 1"]), None, failed=True)
        self.assertEqual(out["completeness"], "incomplete")
        self.assertTrue(any("unavailable" in x for x in out["coverage"]["limitations"]))

    def test_request_includes_unidentified_labels_names_and_profile(self):
        result = self.flow(["Zzz Madeup 1"])
        products = [{"productID": "serum", "ingredients": [{"originalText": "Retinol"}, {"originalText": "Zzz Madeup 1"}]}]
        request = build_research_request(result, products, {
            "productNames": {"serum": "Night serum"}, "skin": {"skinType": "dry", "concerns": ["Acne prone"]},
            "allergenNames": ["linalool"]})
        self.assertEqual(request["unidentified"], ["Zzz Madeup 1"])
        cleaned = n.clean_request(request)
        self.assertEqual(cleaned["skin"]["skinType"], "dry")
        self.assertEqual(cleaned["products"][0]["name"], "Night serum")
        self.assertEqual(cleaned["allergens"], ["linalool"])


class Researcher:
    def __init__(self, body):
        self.body, self.requests = body, []

    def research(self, request):
        self.requests.append(request)
        return self.body


class EndpointTests(unittest.TestCase):
    def serve(self, researcher):
        server = _make_server()
        server.notes_researcher = researcher
        server.notes_cache = n.InMemoryNotesCache()
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close(), thread.join()))
        return server

    def payload(self):
        return {**VALID_NORMAL_PAYLOAD, "researchContext": {
            "productNames": {"serum_hydrating": "Hydrating serum"},
            "skin": {"skinType": "dry", "concerns": ["Barrier repair"]}, "allergenNames": []}}

    def test_research_findings_appear_in_the_analysis_response(self):
        body = {"contractVersion": 1, "notes": [note(productIDs=["serum_hydrating"])], "identified": []}
        researcher = Researcher(body)
        status, response = _request(self.serve(researcher), "POST", body=self.payload())
        self.assertEqual(status, 200)
        self.assertEqual(response["outcome"], "findings")
        self.assertTrue(any(f["ruleStatus"] == "ai-assisted" for f in response["findings"]))
        self.assertEqual(researcher.requests[0]["skin"]["skinType"], "dry")

    def test_without_research_context_the_response_is_unchanged(self):
        researcher = Researcher({"contractVersion": 1, "notes": [note()], "identified": []})
        status, response = _request(self.serve(researcher), "POST", body=VALID_NORMAL_PAYLOAD)
        self.assertEqual(status, 200)
        self.assertEqual(response["outcome"], "noFindings")
        self.assertEqual(researcher.requests, [])

    def test_a_failing_researcher_never_breaks_the_analysis(self):
        class Boom:
            def research(self, request):
                raise n.NotesError("unavailable")

        status, response = _request(self.serve(Boom()), "POST", body=self.payload())
        self.assertEqual(status, 200)
        self.assertEqual(response["outcome"], "noFindings")


if __name__ == "__main__":
    unittest.main()
