"""Explainer lane: plain-language ingredient explanations, grouped by purpose.

Each ingredient gets two short sentences: what it is for (`summary`) and how that relates to
this person's skin type (`detail`). Their skin type is the only personal fact sent.

Design (all enforced here, not by the prompt):

* Grounded: every explanation is written from the ingredient's own CosIng record
  (name, functions, description). The caller sends IDs only; names and facts come from
  the server's reference index, and IDs it does not know are reported, never guessed.
* Grouping is deterministic (from CosIng functions and the approved classes), so the model
  only writes text and cannot move an ingredient between groups.
* The model output is validated: exact ID set, length limits, and no claims about safety,
  treatment, cure or diagnosis. Anything invalid becomes the fallback line.
* Fallback needs no AI: "Listed as: humectant, solvent." The section never goes blank.
* The purpose sentence is general and the skin sentence depends only on the skin type. One
  entry per ingredient holds the purpose and at most 5 skin sentences (normal, dry, oily,
  combination, or no skin type), shared by everyone. No concerns or identity are stored. A
  cached entry is reused only for the same playbook version.
* Separate from the safety analysis. It never changes a finding, a color, or completeness.
"""

from __future__ import annotations

import json
import re
from concurrent.futures import ThreadPoolExecutor
from collections.abc import Mapping
from datetime import datetime, timezone
from typing import Any

from Backend.agent import playbook
from Backend.agent.ai_normalization import ProviderError
from Backend.agent.matching import RISKY_FUNCTIONS, RISKY_NAME
from Backend.agent.research import batch_get

PROMPT_VERSION = playbook.load("explain").version


def focus_mode_enabled() -> bool:
    """Cost-saving mode: only flagged and active ingredients get a written description.
    Off by default, so every ingredient in a product gets its one-sentence description.
    AESTHELITY_EXPLAIN_FOCUS=1 turns it on."""
    import os

    return os.environ.get("AESTHELITY_EXPLAIN_FOCUS", "0").strip().lower() in {"1", "true", "on", "yes"}
COLLECTION = "ingredientExplanations"
MAX_INGREDIENTS = 300
CHUNK_SIZE = 30
MAX_PARALLEL_CALLS = 4
MAX_SUMMARY_CHARS = 140
MAX_DETAIL_CHARS = 320
DISCLAIMER = "General information about what ingredients do. It is not medical advice or a safety check."

GROUPS = [
    ("active", "Active ingredients"),
    ("soothing", "Soothing"),
    ("moisturizing", "Hydrating and moisturizing"),
    ("conditioning", "Skin conditioning"),
    ("protective", "Protective and antioxidant"),
    ("cleansing", "Cleansing"),
    ("preservative", "Preservatives (keep the product fresh)"),
    ("texture", "Base and texture"),
    ("fragrance", "Fragrance"),
    ("other", "Other ingredients"),
]
GROUP_TITLES = dict(GROUPS)
ACTIVE_CLASSES = {"retinoid", "aha", "bha", "exfoliant", "acne-treatment", "vitamin-c", "vitamin-b3", "peroxide"}

_FUNCTION_GROUPS: list[tuple[str, tuple[str, ...]]] = [
    ("soothing", ("SOOTHING",)),
    ("moisturizing", ("HUMECTANT", "EMOLLIENT", "OCCLUSIVE", "MOISTURISING", "SKIN CONDITIONING - ", "REFATTING")),
    ("protective", ("UV FILTER", "UV ABSORBER", "SKIN PROTECTING", "ANTIOXIDANT", "LIGHT STABILIZER")),
    ("texture", ("VISCOSITY", "GEL FORMING", "BINDING", "EMULSION STABILISING")),
    ("cleansing", ("CLEANSING", "SURFACTANT - CLEANSING", "FOAM BOOSTING")),
    ("preservative", ("PRESERVATIVE", "ANTIMICROBIAL")),
    ("texture", ("VISCOSITY", "EMULSI", "FILM FORMING", "BINDING", "SOLVENT", "BUFFERING", "OPACIFYING",
                 "BULKING", "CHELATING", "SURFACTANT", "GEL FORMING", "SLIP MODIFIER", "PH ADJUSTERS")),
    ("conditioning", ("SKIN CONDITIONING",)),
    ("fragrance", ("PERFUMING", "FRAGRANCE")),
]

# Wording the explanations must never use (same spirit as the analysis validator).
_BANNED = re.compile(
    r"\b(safe|safer|safely|safety|dangerous|toxic|harmful|diagnos\w*|prescrib\w*|cure\w*|heal\w*|"
    r"treat\w*|guarantee\w*|clinically proven|detox\w*|anti-?aging|reverse\w*|miracle)\b",
    re.IGNORECASE,
)

_SCHEMA = {
    "type": "object",
    "properties": {
        "ingredients": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                    "purpose": {"type": "string"},
                    "skinNote": {"type": "string"},
                },
                "required": ["id", "purpose", "skinNote"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["ingredients"],
    "additionalProperties": False,
}


def display_name(record: Mapping[str, Any]) -> str:
    name = str(record.get("canonicalName") or record.get("name") or record.get("id") or "")
    return name.title() if name.isupper() else name


def group_for(record: Mapping[str, Any]) -> str:
    functions = [str(value).upper() for value in record.get("functions", [])]
    names = [str(record.get("name", "")), *[str(v) for v in record.get("inciNames", [])]]
    classes = {str(value) for value in record.get("classes", [])}
    if (
        set(functions) & RISKY_FUNCTIONS
        or classes & ACTIVE_CLASSES
        or any(RISKY_NAME.search(name) for name in names)
    ):
        return "active"
    if classes & {"fragrance", "fragrance-allergen"}:
        return "fragrance"
    if "antioxidant" in classes:
        return "protective"
    for group, needles in _FUNCTION_GROUPS:
        if any(needle in function for function in functions for needle in needles):
            return group
    return "other"


def _fallback(record: Mapping[str, Any]) -> dict[str, str]:
    functions = [value.lower() for value in record.get("functions", []) if value and value != "NOT REPORTED"]
    if functions:
        text = "Listed in the ingredient database as: " + ", ".join(functions[:4]) + "."
    else:
        text = "Listed in the ingredient database. No plain-language description is available yet."
    return {"summary": text, "detail": ""}


def _facts(record: Mapping[str, Any]) -> dict[str, Any]:
    return {
        "id": record["id"],
        "name": display_name(record),
        "functions": [value.lower() for value in record.get("functions", [])][:6],
        "description": str(record.get("description") or "")[:300],
    }


def validate_model_output(raw: Any, wanted: list[str]) -> dict[str, dict[str, str]]:
    """Keep only well-formed, wording-safe entries for requested IDs. Others fall back."""
    good: dict[str, dict[str, str]] = {}
    rows = raw.get("ingredients") if isinstance(raw, Mapping) else None
    if not isinstance(rows, list):
        return good
    allowed = set(wanted)
    for row in rows:
        if not isinstance(row, Mapping) or set(row) != {"id", "purpose", "skinNote"}:
            continue
        ingredient_id, summary, detail = row["id"], row["purpose"], row["skinNote"]
        if ingredient_id not in allowed or ingredient_id in good:
            continue
        if not all(isinstance(value, str) and value.strip() for value in (summary, detail)):
            continue
        summary, detail = summary.strip(), detail.strip()
        if len(summary) > MAX_SUMMARY_CHARS or len(detail) > MAX_DETAIL_CHARS:
            continue
        if _BANNED.search(summary) or _BANNED.search(detail):
            continue
        good[ingredient_id] = {"summary": summary, "detail": detail}
    return good


def merge_entry(existing: Mapping[str, Any] | None, new: Mapping[str, Any]) -> dict[str, Any]:
    """Add new skin sentences to an entry of the same version. An older version is replaced."""
    merged = dict(new)
    if existing and existing.get("promptVersion") == new.get("promptVersion"):
        merged["summary"] = existing.get("summary") or new.get("summary")
        merged["skinNotes"] = {**(existing.get("skinNotes") or {}), **(new.get("skinNotes") or {})}
    return merged


class InMemoryExplanationCache:
    def __init__(self) -> None:
        self.items: dict[str, dict[str, Any]] = {}

    def get_many(self, ids: list[str]) -> dict[str, dict[str, Any]]:
        return {i: self.items[i] for i in ids if i in self.items}

    def put_many(self, entries: Mapping[str, Mapping[str, Any]]) -> None:
        for key, value in entries.items():
            self.items[key] = merge_entry(self.items.get(key), value)


class FirestoreExplanationCache:
    """Shared cache. Any read/write failure is a cache miss, never an error for the user."""

    def __init__(self, db: Any):
        self.db = db

    def get_many(self, ids: list[str]) -> dict[str, dict[str, Any]]:
        return batch_get(self.db, COLLECTION, ids)

    def put_many(self, entries: Mapping[str, Mapping[str, Any]]) -> None:
        for ingredient_id, value in entries.items():
            try:
                document = self.db.collection(COLLECTION).document(ingredient_id)
                snapshot = document.get()
                existing = (snapshot.to_dict() or {}) if snapshot.exists else None
                document.set(merge_entry(existing, value))
            except Exception:
                continue


class AnthropicExplanationProvider:
    """One Haiku call for all ingredients that are not cached yet."""

    def __init__(self, client: Any):
        self.client = client

    @classmethod
    def from_environment(cls) -> "AnthropicExplanationProvider | None":
        from Backend.agent.anthropic_provider import (
            DEFAULT_NORMALIZATION_MODEL, AnthropicClient, ai_provider_name,
        )
        import os

        if ai_provider_name() != "anthropic":
            return None
        return cls(AnthropicClient(
            api_key=os.environ.get("ANTHROPIC_API_KEY", ""),
            model=os.environ.get("ANTHROPIC_EXPLANATION_MODEL") or DEFAULT_NORMALIZATION_MODEL,
            max_tokens=4096,
        ))

    def explain(self, facts: list[dict[str, Any]], skin: Mapping[str, Any] | None = None) -> Any:
        return self.client.call_tool(
            system=playbook.load("explain").system,
            user_text=json.dumps({"skin": dict(skin or {}), "ingredients": facts}, ensure_ascii=False),
            schema=_SCHEMA,
            tool_name="ingredient_explanations",
        )


SKIN_TYPES = ("normal", "dry", "oily", "combination")


def skin_key(skin: Any) -> str:
    """The one skin fact that matters here: normal, dry, oily, combination, or none."""
    value = skin.get("skinType") if isinstance(skin, Mapping) else None
    value = value.strip().lower() if isinstance(value, str) else ""
    return value if value in SKIN_TYPES else "none"


def clean_skin(skin: Any) -> dict[str, Any]:
    """Skin type only. Concerns and anything else are dropped before they reach the model or the cache."""
    key = skin_key(skin)
    return {"skinType": None if key == "none" else key}


def _generate_chunk(provider: Any, chunk: list[Mapping[str, Any]], skin: Mapping[str, Any]) -> dict[str, dict[str, str]]:
    """One model call. A failed call gives {} here; explain_ingredients sees the gap and reports it."""
    try:
        ids = [record["id"] for record in chunk]
        return validate_model_output(provider.explain([_facts(record) for record in chunk], skin), ids)
    except Exception as error:  # includes ProviderError: nothing the model does may break the answer
        print(f"Ingredient explanation call failed: {type(error).__name__}")
        return {}


def _generate(provider: Any, records: list[Mapping[str, Any]], skin: Mapping[str, Any]) -> dict[str, dict[str, str]]:
    """Ask the model in small parallel batches so long routines stay inside the app's timeout."""
    chunks = [records[i:i + CHUNK_SIZE] for i in range(0, len(records), CHUNK_SIZE)]
    if len(chunks) == 1:
        return _generate_chunk(provider, chunks[0], skin)
    merged: dict[str, dict[str, str]] = {}
    with ThreadPoolExecutor(max_workers=min(MAX_PARALLEL_CALLS, len(chunks))) as pool:
        for part in pool.map(lambda chunk: _generate_chunk(provider, chunk, skin), chunks):
            merged.update(part)
    return merged


def provider_status(source: Mapping[str, str], wanted: list[str]) -> str:
    """"ok" when every ingredient that should have a written explanation has one.

    "partial" when some fell back to the plain database line, "unavailable" when all did.
    Anything other than "ok" must never be saved as the finished answer.
    """
    if not wanted:
        return "ok"
    missed = [i for i in wanted if source.get(i) == "fallback"]
    if not missed:
        return "ok"
    return "unavailable" if len(missed) == len(wanted) else "partial"


def explain_ingredients(
    ingredient_ids: list[str], reference: Any, *, provider: Any, cache: Any, skin: Mapping[str, Any] | None = None,
    flagged: list[str] | None = None,
) -> dict[str, Any]:
    """Return grouped explanations for the given reference-catalog ingredient IDs.

    `flagged` switches on focus mode, which keeps the cost down. Only flagged ingredients and
    active ingredients are written by the model. Flagged ones get both sentences. Active ones
    that nothing flagged get the purpose only, so the list never raises a worry the analysis
    does not. Everything else shows the free database wording. `flagged=None` explains all.
    """
    ordered: list[str] = []
    for value in ingredient_ids:
        if isinstance(value, str) and value and value not in ordered:
            ordered.append(value)
    records = {i: reference.records[i] for i in ordered if i in reference.records} if reference else {}
    unknown = [i for i in ordered if i not in records]
    known = [i for i in ordered if i in records]

    skin = clean_skin(skin)
    key = skin_key(skin)
    cached = cache.get_many(known) if cache is not None else {}
    purposes: dict[str, str] = {}
    skin_notes: dict[str, str] = {}
    for ingredient_id, entry in cached.items():
        if entry.get("promptVersion") != PROMPT_VERSION or not isinstance(entry.get("summary"), str):
            continue
        note = (entry.get("skinNotes") or {}).get(key)
        if isinstance(note, str):
            purposes[ingredient_id], skin_notes[ingredient_id] = entry["summary"], note
    texts: dict[str, dict[str, str]] = {
        i: {"summary": purposes[i], "detail": skin_notes[i]} for i in purposes
    }
    source: dict[str, str] = {i: "cache" for i in texts}

    focus_mode = flagged is not None
    flagged_ids = {i for i in (flagged or []) if i in records}
    explain_ids = set(known) if not focus_mode else {
        i for i in known if i in flagged_ids or group_for(records[i]) == "active"
    }
    missing = [i for i in known if i not in texts and i in explain_ids]
    if missing and provider is not None:
        generated = _generate(provider, [records[i] for i in missing], skin)
        stamp = datetime.now(timezone.utc).isoformat()
        entries: dict[str, dict[str, Any]] = {}
        for ingredient_id, text in generated.items():
            old = cached.get(ingredient_id)
            keep = old["summary"] if old and old.get("promptVersion") == PROMPT_VERSION and isinstance(old.get("summary"), str) else None
            text = {"summary": keep or text["summary"], "detail": text["detail"]}  # the purpose stays the same for everyone
            texts[ingredient_id] = text
            source[ingredient_id] = "ai"
            entries[ingredient_id] = {"promptVersion": PROMPT_VERSION, "createdAt": stamp,
                                      "summary": text["summary"], "skinNotes": {key: text["detail"]}}
        if entries and cache is not None:
            cache.put_many(entries)
    for ingredient_id in known:
        if ingredient_id not in texts:
            texts[ingredient_id] = _fallback(records[ingredient_id])
            source[ingredient_id] = "fallback" if ingredient_id in explain_ids else "database"
        elif focus_mode and ingredient_id not in flagged_ids:
            texts[ingredient_id] = {"summary": texts[ingredient_id]["summary"], "detail": ""}

    buckets: dict[str, list[dict[str, Any]]] = {key: [] for key, _ in GROUPS}
    for ingredient_id in known:
        record = records[ingredient_id]
        buckets[group_for(record)].append({
            "id": ingredient_id,
            "name": display_name(record),
            "summary": texts[ingredient_id]["summary"],
            "detail": texts[ingredient_id]["detail"],
            "source": source[ingredient_id],
            "focus": (not focus_mode) or ingredient_id in explain_ids,
            "flagged": ingredient_id in flagged_ids,
        })
    groups = [
        {"groupID": key, "title": title, "ingredients": buckets[key]}
        for key, title in GROUPS if buckets[key]
    ]
    actives = len(buckets["active"])
    overview = f"{len(known)} ingredient{'' if len(known) == 1 else 's'}"
    if actives:
        overview += f", including {actives} active ingredient{'' if actives == 1 else 's'}"
    return {
        "contractVersion": 1,
        "promptVersion": PROMPT_VERSION,
        "overview": overview + ".",
        "groups": groups,
        "unknownIDs": unknown,
        "providerStatus": provider_status(source, [i for i in known if i in explain_ids]),
        "disclaimer": DISCLAIMER,
    }


def subset_for_product(body: Mapping[str, Any], ingredient_ids: list[str], unmatched: list[str]) -> dict[str, Any]:
    """Re-group an explain_ingredients() result for one product's ingredients (label order)."""
    entries: dict[str, tuple[str, dict[str, Any]]] = {
        item["id"]: (group["groupID"], item) for group in body["groups"] for item in group["ingredients"]
    }
    seen: list[str] = []
    for ingredient_id in ingredient_ids:
        if ingredient_id in entries and ingredient_id not in seen:
            seen.append(ingredient_id)
    groups = []
    for key, title in GROUPS:
        items = [entries[i][1] for i in seen if entries[i][0] == key]
        if items:
            groups.append({"groupID": key, "title": title, "ingredients": items})
    actives = sum(1 for i in seen if entries[i][0] == "active")
    overview = f"{len(seen)} ingredient{'' if len(seen) == 1 else 's'} recognized"
    if actives:
        overview += f", including {actives} active ingredient{'' if actives == 1 else 's'}"
    return {"overview": overview + ".", "groups": groups, "unmatchedTexts": unmatched}
