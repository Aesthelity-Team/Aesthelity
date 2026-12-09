"""Research lane: a reusable library of source-backed ingredient notes.

How it works

1. Each ingredient in a routine gets a key from the official ingredient list, so aliases
   share one entry ("Vitamin A", "Retinol" and its INCI name are one key). Text the list
   does not know falls back to its normalized spelling.
2. The library (Firestore collection `ingredientKnowledge`) is checked first. A note that
   is younger than 30 days (AESTHELITY_RESEARCH_MAX_AGE_DAYS) is reused with no web search.
3. Only ingredients with no fresh note get researched, by a small agent that searches
   trusted sites and reports what pages say. One run per ingredient, run in parallel.
   The result replaces the old note, so research stays current.
4. Everything the agent reports is checked by code before it is stored: the source URL must
   be one its search returned, the page is fetched and must contain the quoted text, and
   banned wording is dropped. A page that cannot be fetched keeps the link, marked
   "not independently checked", and the fact is limited to low confidence.
5. At analysis time plain code (no AI) picks the stored facts that apply to this routine
   and this person: an interaction only when both sides are in the routine in different
   products, a skin-fit fact only when it names the person's skin type or a concern.
   Only facts marked "caution" become findings. Everything else stays in the library and
   never changes the result, so a routine with nothing specific to flag is not turned
   yellow just because the internet always has something to say.

The agent cannot decide red or green. Findings from here are capped at caution.
"""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
from collections.abc import Mapping
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from typing import Any, Callable
from urllib.parse import urldefrag, urlparse
from uuid import uuid4

from Backend.agent import playbook
from Backend.agent.matching import RISKY_NAME, _finalize, _is_risky, _lookup
from Backend.agent.timeouts import RESEARCH_CALL_SECONDS
from Backend.agent.verify_product_lists import fetch_page_text, make_post
from Backend.ingredient_catalog import name_key
from Backend.agent.evidence import verified_claims, CLAIM_POLICY

COLLECTION = "ingredientKnowledge"
DEFAULT_MODEL = "claude-haiku-5-5"
WEB_SEARCH_TOOL = "web_search_20250305"
MAX_TURNS = 6
MAX_FACTS = 8
MAX_SOURCES = 3
MAX_ACTION_CHARS = 120
MAX_FINDINGS = 6
MAX_LABELS = 8
DEFAULT_MAX_AGE_DAYS = 30
# Earlier versions did not bind the literal claim to its canonical ingredient.
COMPATIBLE_VERSIONS = set()
DEFAULT_MAX_INGREDIENTS = 6
DEFAULT_SEARCHES = 3
DEFAULT_DOMAINS = (
    "pubmed.ncbi.nlm.nih.gov", "ncbi.nlm.nih.gov", "nih.gov", "aad.org", "dermnetnz.org",
    "cir-safety.org", "ec.europa.eu", "fda.gov", "mayoclinic.org", "clevelandclinic.org",
    "health.harvard.edu", "cosmeticsinfo.org", "incidecoder.com", "ewg.org",
    "paulaschoice.com", "skinsort.com",
)
KINDS = ("interaction", "skin-fit", "ingredient-note")
EMPHASIS = ("info", "caution")
SEVERITY = ("low", "moderate", "high")
CONFIDENCE = ("high", "medium", "low")
SKIN_TYPES = ("normal", "dry", "oily", "combination")
# The exact words the app uses for skin concerns.
CONCERNS = (
    "Acne prone", "Sensitivity & redness", "Barrier repair", "Anti-aging / fine lines",
    "Dryness & hydration", "Hyperpigmentation & dark spots", "Oil control & pores", "Uneven texture",
)
CLASSES = ("retinoid", "aha", "bha", "exfoliant", "acne-treatment", "vitamin-c", "vitamin-b3", "peroxide", "fragrance")
ACTIVE_CLASSES = set(CLASSES) - {"fragrance"}
CATEGORY = {"interaction": "Products together", "skin-fit": "Your skin profile", "ingredient-note": "Ingredient"}
RESOLVABLE_GAPS = {"coverage.reference-evidence-insufficient"}
LIST_GAP_REASONS = {"partial-list"}
LIMITATION_FINDING = (
    "AI-researched from the linked sources. It is general information and is not checked by "
    "Aesthelity's approved rules."
)

_BANNED = re.compile(
    r"\b(safe|safer|safely|safety|dangerous|toxic|harmful|diagnos\w*|prescrib\w*|cure\w*|heal\w*|"
    r"treat\w*|guarantee\w*|clinically proven|detox\w*|anti-?aging|reverse\w*|miracle)\b",
    re.IGNORECASE,
)

_STRINGS = {"type": "array", "items": {"type": "string"}}
_SOURCE_ITEM = {
    "type": "object",
    "additionalProperties": False,
    "properties": {"url": {"type": "string"}, "title": {"type": "string"}, "quote": {"type": "string"}},
    "required": ["url", "title", "quote"],
}
INGREDIENT_TOOL = {
    "name": "report_ingredient",
    "description": "Report the source-backed facts you found for this ingredient.",
    "input_schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "facts": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": False,
                    "properties": {
                        "kind": {"type": "string", "enum": list(KINDS)},
                        "emphasis": {"type": "string", "enum": list(EMPHASIS)},
                        "severity": {"type": "string", "enum": list(SEVERITY)},
                        "title": {"type": "string"},
                        "text": {"type": "string"},
                        "action": {"type": "string"},
                        "withIngredients": _STRINGS,
                        "withClasses": {"type": "array", "items": {"type": "string", "enum": list(CLASSES)}},
                        "skinTypes": {"type": "array", "items": {"type": "string", "enum": list(SKIN_TYPES)}},
                        "concerns": {"type": "array", "items": {"type": "string", "enum": list(CONCERNS)}},
                        "confidence": {"type": "string", "enum": list(CONFIDENCE)},
                        "sources": {"type": "array", "items": _SOURCE_ITEM},
                    },
                    "required": ["kind", "emphasis", "severity", "title", "text", "action", "withIngredients",
                                 "withClasses", "skinTypes", "concerns", "confidence", "sources"],
                },
            }
        },
        "required": ["facts"],
    },
}
LABEL_TOOL = {
    "name": "report_labels",
    "description": "Report which standard ingredient each unclear label text is.",
    "input_schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "identified": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": False,
                    "properties": {
                        "labelText": {"type": "string"},
                        "identifiedAs": {"type": "string"},
                        "confidence": {"type": "string", "enum": list(CONFIDENCE)},
                        "sourceUrl": {"type": "string"},
                        "sourceTitle": {"type": "string"},
                        "quote": {"type": "string"},
                    },
                    "required": ["labelText", "identifiedAs", "confidence", "sourceUrl", "sourceTitle", "quote"],
                },
            }
        },
        "required": ["identified"],
    },
}

CONCERN_TYPES = ("pore-clogging", "breakouts", "dryness")
MAX_DESCRIPTION_CHARS = 180
MAX_CONCERN_CHARS = 240
MAX_COMMON_CHARS = 100
PROFILE_TOOL = {
    "name": "report_profile",
    "description": "Report the source-backed profile of this one ingredient.",
    "input_schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "canonicalName": {"type": "string"},
            "alsoKnownAs": _STRINGS,
            "catalogMatch": {"type": "string"},
            "description": {"type": "string"},
            "identity": {"type": "array", "items": _SOURCE_ITEM},
            "assessment": _SOURCE_ITEM,
            "concerns": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": False,
                    "properties": {
                        "type": {"type": "string", "enum": list(CONCERN_TYPES)},
                        "note": {"type": "string"},
                        "howCommon": {"type": "string"},
                        "confidence": {"type": "string", "enum": list(CONFIDENCE)},
                        "source": _SOURCE_ITEM,
                    },
                    "required": ["type", "note", "howCommon", "confidence", "source"],
                },
            },
        },
        "required": ["canonicalName", "alsoKnownAs", "catalogMatch", "description", "identity", "concerns"],
    },
}

Post = Callable[[dict[str, Any]], dict[str, Any]]
Fetch = Callable[[str], str]


class ResearchError(Exception):
    """Sanitized failure; the code is safe to log."""

    def __init__(self, code: str, detail: str = ""):
        super().__init__(code)
        self.code = code
        self.detail = detail  # the API's own message, shown only by the seed script


# ----------------------------------------------------------------------------- settings

def _domains() -> list[str] | None:
    raw = os.environ.get("AESTHELITY_NOTES_DOMAINS")
    if raw is None:
        return list(DEFAULT_DOMAINS)
    raw = raw.strip()
    if raw == "*":
        return None
    return [d.strip() for d in raw.split(",") if d.strip()] or list(DEFAULT_DOMAINS)


def _int_env(name: str, default: int, low: int, high: int) -> int:
    try:
        return max(low, min(high, int(os.environ.get(name, str(default)))))
    except ValueError:
        return default


def max_age() -> timedelta:
    """How long a stored note is reused before it is researched again."""
    return timedelta(days=_int_env("AESTHELITY_RESEARCH_MAX_AGE_DAYS", DEFAULT_MAX_AGE_DAYS, 1, 365))


def max_ingredients_per_analysis() -> int:
    return _int_env("AESTHELITY_RESEARCH_MAX_INGREDIENTS", DEFAULT_MAX_INGREDIENTS, 1, 12)


def _max_searches() -> int:
    return _int_env("AESTHELITY_NOTES_MAX_SEARCHES", DEFAULT_SEARCHES, 1, 8)


# ----------------------------------------------------------------------------- the search loop

def _canon_url(url: str) -> str:
    return urldefrag(url.strip())[0].rstrip("/")


def converse(post: Post, *, system: str, user_text: str, tool: dict[str, Any], model: str | None = None
             ) -> tuple[dict[str, Any], set[str]]:
    """One agent run: the model may search the web several times, then must call `tool`.

    Returns the tool input and the set of URLs the web search actually returned.
    """
    model = model or os.environ.get("ANTHROPIC_NOTES_MODEL") or DEFAULT_MODEL
    search = {"type": os.environ.get("ANTHROPIC_WEB_SEARCH_TOOL") or WEB_SEARCH_TOOL,
              "name": "web_search", "max_uses": _max_searches()}
    domains = _domains()
    if domains:
        search["allowed_domains"] = domains
    messages: list[dict[str, Any]] = [{"role": "user", "content": user_text}]
    seen: set[str] = set()
    nudged = False
    for _ in range(MAX_TURNS):
        envelope = post({
            "model": model, "max_tokens": 4096, "system": system, "messages": messages,
            "tools": [search, tool], "tool_choice": {"type": "auto"},
        })
        content = envelope.get("content") or []
        for block in content:
            if isinstance(block, dict) and block.get("type") == "web_search_tool_result":
                results = block.get("content")
                if isinstance(results, list):
                    seen.update(_canon_url(r.get("url", "")) for r in results if isinstance(r, dict))
        for block in content:
            if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") == tool["name"]:
                result = block.get("input")
                if isinstance(result, dict):
                    return result, seen
                raise ResearchError("invalid_response")
        stop = envelope.get("stop_reason")
        if stop == "pause_turn":
            messages.append({"role": "assistant", "content": content})
            continue
        if stop == "end_turn" and not nudged:
            nudged = True
            messages.append({"role": "assistant", "content": content})
            messages.append({"role": "user",
                             "content": f"Now call {tool['name']} with what you found (an empty list is fine)."})
            continue
        break
    raise ResearchError("no_report")


# ----------------------------------------------------------------------------- checks

def _quote_on_page(quote: str, page: str) -> bool:
    """Every sizable fragment of the quote (split on ellipses) appears on the page."""
    haystack = f" {name_key(page)} "
    fragments = [f for f in re.split(r"\.\.\.|…", quote) if len(name_key(f)) >= 20]
    return bool(fragments) and all(f" {name_key(f)} " in haystack for f in fragments)


def _memoized(fetch: Fetch) -> Fetch:
    cache: dict[str, Any] = {}

    def wrapper(url: str) -> str:
        if url not in cache:
            try:
                cache[url] = fetch(url)
            except Exception as error:  # remember failures too
                cache[url] = error
        value = cache[url]
        if isinstance(value, Exception):
            raise value
        return value

    return wrapper


def _clean_sources(raw: Any, seen: set[str]) -> list[dict[str, str]]:
    out = []
    for source in raw[:MAX_SOURCES] if isinstance(raw, list) else []:
        if not isinstance(source, dict):
            continue
        url, quote = source.get("url"), source.get("quote")
        if (not isinstance(url, str) or not url.startswith("https://") or _canon_url(url) not in seen
                or not isinstance(quote, str) or not quote.strip()):
            continue
        out.append({"url": url.strip(), "title": str(source.get("title") or "")[:160], "quote": quote.strip()[:300]})
    return out


def _only(values: Any, allowed: tuple[str, ...]) -> list[str]:
    return [v for v in values if isinstance(v, str) and v in allowed] if isinstance(values, list) else []


def validate_facts(raw: Mapping[str, Any], seen: set[str], fetch: Fetch, ingredient_name: str | None = None) -> list[dict[str, Any]]:
    """Keep only well-formed, wording-safe, source-verified facts."""
    candidates = []
    for fact in (raw.get("facts") if isinstance(raw.get("facts"), list) else [])[:MAX_FACTS]:
        if not isinstance(fact, dict):
            continue
        title, text = fact.get("title"), fact.get("text")
        if (fact.get("kind") not in KINDS or fact.get("emphasis") not in EMPHASIS
                or fact.get("confidence") not in CONFIDENCE
                or not isinstance(title, str) or not isinstance(text, str)
                or not title.strip() or not text.strip() or len(title) > 100 or len(text) > 400
                or _BANNED.search(title) or _BANNED.search(text)):
            continue
        sources = _clean_sources(fact.get("sources"), seen)
        if not sources:
            continue
        action = fact.get("action")
        action = action.strip() if isinstance(action, str) else ""
        if len(action) > MAX_ACTION_CHARS or _BANNED.search(action):
            action = ""  # a missing suggestion is fine; a wrong one is not
        with_ingredients = [i.strip()[:80] for i in fact.get("withIngredients", [])
                            if isinstance(i, str) and i.strip()][:6]
        candidates.append({
            "kind": fact["kind"], "emphasis": fact["emphasis"],
            "severity": fact.get("severity") if fact.get("severity") in SEVERITY else "low",
            "title": title.strip(), "text": text.strip(), "action": action,
            "withIngredients": with_ingredients,
            "withClasses": _only(fact.get("withClasses"), CLASSES),
            "skinTypes": _only(fact.get("skinTypes"), SKIN_TYPES),
            "concerns": _only(fact.get("concerns"), CONCERNS),
            "confidence": fact["confidence"], "sources": sources,
        })
    urls = sorted({s["url"] for fact in candidates for s in fact["sources"]})

    def load(url: str) -> tuple[str, str | None]:
        try:
            return url, fetch(url)
        except Exception:
            return url, None

    pages: dict[str, str | None] = {}
    if urls:
        with ThreadPoolExecutor(max_workers=4) as pool:
            pages = dict(pool.map(load, urls))
    verified = []
    for fact in candidates:
        kept = []
        for source in fact["sources"]:
            page = pages.get(source["url"])
            if page is not None and _quote_on_page(source["quote"], page):
                kept.append({**source, "checked": True})
        if not kept:
            continue
        confidence = fact["confidence"] if any(s["checked"] for s in kept) else "low"
        verified.append({**fact, "sources": kept, "confidence": confidence})
    return verified_claims(verified, ingredient_name) if ingredient_name else verified


def validate_labels(raw: Mapping[str, Any], wanted: set[str], seen: set[str], fetch: Fetch) -> list[dict[str, Any]]:
    """Source-backed identifications of label texts. Same checks as facts."""
    out: list[dict[str, Any]] = []
    rows = raw.get("identified") if isinstance(raw.get("identified"), list) else []
    for row in rows[:MAX_LABELS]:
        if not isinstance(row, dict):
            continue
        label, name, url, quote = row.get("labelText"), row.get("identifiedAs"), row.get("sourceUrl"), row.get("quote")
        if (label not in wanted or not isinstance(name, str) or not name.strip() or len(name) > 120
                or row.get("confidence") not in CONFIDENCE or _BANNED.search(name)
                or not isinstance(url, str) or not url.startswith("https://") or _canon_url(url) not in seen
                or not isinstance(quote, str) or not quote.strip()):
            continue
        try:
            page = fetch(url)
        except Exception:
            page = None
        if page is not None and not _quote_on_page(quote, page):
            continue
        checked = page is not None
        out.append({"labelText": label, "identifiedAs": name.strip(),
                    "confidence": row["confidence"] if checked else "low",
                    "source": {"url": url.strip(), "title": str(row.get("sourceTitle") or "")[:160],
                               "quote": quote.strip()[:300], "checked": checked}})
    return out


def _verify_sources(sources: list[dict[str, str]], fetch: Fetch) -> list[dict[str, Any]]:
    """Open each page and keep a source only when its quote is on the page. A page that cannot
    be opened keeps the link, marked unchecked."""
    pages: dict[str, str | None] = {}
    for url in sorted({s["url"] for s in sources}):
        try:
            pages[url] = fetch(url)
        except Exception:
            pages[url] = None
    kept = []
    for source in sources:
        page = pages.get(source["url"])
        if page is None:
            kept.append({**source, "checked": False})
        elif _quote_on_page(source["quote"], page):
            kept.append({**source, "checked": True})
    return kept


def empty_profile() -> dict[str, Any]:
    return {"canonicalName": "", "alsoKnownAs": [], "catalogMatch": "", "description": "", "identity": [],
            "concerns": []}


def validate_profile(raw: Any, offered: list[str], seen: set[str], fetch: Fetch) -> dict[str, Any]:
    """A profile in which every claim has a verified source. Anything else is dropped."""
    out = empty_profile()
    if not isinstance(raw, Mapping):
        return out
    identity = _verify_sources(_clean_sources(raw.get("identity"), seen), fetch)
    if identity:
        out["identity"] = identity
        name = raw.get("canonicalName")
        if isinstance(name, str) and name.strip() and len(name) <= 120 and not _BANNED.search(name):
            out["canonicalName"] = name.strip()
        description = raw.get("description")
        if (isinstance(description, str) and description.strip() and len(description) <= MAX_DESCRIPTION_CHARS
                and not _BANNED.search(description) and len(re.findall(r"[.!?](?:\s|$)", description.strip())) <= 1):
            out["description"] = description.strip()
        match = raw.get("catalogMatch")
        if isinstance(match, str) and match.strip():
            lowered = {name_key(o): o for o in offered}
            out["catalogMatch"] = lowered.get(name_key(match), "")
        also = raw.get("alsoKnownAs")
        out["alsoKnownAs"] = [a.strip()[:80] for a in also if isinstance(a, str) and a.strip()][:6] if isinstance(also, list) else []
    concerns: dict[str, dict[str, Any]] = {}
    for item in (raw.get("concerns") if isinstance(raw.get("concerns"), list) else [])[:6]:
        if not isinstance(item, dict) or item.get("type") not in CONCERN_TYPES or item["type"] in concerns:
            continue
        note, confidence = item.get("note"), item.get("confidence")
        if (not isinstance(note, str) or not note.strip() or len(note) > MAX_CONCERN_CHARS or _BANNED.search(note)
                or confidence not in CONFIDENCE):
            continue
        kept = _verify_sources(_clean_sources([item.get("source")], seen), fetch)
        if not kept:
            continue
        common = item.get("howCommon")
        common = common.strip() if isinstance(common, str) else ""
        quote = kept[0]["quote"]
        if (len(common) > MAX_COMMON_CHARS or _BANNED.search(common)
                or any(number not in quote for number in re.findall(r"\d+(?:\.\d+)?", common))):
            common = ""  # a number or frequency the quote does not contain is dropped
        concerns[item["type"]] = {
            "type": item["type"], "note": note.strip(), "howCommon": common,
            "confidence": confidence if kept[0]["checked"] else "low", "source": kept[0],
        }
    out["concerns"] = list(concerns.values())
    # A reviewer's own conclusion about use in cosmetics, kept word for word and only when its page was opened
    # and the quote is really on it. The app shows it as that source's statement, never as ours.
    kept = _verify_sources(_clean_sources([raw.get("assessment")], seen), fetch) if raw.get("assessment") else []
    if kept and kept[0]["checked"]:
        out["assessment"] = kept[0]
    return out


# ----------------------------------------------------------------------------- the researcher

def _fetch_allowed(url: str) -> str:
    """Open a source page only when it is on one of the allowed websites (and a public address)."""
    return fetch_page_text(url, allowed_domains=_domains())


class Researcher:
    """Runs the research agents. Production uses Anthropic; tests pass a fake `post`."""

    def __init__(self, post: Post, fetch: Fetch | None = None):
        self.post = post
        self.fetch = fetch or _fetch_allowed

    @classmethod
    def from_environment(cls) -> "Researcher | None":
        from Backend.agent.anthropic_provider import ai_provider_name

        if ai_provider_name() != "anthropic":
            return None
        key = os.environ.get("ANTHROPIC_API_KEY", "")
        return cls(make_post(key, timeout=RESEARCH_CALL_SECONDS)) if key else None

    def _charge(self) -> None:
        from Backend.agent.anthropic_provider import _SHARED_BUDGET, ProviderError

        try:
            _SHARED_BUDGET.charge()
        except ProviderError:
            raise ResearchError("rate_limited") from None

    def _run(self, system: str, user: dict[str, Any], tool: dict[str, Any]) -> tuple[dict[str, Any], set[str]]:
        self._charge()
        try:
            return converse(self.post, system=system, user_text=json.dumps(user, ensure_ascii=False), tool=tool)
        except ResearchError:
            raise
        except Exception as error:
            raise ResearchError("unavailable", " ".join(str(error).split())[:240]) from None

    def research_ingredient(self, name: str, aliases: list[str]) -> list[dict[str, Any]]:
        """Verified facts for one ingredient. Raises ResearchError when the run failed."""
        raw, seen = self._run(
            playbook.load("research").system,
            {"ingredient": name, "alsoKnownAs": aliases[:6], "skinTypes": list(SKIN_TYPES), "concerns": list(CONCERNS)},
            INGREDIENT_TOOL,
        )
        return validate_facts(raw, seen, _memoized(self.fetch), ingredient_name=name)

    def profile_ingredient(self, name: str, aliases: list[str], catalog_names: list[str]) -> dict[str, Any]:
        """Source-backed profile of one ingredient. Raises ResearchError when the run failed."""
        raw, seen = self._run(
            playbook.load("profile").system,
            {"ingredient": name, "alsoKnownAs": aliases[:6], "catalogNames": catalog_names[:60],
             "concernTypes": list(CONCERN_TYPES)},
            PROFILE_TOOL,
        )
        return validate_profile(raw, catalog_names, seen, _memoized(self.fetch))

    def identify_labels(self, labels: list[str]) -> list[dict[str, Any]]:
        raw, seen = self._run(playbook.load("label").system, {"unidentifiedLabels": labels}, LABEL_TOOL)
        return validate_labels(raw, set(labels), seen, _memoized(self.fetch))


# ----------------------------------------------------------------------------- the library

class InMemoryStore:
    def __init__(self) -> None:
        self.items: dict[str, dict[str, Any]] = {}

    def get_many(self, keys: list[str]) -> dict[str, dict[str, Any]]:
        return {k: copy.deepcopy(self.items[k]) for k in keys if k in self.items}

    def put(self, key: str, doc: dict[str, Any]) -> None:
        self.items[key] = copy.deepcopy(doc)


def batch_get(db: Any, collection: str, keys: list[str]) -> dict[str, dict[str, Any]]:
    """Documents by key, in ONE round trip (a lookup of dozens of ingredients used to take seconds because each
    document was fetched on its own). Falls back to one at a time if the batch call is not available.
    Any failure is a miss, never an error."""
    keys = list(dict.fromkeys(keys))
    if not keys:
        return {}
    found: dict[str, dict[str, Any]] = {}
    try:
        refs = [db.collection(collection).document(key) for key in keys]
        for snapshot in db.get_all(refs):
            if snapshot.exists:
                found[snapshot.id] = snapshot.to_dict() or {}
        return found
    except Exception:
        found = {}
    for key in keys:
        try:
            snapshot = db.collection(collection).document(key).get()
            if snapshot.exists:
                found[key] = snapshot.to_dict() or {}
        except Exception:
            continue
    return found


class FirestoreStore:
    """Any failure is a cache miss, never an error for the person."""

    def __init__(self, db: Any):
        self.db = db

    def get_many(self, keys: list[str]) -> dict[str, dict[str, Any]]:
        return batch_get(self.db, COLLECTION, keys)

    def fetch_many(self, keys: list[str]) -> dict[str, dict[str, Any]]:
        """One bounded batch read for analysis knowledge. Raises on failure so the caller does not cache an outage
        as "missing", and never falls back to one read per document."""
        if not keys:
            return {}
        refs = [self.db.collection(COLLECTION).document(key) for key in keys]
        return {snapshot.id: snapshot.to_dict() or {} for snapshot in self.db.get_all(refs, timeout=5, retry=None)
                if snapshot.exists}

    def get_identities(self, keys: list[str]) -> dict[str, dict[str, Any]]:
        """One bounded cache read for verification; never retry per document."""
        if not keys:
            return {}
        try:
            refs = [self.db.collection(COLLECTION).document(key) for key in keys]
            return {snapshot.id: snapshot.to_dict() for snapshot in self.db.get_all(refs, timeout=2, retry=None)
                    if snapshot.exists}
        except Exception:
            return {}

    def put_identities(self, docs: dict[str, dict[str, Any]]) -> None:
        """One bounded batch write of validated identity metadata, not aliases."""
        if not docs:
            return
        try:
            batch = self.db.batch()
            for key, doc in docs.items():
                batch.set(self.db.collection(COLLECTION).document(key), doc)
            batch.commit(timeout=2, retry=None)
        except Exception:
            return

    def put(self, key: str, doc: dict[str, Any]) -> None:
        try:
            self.db.collection(COLLECTION).document(key).set(doc)  # replaces any older note
        except Exception:
            return


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _fresh(doc: Mapping[str, Any] | None, version: str, now: datetime) -> bool:
    if not doc or (doc.get("version") != version and doc.get("version") not in COMPATIBLE_VERSIONS):
        return False
    try:
        stamp = datetime.fromisoformat(str(doc.get("researchedAt")))
    except ValueError:
        return False
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=timezone.utc)
    return now - stamp < max_age()


# ----------------------------------------------------------------------------- the routine

def routine_ingredients(
    products: list[Mapping[str, Any]], reference: Any, allergens: list[str]
) -> dict[str, dict[str, Any]]:
    """One entry per distinct ingredient. Aliases of one ingredient share an entry."""
    allergen_keys = {name_key(a) for a in allergens}
    found: dict[str, dict[str, Any]] = {}
    for product in products:
        product_id = product["productID"]
        for row in product.get("ingredients", []):
            if row.get("status") == "excluded":
                continue
            text = row.get("originalText") or row.get("original_text")
            if not isinstance(text, str) or not text.strip():
                continue
            verified_id = row.get("ingredientID") if row.get("status") == "matched" else None
            kind, ids, _ = _lookup(reference, text) if reference is not None and "status" not in row else ("unknown", [], None)
            record = reference.records.get(verified_id) if verified_id and reference is not None else (
                reference.records.get(ids[0]) if reference is not None and kind == "resolved" and len(ids) == 1 else None)
            if record is not None:
                key, name = "ref-" + record["id"], str(record.get("canonicalName") or record.get("name") or text)
                classes = set(record.get("classes", []))
                notable = (_is_risky(record, text) or bool(classes & (ACTIVE_CLASSES | {"fragrance", "fragrance-allergen"}))
                           or name_key(name) in allergen_keys)
            else:
                key, name, classes, notable = "txt-" + name_key(text), text.strip(), set(), False
            if not name_key(text):
                continue
            entry = found.setdefault(key, {"key": key, "name": name, "aliases": [], "products": set(),
                                           "classes": classes, "notable": notable, "resolved": record is not None,
                                           "ingredientID": record["id"] if record else None})
            entry["products"].add(product_id)
            if text.strip() not in entry["aliases"] and len(entry["aliases"]) < 8:
                entry["aliases"].append(text.strip())
    return found


def _priority(entry: Mapping[str, Any]) -> tuple[int, str]:
    return (0 if entry["classes"] & ACTIVE_CLASSES else 1, entry["name"])


def empty_retry_age() -> timedelta:
    """How long a research run that verified nothing is remembered in this process before it may be retried.
    Kept in memory only: an empty result adds no reusable knowledge, so it is never written."""
    return timedelta(hours=_int_env("AESTHELITY_RESEARCH_EMPTY_RETRY_HOURS", 6, 1, 24 * 30))


class KnowledgeCache:
    """Process-wide, versioned read-through cache for `ref-<ingredientID>` knowledge documents.

    Key: (research playbook version, library key). Scope: one backend process, shared by all requests.
    - A found document is kept `found_ttl` seconds (AESTHELITY_KNOWLEDGE_CACHE_SECONDS, default 600). Whether it is
      still fresh enough to use is decided on every use by its own `researchedAt`, so this TTL only bounds how long
      another instance's newer write can go unseen.
    - A missing document is kept `missing_ttl` seconds (default 120), so one absent document is not fetched again on
      every request, but a document written elsewhere shows up soon.
    - A research run that verified nothing is remembered for `empty_retry_age()` and never persisted.
    - A failed read is never cached: an outage is not proof that no knowledge exists.
    - A failed research provider is skipped for `provider_backoff` seconds (default 60), then tried again.
    - A process restart empties everything; the next request rereads only what it needs.
    Concurrent requests that need the same uncached research share one in-flight run, and only that run writes.
    """

    def __init__(self, *, found_ttl: float | None = None, missing_ttl: float = 120.0, provider_backoff: float = 60.0,
                 clock: Callable[[], float] | None = None):
        import threading
        import time

        self.found_ttl = float(_int_env("AESTHELITY_KNOWLEDGE_CACHE_SECONDS", 600, 0, 86_400)) if found_ttl is None else found_ttl
        self.missing_ttl, self.provider_backoff = missing_ttl, provider_backoff
        self.clock = clock or time.monotonic
        self._lock = threading.Lock()
        self._entries: dict[tuple[str, str], tuple[float, str, Any]] = {}
        self._inflight: dict[tuple[str, str], Any] = {}
        self._provider_down_until = 0.0
        self.counters = {"documentReads": 0, "readBatches": 0, "writes": 0, "researchCalls": 0, "coalesced": 0}

    def _get(self, version: str, key: str) -> tuple[str, Any] | None:
        entry = self._entries.get((version, key))
        if entry is None:
            return None
        if entry[0] <= self.clock():
            self._entries.pop((version, key), None)
            return None
        return entry[1], copy.deepcopy(entry[2])

    def lookup(self, store: Any, version: str, keys: list[str]) -> tuple[dict[str, tuple[str, Any]], bool]:
        """{key: (kind, doc)} for kind in found/missing/empty, and whether every needed read succeeded.
        Only cache misses are read, once, in one bounded batch."""
        out: dict[str, tuple[str, Any]] = {}
        misses = []
        with self._lock:
            for key in dict.fromkeys(keys):
                hit = self._get(version, key)
                if hit is None:
                    misses.append(key)
                else:
                    out[key] = hit
        if not misses or store is None:
            return out, True
        try:
            fetch = getattr(store, "fetch_many", None) or store.get_many
            docs = fetch(misses)
        except Exception:
            return out, False
        now = self.clock()
        with self._lock:
            self.counters["documentReads"] += len(misses)  # Firestore bills each requested document, found or not
            self.counters["readBatches"] += 1
            for key in misses:
                doc = docs.get(key)
                if doc is None:
                    self._entries[(version, key)] = (now + self.missing_ttl, "missing", None)
                    out[key] = ("missing", None)
                else:
                    self._entries[(version, key)] = (now + self.found_ttl, "found", copy.deepcopy(doc))
                    out[key] = ("found", doc)
        return out, True

    def remember_empty(self, version: str, key: str, age: timedelta) -> None:
        with self._lock:
            self._entries[(version, key)] = (self.clock() + age.total_seconds(), "empty", None)

    def put(self, store: Any, version: str, key: str, doc: dict[str, Any]) -> None:
        if store is not None:
            store.put(key, doc)
            with self._lock:
                self.counters["writes"] += 1
        with self._lock:
            self._entries[(version, key)] = (self.clock() + self.found_ttl, "found", copy.deepcopy(doc))

    def provider_down(self) -> bool:
        return self.clock() < self._provider_down_until

    def mark_provider_down(self) -> None:
        with self._lock:
            self._provider_down_until = self.clock() + self.provider_backoff

    def run_once(self, version: str, key: str, work: Callable[[], Any], *, timeout: float) -> tuple[Any, bool]:
        """(result, leader). The first caller runs `work`; concurrent callers for the same key wait for that result
        instead of starting their own. Only the leader may write what it produced."""
        from concurrent.futures import Future

        with self._lock:
            future = self._inflight.get((version, key))
            leader = future is None
            if leader:
                future = Future()
                self._inflight[(version, key)] = future
                self.counters["researchCalls"] += 1
            else:
                self.counters["coalesced"] += 1
        if not leader:
            try:
                return future.result(timeout=timeout), False
            except Exception:
                return None, False
        try:
            result = work()
            future.set_result(result)
            return result, True
        except BaseException as error:
            future.set_exception(error)
            raise
        finally:
            with self._lock:
                self._inflight.pop((version, key), None)


class Knowledge:
    """Library lookups plus research for what is missing or old.

    Lookup order for each unique ingredient: this request's results, the process cache, then one batched read of
    the remaining cache misses, then (only where still missing, allowed and within budget) research by canonical
    identity. Identity is never re-resolved here.
    """

    def __init__(self, store: Any, researcher: Any, *, now: Callable[[], datetime] = _now,
                 cache: KnowledgeCache | None = None):
        self.store, self.researcher, self.now = store, researcher, now
        self.cache = cache if cache is not None else KnowledgeCache()

    def facts_for(self, routine, *, limit=None, required_kinds=None):
        """Bounded reuse/research of verified subject-specific claims only.

        Expired, unrelated, unchecked and empty evidence cannot close coverage. Only validated, changed claims are
        written, once per ingredient. `stats["states"]` gives each looked-up key's knowledge state:
        available, limited (looked up/researched, nothing usable for the needed checks), not-researched, or
        unavailable (a provider or the library read failed).
        """
        version = playbook.load("research").version
        required_kinds = required_kinds or {}
        eligible = sorted((entry for entry in routine.values() if entry["resolved"] and
                           (entry["notable"] or entry.get("neededChecks"))), key=_priority)
        wanted = eligible[:24]  # bounded keyed cache reads, never a collection scan
        states: dict[str, str] = {entry["key"]: "not-researched" for entry in eligible[24:]}
        stats = {"reused": 0, "researched": 0, "failed": 0, "skipped": len(eligible) - len(wanted),
                 "stale": 0, "unverified": 0, "states": states}
        docs, read_ok = self.cache.lookup(self.store, version, [entry["key"] for entry in wanted])
        now = self.now()
        facts, todo = {}, []
        for entry in wanted:
            key = entry["key"]
            kind, doc = docs.get(key, ("missing", None))
            needed = required_kinds.get(key, set())
            if kind == "empty":  # researched recently in this process; nothing verified
                states[key] = "limited"
                continue
            current = verified_claims(doc.get("facts", []), entry["name"]) if kind == "found" and _fresh(doc, version, now) else []
            if current:
                facts[key] = current
            if kind == "found" and _fresh(doc, version, now):
                # Research is per ingredient, not per check: a fresh run is not repeated just because it lacks a
                # claim kind. That kind stays limited until the document ages out.
                if current and needed.issubset({fact["kind"] for fact in current}):
                    stats["reused"] += 1
                    states[key] = "available"
                else:
                    states[key] = "limited" if current or needed else "available"
                    if current:
                        stats["reused"] += 1
                continue
            if not read_ok and key not in docs:
                states[key] = "unavailable"  # never research blind while the library cannot be read
                stats["failed"] += 1
                continue
            todo.append(entry)
        limit = max_ingredients_per_analysis() if limit is None else max(0, limit)
        stats["skipped"] += max(0, len(todo) - limit)
        for entry in todo[limit:]:
            states[entry["key"]] = "not-researched"
        todo = todo[:limit]
        if not todo:
            return facts, stats
        if self.researcher is None:
            for entry in todo:
                states[entry["key"]] = "not-researched"
            return facts, stats

        def research(entry):
            if self.cache.provider_down():
                raise ResearchError("unavailable", "provider backoff")
            return self.researcher.research_ingredient(entry["name"], entry["aliases"])

        def work(entry):
            try:
                raw, leader = self.cache.run_once(version, entry["key"], lambda: research(entry),
                                                  timeout=RESEARCH_CALL_SECONDS)
                return entry, raw, leader
            except Exception:
                self.cache.mark_provider_down()  # do not keep calling a failing provider in this or the next request
                return entry, None, True

        with ThreadPoolExecutor(max_workers=min(4, len(todo))) as pool:
            outcomes = list(pool.map(work, todo))
        for entry, raw, leader in outcomes:
            key = entry["key"]
            if raw is None:
                stats["failed"] += 1
                states[key] = "unavailable"
                continue
            checked = verified_claims(raw, entry["name"])
            needed = required_kinds.get(key, set())
            if not checked:
                stats["unverified"] += 1
                states[key] = "limited"
                if leader:
                    self.cache.remember_empty(version, key, empty_retry_age())
                continue
            stats["researched"] += 1
            facts[key] = checked
            states[key] = "available" if needed.issubset({fact["kind"] for fact in checked}) else "limited"
            if not leader:
                continue  # the run that produced this result already wrote it
            # Write only validated, reusable claims. The prior document is the one already read above (no extra
            # read-before-write); since it was stale or missing, the refreshed researchedAt must be stored even when
            # the claims are unchanged, or every later request would research again.
            self.cache.put(self.store, version, key, {
                "key": key, "name": entry["name"], "aliases": entry["aliases"],
                "ingredientID": entry.get("ingredientID"), "version": version, "claimPolicy": CLAIM_POLICY,
                "provenance": "ai-research-source-verified",  # never marked as internally reviewed
                "researchedAt": self.now().isoformat(timespec="seconds"), "facts": checked})
        return facts, stats

    def identify(self, labels: list[str]) -> tuple[list[dict[str, Any]], bool]:
        """(identifications, ok). Cached per label text, including 'could not tell'."""
        labels = list(dict.fromkeys(labels))[:MAX_LABELS]
        if not labels:
            return [], True
        version = playbook.load("label").version
        keys = {label: "label-" + name_key(label)[:100] for label in labels}
        docs = self.store.get_many(list(keys.values())) if self.store is not None else {}
        now = self.now()
        found: list[dict[str, Any]] = []
        todo = []
        for label in labels:
            doc = docs.get(keys[label])
            if _fresh(doc, version, now):
                if doc.get("identified"):
                    found.append(doc["identified"])
            else:
                todo.append(label)
        if not todo:
            return found, True
        if self.researcher is None:
            return found, False
        try:
            rows = self.researcher.identify_labels(todo)
        except Exception:
            return found, False
        by_label = {row["labelText"]: row for row in rows}
        for label in todo:
            row = by_label.get(label)
            if row:
                found.append(row)
            if self.store is not None:
                self.store.put(keys[label], {"key": keys[label], "version": version, "labelText": label,
                                             "researchedAt": self.now().isoformat(timespec="seconds"),
                                             "identified": row})
        return found, True


# ----------------------------------------------------------------------------- picking what applies

_SEVERITY_RANK = {"high": 0, "moderate": 1, "low": 2}


def _partner_keys(fact: Mapping[str, Any], reference: Any) -> tuple[set[str], set[str]]:
    keys: set[str] = set()
    names: set[str] = set()
    for name in fact.get("withIngredients", []):
        names.add(name_key(name))
        if reference is not None:
            kind, ids, _ = _lookup(reference, name)
            if kind == "resolved" and len(ids) == 1:
                keys.add("ref-" + ids[0])
    return keys, names


def select_notes(
    routine: Mapping[str, Mapping[str, Any]],
    facts: Mapping[str, list[dict[str, Any]]],
    skin: Mapping[str, Any],
    reference: Any,
) -> list[dict[str, Any]]:
    """The stored facts that apply to this routine and this person, as finding-ready notes."""
    skin_type = str(skin.get("skinType") or "").strip().lower()
    concerns = {name_key(c) for c in (skin.get("concerns") or [])}
    chosen: dict[Any, dict[str, Any]] = {}

    def add(identity: Any, fact: Mapping[str, Any], product_ids: set[str], ingredients: list[str]) -> None:
        note = {k: fact[k] for k in ("kind", "emphasis", "severity", "title", "text", "confidence", "sources")}
        note["action"] = fact.get("action", "")
        note["productIDs"] = sorted(product_ids)
        note["ingredients"] = ingredients
        note["ingredientIDs"] = [entry["ingredientID"] for entry in routine.values()
                                 if entry.get("ingredientID") and entry["name"] in ingredients]
        old = chosen.get(identity)
        if old is None or _SEVERITY_RANK[note["severity"]] < _SEVERITY_RANK[old["severity"]]:
            chosen[identity] = note

    for key, entry_facts in facts.items():
        entry = routine.get(key)
        if entry is None:
            continue
        for fact in verified_claims(entry_facts, entry["name"]):
            if fact.get("emphasis") != "caution":
                continue  # general information never changes the result
            if fact["kind"] == "interaction":
                partner_keys, partner_names = _partner_keys(fact, reference)
                for other_key, other in routine.items():
                    if other_key == key:
                        continue
                    if not (other_key in partner_keys or name_key(other["name"]) in partner_names
                            or set(fact.get("withClasses", [])) & set(other["classes"])):
                        continue
                    together = entry["products"] | other["products"]
                    if len(together) < 2:
                        continue  # both are in one product, which was made to work that way
                    add(("pair", frozenset((key, other_key))), fact, together, [entry["name"], other["name"]])
            elif fact["kind"] == "ingredient-note":
                add(("ingredient", key, fact["text"]), fact, set(entry["products"]), [entry["name"]])
            elif fact["kind"] == "skin-fit":
                types, wanted = fact.get("skinTypes", []), {name_key(c) for c in fact.get("concerns", [])}
                if (skin_type and skin_type in types) or (concerns & wanted):
                    add(("skin", key, fact["title"]), fact, set(entry["products"]), [entry["name"]])
    notes = sorted(chosen.values(), key=lambda n: (_SEVERITY_RANK[n["severity"]], n["title"]))
    return notes[:MAX_FINDINGS]


# ----------------------------------------------------------------------------- into the analysis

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
        "outcome": "caution",  # research can never produce red
        "categoryID": "ai-research",
        "severity": note.get("severity", "low"),
        "productIDs": list(note.get("productIDs", [])),
        "ingredientIDs": list(note.get("ingredientIDs", [])),
        "explanation": f"{note['title']}. {note['text']}",
        "reason": note["title"],
        "action": note.get("action", ""),
        "limitations": limitations,
        "evidence": evidence,
    }
    if note.get("ingredients"):
        finding["originalText"] = ", ".join(note["ingredients"])
    return finding


def apply_research(
    result: Mapping[str, Any],
    research: Mapping[str, Any] | None,
    reference: Any,
    *,
    allergy_status: str | None,
    research_failed: bool = False,
    resolve_gaps: bool = True,
) -> dict[str, Any]:
    """Add research findings and resolve the gaps that research can honestly answer.

    Resolved: a label text identified from a source, "the approved references were not
    sufficient", and "the ingredient list may be incomplete" (kept as a limitation).
    Still gaps: unknown allergy status, a product with no ingredients, a label nobody could
    identify, an identification that looks like an active or lands on an approved ingredient,
    a failed rules check, and any run where research could not be completed.
    """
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
        if resolve_gaps and (finding.get("ruleID") in RESOLVABLE_GAPS or (
            finding.get("ruleID") == "coverage.unresolved-input" and finding.get("reason") in LIST_GAP_REASONS
        )):
            if finding.get("reason") in LIST_GAP_REASONS:
                coverage["listMayBeIncomplete"] = True
            continue
        kept.append(finding)

    new_findings = [_finding_from_note(note, today) for note in research.get("notes", [])]
    coverage["researchRan"] = True
    coverage["researchedFindingCount"] = len(new_findings)
    stats = research.get("stats") or {}
    coverage["researchReusedCount"] = stats.get("reused", 0)
    coverage["researchNewCount"] = stats.get("researched", 0)
    if stats.get("unverified", 0) > 0:
        coverage["researchUnverifiedCount"] = stats["unverified"]
    if stats.get("skipped", 0) > 0:
        coverage["researchSkippedCount"] = stats["skipped"]
        # Budget reached: the analysis is still complete and usable; these ingredients stay open knowledge gaps
        # (they are not counted as "no concern") and are picked up by a later explicit analysis.
        coverage.setdefault("limitations", []).append(
            f"Supporting information was gathered for part of the routine; {stats['skipped']} "
            "ingredient(s) were not looked up this time."
        )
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


def unidentified_labels(result: Mapping[str, Any]) -> list[str]:
    return [
        f["originalText"] for f in result.get("findings", [])
        if f.get("ruleID") == "coverage.unresolved-input"
        and f.get("reason") in {"normalization-unknown", "normalization-uncertain"}
        and isinstance(f.get("originalText"), str)
    ][:MAX_LABELS]
