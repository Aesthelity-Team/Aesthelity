"""Plain-language ingredient explanations, grouped by purpose.

Design (all enforced here, not by the prompt):

* Grounded: every explanation is written from the ingredient's own CosIng record
  (name, functions, description). The caller sends IDs only; names and facts come from
  the server's reference index, and IDs it does not know are reported, never guessed.
* Grouping is deterministic (from CosIng functions and the approved classes), so the model
  only writes text and cannot move an ingredient between groups.
* The model output is validated: exact ID set, length limits, and no claims about safety,
  treatment, cure or diagnosis. Anything invalid becomes the fallback line.
* Fallback needs no AI: "Listed as: humectant, solvent." The section never goes blank.
* Explanations are general (not tailored to a person), so they are cached per ingredient
  and shared. A cached entry is reused only for the same prompt version.
* Separate from the safety analysis. It never changes a finding, a color, or completeness.
"""

from __future__ import annotations

import json
import re
from concurrent.futures import ThreadPoolExecutor
from collections.abc import Mapping
from datetime import datetime, timezone
from typing import Any

from Backend.ai_normalization import ProviderError
from Backend.recognized_ingredients import RISKY_FUNCTIONS, RISKY_NAME

PROMPT_VERSION = "ingredient-explanations-v1"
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
                    "summary": {"type": "string"},
                    "detail": {"type": "string"},
                },
                "required": ["id", "summary", "detail"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["ingredients"],
    "additionalProperties": False,
}

PROMPT = """You explain skincare ingredients to a regular person in calm, plain language.
For each ingredient you get facts from an official ingredient database: its name, the functions
it is listed for, and a short description. Use only those facts.

For every ingredient return:
- summary: ONE short sentence (under 20 words) saying what it is or does in a product.
- detail: ONE or TWO sentences with a little more, for someone who taps "see more".

Rules:
- Say what the ingredient is used for ("helps keep water in the skin", "keeps the product fresh").
  Do not promise results and do not describe effects on the person's skin beyond that.
- Never use these words, even negated: safe, safety, dangerous, toxic, harmful, diagnose, prescribe,
  cure, heal, treat, guarantee, detox, anti-aging, reverse, miracle, clinically proven.
- Do not mention percentages, brands, studies or other ingredients.
- No scary language and no medical advice. Short, friendly, everyday words.
- Return one entry for every id given, using exactly that id.
Return your answer only by calling the tool."""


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
    return {"summary": text, "detail": text}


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
        if not isinstance(row, Mapping) or set(row) != {"id", "summary", "detail"}:
            continue
        ingredient_id, summary, detail = row["id"], row["summary"], row["detail"]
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


class InMemoryExplanationCache:
    def __init__(self) -> None:
        self.items: dict[str, dict[str, Any]] = {}

    def get_many(self, ids: list[str]) -> dict[str, dict[str, Any]]:
        return {i: self.items[i] for i in ids if i in self.items}

    def put_many(self, entries: Mapping[str, Mapping[str, Any]]) -> None:
        for key, value in entries.items():
            self.items[key] = dict(value)


class FirestoreExplanationCache:
    """Shared cache. Any read/write failure is a cache miss, never an error for the user."""

    def __init__(self, db: Any):
        self.db = db

    def get_many(self, ids: list[str]) -> dict[str, dict[str, Any]]:
        found: dict[str, dict[str, Any]] = {}
        for ingredient_id in ids:
            try:
                snapshot = self.db.collection(COLLECTION).document(ingredient_id).get()
                if snapshot.exists:
                    found[ingredient_id] = snapshot.to_dict() or {}
            except Exception:
                continue
        return found

    def put_many(self, entries: Mapping[str, Mapping[str, Any]]) -> None:
        for ingredient_id, value in entries.items():
            try:
                self.db.collection(COLLECTION).document(ingredient_id).set(dict(value))
            except Exception:
                continue


class AnthropicExplanationProvider:
    """One Haiku call for all ingredients that are not cached yet."""

    def __init__(self, client: Any):
        self.client = client

    @classmethod
    def from_environment(cls) -> "AnthropicExplanationProvider | None":
        from Backend.anthropic_provider import (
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

    def explain(self, facts: list[dict[str, Any]]) -> Any:
        return self.client.call_tool(
            system=PROMPT,
            user_text=json.dumps(facts, ensure_ascii=False),
            schema=_SCHEMA,
            tool_name="ingredient_explanations",
        )


def _generate_chunk(provider: Any, chunk: list[Mapping[str, Any]]) -> dict[str, dict[str, str]]:
    try:
        ids = [record["id"] for record in chunk]
        return validate_model_output(provider.explain([_facts(record) for record in chunk]), ids)
    except (ProviderError, Exception):
        return {}


def _generate(provider: Any, records: list[Mapping[str, Any]]) -> dict[str, dict[str, str]]:
    """Ask the model in small parallel batches so long routines stay inside the app's timeout."""
    chunks = [records[i:i + CHUNK_SIZE] for i in range(0, len(records), CHUNK_SIZE)]
    if len(chunks) == 1:
        return _generate_chunk(provider, chunks[0])
    merged: dict[str, dict[str, str]] = {}
    with ThreadPoolExecutor(max_workers=min(MAX_PARALLEL_CALLS, len(chunks))) as pool:
        for part in pool.map(lambda chunk: _generate_chunk(provider, chunk), chunks):
            merged.update(part)
    return merged


def explain_ingredients(
    ingredient_ids: list[str], reference: Any, *, provider: Any, cache: Any
) -> dict[str, Any]:
    """Return grouped explanations for the given reference-catalog ingredient IDs."""
    ordered: list[str] = []
    for value in ingredient_ids:
        if isinstance(value, str) and value and value not in ordered:
            ordered.append(value)
    records = {i: reference.records[i] for i in ordered if i in reference.records} if reference else {}
    unknown = [i for i in ordered if i not in records]
    known = [i for i in ordered if i in records]

    cached = cache.get_many(known) if cache is not None else {}
    texts: dict[str, dict[str, str]] = {}
    source: dict[str, str] = {}
    for ingredient_id, entry in cached.items():
        if (
            entry.get("promptVersion") == PROMPT_VERSION
            and isinstance(entry.get("summary"), str)
            and isinstance(entry.get("detail"), str)
        ):
            texts[ingredient_id] = {"summary": entry["summary"], "detail": entry["detail"]}
            source[ingredient_id] = "cache"

    missing = [i for i in known if i not in texts]
    if missing and provider is not None:
        generated = _generate(provider, [records[i] for i in missing])
        stamp = datetime.now(timezone.utc).isoformat()
        for ingredient_id, text in generated.items():
            texts[ingredient_id] = text
            source[ingredient_id] = "ai"
        if generated and cache is not None:
            cache.put_many({
                i: {**text, "promptVersion": PROMPT_VERSION, "createdAt": stamp} for i, text in generated.items()
            })
    for ingredient_id in known:
        if ingredient_id not in texts:
            texts[ingredient_id] = _fallback(records[ingredient_id])
            source[ingredient_id] = "fallback"

    buckets: dict[str, list[dict[str, Any]]] = {key: [] for key, _ in GROUPS}
    for ingredient_id in known:
        record = records[ingredient_id]
        buckets[group_for(record)].append({
            "id": ingredient_id,
            "name": display_name(record),
            "summary": texts[ingredient_id]["summary"],
            "detail": texts[ingredient_id]["detail"],
            "source": source[ingredient_id],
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
