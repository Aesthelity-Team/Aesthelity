"""Best-guess reading of ingredient text that could not be matched exactly.

Real labels get scanned smudged, torn or misspelled ("jasmimum officinale"). Instead of
leaving those as gaps, the model may propose the most likely ingredient, but only by
choosing from candidates that this module found in the CosIng reference list. It cannot
invent an ingredient.

A guess is always labeled as a guess, with its confidence, and:

* it is never treated as a verified match;
* it never creates or changes a finding;
* a guess that lands on a reviewed (approved-tier) ingredient or an active-looking one
  stays a gap, because a wrong guess there could hide a real rule;
* low-confidence guesses stay gaps.

Enabled by default. Turn off with AESTHELITY_BEST_GUESS=0. Needs the Anthropic provider.
"""

from __future__ import annotations

import copy
import difflib
import json
import os
from collections.abc import Mapping
from typing import Any

from Backend.ingredient_catalog import _PARENTHETICAL, _PARENTHETICAL_INNER, name_key
from Backend.recognized_ingredients import _finalize, _is_risky, _lookup

MAX_GUESSES = 12
MAX_CANDIDATES = 6
CUTOFF = 0.6
ACCEPTED_CONFIDENCE = {"high", "medium", "low"}
RETRIABLE_REASONS = {"normalization-unknown", "normalization-uncertain"}

PROMPT = (
    "You help read skincare ingredient labels that were scanned or typed imperfectly "
    "(smudged, torn, misspelled, or written with a common or color name such as "
    "\"Blue 1\", \"Yellow 5\" or \"Vitamin E\"). For each label text you get a possibly "
    "empty list of candidate ingredient names from an official reference list. Make your "
    "best guess at what the text means. If a candidate fits, return its id. If none fits "
    "but you know the standard INCI name or color index (CI) name, return that in "
    "suggestedName and leave candidateID null. Return nothing only when you truly cannot "
    "tell. Always be honest about confidence: high only for a clear misspelling or an exact "
    "known synonym, medium for a probable reading, low for a plausible but uncertain "
    "reading. A low-confidence guess is fine; it will be shown to the person as uncertain. "
    "Answer only through the tool."
)

SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "properties": {
        "guesses": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "properties": {
                    "index": {"type": "integer"},
                    "candidateID": {"type": ["string", "null"]},
                    "suggestedName": {"type": ["string", "null"]},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                },
                "required": ["index", "candidateID", "suggestedName", "confidence"],
            },
        }
    },
    "required": ["guesses"],
}


def best_guess_enabled() -> bool:
    return os.environ.get("AESTHELITY_BEST_GUESS", "1").strip().lower() not in {"0", "false", "off"}


class AnthropicBestGuessProvider:
    def __init__(self, client: Any):
        self.client = client

    @classmethod
    def from_environment(cls) -> "AnthropicBestGuessProvider | None":
        from Backend.anthropic_provider import (
            DEFAULT_NORMALIZATION_MODEL, AnthropicClient, ai_provider_name,
        )

        if ai_provider_name() != "anthropic":
            return None
        return cls(AnthropicClient(
            api_key=os.environ.get("ANTHROPIC_API_KEY", ""),
            model=os.environ.get("ANTHROPIC_BEST_GUESS_MODEL") or DEFAULT_NORMALIZATION_MODEL,
            max_tokens=1024,
        ))

    def guess(self, items: list[dict[str, Any]]) -> Any:
        return self.client.call_tool(
            system=PROMPT,
            user_text=json.dumps(items, ensure_ascii=False),
            schema=SCHEMA,
            tool_name="ingredient_best_guess",
        )


def candidates_for(reference: Any, text: str) -> list[dict[str, str]]:
    """Closest reference names for a label text, using the whole text and its parts."""
    keys = getattr(reference, "_guess_keys", None)
    if keys is None:
        keys = list(reference.owner.keys())
        try:
            reference._guess_keys = keys
        except AttributeError:
            pass
    queries = {name_key(text)}
    outer = _PARENTHETICAL.sub(" ", text)
    inner = " ".join(_PARENTHETICAL_INNER.findall(text))
    for part in (outer, inner):
        if name_key(part):
            queries.add(name_key(part))
    found: dict[str, str] = {}
    for query in queries:
        if not query:
            continue
        for key in difflib.get_close_matches(query, keys, n=MAX_CANDIDATES, cutoff=CUTOFF):
            ingredient_id = reference.owner[key]
            found.setdefault(ingredient_id, key)
    out = []
    for ingredient_id in found:
        record = reference.records.get(ingredient_id)
        if record:
            out.append({"id": ingredient_id, "name": str(record.get("name", ""))})
    return out[:MAX_CANDIDATES]


def apply_best_guess_tier(
    result: Mapping[str, Any], reference: Any, provider: Any, *, allergy_status: str | None
) -> dict[str, Any]:
    """Return a copy of the result with confidently guessed gap rows labeled as guesses."""
    out = copy.deepcopy(dict(result))
    if reference is None or provider is None or out.get("canonicalDataVersion") is None:
        return out
    pending: list[tuple[dict[str, Any], list[dict[str, str]]]] = []
    for finding in out.get("findings", []):
        text = finding.get("originalText")
        if (
            finding.get("ruleID") == "coverage.unresolved-input"
            and finding.get("reason") in RETRIABLE_REASONS
            and isinstance(text, str)
            and len(pending) < MAX_GUESSES
        ):
            pending.append((finding, candidates_for(reference, text)))
    if not pending:
        return out
    request = [
        {"index": i, "labelText": f["originalText"], "candidates": options}
        for i, (f, options) in enumerate(pending)
    ]
    try:
        raw = provider.guess(request)
        rows = raw.get("guesses") if isinstance(raw, dict) else None
    except Exception:
        return out
    if not isinstance(rows, list):
        return out
    accepted: dict[int, dict[str, Any]] = {}
    for row in rows:
        if not isinstance(row, dict):
            continue
        index, candidate, confidence = row.get("index"), row.get("candidateID"), row.get("confidence")
        if not isinstance(index, int) or isinstance(index, bool) or not 0 <= index < len(pending):
            continue
        finding, options = pending[index]
        if confidence not in ACCEPTED_CONFIDENCE:
            continue
        basis = "reference-candidate"
        if candidate is None or candidate not in {o["id"] for o in options}:
            candidate = None
            suggested = row.get("suggestedName")
            if isinstance(suggested, str) and suggested.strip():
                kind, ids, _ = _lookup(reference, suggested.strip())
                if kind == "resolved" and len(ids) == 1:
                    candidate, basis = ids[0], "model-suggested-name"
        if candidate is None:
            continue
        record = reference.records.get(candidate)
        if record is None or record.get("tier") == "approved" or _is_risky(record, finding["originalText"]):
            continue
        accepted[index] = {
            "productIDs": list(finding.get("productIDs", [])),
            "originalText": finding["originalText"],
            "guessedName": record.get("name"),
            "referenceID": candidate,
            "confidence": confidence,
            "basis": basis,
        }
    if not accepted:
        return out
    guessed_findings = {id(pending[i][0]) for i in accepted}
    kept = [f for f in out["findings"] if id(f) not in guessed_findings]
    out["findings"] = kept
    coverage = out.setdefault("coverage", {})
    coverage["bestGuessIngredients"] = [accepted[i] for i in sorted(accepted)]
    coverage["bestGuessCount"] = len(accepted)
    coverage["bestGuessLowConfidenceCount"] = sum(1 for g in accepted.values() if g["confidence"] == "low")
    coverage["unknownIngredientCount"] = max(0, int(coverage.get("unknownIngredientCount", 0)) - len(accepted))
    coverage.setdefault("limitations", []).append(
        "Some ingredient names were unclear and were read as a best guess. They are not verified matches."
    )
    return _finalize(out, kept, coverage, allergy_status)


def guess_note(coverage: Mapping[str, Any]) -> str:
    guesses = coverage.get("bestGuessIngredients") or []
    if not guesses:
        return ""
    wording = {"high": "high confidence", "medium": "medium confidence", "low": "low confidence, please double-check"}
    ordered = sorted(guesses, key=lambda g: g["confidence"] != "low")
    parts = [
        f"\u201c{g['originalText']}\u201d as {g['guessedName']} ({wording.get(g['confidence'], g['confidence'])})"
        for g in ordered[:4]
    ]
    more = len(guesses) - len(parts)
    tail = f", and {more} more" if more > 0 else ""
    return (
        " Best guess: some label text was unclear, so we read " + "; ".join(parts) + tail
        + ". These are guesses, not verified matches. Check the product label."
    )
