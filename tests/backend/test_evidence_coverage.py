"""Offline acceptance cases for identity, scoped coverage and claim verification."""
import copy
import threading
import unittest
from Backend.agent import research as research
from Backend.agent.manager import AgentTeam
from Backend.analysis_engine_input import analysis_product, analysis_normalization, canonical_records
from Backend.ingredient_catalog import ReferenceIndex, build_catalog, parse_cosing_csv, resolve_ingredient_texts
from analysis_engine.ai_analysis import analyze_normalized_routine
from test_analysis_engine_input import APPROVED, CSV, FakeProvider, CAUTION_REFERENCE
from test_authenticated_analysis import _make_server, _request

NAME = "PROPYLENE GLYCOL"
URL = "https://www.aad.org/fixture"
QUOTE = "Propylene Glycol may irritate dry skin."


def sourced(text=QUOTE, **extra):
    fact = dict(kind="skin-fit", emphasis="caution", severity="moderate", title="Source claim",
                text=text, action="", withIngredients=[], withClasses=[], skinTypes=["dry"],
                concerns=[], confidence="high", sources=[dict(url=URL, title="Fixture", quote=text)])
    fact.update(extra)
    return fact


class EvidenceCoverageTests(unittest.TestCase):
    def setUp(self):
        csv = CSV + '40004,"PROPYLENE GLYCOL","","",57-55-6,,"","","HUMECTANT",01/01/2010\n'
        self.reference = ReferenceIndex(build_catalog(parse_cosing_csv(csv), APPROVED, version="coverage-test"))
        self.store = research.InMemoryStore()
        self.calls = []

    def run_analysis(self, texts, facts=None, page=QUOTE, refs=(), output=None):
        products = [analysis_product(f"p{i}", resolve_ingredient_texts([text], APPROVED, self.reference),
                    APPROVED, reference=self.reference, list_status="complete") for i, text in enumerate(texts)]
        result = analyze_normalized_routine(analysis_normalization(products),
            dict(period="pm", recordedAllergies=dict(status="known", ingredientIDs=[]),
                 skinProfile=dict(skinType="dry", concerns=[])),
            canonical_records(APPROVED, self.reference), list(refs),
            FakeProvider(output or dict(assessment="no_findings", findings=[])))
        owner = self
        class Researcher:
            def research_ingredient(self, name, aliases):
                owner.calls.append(name)
                return research.validate_facts(dict(facts=facts or []), {URL}, lambda url: page, ingredient_name=name)
        return AgentTeam(researcher=Researcher(), store=self.store).run(result,
            payload=dict(researchContext=dict(skin=dict(skinType="dry", concerns=[]))),
            products=products, reference=self.reference, allergy_status="known")

    def test_reference_identity_with_verified_evidence_shows_finding_and_scoped_coverage(self):
        result = self.run_analysis([NAME], [sourced()])
        self.assertEqual(result["normalization"]["products"][0]["ingredients"][0]["status"], "matched")
        self.assertEqual(result["coverage"]["checks"]["identity"]["status"], "assessed")
        self.assertEqual(result["coverage"]["checks"]["skinProfile"]["status"], "assessed")
        self.assertEqual(result["coverage"]["checks"]["interactions"]["status"], "not_applicable")
        self.assertTrue(any(f["outcome"] == "caution" for f in result["findings"]))
        self.assertFalse(any(f["ruleID"].startswith("coverage.") for f in result["findings"]))
        self.assertEqual(len(self.store.items), 1)
        self.run_analysis([NAME])
        self.assertEqual(self.calls, [NAME])  # verified cache reused without a second provider call

    def test_identified_without_verified_evidence_stays_limited_not_unidentified(self):
        for facts, page in (([], QUOTE), ([sourced()], None),
                ([sourced("Dipropylene Glycol may irritate dry skin.")], "Dipropylene Glycol may irritate dry skin."),
                ([sourced(sources=[dict(url=URL, title="x", quote="An unrelated source claim.")])], "An unrelated source claim.")):
            with self.subTest(page=page):
                result = self.run_analysis([NAME], facts, page)
                coverage = result["coverage"]
                self.assertEqual(coverage["unknownIngredientCount"], 0)
                self.assertEqual(coverage["analysisKnowledgeGapCount"], 1)
                self.assertEqual(coverage["limitedIngredients"][0]["canonicalName"], NAME)
                self.assertEqual(coverage["checks"]["skinProfile"]["status"], "not_assessed")
                self.assertFalse(any(f["outcome"] == "caution" for f in result["findings"]))
                self.assertEqual(self.store.items, {})
                self.assertNotIn("displayLabel", result)

    def test_supported_warning_survives_other_ingredients_and_checks_with_gaps(self):
        output = dict(assessment="findings", findings=[dict(referenceIDs=["retinoid-exfoliant"], outcome="caution",
            productIDs=["p0", "p1"], ingredientIDs=["retinol", "glycolic-acid"],
            explanation="Retinol with an exfoliant may increase irritation.", reason="Reference matches.")])
        result = self.run_analysis(["Retinol", "Glycolic Acid", NAME], refs=[CAUTION_REFERENCE], output=output)
        self.assertTrue(any(f["ruleID"] == "retinoid-exfoliant" and f["outcome"] == "caution" for f in result["findings"]))
        self.assertEqual(result["coverage"]["checks"]["identity"]["status"], "assessed")
        self.assertEqual(result["coverage"]["checks"]["interactions"]["status"], "partial")
        self.assertEqual(result["coverage"]["checks"]["skinProfile"]["status"], "not_assessed")
        self.assertEqual(result["outcome"], "findings")

    def test_genuinely_unidentified_stays_unidentified_without_research_identity_promotion(self):
        result = self.run_analysis(["Mystery Complex 9"], [sourced()])
        self.assertEqual(result["coverage"]["unknownIngredientCount"], 1)
        self.assertEqual(result["coverage"]["unidentifiedRows"][0]["originalText"], "Mystery Complex 9")
        self.assertEqual(result["coverage"]["identifiedIngredientCount"], 0)
        self.assertEqual(self.calls, [])

    def test_unrelated_partner_or_profile_and_negated_risk_do_not_verify(self):
        for raw in (sourced(withIngredients=["Retinol"], kind="interaction"),
                    sourced(skinTypes=["oily"]), sourced("Propylene Glycol does not irritate dry skin.")):
            self.assertEqual(research.validate_facts(dict(facts=[raw]), {URL}, lambda u: raw["text"], NAME), [])

    def test_http_handoff_preserves_identity_coverage_and_supported_warning(self):
        server = _make_server()
        server.reference_index = self.reference
        store = research.InMemoryStore()
        class Researcher:
            def research_ingredient(self, name, aliases):
                return research.validate_facts(dict(facts=[sourced()]), {URL}, lambda u: QUOTE, name)
        server.researcher, server.knowledge_store = Researcher(), store
        thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close(), thread.join()))
        payload = dict(contractVersion=1, period="pm", recordedAllergies=dict(status="known", ingredientIDs=[]),
            researchContext=dict(skin=dict(skinType="Dry", concerns=[])),
            products=[dict(productID="pg", listStatus="complete", catalogVersion=APPROVED["version"],
                ingredients=[dict(originalText=NAME, mapping="confirmed", ingredientID="propylene-glycol")])])
        status, body = _request(server, "POST", body=payload)
        self.assertEqual(status, 200)
        self.assertEqual(body["normalization"]["products"][0]["ingredients"][0]["status"], "matched")
        self.assertEqual(body["coverage"]["checks"]["skinProfile"]["status"], "assessed")
        self.assertTrue(any(f["ruleID"] == "research.skin-fit" for f in body["findings"]))
        self.assertNotIn("_coverageInputs", body)
