"""AI research that feeds the analysis itself (see research_tier.py).

An AI agent searches trusted sources for what is known about the ingredients in a routine
(interactions between products, fit with the person's skin profile, allergens they listed)
and identifies ingredients the catalog could not. The result is folded into the analysis as
"ai-assisted" findings. It cannot add a note that does not have a real source:

* every note must cite 1 to 3 sources, and each source URL must be one the web search
  actually returned in this research run (an invented link is dropped);
* the server then fetches each page and checks that the quoted text is really on it. A page
  that does not contain the quote drops that source. A page that cannot be fetched keeps the
  link but marks it "not independently checked" and caps the note at low confidence;
* a note with no surviving source is dropped, as is any note using banned wording
  (diagnoses, cures, "safe", guarantees);
* results are cached by the inputs, so repeating a routine is instant and free.

Search is limited to a list of trusted domains (override with AESTHELITY_NOTES_DOMAINS,
comma separated; "*" removes the limit). Needs the Anthropic provider and web search enabled
for the organization in the Claude Console.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from typing import Any, Callable, Mapping
from urllib.parse import urldefrag

from Backend.ingredient_catalog import name_key
from Backend.verify_product_lists import fetch_page_text, make_post

PROMPT_VERSION = "ai-notes-v2"
COLLECTION = "aiResearchNotes"
DEFAULT_MODEL = "claude-sonnet-5-5"
WEB_SEARCH_TOOL = "web_search_20250305"
MAX_TURNS = 6
MAX_NOTES = 8
MAX_SOURCES = 3
MAX_PRODUCTS = 8
MAX_INGREDIENTS_PER_PRODUCT = 120
DEFAULT_DOMAINS = (
    "pubmed.ncbi.nlm.nih.gov", "ncbi.nlm.nih.gov", "nih.gov", "aad.org", "dermnetnz.org",
    "cir-safety.org", "ec.europa.eu", "fda.gov", "mayoclinic.org", "clevelandclinic.org",
    "health.harvard.edu", "cosmeticsinfo.org", "incidecoder.com", "ewg.org",
)
DISCLAIMER = (
    "AI-researched from the sources linked on each note. It is general information, not medical "
    "advice, and it is not checked by Aesthelity's approved rules."
)
KINDS = ("interaction", "skin-fit", "ingredient-note")
EMPHASIS = ("info", "caution")
SEVERITY = ("low", "moderate", "high")
CONFIDENCE = ("high", "medium", "low")

_BANNED = re.compile(
    r"\b(safe|safer|safely|safety|dangerous|toxic|harmful|diagnos\w*|prescrib\w*|cure\w*|heal\w*|"
    r"treat\w*|guarantee\w*|clinically proven|detox\w*|anti-?aging|reverse\w*|miracle)\b",
    re.IGNORECASE,
)

PROMPT = (
    "You research skincare routines for a consumer app. You get the products in one routine "
    "(names and ingredient lists), the person's skin type, concerns and listed allergens, and "
    "possibly a list of label texts we could not identify. Use web search to find what "
    "trusted sources say about: (1) interactions or layering problems between ingredients in "
    "DIFFERENT products of this routine, (2) ingredients that may matter for THIS person's "
    "skin type, concerns or listed allergens (tailor every note to the profile you were given; "
    "skip anything irrelevant to it), and (3) anything else a person would want to know, such "
    "as an ingredient that is commonly irritating. For every label text in unidentifiedLabels, "
    "find out which standard ingredient it is (for example a color index number or a common "
    "name) and report it under identified, but only when a page you found states it. Report "
    "only what a page you found actually says. If you find nothing supported, report no notes; "
    "that is a good answer. Never use your memory as a source. Write in calm, plain language "
    "with hedged wording (may, can, some people). Never diagnose, never say anything is safe "
    "or guaranteed, never recommend stopping a medication. Each note needs 1 to 3 sources: the "
    "exact page URL, its title and a short verbatim quote (under 200 characters) from the page "
    "that supports it. Set severity low for mild or general points, moderate for a clear "
    "irritation or layering concern, and high only when a source describes a significant "
    "problem for this profile. Use confidence high only when a source directly states the "
    "claim, medium when it clearly implies it, low otherwise. Use at most 6 notes. Finish by "
    "calling report_notes."
)

REPORT_TOOL = {
    "name": "report_notes",
    "description": "Report the researched notes.",
    "input_schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "notes": {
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
                        "productIDs": {"type": "array", "items": {"type": "string"}},
                        "ingredients": {"type": "array", "items": {"type": "string"}},
                        "confidence": {"type": "string", "enum": list(CONFIDENCE)},
                        "sources": {
                            "type": "array",
                            "items": {
                                "type": "object",
                                "additionalProperties": False,
                                "properties": {
                                    "url": {"type": "string"},
                                    "title": {"type": "string"},
                                    "quote": {"type": "string"},
                                },
                                "required": ["url", "title", "quote"],
                            },
                        },
                    },
                    "required": ["kind", "emphasis", "severity", "title", "text", "productIDs", "ingredients",
                                 "confidence", "sources"],
                },
            },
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
            },
        },
        "required": ["notes", "identified"],
    },
}

Post = Callable[[dict[str, Any]], dict[str, Any]]
Fetch = Callable[[str], str]


class NotesError(Exception):
    """Sanitized failure; the code is safe to show."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


# ----------------------------------------------------------------------------- request

def clean_request(payload: Mapping[str, Any]) -> dict[str, Any]:
    """Validate and normalize the endpoint payload. Raises ValueError with a safe message."""
    products = payload.get("products")
    if not isinstance(products, list) or not 1 <= len(products) <= MAX_PRODUCTS:
        raise ValueError(f"products must have 1 to {MAX_PRODUCTS} entries.")
    cleaned = []
    for item in products:
        if not isinstance(item, dict):
            raise ValueError("Each product must be an object.")
        product_id, name, texts = item.get("productID"), item.get("name", ""), item.get("ingredientTexts")
        if not isinstance(product_id, str) or not product_id or len(product_id) > 100:
            raise ValueError("Each product needs a productID.")
        if not isinstance(name, str) or len(name) > 120:
            raise ValueError("Product names must be at most 120 characters.")
        if (not isinstance(texts, list) or len(texts) > MAX_INGREDIENTS_PER_PRODUCT
                or any(not isinstance(t, str) or not t.strip() or len(t) > 200 for t in texts)):
            raise ValueError("ingredientTexts must be non-empty strings.")
        if texts:
            cleaned.append({"productID": product_id, "name": name.strip(), "ingredients": [t.strip() for t in texts]})
    if not cleaned:
        raise ValueError("No product has any ingredients to research.")
    skin = payload.get("skin") or {}
    allergens = payload.get("allergens") or []
    if not isinstance(skin, dict) or not isinstance(allergens, list):
        raise ValueError("skin must be an object and allergens a list.")
    skin_type = skin.get("skinType")
    concerns = skin.get("concerns") or []
    if skin_type is not None and (not isinstance(skin_type, str) or len(skin_type) > 40):
        raise ValueError("skinType is invalid.")
    for values, limit, label in ((concerns, 12, "concerns"), (allergens, 20, "allergens")):
        if (not isinstance(values, list) or len(values) > limit
                or any(not isinstance(v, str) or not v.strip() or len(v) > 80 for v in values)):
            raise ValueError(f"{label} is invalid.")
    unidentified = payload.get("unidentified") or []
    if (not isinstance(unidentified, list) or len(unidentified) > 20
            or any(not isinstance(u, str) or not u.strip() or len(u) > 200 for u in unidentified)):
        raise ValueError("unidentified is invalid.")
    period = payload.get("period")
    return {
        "period": period if period in {"am", "pm"} else None,
        "products": cleaned,
        "skin": {"skinType": skin_type, "concerns": sorted(c.strip() for c in concerns)},
        "allergens": sorted(a.strip() for a in allergens),
        "unidentified": sorted({u.strip() for u in unidentified}),
    }


def cache_key(request: Mapping[str, Any]) -> str:
    """Same ingredients, skin profile and allergens give the same key, regardless of order."""
    canonical = {
        "v": PROMPT_VERSION,
        "period": request.get("period"),
        "products": sorted(
            [sorted(name_key(i) for i in p["ingredients"]) for p in request["products"]]
        ),
        "skin": request["skin"],
        "allergens": request["allergens"],
        "unidentified": sorted(name_key(u) for u in request.get("unidentified", [])),
    }
    return hashlib.sha256(json.dumps(canonical, sort_keys=True).encode("utf-8")).hexdigest()


# ----------------------------------------------------------------------------- agent

def _domains() -> list[str] | None:
    raw = os.environ.get("AESTHELITY_NOTES_DOMAINS")
    if raw is None:
        return list(DEFAULT_DOMAINS)
    raw = raw.strip()
    if raw == "*":
        return None
    return [d.strip() for d in raw.split(",") if d.strip()] or list(DEFAULT_DOMAINS)


def _context(request: Mapping[str, Any]) -> str:
    return json.dumps({
        "routinePeriod": request.get("period"),
        "products": [{"productID": p["productID"], "name": p["name"], "ingredients": p["ingredients"]}
                     for p in request["products"]],
        "skinType": request["skin"]["skinType"],
        "skinConcerns": request["skin"]["concerns"],
        "listedAllergens": request["allergens"],
        "unidentifiedLabels": request.get("unidentified", []),
    }, ensure_ascii=False)


def _max_searches() -> int:
    """Fewer searches is faster and cheaper. Override with AESTHELITY_NOTES_MAX_SEARCHES (1 to 8)."""
    try:
        return max(1, min(8, int(os.environ.get("AESTHELITY_NOTES_MAX_SEARCHES", "4"))))
    except ValueError:
        return 4


def run_agent(request: Mapping[str, Any], post: Post, *, model: str | None = None) -> tuple[dict[str, Any], set[str]]:
    """Returns the report tool input and the set of URLs the web search returned."""
    model = model or os.environ.get("ANTHROPIC_NOTES_MODEL") or DEFAULT_MODEL
    search = {"type": os.environ.get("ANTHROPIC_WEB_SEARCH_TOOL") or WEB_SEARCH_TOOL,
              "name": "web_search", "max_uses": _max_searches()}
    domains = _domains()
    if domains:
        search["allowed_domains"] = domains
    messages: list[dict[str, Any]] = [{"role": "user", "content": _context(request)}]
    seen: set[str] = set()
    nudged = False
    for _ in range(MAX_TURNS):
        envelope = post({
            "model": model, "max_tokens": 4096, "system": PROMPT, "messages": messages,
            "tools": [search, REPORT_TOOL], "tool_choice": {"type": "auto"},
        })
        content = envelope.get("content") or []
        for block in content:
            if isinstance(block, dict) and block.get("type") == "web_search_tool_result":
                results = block.get("content")
                if isinstance(results, list):
                    seen.update(_canon_url(r.get("url", "")) for r in results if isinstance(r, dict))
        for block in content:
            if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") == "report_notes":
                result = block.get("input")
                if isinstance(result, dict):
                    return result, seen
                raise NotesError("invalid_response")
        stop = envelope.get("stop_reason")
        if stop == "pause_turn":
            messages.append({"role": "assistant", "content": content})
            continue
        if stop == "end_turn" and not nudged:
            nudged = True
            messages.append({"role": "assistant", "content": content})
            messages.append({"role": "user", "content": "Now call report_notes with what you found (an empty list is fine)."})
            continue
        break
    raise NotesError("no_report")


def _canon_url(url: str) -> str:
    return urldefrag(url.strip())[0].rstrip("/")


# ----------------------------------------------------------------------------- checks

def _quote_on_page(quote: str, page: str) -> bool:
    """Every sizable fragment of the quote (split on ellipses) appears on the page."""
    haystack = f" {name_key(page)} "
    fragments = [f for f in re.split(r"\.\.\.|…", quote) if len(name_key(f)) >= 20]
    return bool(fragments) and all(f" {name_key(f)} " in haystack for f in fragments)


def validate_notes(
    raw: Mapping[str, Any], request: Mapping[str, Any], seen_urls: set[str], fetch: Fetch
) -> list[dict[str, Any]]:
    product_ids = {p["productID"] for p in request["products"]}
    pages: dict[str, str | None] = {}
    candidates: list[dict[str, Any]] = []
    for note in (raw.get("notes") if isinstance(raw.get("notes"), list) else [])[:MAX_NOTES]:
        if not isinstance(note, dict):
            continue
        title, text = note.get("title"), note.get("text")
        if (note.get("kind") not in KINDS or note.get("emphasis") not in EMPHASIS
                or note.get("confidence") not in CONFIDENCE
                or not isinstance(title, str) or not isinstance(text, str)
                or not title.strip() or not text.strip() or len(title) > 100 or len(text) > 400
                or _BANNED.search(title) or _BANNED.search(text)):
            continue
        ids = [i for i in note.get("productIDs", []) if isinstance(i, str) and i in product_ids]
        ingredients = [i.strip() for i in note.get("ingredients", []) if isinstance(i, str) and i.strip()][:6]
        sources = []
        for source in note.get("sources", [])[:MAX_SOURCES] if isinstance(note.get("sources"), list) else []:
            if not isinstance(source, dict):
                continue
            url, quote = source.get("url"), source.get("quote")
            if (not isinstance(url, str) or not url.startswith("https://")
                    or _canon_url(url) not in seen_urls or not isinstance(quote, str) or not quote.strip()):
                continue
            sources.append({"url": url.strip(), "title": str(source.get("title") or "")[:160], "quote": quote.strip()[:300]})
        if sources:
            severity = note.get("severity") if note.get("severity") in SEVERITY else "low"
            candidates.append({"kind": note["kind"], "emphasis": note["emphasis"], "severity": severity, "title": title.strip(),
                               "text": text.strip(), "productIDs": ids, "ingredients": ingredients,
                               "confidence": note["confidence"], "sources": sources})
    urls = sorted({s["url"] for note in candidates for s in note["sources"]})

    def load(url: str) -> tuple[str, str | None]:
        try:
            return url, fetch(url)
        except Exception:
            return url, None

    if urls:
        with ThreadPoolExecutor(max_workers=4) as pool:
            pages = dict(pool.map(load, urls))
    verified_notes = []
    for note in candidates:
        kept = []
        for source in note["sources"]:
            page = pages.get(source["url"])
            if page is None:
                kept.append({**source, "checked": False})
            elif _quote_on_page(source["quote"], page):
                kept.append({**source, "checked": True})
        if not kept:
            continue
        confidence = note["confidence"] if any(s["checked"] for s in kept) else "low"
        verified_notes.append({**note, "sources": kept, "confidence": confidence})
    return verified_notes


def validate_identifications(
    raw: Mapping[str, Any], request: Mapping[str, Any], seen_urls: set[str], fetch: Fetch
) -> list[dict[str, Any]]:
    """Source-backed identifications of label texts we could not match. Same checks as notes."""
    wanted = set(request.get("unidentified", []))
    out: list[dict[str, Any]] = []
    rows = raw.get("identified") if isinstance(raw.get("identified"), list) else []
    for row in rows[:20]:
        if not isinstance(row, dict):
            continue
        label, name, url, quote = row.get("labelText"), row.get("identifiedAs"), row.get("sourceUrl"), row.get("quote")
        if (label not in wanted or not isinstance(name, str) or not name.strip() or len(name) > 120
                or row.get("confidence") not in CONFIDENCE or _BANNED.search(name)
                or not isinstance(url, str) or not url.startswith("https://") or _canon_url(url) not in seen_urls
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


# ----------------------------------------------------------------------------- caching and entry point

class InMemoryNotesCache:
    def __init__(self):
        self.items: dict[str, dict[str, Any]] = {}

    def get(self, key: str) -> dict[str, Any] | None:
        return self.items.get(key)

    def put(self, key: str, body: dict[str, Any]) -> None:
        self.items[key] = body


class FirestoreNotesCache:
    """Any failure is a cache miss, never an error for the person."""

    def __init__(self, db: Any):
        self.db = db

    def get(self, key: str) -> dict[str, Any] | None:
        try:
            snapshot = self.db.collection(COLLECTION).document(key).get()
            data = (snapshot.to_dict() or {}) if snapshot.exists else {}
            return data.get("body") if data.get("promptVersion") == PROMPT_VERSION else None
        except Exception:
            return None

    def put(self, key: str, body: dict[str, Any]) -> None:
        try:
            self.db.collection(COLLECTION).document(key).set({
                "promptVersion": PROMPT_VERSION, "body": body,
                "createdAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            })
        except Exception:
            return


class AnthropicNotesResearcher:
    def __init__(self, post: Post, fetch: Fetch = fetch_page_text):
        self.post = post
        self.fetch = fetch

    @classmethod
    def from_environment(cls) -> "AnthropicNotesResearcher | None":
        from Backend.anthropic_provider import ai_provider_name

        if ai_provider_name() != "anthropic":
            return None
        key = os.environ.get("ANTHROPIC_API_KEY", "")
        return cls(make_post(key, timeout=150.0)) if key else None

    def research(self, request: Mapping[str, Any]) -> dict[str, Any]:
        from Backend.anthropic_provider import _SHARED_BUDGET, ProviderError

        try:
            _SHARED_BUDGET.charge()
        except ProviderError:
            raise NotesError("rate_limited") from None
        try:
            raw, seen = run_agent(request, self.post)
        except NotesError:
            raise
        except Exception:
            raise NotesError("unavailable") from None
        fetch = _memoized(self.fetch)
        notes = validate_notes(raw, request, seen, fetch)
        identified = validate_identifications(raw, request, seen, fetch)
        return {
            "contractVersion": 1, "promptVersion": PROMPT_VERSION,
            "generatedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "disclaimer": DISCLAIMER, "notes": notes, "identified": identified,
        }


def get_notes(request: Mapping[str, Any], researcher: Any, cache: Any) -> tuple[dict[str, Any], bool]:
    """Cached result when available. Returns (body, fromCache). Raises NotesError."""
    if researcher is None:
        raise NotesError("not_configured")
    key = cache_key(request)
    hit = cache.get(key) if cache is not None else None
    if hit is not None:
        return hit, True
    body = researcher.research(request)
    if cache is not None:
        cache.put(key, body)
    return body, False
