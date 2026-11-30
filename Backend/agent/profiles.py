"""Ingredient profiles: what an ingredient is, and whether sources say it affects pores, breakouts or dryness.

A profile is made by a small web agent (see `lane: profile` in `PROMPTS.md`) that searches trusted
sites for ONE ingredient. Code then opens every page and keeps a claim only when its quote is
really on the page. A profile holds:

- the standard name and other names a page lists
- which catalog name it matches, when a page shows they are the same ingredient
- a one-sentence description
- notes such as "may clog pores", "may cause breakouts" or "may be drying", each with its source

Profiles are saved in the library (Firestore `ingredientKnowledge`, key `profile-...`) and
reused for 365 days (AESTHELITY_PROFILE_MAX_AGE_DAYS), so an ingredient is researched once and
every later person gets it free. A profile is researched again only when it is older than that
or when the profile lane in PROMPTS.md changes its version line, so do not edit that line casually.
Research is limited per request (AESTHELITY_PROFILE_MAX_PER_REQUEST, default 4); the rest fill
in on later requests, or ahead of time with `seed_profiles.py`.

Profiles never change a finding, a color or completeness. They are general information.

AESTHELITY_WEB_PROFILES=0 turns web profiles off.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from datetime import datetime, timedelta, timezone
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Callable
from urllib.parse import urlparse

from Backend.agent import playbook
from Backend.agent.research import _int_env, _now, empty_profile
from Backend.ingredient_catalog import name_key

CONCERN_LABELS = {
    "pore-clogging": "May clog pores",
    "breakouts": "May cause breakouts for some people",
    "dryness": "May be drying",
}
ASSESSMENT_DISCLAIMER = ("This is what the source says about the ingredient in general. It is not about your skin, "
                         "allergies or routine, so use your own judgment.")
NONE_FOUND = "No pore-clogging, breakout or dryness concerns were found in the sources we checked."


def profiles_enabled() -> bool:
    from Backend.agent.ai_normalization import load_backend_env

    load_backend_env()
    return os.environ.get("AESTHELITY_WEB_PROFILES", "1").strip().lower() not in {"0", "false", "off", "no"}


def profile_limit() -> int:
    return _int_env("AESTHELITY_PROFILE_MAX_PER_REQUEST", 4, 0, 30)


def profile_max_age() -> timedelta:
    return timedelta(days=_int_env("AESTHELITY_PROFILE_MAX_AGE_DAYS", 365, 1, 3650))


# Profiles written by these older playbook versions are still used, so improving the prompt never
# triggers surprise web searches. `seed_profiles.py --upgrade` researches them again on purpose.
COMPATIBLE_VERSIONS = {"profile-v1"}


def _fresh_profile(doc: Mapping[str, Any] | None, version: str, now: datetime, *, strict: bool = False) -> bool:
    if not doc or not isinstance(doc.get("profile"), dict):
        return False
    if doc.get("version") != version and (strict or doc.get("version") not in COMPATIBLE_VERSIONS):
        return False
    try:
        stamp = datetime.fromisoformat(str(doc.get("researchedAt")))
    except ValueError:
        return False
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=timezone.utc)
    return now - stamp < profile_max_age()


def profile_key(ingredient_id: str | None, text: str) -> str:
    return f"profile-ref-{ingredient_id}" if ingredient_id else "profile-txt-" + name_key(text)[:100]


def _domain(url: str) -> str:
    return (urlparse(url).netloc or "source").removeprefix("www.")


def concern_view(profile: Mapping[str, Any] | None) -> dict[str, Any]:
    """What the app shows under the description.

    status "found": at least one sourced note. "none-found": we looked and no page said so.
    "not-checked": no profile yet (or the web lookup found nothing about the ingredient).
    """
    if not profile or not profile.get("identity"):
        return {"status": "not-checked", "items": [], "message": "", "assessment": None}
    items = []
    for concern in profile.get("concerns", []):
        source = concern.get("source") or {}
        items.append({
            "type": concern["type"],
            "label": CONCERN_LABELS.get(concern["type"], concern["type"]),
            "note": concern["note"],
            "howCommon": concern.get("howCommon", ""),
            "confidence": concern.get("confidence", "low"),
            "source": {"title": source.get("title") or _domain(source.get("url", "")), "url": source.get("url", ""),
                       "publisher": _domain(source.get("url", "")), "checked": bool(source.get("checked"))},
        })
    assessment = None
    if isinstance(profile.get("assessment"), dict) and profile["assessment"].get("quote"):
        found = profile["assessment"]
        assessment = {
            "publisher": _domain(found.get("url", "")), "quote": found["quote"],
            "source": {"title": found.get("title") or _domain(found.get("url", "")), "url": found.get("url", ""),
                       "publisher": _domain(found.get("url", "")), "checked": True},
            "disclaimer": ASSESSMENT_DISCLAIMER,
        }
    if items:
        return {"status": "found", "items": items, "message": "", "assessment": assessment}
    return {"status": "none-found", "items": [], "message": NONE_FOUND, "assessment": assessment}


class Profiles:
    """Library lookups plus web research for what is missing or old."""

    def __init__(self, store: Any, researcher: Any, *, now: Callable[[], Any] = _now):
        self.store, self.researcher, self.now = store, researcher, now
        self.failures: list[tuple[str, str]] = []  # (ingredient, short reason) from the latest ensure()

    def load(self, keys: list[str], *, strict: bool = False) -> dict[str, dict[str, Any]]:
        """Fresh stored profiles only, by key. `strict` accepts only the current playbook version."""
        if self.store is None or not keys:
            return {}
        version = playbook.load("profile").version
        now = self.now()
        try:
            docs = self.store.get_many(list(dict.fromkeys(keys)))
        except Exception:
            return {}
        return {key: doc["profile"] for key, doc in docs.items() if _fresh_profile(doc, version, now, strict=strict)}

    def remember(self, key: str, name: str, profile: Mapping[str, Any]) -> bool:
        """Also save a profile under another key (for example the catalog id it turned out to be),
        unless that key already has a fresh one. Costs nothing: no web search."""
        if self.store is None or not profile.get("identity") or key in self.load([key]):
            return False
        try:
            self.store.put(key, {
                "key": key, "name": name, "version": playbook.load("profile").version,
                "researchedAt": self.now().isoformat(timespec="seconds"), "profile": dict(profile),
            })
        except Exception:
            return False
        return True

    def ensure(
        self, items: list[Mapping[str, Any]], *, limit: int | None = None, strict: bool = False, force: bool = False
    ) -> tuple[dict[str, dict[str, Any]], dict[str, int]]:
        """(profiles by key, stats). Each item: key, name, aliases, catalogNames.

        At most `limit` ingredients are researched in this call. Failures are not stored, so a
        later request tries again.
        """
        stats = {"reused": 0, "researched": 0, "failed": 0, "skipped": 0}
        found = {} if force else self.load([item["key"] for item in items], strict=strict)
        stats["reused"] = len(found)
        todo = [item for item in items if item["key"] not in found]
        limit = profile_limit() if limit is None else limit
        stats["skipped"] = max(0, len(todo) - limit)
        todo = todo[:limit]
        if not todo or self.researcher is None:
            stats["skipped"] += len(todo) if self.researcher is None else 0
            return found, stats
        version = playbook.load("profile").version

        self.failures = []

        def work(item: Mapping[str, Any]) -> tuple[Mapping[str, Any], dict[str, Any] | None]:
            try:
                return item, self.researcher.profile_ingredient(
                    item["name"], list(item.get("aliases", [])), list(item.get("catalogNames", [])))
            except Exception as error:
                code = str(getattr(error, "code", "") or type(error).__name__)
                detail = str(getattr(error, "detail", "") or "")
                self.failures.append((str(item["name"]), f"{code}: {detail}" if detail else code))
                return item, None

        with ThreadPoolExecutor(max_workers=min(4, len(todo))) as pool:
            outcomes = list(pool.map(work, todo))
        for item, profile in outcomes:
            if profile is None:
                stats["failed"] += 1
                continue
            stats["researched"] += 1
            found[item["key"]] = profile
            if self.store is not None:
                try:
                    self.store.put(item["key"], {
                        "key": item["key"], "name": item["name"], "version": version,
                        "researchedAt": self.now().isoformat(timespec="seconds"), "profile": profile,
                    })
                except Exception:
                    pass
        return found, stats


def attach_concerns(
    body: dict[str, Any], reference: Any, profiles: "Profiles | None", *, limit: int | None = None
) -> dict[str, int]:
    """Add `concerns` to every ingredient card in an explain_ingredients() body, in place."""
    cards = [item for group in body.get("groups", []) for item in group.get("ingredients", [])]
    if not cards:
        return {"unresolved": 0}
    keys = {item["id"]: profile_key(item["id"], "") for item in cards}
    found: dict[str, dict[str, Any]] = {}
    stats: dict[str, int] = {}
    if profiles is not None:
        found = profiles.load(list(keys.values()))
        missing = []
        for item in cards:
            if keys[item["id"]] in found:
                continue
            record = (reference.records.get(item["id"]) if reference is not None else None) or {}
            aliases = [str(a) for a in [*record.get("inciNames", []), *record.get("aliases", [])] if a][:6]
            missing.append({"key": keys[item["id"]], "name": item["name"], "aliases": aliases, "catalogNames": []})
        if missing:
            fresh, stats = profiles.ensure(missing, limit=limit)
            found.update(fresh)
    for item in cards:
        item["concerns"] = concern_view(found.get(keys[item["id"]]))
    # How many cards still have no saved profile (0 when web profiles are off, since nothing more will come).
    stats["unresolved"] = 0 if profiles is None else sum(1 for item in cards if keys[item["id"]] not in found)
    return stats


__all__ = ["Profiles", "attach_concerns", "concern_view", "profile_key", "profile_limit", "profiles_enabled",
           "empty_profile"]
