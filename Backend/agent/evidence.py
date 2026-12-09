"""Conservative claim/subject binding for source-checked research facts.

A URL or an ingredient mention is not evidence for an arbitrary paraphrase.
Only literal, subject-specific excerpts verified on a source page are accepted.
This deliberately leaves unsupported or conditional generalizations unassessed.
"""
from __future__ import annotations

import re
from collections.abc import Mapping
from Backend.ingredient_catalog import name_key

CLAIM_POLICY = "literal-subject-claim-v1"
_RISK = re.compile(r"irritat|sensiti[sz]|allerg|dermatitis|stinging|drying|avoid|adverse", re.I)
_NEGATED = re.compile(r"\b(?:does not|do not|did not|no evidence|without|not associated|not cause)\b", re.I)
_CONCERNS = {
    "Acne prone": ("acne",), "Sensitivity & redness": ("sensitive", "sensitivity", "redness"),
    "Barrier repair": ("barrier",), "Anti-aging / fine lines": ("fine lines", "wrinkles"),
    "Dryness & hydration": ("dry", "dryness", "hydration"),
    "Hyperpigmentation & dark spots": ("hyperpigmentation", "dark spots"),
    "Oil control & pores": ("oil", "pores"), "Uneven texture": ("texture",),
}


def mentions(text: str, name: str) -> bool:
    return bool(name_key(name)) and f" {name_key(name)} " in f" {name_key(text)} "


def verified_claims(facts, ingredient_name: str):
    """Keep claims whose exact text and applicability are in a checked quote.

    Reused cache entries undergo the same validation; failed page fetches,
    unrelated subjects, inferred partners and empty results cannot close gaps.
    """
    accepted = []
    for fact in facts if isinstance(facts, list) else []:
        if not isinstance(fact, Mapping) or fact.get("kind") not in {"interaction", "skin-fit", "ingredient-note"}:
            continue
        if (fact.get("emphasis") not in {"caution", "info"}
                or fact.get("confidence") not in {"high", "medium", "low"}
                or not isinstance(fact.get("sources"), list)
                or any(not isinstance(fact.get(key, []), list) or
                       any(not isinstance(v, str) or not v for v in fact.get(key, []))
                       for key in ("withIngredients", "withClasses", "skinTypes", "concerns"))):
            continue
        text = fact.get("text")
        if not isinstance(text, str) or not mentions(text, ingredient_name):
            continue
        sources = [dict(source) for source in fact.get("sources", []) if isinstance(source, Mapping)
                   and source.get("checked") is True and isinstance(source.get("quote"), str)
                   and name_key(source["quote"]) == name_key(text)]
        if not sources:
            continue
        if fact.get("emphasis") == "caution" and (not _RISK.search(text) or _NEGATED.search(text)):
            continue
        partners, classes = fact.get("withIngredients", []), fact.get("withClasses", [])
        if fact["kind"] == "interaction" and (
            not (partners or classes) or any(not mentions(text, target) for target in [*partners, *classes])
        ):
            continue
        if any(not mentions(text, skin) for skin in fact.get("skinTypes", [])):
            continue
        if any(not any(mentions(text, term) for term in _CONCERNS.get(concern, (concern,)))
               for concern in fact.get("concerns", [])):
            continue
        out = dict(fact)
        out.update(sources=sources, claimVerification={"policy": CLAIM_POLICY, "ingredientName": ingredient_name})
        # Source text is the claim. A model-authored title/action cannot expand it.
        out["title"] = f"{ingredient_name}: {fact['kind'].replace('-', ' ')}"[:100]
        action = str(fact.get("action") or "")
        out["action"] = action if action and mentions(text, action) else ""
        out["severity"] = "moderate" if re.search(r"\bsevere\b", text, re.I) else "low"
        accepted.append(out)
    return accepted
