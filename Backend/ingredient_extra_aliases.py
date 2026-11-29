"""Reviewed extra names for ingredients on the full official list.

`Backend/data/extra_aliases.json` lists everyday names and common misspellings that the official
list does not contain ("Shea Butter", "XANTHAM GUM"). Each row points at an ingredient id that
already exists. Nothing is applied until a person fills in `reviewedBy`, and these names never
touch the approved catalog: an ingredient in the approved catalog gets its aliases through the
approved-catalog review instead, because an alias there can change what the rules see.

A name is skipped, never forced, when it is already used by any ingredient or is a name the team
marked ambiguous (so an extra alias can never steal or settle an existing name).
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from Backend.ingredient_cleanup import name_key

EXTRA_ALIASES_PATH = Path(__file__).resolve().parent / "data" / "extra_aliases.json"


def load_extra_aliases(path: str | Path = EXTRA_ALIASES_PATH) -> dict[str, Any]:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"reviewedBy": "", "aliases": []}
    return data if isinstance(data, dict) else {"reviewedBy": "", "aliases": []}


def apply_extra_aliases(
    catalog: Mapping[str, Any], path: str | Path = EXTRA_ALIASES_PATH, *, ignore_review: bool = False
) -> dict[str, Any]:
    """Add the reviewed names to `catalog["ingredients"]` in place. Returns {applied, skipped}."""
    result: dict[str, Any] = {"applied": 0, "skipped": []}
    data = load_extra_aliases(path)
    if not ignore_review and not str(data.get("reviewedBy") or "").strip():
        return result
    records = {record["id"]: record for record in catalog["ingredients"]}
    taken = {key for record in records.values() for key in record.get("aliasKeys", [])}
    for term in catalog.get("ambiguousTerms", []):
        taken.update(name_key(name) for name in term.get("terms", []))
    for row in data.get("aliases", []):
        record = records.get(row.get("id")) if isinstance(row, Mapping) else None
        if record is None:
            result["skipped"].append((row.get("id") if isinstance(row, Mapping) else row, "unknown ingredient id"))
            continue
        if record.get("tier") == "approved":
            result["skipped"].append((row["id"], "approved ingredient: use the approved-catalog review"))
            continue
        for name in row.get("names", []):
            key = name_key(name) if isinstance(name, str) else ""
            if not key or key in taken:
                result["skipped"].append((name, "name already in use or ambiguous"))
                continue
            taken.add(key)
            record.setdefault("aliases", []).append(name)
            record["aliasKeys"] = sorted({*record.get("aliasKeys", []), key})
            result["applied"] += 1
    return result
