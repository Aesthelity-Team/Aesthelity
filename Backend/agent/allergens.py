"""Recorded allergens are always flagged, whichever path produced the result.

The approved rules engine flags a recorded allergen when a product row matches the
allergy by exact catalog ID. The AI analysis path does not: it only looks at
references that need an allergy as a condition. So a routine could contain an
ingredient the person recorded as an allergy and still come back "No recorded
conflicts". This module is the fixed step that closes that gap. It runs after all
other steps and cannot be skipped by the model.

Two kinds of match are flagged:

* a confirmed row (exact catalog match) whose ingredient ID is in the recorded list
* an ingredient the AI identified with exact, high or medium confidence whose
  catalog ID is in the recorded list (for example "LINANOOL" read as linalool)

AI-identified matches say so in their text, because they are not verified catalog
matches. A low-confidence AI match is not flagged as an allergen, but it is listed in
the coverage limitations so the person knows it was not checked.
"""

from __future__ import annotations

import copy
from collections.abc import Iterable, Mapping
from typing import Any
from uuid import uuid4

RULE_ID = "allergy.recorded-ingredient"
FLAG_CONFIDENCE = {"exact", "high", "medium"}

SUMMARY = (
    "An ingredient in this routine matches an allergy you recorded. "
    "Review the findings. This is not medical advice."
)


def _ordered_unique(values: Iterable[str]) -> list[str]:
    seen: list[str] = []
    for value in values:
        if value not in seen:
            seen.append(value)
    return seen


def _confirmed_matches(result: Mapping[str, Any], allergy_ids: set[str]) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    for product in (result.get("normalization") or {}).get("products") or []:
        for row in product.get("ingredients") or []:
            ingredient_id = row.get("ingredientID")
            if row.get("status") == "matched" and ingredient_id in allergy_ids:
                found.append((product.get("productID"), ingredient_id))
    return found


def _ai_matches(
    notes: Iterable[Mapping[str, Any]], allergy_ids: set[str]
) -> tuple[list[tuple[str, str, str]], list[str]]:
    flagged: list[tuple[str, str, str]] = []
    low: list[str] = []
    for note in notes:
        ingredient_id = note.get("referenceID")
        if ingredient_id not in allergy_ids:
            continue
        if note.get("confidence") in FLAG_CONFIDENCE:
            for product_id in note.get("productIDs") or [None]:
                flagged.append((product_id, ingredient_id, str(note.get("originalText") or ingredient_id)))
        else:
            low.append(str(note.get("originalText") or ingredient_id))
    return flagged, low


def flag_recorded_allergens(
    result: Mapping[str, Any],
    notes: Iterable[Mapping[str, Any]],
    *,
    allergies: Mapping[str, Any],
) -> dict[str, Any]:
    """Add one allergen finding per matching ingredient. Unchanged when nothing matches."""
    out = copy.deepcopy(dict(result))
    if allergies.get("status") != "known" or not allergies.get("ingredientIDs"):
        return out
    allergy_ids = set(allergies["ingredientIDs"])
    notes = list(notes)
    confirmed = _confirmed_matches(out, allergy_ids)
    by_ai, low = _ai_matches(notes, allergy_ids)

    coverage = out.setdefault("coverage", {})
    if low:
        coverage.setdefault("limitations", []).append(
            "An ingredient name may match a recorded allergy, but the AI was not confident enough to flag it: "
            + ", ".join(sorted(set(low)))
            + ". Check the label."
        )

    # Someone else (an approved reference) may already have flagged this ingredient in this product.
    already = [
        (set(item.get("ingredientIDs") or []), set(item.get("productIDs") or []))
        for item in out.get("findings") or []
        if item.get("outcome") == "allergen"
    ]
    new_findings: list[dict[str, Any]] = []
    grouped: dict[str, dict[str, Any]] = {}
    for product_id, ingredient_id in confirmed:
        entry = grouped.setdefault(ingredient_id, {"products": [], "ai": False, "names": []})
        entry["products"].append(product_id)
    for product_id, ingredient_id, text in by_ai:
        entry = grouped.setdefault(ingredient_id, {"products": [], "ai": False, "names": []})
        if product_id is not None:
            entry["products"].append(product_id)
        entry["names"].append(text)
        if (product_id, ingredient_id) not in confirmed:
            entry["ai"] = True

    for ingredient_id, entry in grouped.items():
        product_ids = _ordered_unique(p for p in entry["products"] if p)
        if any(ingredient_id in ids and (not product_ids or set(product_ids) <= products) for ids, products in already):
            continue
        if entry["ai"]:
            shown = ", ".join(_ordered_unique(entry["names"]))
            explanation = (
                f"You recorded an allergy to {ingredient_id}. The ingredient \"{shown}\" was identified "
                f"by AI as {ingredient_id}. This is not a verified catalog match, so please check the label."
            )
            reason = "Identified by AI with high or medium confidence. Not a verified catalog match."
            status = "ai-assisted"
        else:
            explanation = (
                f"The recorded allergy list names {ingredient_id}, and the listed product rows "
                "contain that exact confirmed ingredient ID."
            )
            reason = "The match is exact confirmed ID equality."
            status = "approved"
        new_findings.append({
            "findingID": str(uuid4()),
            "ruleID": RULE_ID,
            "ruleStatus": status,
            "outcome": "allergen",
            "categoryID": "recorded-allergy",
            "severity": "high",
            "productIDs": product_ids,
            "ingredientIDs": [ingredient_id],
            "explanation": explanation,
            "reason": reason,
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."],
        })

    # Say what the allergy check covered, so a clean card can state it. The person's own recorded allergy IDs are echoed back so the card can name them.
    flagged_ids = {
        i
        for f in [*(out.get("findings") or []), *new_findings]
        if f.get("outcome") == "allergen"
        for i in f.get("ingredientIDs") or []
    }
    coverage["allergyCheck"] = {
        "recordedCount": len(allergy_ids),
        "matchCount": len(flagged_ids),
        "notFoundIDs": sorted(allergy_ids - flagged_ids),
        "allIngredientsIdentified": not coverage.get("unknownIngredientCount") and not low,
    }
    if not new_findings:
        return out
    out["findings"] = [*(out.get("findings") or []), *new_findings]
    out["outcome"] = "findings"
    out.pop("displayLabel", None)
    (out.get("coverage") or {}).pop("noApplicableRules", None)  # the allergy check did find something
    out["summary"] = SUMMARY
    return out
