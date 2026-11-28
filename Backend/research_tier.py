"""Fold source-backed AI research into the analysis itself.

The approved rules still run first and still produce their own findings. This step then
adds what the research agent found, in the same findings list and the same cards:

* each verified note becomes a finding marked "ai-assisted", with the source links as its
  evidence, tailored to the skin profile the agent was given;
* each source-backed identification of an unmatched label removes that row's "unverified
  ingredient" gap;
* if research ran, two gaps that research can honestly answer are no longer shown as gaps:
  "the approved references were not sufficient" and "the ingredient list may be incomplete"
  (the second stays in the summary as a limitation; a product with no ingredients at all
  still stays a gap);
* anything research cannot answer stays a gap: unknown allergy status, ingredients nobody
  could identify, an identification that looks like an active or lands on an approved-rule
  ingredient, a failed rules check, or research that was unavailable.

Nothing here claims safety. "No recorded conflicts" keeps its "not a safety guarantee" note.
"""

from __future__ import annotations

import copy
import hashlib
from collections.abc import Mapping
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urlparse
from uuid import uuid4

from Backend.recognized_ingredients import RISKY_NAME, _finalize, _lookup

CATEGORY = {
    "interaction": "Products together",
    "skin-fit": "Your skin profile",
    "ingredient-note": "Ingredient",
}
RESOLVABLE_GAPS = {"coverage.reference-evidence-insufficient"}
LIST_GAP_REASONS = {"partial-list"}
LIMITATION_FINDING = "AI-researched from the linked sources. It is general information and is not checked by Aesthelity's approved rules."


def build_research_request(
    result: Mapping[str, Any], products: list[Mapping[str, Any]], context: Mapping[str, Any]
) -> dict[str, Any]:
    """Payload for ai_notes.clean_request from the analysis input plus the app's research context."""
    names = context.get("productNames") if isinstance(context.get("productNames"), dict) else {}
    skin = context.get("skin") if isinstance(context.get("skin"), dict) else {}
    unidentified = [
        f["originalText"] for f in result.get("findings", [])
        if f.get("ruleID") == "coverage.unresolved-input"
        and f.get("reason") in {"normalization-unknown", "normalization-uncertain"}
        and isinstance(f.get("originalText"), str)
    ]
    return {
        "period": result.get("period"),
        "products": [
            {
                "productID": product["productID"],
                "name": str(names.get(product["productID"], "Product"))[:120],
                "ingredientTexts": [row["originalText"] for row in product.get("ingredients", [])
                                    if isinstance(row.get("originalText"), str)],
            }
            for product in products
        ],
        "skin": {"skinType": skin.get("skinType"), "concerns": skin.get("concerns") or []},
        "allergens": context.get("allergenNames") or [],
        "unidentified": unidentified[:20],
    }


def _domain(url: str) -> str:
    return (urlparse(url).netloc or "source").removeprefix("www.")


def _finding_from_note(note: Mapping[str, Any], today: str) -> dict[str, Any]:
    evidence = [
        {
            "referenceID": "ai-research-" + hashlib.sha256(source["url"].encode()).hexdigest()[:10],
            "referenceVersion": 1,
            "source": {"title": source.get("title") or _domain(source["url"]), "publisher": _domain(source["url"]),
                       "url": source["url"], "accessedOn": today},
            "claim": source["quote"],
        }
        for source in note.get("sources", [])
    ]
    limitations = [LIMITATION_FINDING, f"{note.get('confidence', 'low').capitalize()} confidence."]
    if any(not s.get("checked") for s in note.get("sources", [])):
        limitations.append("We couldn't open every linked page to confirm the quote.")
    finding: dict[str, Any] = {
        "findingID": str(uuid4()),
        "ruleID": f"research.{note['kind']}",
        "ruleStatus": "ai-assisted",
        "outcome": "caution",
        "categoryID": "ai-research",
        "severity": note.get("severity", "low"),
        "productIDs": list(note.get("productIDs", [])),
        "ingredientIDs": [],
        "explanation": f"{note['title']}. {note['text']}",
        "reason": note["title"],
        "limitations": limitations,
        "evidence": evidence,
    }
    if note.get("ingredients"):
        finding["originalText"] = ", ".join(note["ingredients"])
    return finding


def apply_research_tier(
    result: Mapping[str, Any],
    research: Mapping[str, Any] | None,
    reference: Any,
    *,
    allergy_status: str | None,
    research_failed: bool = False,
) -> dict[str, Any]:
    out = copy.deepcopy(dict(result))
    coverage = out.setdefault("coverage", {})
    if research is None:
        if research_failed:
            coverage.setdefault("limitations", []).append(
                "AI research was unavailable, so details we couldn't match were not looked up."
            )
        return out

    today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    identified = {row["labelText"]: row for row in research.get("identified", [])}
    kept: list[dict[str, Any]] = []
    resolved_rows: list[dict[str, Any]] = []
    for finding in out.get("findings", []):
        text = finding.get("originalText")
        if finding.get("ruleID") == "coverage.unresolved-input" and isinstance(text, str) and text in identified:
            row = identified[text]
            name = row["identifiedAs"]
            kind, ids, _ = _lookup(reference, name) if reference is not None else ("unknown", [], None)
            record = reference.records.get(ids[0]) if reference is not None and kind == "resolved" and len(ids) == 1 else None
            if not RISKY_NAME.search(name) and not (record and record.get("tier") == "approved"):
                resolved_rows.append({
                    "productIDs": list(finding.get("productIDs", [])), "originalText": text,
                    "identifiedAs": name, "confidence": row["confidence"], "source": row["source"],
                })
                continue
        if finding.get("ruleID") in RESOLVABLE_GAPS or (
            finding.get("ruleID") == "coverage.unresolved-input" and finding.get("reason") in LIST_GAP_REASONS
        ):
            if finding.get("reason") in LIST_GAP_REASONS:
                coverage["listMayBeIncomplete"] = True
            continue
        kept.append(finding)

    new_findings = [_finding_from_note(note, today) for note in research.get("notes", [])]
    coverage["researchRan"] = True
    coverage["researchedFindingCount"] = len(new_findings)
    if resolved_rows:
        coverage["researchIdentified"] = resolved_rows
        coverage["unknownIngredientCount"] = max(0, int(coverage.get("unknownIngredientCount", 0)) - len(resolved_rows))
        coverage.setdefault("limitations", []).append(
            "Some ingredient names were identified from linked sources and not from our verified records."
        )
    out["findings"] = kept + new_findings
    return _finalize(out, out["findings"], coverage, allergy_status)


def research_note(coverage: Mapping[str, Any]) -> str:
    note = ""
    rows = coverage.get("researchIdentified") or []
    if rows:
        parts = [f"“{r['originalText']}” as {r['identifiedAs']}" for r in rows[:4]]
        more = len(rows) - len(parts)
        note += (" Identified from linked sources: " + "; ".join(parts)
                 + (f", and {more} more" if more > 0 else "") + ". These are not verified records.")
    if coverage.get("listMayBeIncomplete"):
        note += " A product's ingredient list may be incomplete, so this covers the ingredients listed."
    if coverage.get("researchedFindingCount"):
        note += " Some findings come from AI research of the linked sources, tailored to your skin profile."
    return note
