"""Read-only report: which ingredient names on our products does the system not recognize yet?

It looks at the ingredient lists on every product in Firestore, runs each distinct name
through the same matching the app uses, and shows how many names fall in each group:

  confirmed   in the approved list (the rules can use it)
  recognized  on the full official list but not approved (fine for the recognized tier)
  ambiguous   could mean several ingredients, like "Vitamin C" (a person decides)
  fixable     not recognized as written, but one safe cleanup makes it match an official name
              exactly (a comma split in two, a percentage, accents, a heading stuck on, two
              names joined with a slash or "and", different spacing or hyphens...)
  suggested   still not recognized, but very close to one official name (a likely misspelling).
              These are suggestions for a person to review. Nothing is saved from them.
  unmatched   nothing close. These are the names worth a closer look.

It never writes anything. Run it from the repo root:

    python -m Backend.agent.unmatched_report
    python -m Backend.agent.unmatched_report --top 50 --csv unmatched.csv
    python -m Backend.agent.unmatched_report --products-json path/to/products.json   (no Firestore)
"""

from __future__ import annotations

import argparse
import csv
import difflib
import json
import os
import re
from collections import Counter, defaultdict
from collections.abc import Iterable, Mapping
from pathlib import Path
from typing import Any

from Backend.ingredient_catalog import MAX_RESOLVE_TEXTS, MAX_TEXT_LENGTH, name_key, resolve_ingredient_texts
from Backend.ingredient_cleanup import _squash, cleanup_candidates, prepare, split_parts  # noqa: F401

GROUPS = ("confirmed", "recognized", "ambiguous", "fixable", "suggested", "unmatched")
_GROUP_FOR_MAPPING = {"confirmed": "confirmed", "uncertain": "recognized", "ambiguous": "ambiguous"}
_GOOD = ("confirmed", "uncertain")

SUGGEST_CUTOFF = 0.85
SUGGEST_MIN_LENGTH = 6
_CI_NUMBER = re.compile(r"(?i)ci\s*\d{5}")


def _texts(product: Mapping[str, Any]) -> list[str]:
    found = []
    for item in product.get("ingredients") or []:
        if isinstance(item, Mapping):
            text = item.get("originalText") or item.get("name")
        else:
            text = item
        if isinstance(text, str) and name_key(text) and len(text) <= MAX_TEXT_LENGTH:
            found.append(text.strip())
    return found


def products_from_firestore(db: Any) -> list[dict[str, Any]]:
    rows = []
    for document in db.collection("products").stream():
        data = document.to_dict() or {}
        data["id"] = document.id
        rows.append(data)
    return rows


def products_from_json(path: str | Path) -> list[dict[str, Any]]:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    return list(data["products"] if isinstance(data, dict) else data)


class _Officials:
    """Official names by their squashed spelling, for spacing-insensitive and close matching."""

    def __init__(self, reference: Any):
        self.by_squash: dict[str, set[str]] = defaultdict(set)
        for key, ingredient_id in getattr(reference, "owner", {}).items():
            self.by_squash[_squash(key)].add(ingredient_id)
        self.by_first: dict[str, list[str]] = defaultdict(list)
        for squashed in self.by_squash:
            if squashed:
                self.by_first[squashed[0]].append(squashed)
        self.records = getattr(reference, "records", {})

    def official_name(self, ingredient_id: str) -> str:
        record = self.records.get(ingredient_id) or {}
        return str(record.get("name") or record.get("canonicalName") or ingredient_id)

    def exact(self, text: str) -> str | None:
        ids = self.by_squash.get(_squash(text), set())
        return next(iter(ids)) if len(ids) == 1 else None

    def close(self, text: str) -> tuple[str, float] | None:
        query = _squash(text)
        if len(query) < SUGGEST_MIN_LENGTH:
            return None
        pool = [c for c in self.by_first.get(query[0], []) if abs(len(c) - len(query)) <= 3]
        matches = difflib.get_close_matches(query, pool, n=2, cutoff=SUGGEST_CUTOFF)
        if not matches:
            return None
        scores = [difflib.SequenceMatcher(None, query, m).ratio() for m in matches]
        ids = self.by_squash[matches[0]]
        if len(ids) != 1 or (len(matches) > 1 and abs(scores[0] - scores[1]) < 0.01):
            return None  # not clearly one ingredient
        return next(iter(ids)), scores[0]


def _resolve(
    texts: list[str], approved_catalog: Mapping[str, Any], reference: Any, *, app_cleanup: bool = False
) -> list[Mapping[str, Any]]:
    """Match names the way the app does. The app's own name cleanup is switched off while measuring,
    so the report can show what each cleanup finds, unless `app_cleanup` asks for the app as it is."""
    previous = os.environ.get("AESTHELITY_NAME_CLEANUP")
    os.environ["AESTHELITY_NAME_CLEANUP"] = "1" if app_cleanup else "0"
    try:
        rows: list[Mapping[str, Any]] = []
        for start in range(0, len(texts), MAX_RESOLVE_TEXTS):
            rows.extend(resolve_ingredient_texts(texts[start:start + MAX_RESOLVE_TEXTS], approved_catalog, reference))
        return rows
    finally:
        if previous is None:
            os.environ.pop("AESTHELITY_NAME_CLEANUP", None)
        else:
            os.environ["AESTHELITY_NAME_CLEANUP"] = previous


def build_report(
    products: Iterable[Mapping[str, Any]], approved_catalog: Mapping[str, Any], reference: Any, *, suggest_min_products: int = 2
) -> dict[str, Any]:
    """Group every distinct name (case and punctuation ignored) and count the products using it."""
    users: dict[str, set[str]] = defaultdict(set)
    spelling: dict[str, Counter] = defaultdict(Counter)
    for product in products:
        for text in _texts(product):
            key = name_key(text)
            users[key].add(str(product.get("id") or product.get("name") or "?"))
            spelling[key][text] += 1
    keys = sorted(users)
    names = [spelling[key].most_common(1)[0][0] for key in keys]
    rows = _resolve(names, approved_catalog, reference)
    groups: dict[str, list[dict[str, Any]]] = {group: [] for group in GROUPS}
    pending: list[dict[str, Any]] = []
    for key, name, row in zip(keys, names, rows):
        group = _GROUP_FOR_MAPPING.get(row.get("mapping"), "unmatched")
        item = {"name": name, "products": len(users[key]), "matchedTo": row.get("ingredientID") or row.get("suggestedID")}
        if group in ("ambiguous", "unmatched"):
            pending.append({"group": group, "item": item})
        else:
            groups[group].append(item)

    # Round 1: other readings of the name, each of which must match an official name exactly.
    attempts = [(entry, rule, cleaned) for entry in pending for rule, cleaned in cleanup_candidates(entry["item"]["name"])]
    print(f"Trying cleanups on {len(pending)} names that did not match ({len(attempts)} readings)...", flush=True)
    cleaned_rows = _resolve([cleaned for _, _, cleaned in attempts], approved_catalog, reference)
    for (entry, rule, cleaned), row in zip(attempts, cleaned_rows):
        if "fixed" in entry or row.get("mapping") not in _GOOD:
            continue
        if entry["group"] == "ambiguous" and not _CI_NUMBER.fullmatch(cleaned.strip()):
            continue  # a name the team marked ambiguous is only settled by a specific CI number
        entry["fixed"] = {**entry["item"], "cleanedTo": cleaned, "rule": rule,
                          "matchedTo": row.get("ingredientID") or row.get("suggestedID")}

    # Round 2 (unmatched only): two ingredients in one entry, then different spacing or hyphens.
    officials = _Officials(reference)
    left = [entry for entry in pending if "fixed" not in entry and entry["group"] == "unmatched"]
    split = [(entry, split_parts(entry["item"]["name"])) for entry in left]
    split = [(entry, parts) for entry, parts in split if parts]
    part_rows = _resolve([part for _, parts in split for part in parts], approved_catalog, reference)
    cursor = 0
    for entry, parts in split:
        results = part_rows[cursor:cursor + len(parts)]
        cursor += len(parts)
        if all(row.get("mapping") in _GOOD for row in results):
            entry["fixed"] = {**entry["item"], "cleanedTo": " + ".join(parts), "rule": "two ingredients written as one entry",
                              "matchedTo": ", ".join(str(r.get("ingredientID") or r.get("suggestedID")) for r in results)}
    for entry in left:
        if "fixed" in entry:
            continue
        ingredient_id = officials.exact(prepare(entry["item"]["name"])[0])
        if ingredient_id:
            entry["fixed"] = {**entry["item"], "cleanedTo": officials.official_name(ingredient_id),
                              "rule": "same name with different spacing, hyphens or accents", "matchedTo": ingredient_id}

    # Round 3 (unmatched only): a very close official name is a suggestion, never an answer.
    candidates = [e for e in pending if "fixed" not in e and e["group"] == "unmatched" and e["item"]["products"] >= suggest_min_products]
    print(f"Looking for close matches to {len(candidates)} names used by {suggest_min_products}+ products...", flush=True)
    for entry in candidates:
        found = officials.close(prepare(entry["item"]["name"])[0])
        if found:
            ingredient_id, score = found
            entry["suggested"] = {**entry["item"], "suggestion": officials.official_name(ingredient_id),
                                  "matchedTo": ingredient_id, "score": round(score, 2)}

    fixed_entries = [entry["fixed"] for entry in pending if "fixed" in entry]
    live_rows = _resolve([item["name"] for item in fixed_entries], approved_catalog, reference, app_cleanup=True)
    for item, row in zip(fixed_entries, live_rows):
        item["handledByApp"] = row.get("mapping") in _GOOD  # the app's stricter version of the cleanup already does it
    for entry in pending:
        if "fixed" in entry:
            groups["fixable"].append(entry["fixed"])
        elif "suggested" in entry:
            groups["suggested"].append(entry["suggested"])
        else:
            groups[entry["group"]].append(entry["item"])
    for items in groups.values():
        items.sort(key=lambda item: (-item["products"], item["name"].lower()))
    return {"distinctNames": len(keys), "groups": groups}


def format_report(report: Mapping[str, Any], top: int = 25) -> str:
    total = report["distinctNames"] or 1
    groups = report["groups"]
    lines = [f"Distinct ingredient names on products: {report['distinctNames']}"]
    for group in GROUPS:
        count = len(groups[group])
        lines.append(f"  {group:<11} {count:>5}  ({count * 100 // total}%)")
    if groups["fixable"]:
        handled = sum(1 for i in groups["fixable"] if i.get("handledByApp"))
        lines.append(f"\nFixable by cleanup: {len(groups['fixable'])} names, {handled} of them already handled by the app itself."
                     f"\nUp to {top} (name as written -> cleaned name [rule] and whether the app handles it):")
        lines.extend(f"  {i['products']:>4} product(s)  {i['name']}  ->  {i['cleanedTo']}  [{i['rule']}]  "
                     f"{'app: yes' if i.get('handledByApp') else 'app: not yet'}" for i in groups["fixable"][:top])
    if groups["suggested"]:
        lines.append(f"\nClose to an official name, up to {top} (a person should confirm each one):")
        lines.extend(f"  {i['products']:>4} product(s)  {i['name']}  ->  {i['suggestion']}  ({int(i['score'] * 100)}% similar)"
                     for i in groups["suggested"][:top])
    if groups["unmatched"]:
        lines.append(f"\nTop unmatched names (by number of products using them), up to {top}:")
        lines.extend(f"  {i['products']:>4} product(s)  {i['name']}" for i in groups["unmatched"][:top])
    if groups["ambiguous"]:
        lines.append("\nStill ambiguous after cleanup (need a person to decide, not an alias):")
        lines.extend(f"  {i['products']:>4} product(s)  {i['name']}" for i in groups["ambiguous"][:top])
    return "\n".join(lines)


def write_csv(report: Mapping[str, Any], path: str | Path) -> None:
    with open(path, "w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(["group", "name", "productsUsing", "matchedTo", "cleanedTo", "rule", "suggestion", "similarity", "handledByApp"])
        for group in GROUPS:
            for item in report["groups"][group]:
                writer.writerow([group, item["name"], item["products"], item["matchedTo"] or "",
                                 item.get("cleanedTo", ""), item.get("rule", ""),
                                 item.get("suggestion", ""), item.get("score", ""),
                                 "" if "handledByApp" not in item else ("yes" if item["handledByApp"] else "no")])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--top", type=int, default=25, help="how many names to print in each list")
    parser.add_argument("--csv", default="", help="also write every name and its group to this file")
    parser.add_argument("--products-json", default="", help="read products from a JSON file instead of Firestore")
    parser.add_argument("--suggest-min-products", type=int, default=2,
                        help="only look for close matches for names used by at least this many products")
    args = parser.parse_args()
    from Backend.agent.ai_normalization import load_backend_env
    from Backend.analysis_api import CATALOG_PATH
    from analysis_engine.product_input import load_alias_catalog
    from Backend.ingredient_catalog import load_reference_index

    load_backend_env()
    catalog = load_alias_catalog(CATALOG_PATH)
    reference = load_reference_index(catalog)
    if reference is None:
        raise SystemExit("The full ingredient list is missing. Run the catalog import first.")
    if args.products_json:
        products = products_from_json(args.products_json)
    else:
        try:
            import firebase_admin
            from firebase_admin import credentials, firestore
        except ImportError as error:
            raise SystemExit("Install Backend/requirements.txt first.") from error
        app = firebase_admin.initialize_app(
            credentials.ApplicationDefault(), {"projectId": os.environ.get("FIREBASE_PROJECT_ID", "aesthelity-2026")})
        db = firestore.client(app=app, database_id=os.environ.get("FIRESTORE_DATABASE_ID", "ogdb"))
        products = products_from_firestore(db)
    print(f"Read {len(products)} products. Nothing is written. Matching names, this takes a moment...\n", flush=True)
    report = build_report(products, catalog, reference, suggest_min_products=args.suggest_min_products)
    print(format_report(report, args.top))
    if args.csv:
        write_csv(report, args.csv)
        print(f"\nFull list written to {args.csv}")


if __name__ == "__main__":
    main()
