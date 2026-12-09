"""Coverage of specific checks, independent of ingredient catalog membership."""
from __future__ import annotations
from collections import defaultdict
from Backend.agent.evidence import verified_claims, mentions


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
    interaction_ids, skin_ids, evidence_ids = set(), set(), set()
    model_checked = result.get("analysisProviderStatus") == "ok" and not any(
        f.get("ruleID") == "coverage.reference-evidence-insufficient" for f in result.get("findings", []))
    if model_checked:
        for reference in context["applicableReferences"]:
            if reference.get("allowedOutcome") == "allergen":
                continue
            criteria = reference.get("matchCriteria") or {}
            wanted_ids = set(criteria.get("anyIngredientIDs", [])) | set(criteria.get("allIngredientIDs", []))
            wanted_classes = set(criteria.get("anyIngredientClasses", [])) | set(criteria.get("allIngredientClasses", []))
            covered = {identity for identity, row in known.items()
                       if identity in wanted_ids or set(row.get("classes", [])) & wanted_classes}
            interaction_ids.update(covered)
            evidence_ids.add(reference["referenceID"])
    research = result.get("_verifiedResearchFacts") or {}
    for identity in ids:
        for fact in verified_claims(research.get(identity, []), names[identity]):
            if fact["kind"] == "interaction":
                partners = {other for other in ids if other != identity and (
                    any(mentions(names[other], target) for target in fact.get("withIngredients", []))
                    or set(known[other].get("classes", [])) & set(fact.get("withClasses", [])))}
                partners = {other for other in partners if len(owners[identity] | owners[other]) >= 2}
                if partners:
                    interaction_ids.update({identity, *partners})
            elif fact["kind"] == "skin-fit" and skin_requested:
                if ((skin.get("skinType") and skin["skinType"] in fact.get("skinTypes", [])) or
                        set(skin.get("concerns", [])) & set(fact.get("concerns", []))):
                    skin_ids.add(identity)
    def check(status, assessed=(), unassessed=(), *, requested=True, scope):
        return {"status": status, "requested": requested, "scope": scope,
                "assessedIngredientIDs": sorted(assessed), "unassessedIngredientIDs": sorted(unassessed)}
    identity_status = "assessed" if ids and not unknown else ("partial" if ids else "not_assessed")
    interaction_missing = ids - interaction_ids if interaction_needed else set()
    interaction_status = ("not_applicable" if not interaction_needed else
                          "assessed" if not interaction_missing and not unknown else
                          "partial" if interaction_ids else "not_assessed")
    skin_missing = ids - skin_ids if skin_requested else set()
    skin_status = "assessed" if skin_requested and not skin_missing and not unknown else (
        "partial" if skin_ids else "not_assessed")
    allergy_known = allergy.get("status") == "known" and context.get("allergyIDsKnown", False)
    allergy_status = "not_assessed" if not allergy_known else (
        "not_applicable" if not allergy.get("ingredientIDs") else "partial" if unknown else "assessed")
    checks = {
        "identity": check(identity_status, ids, scope="Catalog identity of submitted ingredient rows; packaging is excluded."),
        "recordedAllergens": check(allergy_status, ids if allergy_known else (),
                                   scope="Presence of explicitly recorded allergens only; this does not predict other allergies."),
        "interactions": check(interaction_status, interaction_ids, interaction_missing,
                              scope="Applicable reviewed rules/references and verified source claims only; not all possible interactions."),
        "skinProfile": check(skin_status, skin_ids, skin_missing, requested=skin_requested,
                             scope="Verified claims applicable to the supplied skin profile; no skin conclusion when not assessed."),
    }
    limited = []
    for identity in sorted(ids):
        missing = [key for key, values in (("interactions", interaction_missing), ("skinProfile", skin_missing)) if identity in values]
        if missing:
            limited.append({"ingredientID": identity, "canonicalName": names[identity],
                            "productIDs": sorted(owners[identity]), "checks": missing})
    coverage = result.setdefault("coverage", {})
    coverage.update(checks=checks, identifiedIngredientCount=len(ids), unidentifiedRows=unknown,
                    unknownIngredientCount=len(unknown), analysisKnowledgeGapCount=len(limited), limitedIngredients=limited)
    for product in result.get("normalization", {}).get("products", []):
        for row in product["ingredients"]:
            if row.get("status") == "matched":
                row["analysisKnowledge"] = "limited" if row.get("ingredientID") in {x["ingredientID"] for x in limited} else ("available" if skin_requested else "not-assessed")
    # No catalog-based downgrade; unresolved inputs and genuinely unassessed requested checks remain explicit.
    gaps = any(c["status"] in {"partial", "not_assessed"} for c in checks.values())
    # No reviewed rule is a routing result, not a failed ingredient identity.
    # Verified research may fill a scoped check even without a catalog rule.
    result["findings"] = [f for f in result.get("findings", []) if not (
        f.get("ruleID") == "coverage.ai-analysis-unavailable"
        and f.get("reason") == "no_relevant_references"
        and interaction_status in {"not_applicable", "assessed"})]
    system_gaps = any(f.get("ruleStatus") == "system-coverage" for f in result.get("findings", []))
    incomplete = gaps or system_gaps or any(p["listStatus"] != "complete" for p in products)
    result["completeness"] = coverage["status"] = "incomplete" if incomplete else "complete"
    supported = any(f.get("outcome") in {"caution", "conflict", "allergen"} for f in result.get("findings", []))
    result["outcome"] = "findings" if supported else ("unknown" if incomplete else "noFindings")
    if incomplete:
        result.pop("displayLabel", None)
    return result
