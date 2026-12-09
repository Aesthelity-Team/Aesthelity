"""Analysis knowledge coverage after identity verification, with operation counts.

Everything here uses local fixtures, a counting in-memory knowledge store and fake researchers:
no Firestore and no AI provider is contacted. "Document reads" below are the documents requested from
the store (Firestore bills each requested document in a batch, found or not), not network round trips.
"""
import copy
import threading
import unittest
from datetime import datetime, timedelta, timezone

from Backend.agent import research
from Backend.agent.evidence import CLAIM_POLICY
from Backend.agent.manager import AgentTeam
from Backend.analysis_api import _preserve_matching_gaps, _public_analysis_body
from Backend.analysis_engine_input import analysis_normalization, analysis_product, canonical_records
from Backend.ingredient_catalog import ReferenceIndex, build_catalog, parse_cosing_csv, resolve_ingredient_texts
from analysis_engine.ai_analysis import analyze_normalized_routine
from analysis_engine.coverage import refresh_check_coverage
from Backend.agent import playbook
from test_analysis_engine_input import APPROVED, CSV, FakeProvider

CSV_PLUS = CSV + (
    '40004,"PROPYLENE GLYCOL","","",57-55-6,,"","","HUMECTANT",01/01/2010\n'
    '40005,"SODIUM LAURYL SULFATE","","",151-21-3,,"","","SURFACTANT",01/01/2010\n'
    '40006,"STEARYL ALCOHOL","","",112-92-5,,"","","EMOLLIENT",01/01/2010\n'
)
SLS, PG, SA = "SODIUM LAURYL SULFATE", "PROPYLENE GLYCOL", "STEARYL ALCOHOL"
URL = "https://www.aad.org/fixture"
NOW = datetime(2026, 12, 9, tzinfo=timezone.utc)


def claim(text, kind="interaction", emphasis="caution", **extra):
    fact = dict(kind=kind, emphasis=emphasis, severity="low", title="t", text=text, action="",
                withIngredients=[], withClasses=[], skinTypes=[], concerns=[], confidence="high",
                sources=[dict(url=URL, title="Fixture", quote=text, checked=True)])
    fact.update(extra)
    return fact


SLS_WITH_RETINOL = claim("Sodium Lauryl Sulfate with Retinol may increase irritation.", withIngredients=["Retinol"])
SLS_DRY_SKIN = claim("Sodium Lauryl Sulfate may be drying and irritate dry skin.", kind="skin-fit", skinTypes=["dry"])


def stored(name, facts, *, age=timedelta(days=1)):
    return {"key": "", "name": name, "aliases": [name], "version": playbook.load("research").version,
            "claimPolicy": CLAIM_POLICY, "researchedAt": (NOW - age).isoformat(timespec="seconds"), "facts": facts}


class CountingStore(research.InMemoryStore):
    """Knowledge store that records every requested document and every write."""

    def __init__(self, items=None):
        super().__init__()
        self.items.update(copy.deepcopy(items or {}))
        self.read_keys, self.read_calls, self.writes = [], 0, []

    def get_many(self, keys):
        self.read_calls += 1
        self.read_keys.extend(keys)
        return super().get_many(keys)

    def put(self, key, doc):
        self.writes.append(key)
        super().put(key, doc)


class FakeResearcher:
    def __init__(self, facts=None, fail=False, gate=None):
        self.facts, self.fail, self.gate = facts or {}, fail, gate
        self.calls, self.lock = [], threading.Lock()

    def research_ingredient(self, name, aliases):
        with self.lock:
            self.calls.append(name)
        if self.gate is not None:
            self.gate.wait(5)
        if self.fail:
            raise research.ResearchError("unavailable")
        return copy.deepcopy(self.facts.get(name.upper(), []))


class KnowledgeCoverageTests(unittest.TestCase):
    def setUp(self):
        self.reference = ReferenceIndex(build_catalog(parse_cosing_csv(CSV_PLUS), APPROVED, version="kc-test"))

    def products(self, spec, list_status="complete"):
        return [analysis_product(pid, resolve_ingredient_texts(texts, APPROVED, self.reference), APPROVED,
                                 reference=self.reference, list_status=list_status) for pid, texts in spec.items()]

    def analyze(self, spec, *, store=None, researcher=None, cache=None, skin=None, allergies=None,
                list_status="complete", allow_research=True, background=None, provider_output=None):
        products = self.products(spec, list_status)
        skin = skin or {}
        result = analyze_normalized_routine(
            analysis_normalization(products),
            dict(period="pm", recordedAllergies=allergies or dict(status="known", ingredientIDs=[]), skinProfile=skin),
            canonical_records(APPROVED, self.reference), [],
            FakeProvider(provider_output or dict(assessment="no_findings", findings=[])))
        team = AgentTeam(researcher=researcher, store=store, cache=cache, background=background)
        out = team.run(result, payload=dict(researchContext=dict(skin=skin)), products=products,
                       reference=self.reference, allergy_status=(allergies or {}).get("status", "known"),
                       allow_research=allow_research)
        return refresh_check_coverage(out)

    # 1 ---------------------------------------------------------------------------------------------
    def test_reference_identity_with_existing_knowledge_is_identified_and_not_limited(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL])})
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store)
        row = out["normalization"]["products"][0]["ingredients"][0]
        self.assertEqual((row["status"], row["ingredientID"]), ("matched", "sodium-lauryl-sulfate"))
        self.assertEqual(row["analysisKnowledge"], "available")
        coverage = out["coverage"]
        self.assertEqual(coverage["unknownIngredientCount"], 0)
        self.assertEqual(coverage["limitedIngredients"], [])
        self.assertEqual(coverage["checks"]["interactions"]["status"], "assessed")
        self.assertFalse(any(f.get("ruleID", "").startswith("coverage.") for f in out["findings"]))
        self.assertTrue(any(f.get("outcome") == "caution" for f in out["findings"]))  # the verified claim applies
        self.assertEqual(store.writes, [])  # reading knowledge never writes

    # 2 ---------------------------------------------------------------------------------------------
    def test_missing_category_knowledge_limits_only_that_check(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_DRY_SKIN])})
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store,
                               skin={"skinType": "dry", "concerns": []})
        coverage = out["coverage"]
        self.assertEqual(coverage["checks"]["identity"]["status"], "assessed")
        self.assertEqual(coverage["checks"]["interactions"]["unassessedIngredientIDs"], ["sodium-lauryl-sulfate"])
        self.assertIn("sodium-lauryl-sulfate", coverage["checks"]["skinProfile"]["assessedIngredientIDs"])
        limited = {item["ingredientID"]: item for item in coverage["limitedIngredients"]}
        self.assertIn("interactions", limited["sodium-lauryl-sulfate"]["checks"])
        self.assertNotIn("skinProfile", limited["sodium-lauryl-sulfate"]["checks"])
        # Its knowledge document is fresh but has no interaction claim: looked up, nothing usable for this check.
        self.assertEqual(limited["sodium-lauryl-sulfate"]["reason"], "no-knowledge-record")
        self.assertTrue(any(f.get("ruleID") == "research.skin-fit" for f in out["findings"]))  # completed check kept
        self.assertEqual(out["outcome"], "findings")
        self.assertEqual(coverage["assessmentLevel"], "limited")

    # 3 ---------------------------------------------------------------------------------------------
    def test_research_fills_gap_and_stale_knowledge_finding_is_reconciled(self):
        store, cache = CountingStore(), research.KnowledgeCache()
        researcher = FakeResearcher({SLS: [SLS_WITH_RETINOL]})
        products = self.products({"cleanser": [SLS], "serum": ["Retinol"]})
        result = analyze_normalized_routine(
            analysis_normalization(products), dict(period="pm", recordedAllergies=dict(status="known", ingredientIDs=[])),
            canonical_records(APPROVED, self.reference), [], FakeProvider(dict(assessment="no_findings", findings=[])))
        self.assertEqual([i["ingredientID"] for i in result["coverage"]["limitedIngredients"]], ["sodium-lauryl-sulfate"])
        # A stale blanket finding from an older pipeline stage is present before enrichment.
        stale = {"findingID": "old", "ruleID": "coverage.analysis-knowledge-limited", "ruleStatus": "system-coverage",
                 "outcome": "unknown", "productIDs": ["cleanser"], "ingredientIDs": ["sodium-lauryl-sulfate"]}
        result["findings"].append(stale)
        with _frozen_now():
            out = AgentTeam(researcher=researcher, store=store, cache=cache).run(
                result, payload={}, products=products, reference=self.reference, allergy_status="known")
        out = refresh_check_coverage(_preserve_matching_gaps(out, [], {}))
        self.assertEqual(out["coverage"]["limitedIngredients"], [])
        self.assertEqual(out["coverage"]["checks"]["interactions"]["status"], "assessed")
        self.assertFalse(any(f.get("ruleID") == "coverage.analysis-knowledge-limited" for f in out["findings"]))
        # Retained provenance: the validated source and claim policy are stored, not marked reviewed.
        doc = store.items["ref-sodium-lauryl-sulfate"]
        self.assertEqual(doc["facts"][0]["sources"][0]["url"], URL)
        self.assertEqual(doc["provenance"], "ai-research-source-verified")
        self.assertNotIn("reviewStatus", doc)
        # Unrelated conclusions are not fabricated: skin was not requested and is not claimed.
        self.assertEqual(out["coverage"]["checks"]["skinProfile"]["status"], "not_applicable")
        self.assertEqual(out["coverage"]["checks"]["skinProfile"]["assessedIngredientIDs"], [])

    # 4 ---------------------------------------------------------------------------------------------
    def test_unsupported_ai_research_is_not_evidence_and_is_not_written(self):
        unsupported = [
            claim("Sodium Lauryl Sulfate with Retinol may increase irritation.", withIngredients=["Retinol"],
                  sources=[dict(url=URL, title="x", quote="A different sentence entirely.", checked=True)]),
            claim("Sodium Lauryl Sulfate with Retinol may increase irritation.", withIngredients=["Retinol"],
                  sources=[dict(url=URL, title="x", quote="Sodium Lauryl Sulfate with Retinol may increase irritation.",
                                checked=False)]),
            claim("Retinol may increase irritation.", withIngredients=["Retinol"]),  # wrong subject
            {"kind": "interaction", "text": None},  # malformed
        ]
        store, researcher = CountingStore(), FakeResearcher({SLS: unsupported})
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher)
        self.assertEqual(researcher.calls.count(SLS), 1)
        self.assertEqual(store.writes, [])
        self.assertEqual(out["completeness"], "incomplete")
        self.assertEqual(out["coverage"]["limitedIngredients"][0]["reason"], "no-knowledge-record")
        self.assertFalse(any(f.get("outcome") == "caution" for f in out["findings"]))

    # 5 ---------------------------------------------------------------------------------------------
    def test_provider_failure_keeps_existing_knowledge_and_is_bounded(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL])})
        cache, researcher = research.KnowledgeCache(), FakeResearcher(fail=True)
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"], "toner": [PG]},
                               store=store, researcher=researcher, cache=cache)
        limited = {i["ingredientID"]: i for i in out["coverage"]["limitedIngredients"]}
        self.assertNotIn("sodium-lauryl-sulfate", limited)  # existing knowledge survives
        self.assertEqual(limited["propylene-glycol"]["reason"], "provider-unavailable")
        self.assertTrue(any(f.get("outcome") == "caution" for f in out["findings"]))  # completed finding survives
        self.assertEqual(out["completeness"], "incomplete")
        # The first provider failure stops further attempts in this request (at most the calls already in
        # flight on the 4-worker pool); nothing is retried per product row, and existing SLS knowledge is reused.
        self.assertLessEqual(len(researcher.calls), 2)
        self.assertNotIn(SLS, researcher.calls)
        first_calls = list(researcher.calls)
        self.assertEqual(store.writes, [])  # a failure is never persisted
        with _frozen_now():
            again = self.analyze({"cleanser": [SLS], "serum": ["Retinol"], "toner": [PG]},
                                 store=store, researcher=researcher, cache=cache)
        self.assertEqual(researcher.calls, first_calls)  # known-unavailable provider is not retried immediately
        self.assertEqual(again["coverage"]["limitedIngredients"][0]["reason"], "provider-unavailable")

    # 6 ---------------------------------------------------------------------------------------------
    def test_unresolved_ingredient_stays_an_identity_gap_beside_aggregation(self):
        out = self.analyze({"cream": ["Mystery Complex 9", PG], "serum": ["Retinol"]}, store=CountingStore())
        coverage = out["coverage"]
        self.assertEqual(coverage["unknownIngredientCount"], 1)
        self.assertEqual(coverage["unidentifiedRows"][0]["originalText"], "Mystery Complex 9")
        self.assertEqual([i["ingredientID"] for i in coverage["limitedIngredients"]], ["propylene-glycol"])
        body = _public_analysis_body(out, catalog_version=1, catalog_source="t", allergy_status="known")
        rules = [f["ruleID"] for f in body["findings"]]
        self.assertIn("coverage.unresolved-input", rules)
        self.assertEqual(rules.count("coverage.analysis-knowledge-limited"), 1)
        self.assertEqual(body["outcome"], "unknown")

    # 7 / 8 -----------------------------------------------------------------------------------------
    def test_list_and_allergy_gaps_are_independent_of_knowledge(self):
        out = self.analyze({"a": ["Water", "Glycerin"], "b": ["Retinol"]}, list_status="partial")
        self.assertEqual(out["coverage"]["limitedIngredients"], [])
        self.assertEqual(out["completeness"], "incomplete")
        out = self.analyze({"a": ["Water", "Glycerin"], "b": ["Retinol"]}, allergies={"status": "unknown"})
        self.assertEqual(out["coverage"]["checks"]["recordedAllergens"]["status"], "not_assessed")
        self.assertEqual(out["completeness"], "incomplete")
        out = self.analyze({"a": ["Water", "Glycerin"], "b": ["Retinol"]})
        self.assertEqual(out["completeness"], "complete")  # reviewed classifications, known allergies, full lists

    # 9 ---------------------------------------------------------------------------------------------
    def test_ingredient_in_four_products_is_looked_up_researched_and_written_once(self):
        store, researcher = CountingStore(), FakeResearcher({SLS: [SLS_WITH_RETINOL]})
        spec = {f"p{i}": [SLS, "Water"] for i in range(4)} | {"serum": ["Retinol"]}
        with _frozen_now():
            out = self.analyze(spec, store=store, researcher=researcher)
        # One document per unique ingredient that needs knowledge (Retinol is an active looked up for cautions).
        self.assertEqual(sorted(store.read_keys), ["ref-retinol", "ref-sodium-lauryl-sulfate"])
        self.assertEqual(researcher.calls.count(SLS), 1)
        self.assertEqual(store.writes, ["ref-sodium-lauryl-sulfate"])
        notes = [f for f in out["findings"] if f.get("ruleID", "").startswith("research.")]
        self.assertEqual(set(notes[0]["productIDs"]), {"p0", "p1", "p2", "p3", "serum"})

    def test_limited_ingredient_keeps_every_affected_product(self):
        spec = {f"p{i}": [PG] for i in range(4)} | {"serum": ["Retinol"]}
        out = self.analyze(spec, store=CountingStore())
        limited = out["coverage"]["limitedIngredients"]
        self.assertEqual(len(limited), 1)
        self.assertEqual(limited[0]["productIDs"], ["p0", "p1", "p2", "p3"])
        self.assertEqual(out["coverage"]["analysisKnowledgeGapCount"], 1)

    # 10 / 11 / 13 ----------------------------------------------------------------------------------
    def test_cold_then_warm_cache_operation_counts(self):
        unrelated = {f"ref-unrelated-{i}": stored(f"X{i}", []) for i in range(20)}
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL]), **unrelated})
        cache, researcher = research.KnowledgeCache(), FakeResearcher({PG: [], SA: []})
        spec = {"cleanser": [SLS, PG], "lotion": [SA, "Glycerin"], "serum": ["Retinol", "Water"]}
        with _frozen_now():
            self.analyze(spec, store=store, researcher=researcher, cache=cache)
        # Cold: only the three reference ingredients that need knowledge, in one batch; nothing unrelated;
        # approved-catalog ingredients need no knowledge document at all.
        self.assertEqual(sorted(store.read_keys), ["ref-propylene-glycol", "ref-retinol",
                                                   "ref-sodium-lauryl-sulfate", "ref-stearyl-alcohol"])
        self.assertEqual(store.read_calls, 1)
        self.assertEqual(sorted(researcher.calls), [PG, "Retinol", SA])  # existing SLS knowledge is not researched
        self.assertEqual(store.writes, [])  # nothing verified, nothing new: no writes
        self.assertEqual(cache.counters["documentReads"], 4)
        with _frozen_now():
            out = self.analyze(spec, store=store, researcher=researcher, cache=cache)
        # Warm: no knowledge reads, no research, no writes.
        self.assertEqual((store.read_calls, len(store.read_keys)), (1, 4))
        self.assertEqual(sorted(researcher.calls), [PG, "Retinol", SA])
        self.assertEqual(store.writes, [])
        self.assertEqual({i["ingredientID"] for i in out["coverage"]["limitedIngredients"]},
                         {"propylene-glycol", "stearyl-alcohol"})

    def test_missing_record_is_not_reread_within_its_short_ttl_and_failed_reads_are_not_cached(self):
        clock = [0.0]
        cache = research.KnowledgeCache(clock=lambda: clock[0], missing_ttl=120)
        store = CountingStore()
        version = playbook.load("research").version
        cache.lookup(store, version, ["ref-a"])
        cache.lookup(store, version, ["ref-a"])
        self.assertEqual(store.read_keys, ["ref-a"])
        clock[0] = 121
        cache.lookup(store, version, ["ref-a"])
        self.assertEqual(store.read_keys, ["ref-a", "ref-a"])

        class Broken:
            calls = 0
            def get_many(self, keys):
                Broken.calls += 1
                raise RuntimeError("outage")
        found, ok = cache.lookup(Broken(), version, ["ref-b"])
        self.assertFalse(ok)
        cache.lookup(Broken(), version, ["ref-b"])
        self.assertEqual(Broken.calls, 2)  # an outage is not remembered as "no knowledge"

    def test_store_outage_blocks_research_and_reports_unavailable(self):
        class Broken(CountingStore):
            def get_many(self, keys):
                raise RuntimeError("outage")
        researcher = FakeResearcher({PG: []})
        out = self.analyze({"a": [PG], "b": ["Retinol"]}, store=Broken(), researcher=researcher)
        self.assertEqual(researcher.calls, [])
        self.assertEqual(out["coverage"]["limitedIngredients"][0]["reason"], "provider-unavailable")

    def test_unchanged_fresh_knowledge_is_never_rewritten(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL])})
        researcher, cache = FakeResearcher({SLS: [SLS_WITH_RETINOL]}), research.KnowledgeCache()
        for _ in range(3):
            with _frozen_now():
                self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher, cache=cache)
        self.assertNotIn(SLS, researcher.calls)
        self.assertEqual(researcher.calls.count("Retinol"), 1)  # empty result remembered in-process, not rewritten
        self.assertEqual(store.writes, [])

    def test_fresh_document_missing_a_claim_kind_is_not_researched_on_every_request(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_DRY_SKIN])})
        researcher = FakeResearcher({SLS: [SLS_WITH_RETINOL]})
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher)
        self.assertNotIn(SLS, researcher.calls)  # researched recently; waits for the document to age out
        self.assertEqual(out["coverage"]["limitedIngredients"][0]["reason"], "no-knowledge-record")

    def test_stale_document_is_refreshed_with_one_write(self):
        store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL], age=timedelta(days=60))})
        researcher = FakeResearcher({SLS: [SLS_WITH_RETINOL]})
        with _frozen_now():
            self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher)
            self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher)
        # Same claims, but researchedAt must move forward or every later request would research again.
        self.assertEqual((researcher.calls.count(SLS), store.writes), (1, ["ref-sodium-lauryl-sulfate"]))

    # 12 --------------------------------------------------------------------------------------------
    def test_concurrent_requests_share_one_research_run_and_one_write(self):
        gate = threading.Event()
        store, cache = CountingStore(), research.KnowledgeCache()
        researcher = FakeResearcher({SLS: [SLS_WITH_RETINOL]}, gate=gate)
        products = self.products({"cleanser": [SLS]})
        verified = analyze_normalized_routine(
            analysis_normalization(products), dict(period="pm", recordedAllergies=dict(status="known", ingredientIDs=[])),
            canonical_records(APPROVED, self.reference), [], FakeProvider(dict(assessment="no_findings", findings=[])))
        routine = research.routine_ingredients(verified["normalization"]["products"], self.reference, [])
        for entry in routine.values():
            entry["neededChecks"] = True
        self.assertEqual(list(routine), ["ref-sodium-lauryl-sulfate"])
        results = []

        def run():
            with _frozen_now():
                results.append(research.Knowledge(store, researcher, cache=cache).facts_for(copy.deepcopy(routine)))

        threads = [threading.Thread(target=run) for _ in range(3)]
        for thread in threads:
            thread.start()
        while cache.counters["researchCalls"] + cache.counters["coalesced"] < 3 and any(t.is_alive() for t in threads):
            gate.wait(0.01)
        gate.set()
        for thread in threads:
            thread.join(5)
        self.assertEqual(researcher.calls, [SLS])
        self.assertEqual(store.writes, ["ref-sodium-lauryl-sulfate"])
        self.assertEqual(cache.counters["coalesced"], 2)
        self.assertEqual(len(results), 3)
        self.assertTrue(all(facts.get("ref-sodium-lauryl-sulfate") for facts, _ in results))

    # 14 --------------------------------------------------------------------------------------------
    def test_personal_context_is_never_stored_as_an_ingredient_fact(self):
        store, cache = CountingStore(), research.KnowledgeCache()
        researcher = FakeResearcher({SLS: [SLS_DRY_SKIN]})
        with _frozen_now():
            dry = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher,
                               cache=cache, skin={"skinType": "dry", "concerns": []})
            oily = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher,
                                cache=cache, skin={"skinType": "oily", "concerns": []})
        self.assertIn("sodium-lauryl-sulfate", dry["coverage"]["checks"]["skinProfile"]["assessedIngredientIDs"])
        self.assertNotIn("sodium-lauryl-sulfate", oily["coverage"]["checks"]["skinProfile"]["assessedIngredientIDs"])
        self.assertFalse(any(f.get("ruleID") == "research.skin-fit" for f in oily["findings"]))
        doc = store.items["ref-sodium-lauryl-sulfate"]
        self.assertEqual(set(doc), {"key", "name", "aliases", "ingredientID", "version", "claimPolicy",
                                    "provenance", "researchedAt", "facts"})  # no skin, allergies or product IDs
        self.assertEqual(researcher.calls.count(SLS), 1)

    # deferral ---------------------------------------------------------------------------------------
    def test_deferred_research_runs_in_background_once_and_never_blocks(self):
        jobs, researcher = [], FakeResearcher({SLS: [SLS_WITH_RETINOL]})
        store, cache = CountingStore(), research.KnowledgeCache()
        with _frozen_now():
            out = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher,
                               cache=cache, allow_research=False, background=jobs.append)
        self.assertEqual(researcher.calls, [])
        self.assertEqual(out["coverage"]["limitedIngredients"][0]["reason"], "not-yet-researched")
        self.assertIn("still being gathered", " ".join(out["coverage"]["limitations"]))
        self.assertEqual(len(jobs), 1)
        with _frozen_now():
            jobs[0]()
            later = self.analyze({"cleanser": [SLS], "serum": ["Retinol"]}, store=store, researcher=researcher,
                                 cache=cache, allow_research=False, background=jobs.append)
        self.assertEqual(researcher.calls.count(SLS), 1)
        self.assertEqual(later["coverage"]["limitedIngredients"], [])
        self.assertEqual(store.read_calls, 1)  # the background write refreshed the process cache

    # 16 --------------------------------------------------------------------------------------------
    def test_saved_results_without_new_fields_do_not_gain_coverage(self):
        legacy = {"period": "pm", "completeness": "incomplete", "outcome": "unknown", "productIDs": ["a"],
                  "coverage": {"status": "incomplete", "unknownIngredientCount": 0, "analysisKnowledgeGapCount": 3},
                  "findings": [{"ruleID": "coverage.analysis-knowledge-limited", "outcome": "unknown",
                                "ruleStatus": "system-coverage", "productIDs": ["a"], "ingredientIDs": ["x"]}]}
        self.assertEqual(refresh_check_coverage(copy.deepcopy(legacy)), legacy)
        body = _public_analysis_body(legacy, catalog_version=1, catalog_source="t", allergy_status="known")
        self.assertEqual((body["outcome"], body["completeness"]), ("unknown", "incomplete"))
        self.assertNotIn("assessmentLevel", body["coverage"])


class EndpointOperationCountTests(unittest.TestCase):
    def test_repeat_analysis_through_the_api_reuses_the_process_cache(self):
        from test_analysis_engine_input import APPROVED as CATALOG
        from test_authenticated_analysis import _make_server, _request

        server = _make_server()
        server.reference_index = ReferenceIndex(build_catalog(parse_cosing_csv(CSV_PLUS), CATALOG, version="kc-http"))
        server.knowledge_store = CountingStore({"ref-sodium-lauryl-sulfate": stored(SLS, [SLS_WITH_RETINOL])})
        server.researcher = FakeResearcher({PG: []})
        server.background_research = lambda work: None
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(lambda: (server.shutdown(), server.server_close(), thread.join()))
        rows = lambda pairs: [dict(originalText=text, mapping="confirmed", ingredientID=identity) for text, identity in pairs]
        payload = dict(contractVersion=1, period="pm", recordedAllergies=dict(status="known", ingredientIDs=[]),
                       products=[dict(productID=pid, listStatus="complete", catalogVersion=CATALOG["version"], ingredients=r)
                                 for pid, r in (("cleanser", rows([(SLS, "sodium-lauryl-sulfate"), (PG, "propylene-glycol")])),
                                                ("toner", rows([(PG, "propylene-glycol")])),
                                                ("serum", rows([("Retinol", "retinol")])))])
        with _frozen_now():
            status, first = _request(server, "POST", body=payload)
            reads, calls, writes = list(server.knowledge_store.read_keys), list(server.researcher.calls), list(server.knowledge_store.writes)
            status2, second = _request(server, "POST", body=payload)
        self.assertEqual((status, status2), (200, 200))
        self.assertEqual(sorted(reads), ["ref-propylene-glycol", "ref-retinol", "ref-sodium-lauryl-sulfate"])
        self.assertEqual(calls.count(PG), 1)  # PG appears in two products: one lookup, one research call
        self.assertEqual(writes, [])
        # Warm repeat: no further knowledge reads, research calls or writes.
        self.assertEqual(server.knowledge_store.read_keys, reads)
        self.assertEqual(server.researcher.calls, calls)
        self.assertEqual(server.knowledge_store.writes, writes)
        for body in (first, second):
            limited = body["coverage"]["limitedIngredients"]
            self.assertEqual([(i["ingredientID"], i["productIDs"]) for i in limited],
                             [("propylene-glycol", ["cleanser", "toner"])])
            self.assertEqual([f["ruleID"] for f in body["findings"]].count("coverage.analysis-knowledge-limited"), 1)
            self.assertTrue(any(f["outcome"] == "caution" for f in body["findings"]))
            self.assertEqual(body["coverage"]["assessmentLevel"], "limited")
            self.assertNotIn("_knowledgeStates", body)


class _frozen_now:
    """Pin research timestamps so freshness does not depend on the wall clock."""

    def __enter__(self):
        self.original = research._now
        research._now = lambda: NOW
        research.Knowledge.__init__.__kwdefaults__["now"] = research._now
        return self

    def __exit__(self, *exc):
        research._now = self.original
        research.Knowledge.__init__.__kwdefaults__["now"] = self.original


if __name__ == "__main__":
    unittest.main()
