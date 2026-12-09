"""Coverage of specific checks, independent of ingredient catalog membership.

Five things are kept apart here:

- identity: whether each submitted row is a verified catalog ingredient;
- knowledge: whether actual records exist for an identified ingredient (a reviewed
  approved-catalog classification, a reviewed rule that names it, or verified source
  claims). Reference-catalog membership alone neither grants nor denies knowledge;
- check execution: per check, which identified ingredients were assessed under the
  implemented method and which were not, and why;
- product list completeness (``listStatus``), which no ingredient knowledge can satisfy;
- user context (recorded allergies, skin profile), which stays a gap when missing.

"No rule matched" is never translated into "safe": a check that ran reports
``assessed`` only within its stated scope, and the response keeps that scope.

This runs last over the final data, so a knowledge gap that later enrichment filled is
not carried forward, and one that is still open cannot be dropped.
"""
from __future__ import annotations

from collections import defaultdict
from typing import Any

from Backend.agent.evidence import mentions, verified_claims

# Per-ingredient knowledge states, as reported in coverage and on matched rows.
AVAILABLE = "available"            # actual records cover the checks that apply to it
LIMITED = "limited"                # looked up (and researched where allowed); nothing usable for a check
NOT_RESEARCHED = "not-researched"  # not yet looked up by research in this request (budget/deadline/off)
UNAVAILABLE = "unavailable"        # a provider failed; retry later
NOT_ASSESSED = "not-assessed"      # no knowledge-dependent check applied to it

# Why a check lacks information for an ingredient. The app maps each to one next step.
_REASONS = {
    LIMITED: "no-knowledge-record",
    NOT_RESEARCHED: "not-yet-researched",
    UNAVAILABLE: "provider-unavailable",
}
_GAP_STATUSES = {"partial", "not_assessed", "unavailable"}
LEGACY_KNOWLEDGE_RULE = "coverage.analysis-knowledge-limited"


def refresh_check_coverage(result):
    context = result.get("_coverageInputs")
    if context is None:  # Older saved results remain readable.
        return result
    products = context["products"]
    known, names, owners, unknown = {}, {}, defaultdict(set), []
    for product in products:
        for row in product["normalizedRows"]:
            if row["status"] == "excluded":
                continue
            identity = row.get("ingredientID") if row["status"] == "matched" else None
            if identity:
                known[identity] = next((r for r in product["ingredients"] if r["ingredientID"] == identity), row)
                names[identity] = row["canonicalName"]
                owners[identity].add(product["productID"])
            else:
                unknown.append({"productID": product["productID"], "index": row["index"], "originalText": row["originalText"]})
    ids = set(known)
    allergy = context["recordedAllergies"]
    skin = dict(context.get("skinProfile") or {})
    if isinstance(skin.get("skinType"), str):
        skin["skinType"] = skin["skinType"].lower()
    skin_requested = bool(skin.get("skinType") or skin.get("concerns"))
    interaction_needed = len(ids) >= 2 or bool(unknown)

    # --- knowledge from actual records -------------------------------------------------
    applicable = [r for r in context["applicableReferences"] if r.get("allowedOutcome") != "allergen"]
    findings = result.get("findings", [])
    provider_ok = result.get("analysisProviderStatus") == "ok" and not any(
        f.get("ruleID") == "coverage.reference-evidence-insufficient" for f in findings)
    # With no applicable reviewed rule there was nothing for the rule step to evaluate;
    # that routing is complete. With applicable rules, the step must actually have run.
    rules_ran = provider_ok or (not applicable and result.get("analysisProviderStatus") in {"ok", "no_relevant_references"})
    referenced = set(context.get("referencedIngredientIDs", []))
    for reference in applicable:
        criteria = reference.get("matchCriteria") or {}
        referenced |= set(criteria.get("anyIngredientIDs", [])) | set(criteria.get("allIngredientIDs", []))
    rule_knowledge = {identity for identity, row in known.items()
                      if row.get("tier", "approved") != "reference" or identity in referenced}
    for reference in applicable:  # class-matched rules cover reviewed classes, not unreviewed reference rows
        criteria = reference.get("matchCriteria") or {}
        wanted = set(criteria.get("anyIngredientClasses", [])) | set(criteria.get("allIngredientClasses", []))
        rule_knowledge |= {identity for identity, row in known.items() if set(row.get("classes", [])) & wanted}

    research = result.get("_verifiedResearchFacts") or {}
    states = result.get("_knowledgeStates") or {}
    interaction_facts, skin_ids = set(), set()
    for identity in ids:
        for fact in verified_claims(research.get(identity, []), names[identity]):
            if fact["kind"] == "interaction":
                # A verified interaction claim is knowledge about this ingredient's
                # interactions; whether a partner is present was evaluated by select_notes.
                interaction_facts.add(identity)
                partners = {other for other in ids if other != identity and (
                    any(mentions(names[other], target) for target in fact.get("withIngredients", []))
                    or set(known[other].get("classes", [])) & set(fact.get("withClasses", [])))}
                interaction_facts |= {other for other in partners if len(owners[identity] | owners[other]) >= 2}
            elif fact["kind"] == "skin-fit" and skin_requested:
                if ((skin.get("skinType") and skin["skinType"] in fact.get("skinTypes", [])) or
                        set(skin.get("concerns", [])) & set(fact.get("concerns", []))):
                    skin_ids.add(identity)

    def check(status, assessed=(), unassessed=(), *, requested=True, scope):
        return {"status": status, "requested": requested, "scope": scope,
                "assessedIngredientIDs": sorted(assessed), "unassessedIngredientIDs": sorted(unassessed)}

    identity_status = "assessed" if ids and not unknown else ("partial" if ids else "not_assessed")

    interaction_ids = (rule_knowledge if rules_ran else set()) | interaction_facts
    interaction_missing = ids - interaction_ids if interaction_needed else set()
    if not interaction_needed:
        interaction_status = "not_applicable"
    elif not rules_ran and not interaction_ids:
        interaction_status = "unavailable"  # the check itself could not be completed
    elif not interaction_missing and not unknown:
        interaction_status = "assessed"
    else:
        interaction_status = "partial" if interaction_ids else "not_assessed"

    skin_missing = ids - skin_ids if skin_requested else set()
    if not skin_requested:
        skin_status = "not_applicable"  # not requested: never a gap, never a skin conclusion
    else:
        skin_status = "assessed" if not skin_missing and not unknown and ids else ("partial" if skin_ids else "not_assessed")

    allergy_known = allergy.get("status") == "known" and context.get("allergyIDsKnown", False)
    allergy_status = "not_assessed" if not allergy_known else (
        "not_applicable" if not allergy.get("ingredientIDs") else "partial" if unknown else "assessed")
    checks = {
        "identity": check(identity_status, ids, scope="Catalog identity of submitted ingredient rows; packaging is excluded."),
        "recordedAllergens": check(allergy_status, ids if allergy_known else (),
                                   scope="Presence of explicitly recorded allergens only; this does not predict other allergies."),
        "interactions": check(interaction_status, interaction_ids & ids if interaction_needed else (), interaction_missing,
                              requested=interaction_needed,
                              scope="Applicable reviewed rules/references and verified source claims only; not all possible interactions."),
        "skinProfile": check(skin_status, skin_ids, skin_missing, requested=skin_requested,
                             scope="Verified claims applicable to the supplied skin profile; no skin conclusion when not assessed."),
    }

    def reason_for(identity, key):
        if key == "interactions" and not rules_ran and identity not in interaction_facts and identity in rule_knowledge:
            return "rule-check-unavailable"
        state = states.get(identity)
        if state in _REASONS:
            return _REASONS[state]
        return "no-knowledge-record"

    limited = []
    for identity in sorted(ids):
        missing = [key for key, values in (("interactions", interaction_missing), ("skinProfile", skin_missing)) if identity in values]
        if missing:
            reasons = {key: reason_for(identity, key) for key in missing}
            # One reason per ingredient for the summary line; the most actionable wins.
            order = ("provider-unavailable", "rule-check-unavailable", "not-yet-researched", "no-knowledge-record")
            reason = next(r for r in order if r in reasons.values())
            limited.append({"ingredientID": identity, "canonicalName": names[identity],
                            "productIDs": sorted(owners[identity]), "checks": missing,
                            "reason": reason, "checkReasons": reasons})
    limited_ids = {item["ingredientID"]: item for item in limited}
    coverage = result.setdefault("coverage", {})
    coverage.update(checks=checks, identifiedIngredientCount=len(ids), unidentifiedRows=unknown,
                    unknownIngredientCount=len(unknown), analysisKnowledgeGapCount=len(limited), limitedIngredients=limited)
    knowledge_checks = (interaction_needed, skin_requested)
    for product in result.get("normalization", {}).get("products", []):
        for row in product["ingredients"]:
            if row.get("status") != "matched":
                continue
            item = limited_ids.get(row.get("ingredientID"))
            if item is not None:
                row["analysisKnowledge"] = {"provider-unavailable": UNAVAILABLE, "rule-check-unavailable": UNAVAILABLE,
                                            "not-yet-researched": NOT_RESEARCHED}.get(item["reason"], LIMITED)
            else:
                row["analysisKnowledge"] = AVAILABLE if any(knowledge_checks) else NOT_ASSESSED

    # Stale or blanket knowledge-gap findings never survive: knowledge gaps are recomputed
    # above from final data. Identity, list, allergy and context gaps are untouched.
    kept = [f for f in findings if f.get("ruleID") != LEGACY_KNOWLEDGE_RULE]
    # No reviewed rule is a routing result, not a failed ingredient identity.
    kept = [f for f in kept if not (
        f.get("ruleID") == "coverage.ai-analysis-unavailable"
        and f.get("reason") == "no_relevant_references"
        and interaction_status in {"not_applicable", "assessed", "partial", "not_assessed"})]
    result["findings"] = kept
    check_gaps = any(c["requested"] and c["status"] in _GAP_STATUSES for c in checks.values())
    system_gaps = any(f.get("ruleStatus") == "system-coverage" for f in kept)
    list_gaps = any(p["listStatus"] != "complete" for p in products)
    incomplete = check_gaps or system_gaps or list_gaps
    result["completeness"] = coverage["status"] = "incomplete" if incomplete else "complete"
    # What the analysis achieved, for an honest heading. "minimal" when a core check
    # could not run at all; "limited" when checks ran but some information is missing.
    core_failed = (identity_status == "not_assessed" or interaction_status == "unavailable"
                   or (interaction_needed and interaction_status == "not_assessed")
                   or any(f.get("ruleID") in {"coverage.ai-analysis-unavailable", "coverage.reference-evidence-insufficient"}
                          for f in kept))
    coverage["assessmentLevel"] = "minimal" if core_failed else ("limited" if incomplete else "full")
    supported = any(f.get("outcome") in {"caution", "conflict", "allergen"} for f in kept)
    result["outcome"] = "findings" if supported else ("unknown" if incomplete else "noFindings")
    if incomplete or result.get("analysisProviderStatus") != "ok":
        result.pop("displayLabel", None)  # green only when reviewed rules actually ran
    return result
