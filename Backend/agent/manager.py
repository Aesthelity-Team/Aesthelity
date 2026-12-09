"""The manager: runs each lane in order and does none of the work itself.

Order (each lane has one job, and only the rules engine can produce red or green):

    rules engine (approved AN-02 rules, outside this folder)
      -> matching lane   recognized tier, then best guess for unclear label text
      -> research lane   ingredient library (reuse, or research what is new or old)
      -> no-rule result  always on, in matching.py

The manager never raises: if a lane cannot run, the gaps it would have resolved stay.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from Backend.agent.matching import (
    apply_best_guess_tier, apply_recognized_tier, best_guess_enabled, recognized_mode_enabled,
)
from analysis_engine.coverage import refresh_check_coverage
from Backend.agent.research import (
    Knowledge, KnowledgeCache, apply_research, routine_ingredients, select_notes, unidentified_labels,
)


def _strings(values: Any, limit: int) -> list[str]:
    if not isinstance(values, list):
        return []
    return [v.strip() for v in values if isinstance(v, str) and v.strip() and len(v) <= 120][:limit]


class AgentTeam:
    def __init__(self, *, guesser: Any = None, researcher: Any = None, store: Any = None,
                 cache: KnowledgeCache | None = None, background: Any = None):
        """`cache` is the process-wide knowledge cache (a fresh one per team when omitted, so one request still
        looks up each ingredient once). `background(work)` runs research that was deferred to keep a request
        within its deadline; without it, deferred research simply waits for a later request."""
        self.guesser, self.researcher, self.store = guesser, researcher, store
        self.cache = cache if cache is not None else KnowledgeCache()
        self.background = background

    def run(
        self,
        result: dict[str, Any],
        *,
        payload: Mapping[str, Any],
        products: list[Mapping[str, Any]],
        reference: Any,
        allergy_status: str | None,
        allow_research: bool = True,
    ) -> dict[str, Any]:
        if recognized_mode_enabled():
            result = apply_recognized_tier(result, reference, allergy_status=allergy_status)
        if best_guess_enabled():
            result = apply_best_guess_tier(result, reference, self.guesser, allergy_status=allergy_status)
        return self._research(result, payload, products, reference, allergy_status, allow_research=allow_research)

    def _research(self, result, payload, products, reference, allergy_status, *, allow_research=True):
        if reference is None:
            return result
        context = payload.get("researchContext") or {}
        skin = context.get("skin") if isinstance(context.get("skin"), dict) else {}
        skin = {"skinType": skin.get("skinType", "").lower() if isinstance(skin.get("skinType"), str) else None,
                "concerns": _strings(skin.get("concerns"), 12)}
        allergens = _strings(context.get("allergenNames"), 20)
        try:
            authoritative = result.get("normalization", {}).get("products", products)
            routine = routine_ingredients(authoritative, reference, allergens)
            inputs = result.get("_coverageInputs")
            if inputs is not None:
                inputs["skinProfile"] = skin
                refresh_check_coverage(result)
            checks = result.get("coverage", {}).get("checks", {})
            required = {}
            for entry in routine.values():
                needed = set()
                identity = entry.get("ingredientID")
                if identity in checks.get("interactions", {}).get("unassessedIngredientIDs", []):
                    needed.add("interaction")
                if identity in checks.get("skinProfile", {}).get("unassessedIngredientIDs", []):
                    needed.add("skin-fit")
                entry["neededChecks"] = bool(needed)
                required[entry["key"]] = needed
            knowledge = Knowledge(self.store, self.researcher if allow_research else None, cache=self.cache)
            facts, stats = knowledge.facts_for(routine, required_kinds=required)
            states = stats.get("states", {})
            deferred = {key: routine[key] for key, state in states.items()
                        if state == "not-researched" and required.get(key)}
            if deferred and not allow_research and self.researcher is not None and self.background is not None:
                later = Knowledge(self.store, self.researcher, cache=self.cache)
                self.background(lambda: later.facts_for(deferred, required_kinds=required))
                result.setdefault("coverage", {}).setdefault("limitations", []).append(
                    "Analysis information for some ingredients is still being gathered. Analyze again later to include it.")
            # Identity resolution is owned by the catalog-backed verifier, not research prose.
            research = {"notes": select_notes(routine, facts, skin, reference), "identified": [], "stats": stats}
            out = apply_research(result, research, reference, allergy_status=allergy_status, resolve_gaps=False)
            out["_verifiedResearchFacts"] = {entry["ingredientID"]: facts.get(entry["key"], [])
                                             for entry in routine.values() if entry.get("ingredientID")}
            out["_knowledgeStates"] = {entry["ingredientID"]: states[entry["key"]]
                                       for entry in routine.values() if entry.get("ingredientID") and entry["key"] in states}
            return refresh_check_coverage(out)
        except Exception as error:
            print(f"AI research skipped: {type(error).__name__}")
            return refresh_check_coverage(apply_research(result, None, reference, allergy_status=allergy_status, research_failed=True))
