"""Ingredient matching lane: read what a label ingredient is, using the official list.

Two steps. Both only ever remove an ingredient's own "unverified" gap; neither creates a
finding or calls anything safe.

1. Recognized tier (on by default, AESTHELITY_RECOGNIZED_MODE=0 turns it off). An ingredient that the full
   CosIng list recognizes exactly, and that is not skin-active, cannot trigger an approved
   rule, so it no longer keeps the result gray by itself.
2. Best guess (on by default, AESTHELITY_BEST_GUESS=0 turns it off). Label text that was
   smudged or misspelled is read as the most likely CosIng name. Every guess is labeled
   with its confidence (low ones are shown as uncertain) and is never a verified match.

Active-looking or approved-tier ingredients are never resolved here, because a wrong match
there could hide a real rule. Also here: the always-on "no applicable rule" result and the
plain-language reasons a result is gray (for the server log).
"""

from __future__ import annotations

import copy
import difflib
import json
import os
import re
from collections.abc import Mapping
from typing import Any

from Backend.agent import playbook
from Backend.agent.ai_normalization import load_backend_env
from Backend.ingredient_catalog import _PARENTHETICAL, _PARENTHETICAL_INNER, name_key

# CosIng functions that suggest a skin-active ingredient a rule might care about.
RISKY_FUNCTIONS = {
    "EXFOLIATING", "KERATOLYTIC", "BLEACHING", "OXIDISING", "ABRASIVE",
    "DEPILATORY", "EPILATING", "TANNING", "HAIR WAVING OR STRAIGHTENING",
}
# Names that look like actives even when CosIng lists a mild function.
RISKY_NAME = re.compile(
    r"RETIN|TRETINOIN|ADAPALENE|TAZAROTENE|PEROXIDE|GLYCOLIC|LACTIC ACID|MANDELIC|"
    r"SALICYL|BENZOYL|AZELA|KOJIC|HYDROQUINONE|ASCORBIC|HYDROXY ACID|AMMONIUM LACTATE",
    re.IGNORECASE,
)
SUMMARY_NOTE = " {n} ingredient{s} recognized by the full ingredient catalog but not covered by any approved rule."


def recognized_mode_enabled() -> bool:
    load_backend_env()
    return os.environ.get("AESTHELITY_RECOGNIZED_MODE", "1").strip().lower() not in {"0", "false", "off", "no"}


def _is_risky(record: Mapping[str, Any], text: str) -> bool:
    functions = {str(value).upper() for value in record.get("functions", [])}
    if functions & RISKY_FUNCTIONS:
        return True
    names = [text, record.get("name", ""), *record.get("inciNames", [])]
    return any(RISKY_NAME.search(str(name)) for name in names)


def _lookup(reference: Any, text: str) -> tuple[str, list[str], str | None]:
    """Reference lookup that also tries the label without a "(common name)" part,
    the same way the main resolver does ("CI 19140 (Yellow 5)", "Water (Aqua)")."""
    kind, ids, matched = reference.lookup(text)
    if kind == "unknown" and "(" in text:
        outer = _PARENTHETICAL.sub(" ", text)
        if outer.strip():
            kind, ids, matched = reference.lookup(outer)
    return kind, ids, matched


def apply_recognized_tier(
    result: Mapping[str, Any], reference: Any, *, allergy_status: str | None
) -> dict[str, Any]:
    """Return a copy of an engine result with safely recognized rows removed from coverage."""
    out = copy.deepcopy(dict(result))
    if reference is None or out.get("canonicalDataVersion") is None:
        return out
    kept: list[dict[str, Any]] = []
    recognized: list[dict[str, Any]] = []
    for finding in out.get("findings", []):
        text = finding.get("originalText")
        if (
            finding.get("ruleID") == "coverage.unresolved-input"
            and finding.get("reason") == "normalization-unknown"
            and isinstance(text, str)
        ):
            kind, ids, _ = _lookup(reference, text)
            record = reference.records.get(ids[0]) if kind == "resolved" and len(ids) == 1 else None
            if record is not None and record.get("tier") != "approved" and not _is_risky(record, text):
                recognized.append({
                    "productIDs": list(finding.get("productIDs", [])),
                    "originalText": text,
                    "referenceID": record["id"],
                    "name": record.get("name"),
                })
                continue
        kept.append(finding)
    if not recognized:
        return out
    out["findings"] = kept
    coverage = out.setdefault("coverage", {})
    coverage["recognizedWithoutRuleCount"] = len(recognized)
    coverage["recognizedIngredients"] = recognized
    coverage["unknownIngredientCount"] = max(0, int(coverage.get("unknownIngredientCount", 0)) - len(recognized))
    coverage.setdefault("limitations", []).append(
        "Some ingredients are recognized but are not covered by any approved rule."
    )
    return _finalize(out, kept, coverage, allergy_status)


def _finalize(
    out: dict[str, Any], kept: list[dict[str, Any]], coverage: dict[str, Any], allergy_status: str | None
) -> dict[str, Any]:
    """Make the result complete when removing gap rows left nothing else unresolved."""
    still_gray = (
        any(item.get("ruleStatus") == "system-coverage" for item in kept)
        or out.get("analysisProviderStatus") != "ok"
        or allergy_status != "known"
        or coverage.get("missingReferenceCount", 0) != 0
        or (out.get("normalization") or {}).get("providerStatus") != "ok"
    )
    if still_gray:
        return out
    out["completeness"] = "complete"
    coverage["status"] = "complete"
    if kept:
        out["outcome"] = "findings"
    else:
        out["outcome"] = "noFindings"
        out["displayLabel"] = "No recorded conflicts"
        out["summary"] = (
            "No evidence-backed findings were returned from the approved references. "
            "This is not a safety guarantee."
        )
    return out


NO_RULE_TEXT = (
    "None of our saved interaction rules apply to this routine's ingredients, so no interactions were checked."
)


def apply_no_rule_tier(result: Mapping[str, Any], *, allergy_status: str | None) -> dict[str, Any]:
    """Always on. No applicable rule is a complete result, but never the green "No recorded conflicts".

    When every ingredient is accounted for but no approved rule applies to the routine, the
    engine reports "no_relevant_references". Nothing was checked, so the result must not look
    like a clean bill. It stays complete (nothing is missing or broken), has no green label, and
    says plainly that none of our saved interaction rules apply. The app shows a neutral
    "No saved rules apply" card for it. Green stays reserved for routines where approved rules
    ran and found nothing. Review feedback on PR #129 asked for this change.
    """
    out = copy.deepcopy(dict(result))
    if (
        out.get("analysisProviderStatus") != "no_relevant_references"
        or out.get("canonicalDataVersion") is None
        or allergy_status != "known"
        or (out.get("normalization") or {}).get("providerStatus") != "ok"
    ):
        return out
    kept = [
        item for item in out.get("findings", [])
        if not (item.get("ruleID") == "coverage.ai-analysis-unavailable"
                and item.get("reason") == "no_relevant_references")
    ]
    if any(item.get("ruleStatus") == "system-coverage" for item in kept):
        return out
    out["findings"] = kept
    out["completeness"] = "complete"
    out["outcome"] = "noFindings" if not kept else "findings"
    coverage = out.setdefault("coverage", {})
    coverage["status"] = "complete"
    coverage["noApplicableRules"] = True
    coverage.setdefault("limitations", []).append(NO_RULE_TEXT)
    out.pop("displayLabel", None)
    if not kept:
        out["summary"] = NO_RULE_TEXT + " This is not a safety guarantee."
    return out


def summary_note(coverage: Mapping[str, Any]) -> str:
    note = ""
    if coverage.get("noApplicableRules"):
        note += " " + NO_RULE_TEXT
    count = int(coverage.get("recognizedWithoutRuleCount", 0) or 0)
    if count:
        note += SUMMARY_NOTE.format(n=count, s="" if count == 1 else "s")
    return note


def explain_gray(result: Mapping[str, Any], *, allergy_status: str | None) -> list[str]:
    """Plain-language reasons a result is not complete. For the server log; no user data beyond ingredient names."""
    reasons: list[str] = []
    if allergy_status != "known":
        reasons.append("allergies not recorded (profile says Not recorded)")
    status = result.get("analysisProviderStatus")
    if status == "no_relevant_references":
        reasons.append("no approved rule applies to this routine's ingredients (no_relevant_references)")
    elif status not in {None, "ok"}:
        reasons.append(f"AI analysis did not complete ({status})")
    if (result.get("normalization") or {}).get("providerStatus") not in {None, "ok"}:
        reasons.append("ingredient matching unavailable")
    for finding in result.get("findings", []):
        rule = finding.get("ruleID", "")
        if rule == "coverage.unresolved-input":
            text = finding.get("originalText")
            reasons.append(f"unverified ingredient {text!r} ({finding.get('reason')})" if text
                           else f"list problem ({finding.get('reason')})")
        elif rule == "coverage.reference-evidence-insufficient":
            reasons.append("AI answered insufficient_evidence")
        elif rule == "coverage.reference-context-incomplete":
            reasons.append("a rule matched but formulation/coapplication details are missing")
    return reasons


# ----------------------------------------------------------------------------
# Best guess
# ----------------------------------------------------------------------------

MAX_GUESSES = 12
MAX_CANDIDATES = 6
CUTOFF = 0.6
ACCEPTED_CONFIDENCE = {"high", "medium", "low"}
RETRIABLE_REASONS = {"normalization-unknown", "normalization-uncertain"}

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
        from Backend.agent.anthropic_provider import (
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
            system=playbook.load("identify").system,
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
