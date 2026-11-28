"""Optional "recognized, no rule" tier for ingredients outside the approved catalog.

Off by default. Enable with AESTHELITY_RECOGNIZED_MODE=1.

Today every ingredient outside the reviewed alias catalog (PD-03) is "unverified" and
keeps the whole routine gray. In this mode an ingredient that the full CosIng catalog
recognizes exactly, and that has no skin-active function, is counted as *recognized*: it
cannot trigger an approved rule, so it no longer blocks a result on its own.

This only ever removes a row's own "unverified" coverage finding. It never creates a
finding, never calls an ingredient safe, and anything else that makes the result
incomplete keeps it gray:

* an ingredient CosIng does not recognize, or recognizes ambiguously
* a recognized ingredient with an exfoliating / keratolytic / bleaching / oxidising /
  abrasive function, or a name that looks like an active (retinoids, peroxides, common
  acids), because it might belong to a rule that has no approved class yet
* partial or unavailable ingredient lists
* a stale catalog version, unknown allergy status, no relevant references, an AI
  failure, or insufficient evidence
"""

from __future__ import annotations

import copy
import os
import re
from collections.abc import Mapping
from typing import Any

from Backend.ai_normalization import load_backend_env
from Backend.ingredient_catalog import _PARENTHETICAL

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
    return os.environ.get("AESTHELITY_RECOGNIZED_MODE", "").strip().lower() in {"1", "true", "yes", "on"}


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


def apply_no_rule_tier(result: Mapping[str, Any], *, allergy_status: str | None) -> dict[str, Any]:
    """Always on. Team decision: no applicable rule is not the same as an unknown result.

    When every ingredient is accounted for but no approved rule applies to the routine,
    the engine reports "no_relevant_references" and stays gray. Here that case becomes
    "No recorded conflicts" with an explicit note that no approved rule applied, so
    nothing was checked for interactions. It is never a safety statement. Anything else
    that makes the result incomplete keeps it gray.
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
    coverage.setdefault("limitations", []).append(
        "No approved rule applies to this routine's ingredients, so no interactions were checked."
    )
    if not kept:
        out["displayLabel"] = "No recorded conflicts"
        out["summary"] = (
            "No evidence-backed findings were returned from the approved references. "
            "This is not a safety guarantee."
        )
    return out


def summary_note(coverage: Mapping[str, Any]) -> str:
    note = ""
    if coverage.get("noApplicableRules"):
        note += " No approved rule applies to this routine's ingredients, so no interactions were checked."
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
