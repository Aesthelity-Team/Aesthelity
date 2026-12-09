"""AI identity step: work out what a label text is when our catalog cannot match it.

Our catalog cannot hold every ingredient that exists, and labels use trade names, common
names, typos, and sometimes several ingredients run together in one entry. This step reads
each unmatched label text, asks the AI when needed, and checks every answer against our own
lists before using it. It runs before the rules engine, so an answer that lands on an
ingredient our approved rules cover is judged by those rules.

What happens to a text:
1. An entry with several ingredients ("A. B", "A and B", or run together) is split into one
   row per ingredient, so each one is identified on its own.
2. A name the official ingredient list knows exactly is identified without the AI. Skin
   actives that the recognized tier refuses are handled here, and said so in the note.
3. Anything else is sent to the AI, which only identifies. Red, orange and green still come
   only from the approved rules.
   - On an approved ingredient (medium or high confidence): the rules apply to it. Low
     confidence is shown and stays a gap.
   - Any other identification is shown with its confidence, and "not in our catalog" where
     that applies. A skin active our rules do not cover says its interactions were not checked.
   - Text that is not an ingredient at all (random letters) stays a gap.

AESTHELITY_AI_RESOLVE=0 turns this step off.
"""

from __future__ import annotations

import copy
import json
import os
import re
from collections.abc import Mapping
from typing import Any

from Backend.agent import playbook
from Backend.agent.ai_normalization import load_backend_env
from Backend.agent.matching import (
    RETRIABLE_REASONS, RISKY_NAME, AnthropicBestGuessProvider, _finalize, _is_risky, _lookup, candidates_for,
)
from Backend.agent.profiles import concern_view, profile_key, profile_limit
from Backend.agent.research import _fresh, _now
from Backend.ingredient_catalog import name_key

MAX_RESOLVE = 12
MAX_PARTS = 12
MAX_TEXT = 120
ACCEPTED = {"high", "medium", "low"}
RULE_CONFIDENCE = {"high", "medium"}
_LETTERS = re.compile(r"[A-Za-zÀ-ɏ]")
_SPLIT = re.compile(r"\.\s+|;\s*|\s+&\s+|\s+and\s+|\s+\(and\)\s+", re.IGNORECASE)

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
                    "alsoContains": {"type": "array", "items": {"type": "string"}},
                },
                "required": ["index", "candidateID", "suggestedName", "confidence", "alsoContains"],
            },
        }
    },
    "required": ["guesses"],
}


def ai_resolve_enabled() -> bool:
    load_backend_env()
    return os.environ.get("AESTHELITY_AI_RESOLVE", "1").strip().lower() not in {"0", "false", "off", "no"}


class AnthropicResolveProvider(AnthropicBestGuessProvider):
    """Same small, fast model as the best-guess step, with the identity playbook."""

    def guess(self, items: Any) -> Any:
        return self.client.call_tool(
            system=playbook.load("resolve").system,
            user_text=json.dumps(items, ensure_ascii=False),
            schema=SCHEMA,
            tool_name="ingredient_resolve",
        )


def _worth_asking(text: Any) -> bool:
    return isinstance(text, str) and 2 < len(text.strip()) <= MAX_TEXT and len(_LETTERS.findall(text)) >= 3


def split_parts(text: str) -> list[str]:
    """Several ingredients in one entry ("A. B", "A and B", "A & B"), or [] when it is one."""
    parts = [piece.strip(" ,.;") for piece in _SPLIT.split(text)]
    parts = [piece for piece in parts if piece]
    if len(parts) < 2 or len(parts) > MAX_PARTS or not all(_worth_asking(piece) for piece in parts):
        return []
    return parts


def _active_looking(reference: Any, ingredient_id: str | None, name: str, text: str) -> bool:
    record = reference.records.get(ingredient_id) if reference is not None and ingredient_id else None
    if record is not None:
        return _is_risky(record, text)
    return bool(RISKY_NAME.search(name) or RISKY_NAME.search(text))


class _Lists:
    """Our approved ingredients and the full reference list, as one place to look names up."""

    def __init__(self, catalog: Mapping[str, Any], reference: Any):
        self.reference = reference
        self.approved = {item["id"]: item for item in catalog.get("ingredients", [])}
        self.owner: dict[str, str] = {}
        for item in self.approved.values():
            for name in [item["name"], *item.get("aliases", [])]:
                self.owner[name_key(name)] = item["id"]

    def exact(self, text: str) -> tuple[str, str | None]:
        """("resolved", id) when the official lists know this exact name, else ("unknown"|"ambiguous", None)."""
        key = name_key(text)
        if key in self.owner:
            return "resolved", self.owner[key]
        if self.reference is not None:
            kind, ids, _ = _lookup(self.reference, text)
            if kind == "resolved" and len(ids) == 1:
                return "resolved", ids[0]
            if kind == "ambiguous":
                return "ambiguous", None
        return "unknown", None

    def name_of(self, ingredient_id: str, fallback: str | None = None) -> str:
        record = self.reference.records.get(ingredient_id) if self.reference is not None else None
        return (self.approved.get(ingredient_id) or {}).get("name") or (record or {}).get("name") or fallback or ingredient_id


def _note(lists: _Lists, text: str, ingredient_id: str | None, name: str | None, confidence: str,
          kind_hint: str | None = None, quiet: bool = False) -> dict[str, Any]:
    note: dict[str, Any] = {
        "originalText": text, "confidence": confidence, "referenceID": ingredient_id, "resolvedName": name,
        "kind": None, "usedForRules": False, "activeLooking": False, "quiet": quiet,
        "webChecked": False, "description": "", "concerns": {"status": "not-checked", "items": [], "message": ""},
        "sources": [],
    }
    if ingredient_id is not None:
        note["resolvedName"] = lists.name_of(ingredient_id, name)
        if ingredient_id in lists.approved:
            note["kind"] = "rules" if confidence in RULE_CONFIDENCE or confidence == "exact" else "unsure-rules"
            note["usedForRules"] = note["kind"] == "rules"
        else:
            note["kind"] = "catalog"
            note["activeLooking"] = _active_looking(lists.reference, ingredient_id, note["resolvedName"], text)
    else:
        note["kind"] = "outside"
        note["activeLooking"] = _active_looking(lists.reference, None, name or "", text)
    return note


def _from_answer(
    lists: _Lists, text: str, answer: Mapping[str, Any] | None, options: list[dict[str, str]]
) -> list[dict[str, Any]]:
    """Check one AI answer against our lists. The first note is the text itself, the rest are
    other ingredients the AI says were run together in it. An empty list means no usable answer."""
    if not isinstance(answer, Mapping) or answer.get("confidence") not in ACCEPTED:
        return []
    confidence = answer["confidence"]
    candidate, suggested = answer.get("candidateID"), answer.get("suggestedName")
    suggested = suggested.strip() if isinstance(suggested, str) and suggested.strip() else None
    if suggested is not None and (len(suggested) > MAX_TEXT or not _LETTERS.search(suggested)):
        suggested = None
    offered = {o["id"] for o in options} | set(lists.approved)
    ingredient_id: str | None = None
    if isinstance(candidate, str) and candidate in offered:
        ingredient_id = candidate
    elif suggested is not None:
        kind, found = lists.exact(suggested)
        if kind == "resolved":
            ingredient_id = found
    if ingredient_id is None and suggested is None:
        return []
    notes = [_note(lists, text, ingredient_id, suggested, confidence)]
    extras = answer.get("alsoContains")
    for extra in (extras if isinstance(extras, list) else [])[:MAX_PARTS]:
        if not isinstance(extra, str) or not _worth_asking(extra):
            continue
        kind, found = lists.exact(extra)
        notes.append(_note(lists, extra.strip(), found if kind == "resolved" else None, extra.strip(), confidence))
    return notes


def _blank(row: Mapping[str, Any], text: str) -> dict[str, Any]:
    out = {k: v for k, v in row.items() if k != "_parts"}
    out.update(
        originalText=text, mapping="unmatched", status="unknown", ingredientID=None, suggestedID=None,
        candidateIDs=[], canonicalName=None, analysisEligible=False, tier=None, reason="unverified-ingredient",
    )
    out.pop("matchedOn", None)
    out.pop("source", None)
    return out


def _apply_to_row(row: dict[str, Any], note: Mapping[str, Any], lists: _Lists) -> None:
    kind, confidence, ingredient_id = note["kind"], note["confidence"], note["referenceID"]
    how = "exact name match" if confidence == "exact" else f"{confidence} confidence"
    if kind == "rules":
        row.update(
            mapping="confirmed", status="resolved", ingredientID=ingredient_id, suggestedID=None, candidateIDs=[],
            canonicalName=lists.approved[ingredient_id]["name"], tier="approved", analysisEligible=True,
            matchedOn="ai-resolved", source="ai-resolved",
            reason=f"ai-resolved ({how}) as {lists.approved[ingredient_id]['name']}",
        )
    elif kind == "catalog":
        record = lists.reference.records.get(ingredient_id) if lists.reference is not None else None
        row.update(
            mapping="uncertain", status="uncertain", ingredientID=None, suggestedID=ingredient_id, candidateIDs=[],
            canonicalName=(record or {}).get("canonicalName") or note["resolvedName"], tier="reference",
            analysisEligible=False, matchedOn="ai-resolved", source="ai-resolved",
            reason=f"ai-resolved ({how}); reference catalog only, not approved for analysis",
        )


_VOWEL = re.compile(r"[aeiouyAEIOUY\u00C0-\u00FF]")


def _web_worthy(text: str) -> bool:
    return 4 < len(text.strip()) <= 60 and bool(_VOWEL.search(text))


def _weak(notes: list[dict[str, Any]] | str | None) -> bool:
    """Nothing placed on the catalog yet: no answer, a name outside it, or low confidence on an approved one."""
    if isinstance(notes, str):
        return False
    return not notes or notes[0]["kind"] in {"outside", "unsure-rules"}


def _with_profile(lists: _Lists, part: str, profile: Mapping[str, Any], previous: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Fold a web profile into the notes for one part. The web result replaces a weak AI answer."""
    identity = profile.get("identity") or []
    if not identity:
        return previous
    confidence = "high" if any(s.get("checked") for s in identity) else "low"
    match = profile.get("catalogMatch") or ""
    found = None
    if match:
        kind, found_id = lists.exact(match)
        found = found_id if kind == "resolved" else None
    name = profile.get("canonicalName") or (previous[0]["resolvedName"] if previous else None) or part
    note = _note(lists, part, found, name, confidence)
    note.update(webChecked=True, description=profile.get("description", ""), concerns=concern_view(profile),
                sources=identity[:1])
    return [note, *previous[1:]]


def expand_split_rows(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Replace an entry that held several ingredients with one row per ingredient."""
    out: list[dict[str, Any]] = []
    for row in rows:
        parts = row.pop("_parts", None)
        out.extend(parts if parts else [row])
    return out


def resolve_unmatched_rows(
    rows: list[tuple[str, dict[str, Any]]],
    *,
    catalog: Mapping[str, Any],
    reference: Any,
    provider: Any,
    store: Any = None,
    profiles: Any = None,
) -> list[dict[str, Any]]:
    """Resolve unmatched label rows in place and return one note per ingredient that got an answer.

    ``rows`` is a list of (productID, row). An entry that held several ingredients gets
    ``row["_parts"]``; ``expand_split_rows`` turns that into separate rows. Never raises: when
    the AI cannot be reached the rows stay as they were.
    """
    wanted: dict[str, list[tuple[str, dict[str, Any]]]] = {}
    for product_id, row in rows:
        text = row.get("originalText")
        # "uncertain" and "ambiguous" rows (an earlier step suggested something but nothing was confirmed) are asked
        # about too: a misspelling such as LINANOOL arrives as uncertain, not unmatched.
        if not row.get("excluded") and row.get("mapping") in {"unmatched", "uncertain", "ambiguous"} and _worth_asking(text):
            wanted.setdefault(text, []).append((product_id, row))
    if not wanted:
        print("AI resolve: no unmatched names to resolve")
        return []
    lists = _Lists(catalog, reference)

    # What each entry is made of, and which parts our own lists already know exactly.
    plan: dict[str, list[str]] = {}
    decided: dict[tuple[str, bool], list[dict[str, Any]] | str] = {}
    to_ask: list[str] = []
    for text in wanted:
        parts = split_parts(text)
        plan[text] = parts or [text]
        whole = not parts
        for part in plan[text]:
            if (part, whole) in decided:
                continue
            kind, found = lists.exact(part)
            if kind == "resolved":
                active = found not in lists.approved and _active_looking(
                    reference, found, lists.name_of(found), part)
                if whole and (found in lists.approved or not active):
                    decided[(part, whole)] = "skip"  # approved names keep their stored mapping; plain names use the recognized tier
                else:
                    decided[(part, whole)] = [_note(lists, part, found, None, "exact", quiet=not active)]
            elif kind == "ambiguous" and whole:
                decided[(part, whole)] = "skip"
            else:
                decided[(part, whole)] = []
                if part not in to_ask:
                    to_ask.append(part)

    answers: dict[str, Any] = {}
    asked = reused = 0
    skipped: list[str] = []
    if to_ask and provider is None:
        print("AI resolve skipped: no AI provider is set up (AESTHELITY_AI_PROVIDER, ANTHROPIC_API_KEY)")
        to_ask = []
    options = {part: candidates_for(reference, part) if reference is not None else [] for part in to_ask}
    if to_ask:
        version = playbook.load("resolve").version
        keys = {part: "resolve-" + name_key(part)[:100] for part in to_ask}
        docs: dict[str, Any] = {}
        if store is not None:
            try:
                docs = store.get_many(list(keys.values()))
            except Exception:
                docs = {}
        now = _now()
        todo: list[str] = []
        for part in to_ask:
            doc = docs.get(keys[part])
            if _fresh(doc, version, now):
                answers[part] = doc.get("answer")
                reused += 1
            else:
                todo.append(part)
        skipped, todo = todo[MAX_RESOLVE:], todo[:MAX_RESOLVE]
        asked = len(todo)
        if todo:
            request = {
                "approvedIngredients": [{"id": i, "name": item["name"]} for i, item in lists.approved.items()],
                "items": [{"index": n, "labelText": part, "candidates": options[part]} for n, part in enumerate(todo)],
            }
            failed = False
            try:
                raw = provider.guess(request)
                returned = raw.get("guesses") if isinstance(raw, dict) else None
            except Exception as error:
                print(f"AI resolve did not complete: {type(error).__name__}: {error}")
                returned, failed = None, True
            if not isinstance(returned, list):
                if not failed:
                    print("AI resolve did not complete: the answer could not be read")
            else:
                by_index = {r["index"]: r for r in returned if isinstance(r, dict)
                            and isinstance(r.get("index"), int) and not isinstance(r.get("index"), bool)}
                for n, part in enumerate(todo):
                    row = by_index.get(n)
                    answer = None if row is None else {
                        "candidateID": row.get("candidateID"), "suggestedName": row.get("suggestedName"),
                        "confidence": row.get("confidence"),
                        "alsoContains": row.get("alsoContains") if isinstance(row.get("alsoContains"), list) else [],
                    }
                    answers[part] = answer
                    if store is not None:
                        try:
                            store.put(keys[part], {
                                "key": keys[part], "version": version, "labelText": part,
                                "researchedAt": now.isoformat(timespec="seconds"), "answer": answer,
                            })
                        except Exception:
                            pass
    for part in to_ask:
        if part in answers:
            for flag in (True, False):
                if decided.get((part, flag)) == []:
                    decided[(part, flag)] = _from_answer(lists, part, answers[part], options[part])

    # Second look, on the web: names the quick step could not place on our catalog. The agent
    # searches trusted sites for other names and the standard name, then tries our catalog again.
    web = {"asked": 0, "reused": 0}
    if profiles is not None:
        weak = []
        for text in wanted:
            for part in plan[text]:
                result = decided.get((part, len(plan[text]) == 1))
                if _weak(result) and _web_worthy(part) and part not in [w["text"] for w in weak]:
                    options.setdefault(part, candidates_for(reference, part) if reference is not None else [])
                    names = [o.get("name") or lists.name_of(o["id"]) for o in options[part]]
                    weak.append({
                        "text": part, "key": profile_key(None, part), "name": part, "aliases": [],
                        "catalogNames": list(dict.fromkeys(
                            [lists.name_of(o["id"]) for o in options[part]] + names
                            + [item["name"] for item in lists.approved.values()])),
                    })
        if weak:
            found_profiles, stats = profiles.ensure(weak, limit=profile_limit())
            web = {"asked": stats["researched"] + stats["failed"], "reused": stats["reused"]}
            for item in weak:
                profile = found_profiles.get(item["key"])
                if not profile:
                    continue
                for flag in (True, False):
                    previous = decided.get((item["text"], flag))
                    if previous is not None and _weak(previous):
                        decided[(item["text"], flag)] = _with_profile(lists, item["text"], profile, previous or [])
                        placed = decided[(item["text"], flag)][0] if decided[(item["text"], flag)] else None
                        if placed and placed["referenceID"]:
                            # the next lookup of this ingredient, by any spelling, finds it without a search
                            profiles.remember(profile_key(placed["referenceID"], ""), placed["resolvedName"], profile)

    # Put the answers on the rows, and collect one note per ingredient.
    notes_by_name: dict[str, dict[str, Any]] = {}
    for text, owners in wanted.items():
        whole = len(plan[text]) == 1
        pieces: list[tuple[str, dict[str, Any] | None]] = []
        for part in plan[text]:
            result = decided.get((part, whole))
            if result == "skip":
                pieces.append((part, None))
                continue
            result = result or []
            first = result[0] if result else None
            pieces.append((part, first))
            for extra in result[1:]:
                pieces.append((extra["originalText"], extra))
        for note in (n for _, n in pieces if n is not None):
            known = notes_by_name.get(note["originalText"])
            if known is None:
                notes_by_name[note["originalText"]] = known = {**note, "productIDs": []}
            known["productIDs"] = sorted({*known["productIDs"], *(pid for pid, _ in owners)})
            known["quiet"] = known["quiet"] and note["quiet"]
        expanded = len(pieces) > 1
        for _, row in owners:
            if not expanded:
                note = pieces[0][1]
                if note is not None:
                    _apply_to_row(row, note, lists)
                continue
            built = []
            for piece_text, note in pieces:
                piece = _blank(row, piece_text)
                if note is not None:
                    _apply_to_row(piece, note, lists)
                built.append(piece)
            row["_parts"] = built
    notes = list(notes_by_name.values())
    counts = {kind: sum(1 for n in notes if n["kind"] == kind) for kind in ("rules", "unsure-rules", "catalog", "outside")}
    print(
        f"AI resolve: names={len(wanted)}, asked the AI about {asked}, reused {reused}, "
        f"identified {len(notes)} (rules={counts['rules']}, unsure={counts['unsure-rules']}, "
        f"catalog={counts['catalog']}, outside={counts['outside']}), over limit={len(skipped)}, "
        f"web lookups: researched {web['asked']}, reused {web['reused']}"
    )
    return notes


def apply_ai_resolved(
    result: Mapping[str, Any], notes: list[dict[str, Any]], *, allergy_status: str | None
) -> dict[str, Any]:
    """Record what the AI identified on the result, and close the gaps it honestly answers."""
    out = copy.deepcopy(dict(result))
    if not notes:
        return out
    by_text = {note["originalText"]: note for note in notes}
    kept: list[dict[str, Any]] = []
    closed = 0
    for finding in out.get("findings", []):
        note = by_text.get(finding.get("originalText")) if isinstance(finding.get("originalText"), str) else None
        if (
            note is not None
            and finding.get("ruleID") == "coverage.unresolved-input"
            and finding.get("reason") in RETRIABLE_REASONS
            and note["kind"] in {"catalog", "outside"}
        ):
            closed += 1
            continue
        kept.append(finding)
    out["findings"] = kept
    coverage = out.setdefault("coverage", {})
    coverage["aiResolvedIngredients"] = [
        {k: note[k] for k in (
            "originalText", "resolvedName", "referenceID", "confidence", "kind", "usedForRules",
            "activeLooking", "quiet", "productIDs", "webChecked", "description", "concerns", "sources",
        )}
        for note in notes
    ]
    coverage["aiResolvedCount"] = len(notes)
    coverage["aiResolvedUsedForRulesCount"] = sum(1 for n in notes if n["usedForRules"])
    coverage["unknownIngredientCount"] = max(0, int(coverage.get("unknownIngredientCount", 0)) - closed)
    if any(not note["quiet"] for note in notes):
        coverage.setdefault("limitations", []).append(
            "Some ingredient names were not directly matched to our catalog and were identified by AI. "
            "They are not verified catalog matches."
        )
    return _finalize(out, kept, coverage, allergy_status)


_WORDING = {
    "exact": "exact name in the official ingredient list",
    "high": "high confidence",
    "medium": "medium confidence",
    "low": "low confidence, please double-check",
}


def ai_resolved_note(coverage: Mapping[str, Any]) -> str:
    rows = [r for r in (coverage.get("aiResolvedIngredients") or []) if not r.get("quiet")]
    if not rows:
        return ""
    order = {"unsure-rules": 0, "outside": 1, "catalog": 2, "rules": 3}
    ordered = sorted(rows, key=lambda r: (not r.get("activeLooking"), order.get(r.get("kind"), 9), r["confidence"] != "low"))
    parts = []
    for row in ordered[:4]:
        detail = _WORDING.get(row["confidence"], row["confidence"])
        if row["kind"] == "rules":
            detail += ", checked against our rules"
        elif row["kind"] == "unsure-rules":
            detail += ", not used in the rules check"
        elif row["kind"] == "outside":
            detail += ", not in our catalog"
        if row.get("webChecked"):
            detail += ", confirmed from a web lookup"
        if row.get("activeLooking"):
            detail += "; this looks like a skin active that our approved rules do not cover, so its interactions were not checked"
        parts.append(f"“{row['originalText']}” as {row['resolvedName']} ({detail})")
    more = len(rows) - len(parts)
    tail = f", and {more} more" if more > 0 else ""
    return (
        " AI-identified: these names were not directly matched to our ingredient catalog, so they were identified by AI: "
        + "; ".join(parts) + tail + ". These are not verified catalog matches."
    )


def describe_unmatched(
    texts: list[str], *, catalog: Mapping[str, Any], reference: Any, profiles: Any = None, store: Any = None,
    research_limit: int | None = None,
) -> dict[str, dict[str, Any]]:
    """What the ingredient list should show for names our catalog could not match.

    Uses answers already remembered by the identity step and the web profile library, and may
    research a few new names (`research_limit`, default the per-request limit; 0 reads saved answers only).
    Never calls the quick AI step.
    """
    worth = [t for t in dict.fromkeys(texts) if _worth_asking(t)]
    if not worth:
        return {}
    lists = _Lists(catalog, reference)
    docs: dict[str, Any] = {}
    if store is not None:
        try:
            docs = store.get_many(["resolve-" + name_key(t)[:100] for t in worth])
        except Exception:
            docs = {}
    notes: dict[str, list[dict[str, Any]]] = {}
    for text in worth:
        doc = docs.get("resolve-" + name_key(text)[:100]) or {}
        options = candidates_for(reference, text) if reference is not None else []
        notes[text] = _from_answer(lists, text, doc.get("answer"), options)
    if profiles is not None:
        weak = [t for t in worth if _weak(notes[t]) and _web_worthy(t)]
        items = []
        for text in weak:
            options = candidates_for(reference, text) if reference is not None else []
            items.append({"text": text, "key": profile_key(None, text), "name": text, "aliases": [],
                          "catalogNames": list(dict.fromkeys(
                              [lists.name_of(o["id"]) for o in options] + [i["name"] for i in lists.approved.values()]))})
        if items:
            found, _ = profiles.ensure(items, limit=profile_limit() if research_limit is None else research_limit)
            for item in items:
                if found.get(item["key"]):
                    notes[item["text"]] = _with_profile(lists, item["text"], found[item["key"]], notes[item["text"]])
                    placed = notes[item["text"]][0] if notes[item["text"]] else None
                    if placed and placed["referenceID"]:
                        profiles.remember(profile_key(placed["referenceID"], ""), placed["resolvedName"], found[item["key"]])
    out: dict[str, dict[str, Any]] = {}
    for text, result in notes.items():
        if not result:
            continue
        note = result[0]
        out[text] = {
            "originalText": text, "name": note["resolvedName"], "id": note["referenceID"],
            "summary": note["description"], "confidence": note["confidence"],
            "source": "web" if note["webChecked"] else "ai", "kind": note["kind"],
            "activeLooking": note["activeLooking"], "concerns": note["concerns"],
            "sources": note["sources"],
        }
    return out
