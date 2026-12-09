"""Find and verify full ingredient lists for catalog products marked partial or unavailable.

Why: a product whose list is "partial" or "unavailable" can never get a clean analysis
result, because a missing ingredient could be the one that conflicts. The AI agent cannot
fix that by guessing. What it can do is look the product up and bring back the real list
from a source a person can check. This script does that in three safe steps.

  status    Read-only. Counts products by list status and lists the incomplete ones.
  propose   For incomplete, non-fictional products: an AI agent searches the web for the
            product's full ingredient list and returns the list, the page URL and a quote.
            Then THIS SCRIPT (not the model) fetches that page and checks that every
            ingredient really appears on it, and that nothing already stored contradicts
            it. Results go to a review file. Nothing is written to Firestore.
  apply     After a person reads the review file, write the approved products to Firestore
            (full list, status "complete", source link, date, how it was verified) and save
            a backup of the old values first. Needs --yes.

Examples (from the repo root, with the same environment as the API):

  python Backend/agent/verify_product_lists.py status
  python Backend/agent/verify_product_lists.py propose --ids obf-ID1,obf-ID2 --out product_list_proposals.json
  python Backend/agent/verify_product_lists.py apply --proposals product_list_proposals.json --approve-all-verified --yes

Uses ANTHROPIC_API_KEY. Web search must be enabled for your organization in the Claude
Console. Model: ANTHROPIC_VERIFY_MODEL (default claude-sonnet-5-5). Web search costs
extra per search, so start with a small --limit.
"""

from __future__ import annotations

import argparse
import html
import http.client
import ipaddress
import json
import os
import re
import socket
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.parse import urlparse
from urllib.request import Request, urlopen

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from Backend.agent.ai_normalization import load_backend_env  # noqa: E402
from Backend.agent.timeouts import PAGE_FETCH_SECONDS  # noqa: E402
from Backend.ingredient_catalog import _PARENTHETICAL, _PARENTHETICAL_INNER, name_key  # noqa: E402

API_URL = "https://api.anthropic.com/v1/messages"
API_VERSION = "2023-06-01"
DEFAULT_MODEL = "claude-sonnet-5-5"
WEB_SEARCH_TOOL = "web_search_20250305"
MAX_TURNS = 6
MAX_PAGE_BYTES = 3_000_000
MIN_INGREDIENTS = 3
VERIFIED_KIND = "agent_found_human_approved"

PROMPT = (
    "You verify skincare product ingredient lists. You are given one product (brand, name, "
    "category) and the ingredients we already have for it, which may be incomplete. Use web "
    "search to find the product's FULL ingredient (INCI) list on the brand's own website "
    "first, then a major retailer. Only report a list if the page is for this exact product "
    "(same brand, same name, same variant and market) and shows the whole list. Copy the "
    "ingredients exactly as written, in label order, without translating, adding or "
    "dropping any. Do not use your memory for the list; it must come from a page you found. "
    "Put the page URL in sourceUrl and a short verbatim excerpt of the list in quote. If you "
    "cannot find a full list for this exact product, set found to false. Finish by calling "
    "the report_ingredient_list tool."
)

REPORT_TOOL = {
    "name": "report_ingredient_list",
    "description": "Report what you found for this product.",
    "input_schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "found": {"type": "boolean"},
            "ingredients": {"type": "array", "items": {"type": "string"}},
            "sourceUrl": {"type": ["string", "null"]},
            "sourceKind": {"type": "string", "enum": ["brand", "retailer", "database", "other", "none"]},
            "quote": {"type": ["string", "null"]},
            "notes": {"type": ["string", "null"]},
        },
        "required": ["found", "ingredients", "sourceUrl", "sourceKind", "quote", "notes"],
    },
}

Post = Callable[[dict[str, Any]], dict[str, Any]]
Fetch = Callable[[str], str]


# ----------------------------------------------------------------------------- HTTP

def make_post(api_key: str, *, timeout: float = 120.0) -> Post:
    def post(body: dict[str, Any]) -> dict[str, Any]:
        request = Request(
            API_URL,
            data=json.dumps(body).encode("utf-8"),
            method="POST",
            headers={"x-api-key": api_key, "anthropic-version": API_VERSION, "content-type": "application/json"},
        )
        try:
            with urlopen(request, timeout=timeout) as response:
                return json.loads(response.read(20_000_000))
        except HTTPError as error:
            detail = error.read(2000).decode("utf-8", "replace")
            raise RuntimeError(f"Anthropic API error {error.code}: {detail}") from None
        except (URLError, TimeoutError, OSError) as error:
            raise RuntimeError(f"Could not reach the Anthropic API: {error}") from None

    return post


MAX_REDIRECTS = 3


def _public_address(host: str, port: int) -> str:
    """The IP address to connect to for `host`, or ValueError if any address it resolves to is not public.

    Blocks private networks, loopback, link-local (including cloud metadata addresses) and reserved
    ranges, so a page URL can never be used to reach something inside our own network.
    """
    try:
        found = {item[4][0] for item in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)}
    except OSError:
        raise ValueError("the page's address could not be looked up") from None
    if not found:
        raise ValueError("the page's address could not be looked up")
    for address in found:
        try:
            public = ipaddress.ip_address(address.split("%")[0]).is_global
        except ValueError:
            public = False
        if not public:
            raise ValueError("the page is not on a public address")
    return sorted(found)[0]


class _PublicHTTPSConnection(http.client.HTTPSConnection):
    """Checks the address and connects to that same address, so the check cannot be sidestepped."""

    def connect(self) -> None:
        address = _public_address(self.host, self.port)
        sock = socket.create_connection((address, self.port), self.timeout, self.source_address)
        self.sock = self._context.wrap_socket(sock, server_hostname=self.host)


class _PublicHTTPSHandler(urllib.request.HTTPSHandler):
    def https_open(self, req: Any) -> Any:
        return self.do_open(_PublicHTTPSConnection, req)


class _CheckedRedirects(urllib.request.HTTPRedirectHandler):
    """Follow a few redirects, but only to https pages that pass the same checks as the first URL."""

    max_redirections = MAX_REDIRECTS

    def __init__(self, allowed_domains: list[str] | None) -> None:
        self.allowed_domains = allowed_domains

    def redirect_request(self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> Any:
        _check_url(newurl, self.allowed_domains)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _host_allowed(host: str, allowed_domains: list[str] | None) -> bool:
    if allowed_domains is None:
        return True
    host = host.lower().rstrip(".")
    return any(host == d.lower() or host.endswith("." + d.lower()) for d in allowed_domains)


def _check_url(url: str, allowed_domains: list[str] | None) -> None:
    parsed = urlparse(url)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError("source URL must be https")
    if parsed.username or parsed.password:
        raise ValueError("source URL cannot carry a login")
    if not _host_allowed(parsed.hostname, allowed_domains):
        raise ValueError("the page is not on an allowed website")


def fetch_page_text(url: str, *, timeout: float = PAGE_FETCH_SECONDS, allowed_domains: list[str] | None = None) -> str:
    """Plain text of a public https page. Raises ValueError for anything else.

    The page must be https on a public address (never a private, loopback or link-local one).
    Up to three redirects are followed, and every hop must pass the same checks. When
    `allowed_domains` is given, the page and every redirect must be on one of those sites.
    """
    _check_url(url, allowed_domains)
    # No proxies: the address check must apply to the real destination, not to a proxy.
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), _PublicHTTPSHandler(), _CheckedRedirects(allowed_domains)
    )
    request = Request(url, headers={"User-Agent": "Mozilla/5.0 (Aesthelity list verification)"})
    try:
        with opener.open(request, timeout=timeout) as response:
            raw = response.read(MAX_PAGE_BYTES + 1)
            charset = response.headers.get_content_charset() or "utf-8"
    except ValueError:
        raise
    except (HTTPError, URLError, TimeoutError, OSError) as error:
        reason = getattr(error, "reason", error)
        if isinstance(reason, ValueError):
            raise reason from None
        raise ValueError(f"could not fetch the page ({error})") from None
    if len(raw) > MAX_PAGE_BYTES:
        raw = raw[:MAX_PAGE_BYTES]
    text = raw.decode(charset, "replace")
    text = re.sub(r"(?is)<(script|style|noscript)[^>]*>.*?</\1>", " ", text)
    text = re.sub(r"(?s)<[^>]+>", " ", text)
    return html.unescape(text)


# ----------------------------------------------------------------------------- agent

def research(product: dict[str, Any], post: Post, *, model: str | None = None) -> dict[str, Any] | None:
    """Ask the model to find and report a full list. Returns the tool input, or None."""
    model = model or os.environ.get("ANTHROPIC_VERIFY_MODEL") or DEFAULT_MODEL
    tool_type = os.environ.get("ANTHROPIC_WEB_SEARCH_TOOL") or WEB_SEARCH_TOOL
    facts = {
        "brand": product.get("brand"),
        "name": product.get("name"),
        "category": product.get("category"),
        "ingredientsWeHave": product.get("ingredients") or [],
    }
    messages: list[dict[str, Any]] = [{"role": "user", "content": json.dumps(facts, ensure_ascii=False)}]
    tools = [{"type": tool_type, "name": "web_search", "max_uses": 4}, REPORT_TOOL]
    nudged = False
    for _ in range(MAX_TURNS):
        envelope = post({
            "model": model, "max_tokens": 4096, "system": PROMPT,
            "messages": messages, "tools": tools, "tool_choice": {"type": "auto"},
        })
        content = envelope.get("content") or []
        for block in content:
            if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") == REPORT_TOOL["name"]:
                result = block.get("input")
                return result if isinstance(result, dict) else None
        stop = envelope.get("stop_reason")
        if stop == "pause_turn":
            messages.append({"role": "assistant", "content": content})
            continue
        if stop == "end_turn" and not nudged:
            nudged = True
            messages.append({"role": "assistant", "content": content})
            messages.append({"role": "user", "content": "Now call report_ingredient_list with what you found."})
            continue
        return None
    return None


# ----------------------------------------------------------------------------- checks

def _variants(name: str) -> set[str]:
    """The name, the name without "(common name)", and the common name alone."""
    inner = " ".join(_PARENTHETICAL_INNER.findall(name))
    return {name_key(name), name_key(_PARENTHETICAL.sub(" ", name)), name_key(inner)} - {""}


def _keys(names: list[str]) -> set[str]:
    keys: set[str] = set()
    for name in names:
        keys |= _variants(name)
    return keys


def missing_from_page(ingredients: list[str], page_text: str) -> list[str]:
    """Ingredients whose normalized name does not appear in the page text."""
    haystack = f" {name_key(page_text)} "
    missing = []
    for name in ingredients:
        if not any(f" {key} " in haystack for key in _variants(name)):
            missing.append(name)
    return missing


def stored_conflicts(stored: list[str], found: list[str]) -> list[str]:
    """Stored ingredients that the found list does not contain (a sign it is another formulation)."""
    found_keys = _keys(found)
    return [name for name in stored if not _variants(name) & found_keys]


def decide(product: dict[str, Any], report: dict[str, Any] | None, fetch: Fetch) -> dict[str, Any]:
    """Turn one agent report into a reviewable proposal. The verdict never comes from the model."""
    base = {
        "productID": product["id"], "brand": product.get("brand"), "name": product.get("name"),
        "storedStatus": product.get("ingredient_list_status"), "storedIngredients": product.get("ingredients") or [],
    }
    if product.get("_snapshotUpdateTime"):
        base["snapshotUpdateTime"] = product["_snapshotUpdateTime"]
    if not report or report.get("found") is not True:
        return {**base, "verdict": "not-found", "reasons": [(report or {}).get("notes") or "no full list found"]}
    found = [i.strip() for i in report.get("ingredients", []) if isinstance(i, str) and i.strip()]
    url = report.get("sourceUrl")
    proposal = {**base, "foundIngredients": found, "sourceUrl": url, "sourceKind": report.get("sourceKind"),
                "quote": report.get("quote"), "agentNotes": report.get("notes")}
    reasons: list[str] = []
    if len(found) < MIN_INGREDIENTS:
        reasons.append(f"fewer than {MIN_INGREDIENTS} ingredients reported")
    if not isinstance(url, str):
        reasons.append("no source URL")
    else:
        try:
            page = fetch(url)
        except ValueError as error:
            reasons.append(str(error))
        else:
            absent = missing_from_page(found, page)
            if absent:
                reasons.append(f"{len(absent)} reported ingredient(s) not found on the page: {absent[:5]}")
    conflicts = stored_conflicts(proposal["storedIngredients"], found)
    if conflicts:
        reasons.append(f"stored ingredients not in the found list (maybe a different formulation): {conflicts[:5]}")
    if reasons:
        return {**proposal, "verdict": "needs-review", "reasons": reasons}
    return {**proposal, "verdict": "page-verified", "reasons": []}


# ----------------------------------------------------------------------------- Firestore

def incomplete_products(db: Any, ids: set[str] | None = None) -> list[dict[str, Any]]:
    products = db.collection("products")
    if ids is not None:
        if any(not value or "/" in value or value in {".", ".."} or len(value.encode("utf-8")) > 1500 for value in ids):
            raise ValueError("Each product ID must be a valid single Firestore document ID.")
        documents = (products.document(product_id).get() for product_id in sorted(ids))
    else:
        documents = products.stream()
    rows = []
    for document in documents:
        if not document.exists:
            continue
        data = document.to_dict() or {}
        data["id"] = document.id
        if (updated_at := getattr(document, "update_time", None)) is not None:
            data["_snapshotUpdateTime"] = updated_at.isoformat()
        if data.get("ingredient_list_status") != "complete":
            rows.append(data)
    return sorted(rows, key=lambda row: row["id"])


def print_status(db: Any) -> None:
    counts: dict[str, int] = {}
    for document in db.collection("products").stream():
        status = (document.to_dict() or {}).get("ingredient_list_status")
        counts[str(status)] = counts.get(str(status), 0) + 1
    print("Products by ingredient list status:", counts)
    for row in incomplete_products(db):
        flag = " (fictional demo, skipped)" if row.get("is_fictional") else ""
        print(f"  {row['id']}: {row.get('brand')} / {row.get('name')} [{row.get('ingredient_list_status')}, "
              f"{len(row.get('ingredients') or [])} stored]{flag}")


def run_propose(db: Any, post: Post, fetch: Fetch, *, limit: int, ids: set[str] | None, out: Path) -> list[dict[str, Any]]:
    todo = [row for row in incomplete_products(db, ids) if not row.get("is_fictional")]
    proposals = []
    for row in todo[:limit]:
        print(f"Researching {row['id']} ({row.get('brand')} / {row.get('name')}) ...", flush=True)
        try:
            report = research(row, post)
        except RuntimeError as error:
            print(f"  stopped: {error}")
            break
        proposal = decide(row, report, fetch)
        print(f"  -> {proposal['verdict']}" + (f": {proposal['reasons']}" if proposal["reasons"] else ""))
        proposals.append(proposal)
    out.write_text(json.dumps({"createdAt": _now(), "proposals": proposals}, indent=2, ensure_ascii=False), encoding="utf-8")
    verified = sum(1 for p in proposals if p["verdict"] == "page-verified")
    print(f"\nWrote {len(proposals)} proposals to {out} ({verified} page-verified). Nothing was written to Firestore.")
    print("Open the file, check each sourceUrl and quote, then run the apply step.")
    return proposals


def run_apply(db: Any, proposals: list[dict[str, Any]], *, approve: set[str] | None, all_verified: bool,
              backup: Path) -> list[str]:
    chosen = [p for p in proposals if p.get("verdict") == "page-verified"
              and (all_verified or (approve and p["productID"] in approve))]
    if not chosen:
        print("Nothing to apply: no page-verified proposal was approved.")
        return []
    saved = []
    originals = {}
    snapshot_versions = {}
    for proposal in chosen:
        reference = db.collection("products").document(proposal["productID"])
        current = reference.get()
        if not current.exists:
            print(f"Skip {proposal['productID']}: not in Firestore.")
            continue
        original = current.to_dict() or {}
        updated_at = getattr(current, "update_time", None)
        review_version = proposal.get("snapshotUpdateTime")
        if (original.get("is_fictional") is not False
                or original.get("ingredient_list_status") == "complete"
                or original.get("ingredient_list_status") != proposal.get("storedStatus")
                or (original.get("ingredients") or []) != proposal.get("storedIngredients")
                or original.get("brand") != proposal.get("brand")
                or original.get("name") != proposal.get("name")
                or (review_version and (updated_at is None or updated_at.isoformat() != review_version))):
            print(f"Skip {proposal['productID']}: record changed since review or is not a real incomplete product.")
            continue
        originals[proposal["productID"]] = original
        snapshot_versions[proposal["productID"]] = updated_at
    if not originals:
        return []
    with backup.open("x", encoding="utf-8") as backup_file:
        json.dump(originals, backup_file, indent=2, ensure_ascii=False, default=str)
    today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    for proposal in chosen:
        if proposal["productID"] not in originals:
            continue
        ref = db.collection("products").document(proposal["productID"])
        updates = {
            "ingredients": proposal["foundIngredients"],
            "ingredient_list_status": "complete",
            "source_url": proposal["sourceUrl"],
            "verified_on": today,
            "provenance": {
                "kind": VERIFIED_KIND,
                "verification_method": (
                    "An AI agent found the list on the source page; the page was fetched and every ingredient "
                    "was found on it; a person approved it."
                ),
                "note": f"Source kind: {proposal.get('sourceKind')}. Quote: {str(proposal.get('quote'))[:300]}",
            },
        }
        if (updated_at := snapshot_versions[proposal["productID"]]) is not None:
            from google.cloud.firestore_v1 import LastUpdateOption
            ref.update(updates, option=LastUpdateOption(updated_at))
        else:
            ref.update(updates)
        saved.append(proposal["productID"])
        print(f"Updated {proposal['productID']}")
    print(f"Backup of the previous values: {backup}")
    return saved


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


# ----------------------------------------------------------------------------- CLI

def _connect() -> tuple[Any, Any]:
    import firebase_admin
    from firebase_admin import credentials, firestore

    project_id = os.environ.get("FIREBASE_PROJECT_ID", "aesthelity-2026")
    database_id = os.environ.get("FIRESTORE_DATABASE_ID", "ogdb")
    app = firebase_admin.initialize_app(credentials.ApplicationDefault(), {"projectId": project_id})
    print(f"Target: project={project_id}, database={database_id}")
    return app, firestore.client(app=app, database_id=database_id)


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("status")
    propose = sub.add_parser("propose")
    propose.add_argument("--limit", type=int, default=5)
    propose.add_argument("--ids", help="comma-separated product ids (read only those documents)")
    propose.add_argument("--out", default="product_list_proposals.json")
    apply = sub.add_parser("apply")
    apply.add_argument("--proposals", required=True)
    apply.add_argument("--approve", default="", help="comma-separated product ids")
    apply.add_argument("--approve-all-verified", action="store_true")
    apply.add_argument("--yes", action="store_true")
    args = parser.parse_args(argv)

    load_backend_env()
    app, db = _connect()
    import firebase_admin

    try:
        if args.command == "status":
            print_status(db)
        elif args.command == "propose":
            key = os.environ.get("ANTHROPIC_API_KEY", "")
            if not key:
                raise SystemExit("ANTHROPIC_API_KEY is not set.")
            ids = None if args.ids is None else {i.strip() for i in args.ids.split(",") if i.strip()}
            if ids == set():
                parser.error("--ids must contain at least one product ID")
            run_propose(db, make_post(key), fetch_page_text, limit=max(1, args.limit), ids=ids, out=Path(args.out))
        else:
            if not args.yes:
                raise SystemExit("Add --yes to write to Firestore. Review the proposals file first.")
            data = json.loads(Path(args.proposals).read_text(encoding="utf-8"))
            approve = {i.strip() for i in args.approve.split(",") if i.strip()} or None
            stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
            run_apply(db, data["proposals"], approve=approve, all_verified=args.approve_all_verified,
                      backup=Path(f"product_list_backup_{stamp}.json"))
    finally:
        firebase_admin.delete_app(app)


if __name__ == "__main__":
    main()
