"""One last check on every result: the rules that must always hold, whatever the earlier steps did.

The analysis is a chain of steps that each edit the same result. Order matters, and a later change
can quietly break an earlier guarantee. This step runs last and checks the promises we make to the
person, by looking only at the finished result:

1. A recorded allergy that exactly matches a confirmed ingredient always has an allergen finding.
   If one is missing it is added, and the problem is reported.
2. A result is not "complete" while ingredients are still unidentified or references are missing.
3. The green "No recorded conflicts" label appears only on a complete result with no findings,
   where approved rules actually ran.
4. "No findings" is never reported while findings exist.

Each repair is returned as a short reason string so the server can log it. An empty list means
nothing needed fixing. Nothing here makes a result look safer than it was: every repair adds a
finding, lowers completeness, or removes a label.
"""

from __future__ import annotations

import copy
from collections.abc import Mapping
from typing import Any

from Backend.agent.allergens import flag_recorded_allergens

_FINDING_OUTCOMES = {"allergen", "caution", "conflict"}


def _missing_allergens(result: Mapping[str, Any], allergy_ids: set[str]) -> list[tuple[str, str]]:
    flagged = [
        (set(item.get("ingredientIDs") or []), set(item.get("productIDs") or []))
        for item in result.get("findings") or []
        if item.get("outcome") == "allergen"
    ]
    missing: list[tuple[str, str]] = []
    for product in (result.get("normalization") or {}).get("products") or []:
        for row in product.get("ingredients") or []:
            ingredient_id = row.get("ingredientID")
            if row.get("status") != "matched" or ingredient_id not in allergy_ids:
                continue
            product_id = product.get("productID")
            covered = any(
                ingredient_id in ids and (not products or product_id in products)
                for ids, products in flagged
            )
            if not covered:
                missing.append((product_id, ingredient_id))
    return missing


def enforce_invariants(
    result: Mapping[str, Any], *, allergies: Mapping[str, Any]
) -> tuple[dict[str, Any], list[str]]:
    """Return the checked result and a list of what had to be fixed (empty when nothing did)."""
    out = copy.deepcopy(dict(result))
    repairs: list[str] = []
    coverage = out.setdefault("coverage", {})

    # 1. Recorded allergens are always flagged.
    if allergies.get("status") == "known" and allergies.get("ingredientIDs"):
        allergy_ids = set(allergies["ingredientIDs"])
        missing = _missing_allergens(out, allergy_ids)
        if missing:
            out = flag_recorded_allergens(out, [], allergies=allergies)
            coverage = out.setdefault("coverage", {})
            repairs.append(f"allergen-finding-added:{','.join(sorted({i for _, i in missing}))}")
            if _missing_allergens(out, allergy_ids):
                # Still missing, so do not claim a complete result.
                out["completeness"] = "incomplete"
                coverage["status"] = "incomplete"
                out.pop("displayLabel", None)
                repairs.append("allergen-still-missing-marked-incomplete")

    # 2. Not complete while ingredients are unidentified or references are missing.
    unfinished = coverage.get("unknownIngredientCount") or coverage.get("missingReferenceCount")
    if out.get("completeness") == "complete" and unfinished:
        out["completeness"] = "incomplete"
        coverage["status"] = "incomplete"
        repairs.append("complete-with-unknown-ingredients")

    # 4. "No findings" with findings present.
    findings = out.get("findings") or []
    if out.get("outcome") == "noFindings" and any(f.get("outcome") in _FINDING_OUTCOMES for f in findings):
        out["outcome"] = "findings"
        repairs.append("no-findings-with-findings")

    # 3. The green label only for a complete, finding-free result where approved rules ran.
    if "displayLabel" in out and (
        findings
        or out.get("outcome") != "noFindings"
        or out.get("completeness") != "complete"
        or coverage.get("noApplicableRules")
    ):
        out.pop("displayLabel", None)
        repairs.append("green-label-removed")

    return out, repairs
