"""Find a product photo for each verified catalog product, show it to a person, then save only approved links.

Photos are looked up once, here, and stored as an optional `image_url` on the product, so the app
never searches for images itself. Two safe steps:

  python -m Backend.agent.fetch_product_images propose [--limit N] [--ids a,b] [--out FILE]
      Reads each verified product's own source page, finds its main photo (the page's `og:image`),
      checks the link really is a small image, writes FILE (JSON) and an HTML preview next to it.
      Nothing in the database changes.

      Products imported from Open Beauty Facts (ids starting `obf-`) whose own page gives no photo
      fall back to Open Beauty Facts' front photo for that barcode (free licence, credit required).

  python -m Backend.agent.fetch_product_images apply --file FILE (--all [--skip id1,id2] | --approve id1,id2)
      Saves `image_url` for the approved products only. Writes a backup of the previous values first
      and refuses a product that changed since the proposal.

  python -m Backend.agent.fetch_product_images import --file LINKS.csv [--trust-links]
      Saves many hand-collected links at once from a CSV with the columns `id,image_url` (other columns
      are ignored; blank image_url rows are skipped). Each link must be plain https and, unless
      --trust-links is given, must load as an image. Uses one backup for the whole batch.

  python -m Backend.agent.fetch_product_images walk
      Easiest way to fill the gaps: steps through every verified product that still has no photo, opens
      its page, and waits for you to paste "Copy Image Address" (Enter skips, q quits).

  python -m Backend.agent.fetch_product_images set --id PRODUCT_ID --url IMAGE_URL
      For a product the tool could not reach (many shops block scripts): open the product page in your
      browser, right-click the photo, "Copy Image Address", and paste it here. The link is checked to be
      a real image, then saved the same careful way.

Photos come from the retailer or brand page the product was verified against. They belong to that
site; this tool only stores the link and the app loads it from there.
"""
from __future__ import annotations

import argparse
import html
import json
import re
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlparse
from urllib.request import Request

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from Backend.agent.timeouts import PAGE_FETCH_SECONDS  # noqa: E402
from Backend.agent.verify_product_lists import (  # noqa: E402
    _CheckedRedirects,
    _PublicHTTPSHandler,
    _check_url,
    _connect,
)

VERIFIED_KINDS = ("manually_verified", "agent_found_human_approved")
MAX_PAGE_BYTES = 1_500_000
MAX_IMAGE_BYTES = 3_000_000
SKIP_WORDS = ("logo", "placeholder", "default", "no-image", "noimage", "coming-soon", "sprite", "favicon")

Fetch = Callable[[str], tuple[bytes, str]]  # url -> (body, content type)


# ----------------------------------------------------------------------------- pure helpers

_META = re.compile(r"(?is)<meta\b[^>]*>")
_ATTR = re.compile(r"""(?is)([a-z_:\-]+)\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))""")


def _attrs(tag: str) -> dict[str, str]:
    found = {}
    for match in _ATTR.finditer(tag):
        found[match.group(1).lower()] = html.unescape(match.group(3) or match.group(4) or match.group(5) or "")
    return found


def candidate_images(page_html: str, page_url: str) -> list[str]:
    """Absolute https image links the page advertises as its main picture, best first."""
    ranked: list[tuple[int, str]] = []
    for tag in _META.findall(page_html):
        attrs = _attrs(tag)
        key = (attrs.get("property") or attrs.get("name") or "").lower()
        value = (attrs.get("content") or "").strip()
        rank = {"og:image:secure_url": 0, "og:image": 1, "twitter:image": 2, "twitter:image:src": 2}.get(key)
        if rank is not None and value:
            ranked.append((rank, value))
    for block in re.findall(r'(?is)<script[^>]+application/ld\+json[^>]*>(.*?)</script>', page_html):
        try:
            data = json.loads(block)
        except ValueError:
            continue
        for item in data if isinstance(data, list) else [data]:
            image = item.get("image") if isinstance(item, dict) else None
            if isinstance(image, list) and image:
                image = image[0]
            if isinstance(image, dict):
                image = image.get("url")
            if isinstance(image, str) and image.strip():
                ranked.append((3, image.strip()))
    urls, seen = [], set()
    for _, value in sorted(ranked, key=lambda pair: pair[0]):
        absolute = urljoin(page_url, value)
        parsed = urlparse(absolute)
        if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
            continue
        if any(word in absolute.lower() for word in SKIP_WORDS) or absolute in seen:
            continue
        seen.add(absolute)
        urls.append(absolute)
    return urls


def _usable_image(url: str, fetch: Fetch) -> int | None:
    try:
        data, content_type = fetch(url)
    except (ValueError, OSError):
        return None
    if content_type.lower().startswith("image/") and 0 < len(data) <= MAX_IMAGE_BYTES:
        return len(data)
    return None


OBF_API = "https://world.openbeautyfacts.org/api/v2/product/{barcode}.json?fields=image_front_url"


def open_beauty_facts_image(product: dict[str, Any], fetch: Fetch) -> str | None:
    """Front photo for an `obf-<barcode>` product from Open Beauty Facts, if it has a usable one."""
    barcode = product["id"].removeprefix("obf-") if product["id"].startswith("obf-") else ""
    if not barcode.isdecimal():
        return None
    try:
        body, _ = fetch(OBF_API.format(barcode=barcode))
        url = (json.loads(body).get("product") or {}).get("image_front_url")
    except (ValueError, OSError, AttributeError):
        return None
    parsed = urlparse(url) if isinstance(url, str) else None
    if not parsed or parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
        return None
    return url if _usable_image(url, fetch) else None


def propose_image(product: dict[str, Any], fetch: Fetch, *, use_open_beauty_facts: bool = True) -> dict[str, Any]:
    """Look at the product's source page and return a proposal (never raises for page problems)."""
    base = {"productID": product["id"], "name": product.get("name"), "brand": product.get("brand"),
            "sourceUrl": product.get("source_url"), "imageUrl": None}
    result = _from_page(product, base, fetch)
    if result["verdict"] != "image-found" and use_open_beauty_facts:
        if url := open_beauty_facts_image(product, fetch):
            return {**base, "imageUrl": url, "verdict": "image-found", "imageSource": "open-beauty-facts"}
    return result


def _from_page(product: dict[str, Any], base: dict[str, Any], fetch: Fetch) -> dict[str, Any]:
    try:
        body, _ = fetch(product["source_url"])
    except (ValueError, OSError) as error:
        return {**base, "verdict": "no-page", "reason": str(error)}
    page = body.decode("utf-8", "replace")
    candidates = candidate_images(page, product["source_url"])
    if not candidates:
        return {**base, "verdict": "no-image", "reason": "the page names no main image"}
    for url in candidates[:3]:
        if (size := _usable_image(url, fetch)) is not None:
            return {**base, "imageUrl": url, "verdict": "image-found", "bytes": size, "imageSource": "product-page"}
    return {**base, "verdict": "no-image", "reason": "none of the advertised links was a usable image"}


# ----------------------------------------------------------------------------- network

def make_fetch(timeout: float = PAGE_FETCH_SECONDS) -> Fetch:
    """Fetch with the same public-address and https-only checks the list verifier uses."""
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), _PublicHTTPSHandler(), _CheckedRedirects(None)
    )

    def fetch(url: str) -> tuple[bytes, str]:
        _check_url(url, None)
        request = Request(url, headers={"User-Agent": "Mozilla/5.0 (Aesthelity product images)"})
        try:
            with opener.open(request, timeout=timeout) as response:
                limit = MAX_IMAGE_BYTES if response.headers.get_content_type().startswith("image/") else MAX_PAGE_BYTES
                return response.read(limit + 1)[:limit], response.headers.get_content_type()
        except ValueError:
            raise
        except (HTTPError, URLError, TimeoutError, OSError) as error:
            reason = getattr(error, "reason", error)
            raise ValueError(f"could not fetch ({error})" if not isinstance(reason, ValueError) else str(reason)) from None

    return fetch


# ----------------------------------------------------------------------------- database steps

def verified_without_image(db: Any, ids: set[str] | None = None) -> list[dict[str, Any]]:
    products = []
    for document in db.collection("products").stream():
        data = document.to_dict() or {}
        data["id"] = document.id
        if ids is not None and document.id not in ids:
            continue
        provenance = data.get("provenance") or {}
        if (data.get("is_fictional") is False and data.get("ingredient_list_status") == "complete"
                and provenance.get("kind") in VERIFIED_KINDS
                and str(data.get("source_url", "")).startswith("https://") and not data.get("image_url")):
            products.append(data)
    return sorted(products, key=lambda p: p["id"])


def write_preview(proposals: list[dict[str, Any]], path: Path) -> None:
    rows = []
    for item in proposals:
        if item.get("imageUrl"):
            picture = f'<img src="{html.escape(item["imageUrl"])}" width="120" style="object-fit:contain">'
        else:
            picture = f'<em>{html.escape(item["verdict"])}</em>'
        source = f" · {html.escape(item['imageSource'])}" if item.get("imageSource") else ""
        rows.append(f"<tr><td>{picture}</td><td><b>{html.escape(str(item['brand']))}</b><br>"
                    f"{html.escape(str(item['name']))}<br><code>{html.escape(item['productID'])}</code>{source}</td></tr>")
    path.write_text("<!doctype html><meta charset=utf-8><title>Product image proposals</title>"
                    "<table cellpadding=8>" + "".join(rows) + "</table>", encoding="utf-8")


def run_propose(db: Any, fetch: Fetch, *, limit: int, ids: set[str] | None, out: Path) -> list[dict[str, Any]]:
    products = verified_without_image(db, ids)[:limit]
    proposals = []
    for number, product in enumerate(products, 1):
        proposal = propose_image(product, fetch)
        proposals.append(proposal)
        print(f"[{number}/{len(products)}] {product['id']}: {proposal['verdict']}")
    out.write_text(json.dumps(proposals, indent=2, ensure_ascii=False), encoding="utf-8")
    preview = out.with_suffix(".html")
    write_preview(proposals, preview)
    found = sum(1 for p in proposals if p["verdict"] == "image-found")
    print(f"\n{found} of {len(proposals)} have an image. Open {preview} in a browser to look at them.")
    print(f"Proposals saved to {out}. Nothing was written to the database.")
    return proposals


def run_apply(db: Any, proposals: list[dict[str, Any]], *, approve: set[str] | None, all_found: bool,
              backup: Path, skip: set[str] | None = None) -> list[str]:
    chosen = [p for p in proposals if p.get("verdict") == "image-found" and p["productID"] not in (skip or set())
              and (all_found or (approve and p["productID"] in approve))]
    if not chosen:
        print("Nothing to apply: no image-found proposal was approved.")
        return []
    originals, versions = {}, {}
    for proposal in chosen:
        reference = db.collection("products").document(proposal["productID"])
        current = reference.get()
        original = current.to_dict() if current.exists else None
        if (original is None or original.get("source_url") != proposal["sourceUrl"]
                or original.get("is_fictional") is not False):
            print(f"Skip {proposal['productID']}: record changed since review.")
            continue
        originals[proposal["productID"]] = {"image_url": original.get("image_url")}
        versions[proposal["productID"]] = getattr(current, "update_time", None)
    if not originals:
        return []
    with backup.open("x", encoding="utf-8") as backup_file:
        json.dump(originals, backup_file, indent=2)
    saved = []
    for proposal in chosen:
        pid = proposal["productID"]
        if pid not in originals:
            continue
        reference = db.collection("products").document(pid)
        if versions[pid] is not None:
            from google.cloud.firestore_v1 import LastUpdateOption
            reference.update({"image_url": proposal["imageUrl"]}, option=LastUpdateOption(versions[pid]))
        else:
            reference.update({"image_url": proposal["imageUrl"]})
        saved.append(pid)
        print(f"Saved image for {pid}")
    print(f"Backup of the previous values: {backup}")
    return saved


def run_set(db: Any, fetch: Fetch, product_id: str, url: str) -> list[str]:
    """Save a link a person copied from the product page, after checking it is a real https image."""
    parsed = urlparse(url)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
        print("That is not a plain https link. Use Copy Image Address on the photo.")
        return []
    current = db.collection("products").document(product_id).get()
    original = current.to_dict() if current.exists else None
    if not original or original.get("is_fictional") is not False:
        print(f"{product_id} is not a real product in the database.")
        return []
    if _usable_image(url, fetch) is None:
        print("That link did not load as an image (or is larger than 3 MB). Nothing was saved.")
        return []
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    proposal = {"productID": product_id, "verdict": "image-found", "imageUrl": url,
                "sourceUrl": original.get("source_url")}
    return run_apply(db, [proposal], approve={product_id}, all_found=False,
                     backup=Path(f"product_image_backup_{stamp}_{product_id[:40]}.json"))


def run_import(db: Any, fetch: Fetch, rows: list[dict[str, str]], *, trust_links: bool, backup: Path) -> list[str]:
    proposals, problems = [], []
    for row in rows:
        product_id, url = (row.get("id") or "").strip(), (row.get("image_url") or "").strip().strip('"')
        if not product_id or not url:
            continue
        parsed = urlparse(url)
        if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password or len(url) > 2000:
            problems.append((product_id, "not a plain https link"))
            continue
        if not trust_links and _usable_image(url, fetch) is None:
            problems.append((product_id, "did not load as an image (try --trust-links if you checked it in a browser)"))
            continue
        document = db.collection("products").document(product_id).get()
        data = document.to_dict() if document.exists else None
        if not data or data.get("is_fictional") is not False:
            problems.append((product_id, "not a real product in the database"))
            continue
        proposals.append({"productID": product_id, "verdict": "image-found", "imageUrl": url,
                          "sourceUrl": data.get("source_url")})
    for product_id, reason in problems:
        print(f"Skip {product_id}: {reason}")
    if not proposals:
        print("No usable links found.")
        return []
    return run_apply(db, proposals, approve=None, all_found=True, backup=backup)


def run_walk(db: Any, fetch: Fetch, *, ask: Callable[[str], str] = input,
             show: Callable[[str], Any] | None = None, ids: set[str] | None = None) -> list[str]:
    """Go through verified products that still have no photo, one at a time.

    For each one it prints the name and its page (and opens it in the browser if `show` is given); the
    person pastes "Copy Image Address", or presses Enter to skip, or types q to stop.
    """
    todo = verified_without_image(db, ids)
    print(f"{len(todo)} verified products have no photo yet.\n")
    saved: list[str] = []
    for number, item in enumerate(todo, 1):
        print(f"[{number}/{len(todo)}] {item.get('brand')} - {item.get('name')}")
        print(f"    id:   {item['id']}")
        print(f"    page: {item['source_url']}")
        if show:
            show(item["source_url"])
        while True:
            answer = ask("    Paste image address (Enter = skip, q = quit): ").strip().strip('"').strip("'")
            if answer.lower() == "q":
                print(f"Stopped. Saved {len(saved)} this time.")
                return saved
            if not answer:
                break
            if run_set(db, fetch, item["id"], answer):
                saved.append(item["id"])
                break
            print("    Try again, or press Enter to skip.")
        print()
    print(f"Done. Saved {len(saved)} this time.")
    return saved


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    propose = sub.add_parser("propose")
    propose.add_argument("--limit", type=int, default=100)
    propose.add_argument("--ids")
    propose.add_argument("--out", default="product_image_proposals.json")
    setter = sub.add_parser("set")
    setter.add_argument("--id", required=True)
    setter.add_argument("--url", required=True)
    bulk = sub.add_parser("import", help="save many hand-collected links from a CSV (id,image_url)")
    bulk.add_argument("--file", required=True)
    bulk.add_argument("--trust-links", action="store_true",
                      help="skip the check that each link loads as an image (https is still required)")
    walk = sub.add_parser("walk", help="step through products with no photo and paste image addresses")
    walk.add_argument("--no-open", action="store_true", help="do not open each page in the browser")
    walk.add_argument("--ids")
    apply = sub.add_parser("apply")
    apply.add_argument("--file", required=True)
    apply.add_argument("--skip", help="comma-separated product ids to leave out of --all")
    group = apply.add_mutually_exclusive_group(required=True)
    group.add_argument("--all", action="store_true", dest="all_found")
    group.add_argument("--approve")
    args = parser.parse_args(argv)

    _, db = _connect()
    if args.command == "propose":
        ids = {i.strip() for i in args.ids.split(",") if i.strip()} if args.ids else None
        run_propose(db, make_fetch(), limit=args.limit, ids=ids, out=Path(args.out))
    elif args.command == "import":
        import csv
        with open(args.file, newline="", encoding="utf-8") as handle:
            rows = list(csv.DictReader(handle))
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        run_import(db, make_fetch(), rows, trust_links=args.trust_links,
                   backup=Path(f"product_image_backup_{stamp}_import.json"))
    elif args.command == "walk":
        import webbrowser
        ids = {i.strip() for i in args.ids.split(",") if i.strip()} if args.ids else None
        run_walk(db, make_fetch(), show=None if args.no_open else webbrowser.open, ids=ids)
    elif args.command == "set":
        run_set(db, make_fetch(), args.id, args.url)
    else:
        proposals = json.loads(Path(args.file).read_text(encoding="utf-8"))
        approve = {i.strip() for i in args.approve.split(",") if i.strip()} if args.approve else None
        skip = {i.strip() for i in args.skip.split(",") if i.strip()} if args.skip else None
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        run_apply(db, proposals, approve=approve, all_found=args.all_found, skip=skip,
                  backup=Path(f"product_image_backup_{stamp}.json"))


if __name__ == "__main__":
    main()
