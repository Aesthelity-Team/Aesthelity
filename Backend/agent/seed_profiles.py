"""Fill the ingredient profile library ahead of time, so people rarely wait for a web lookup.

A profile is the one-sentence description plus any sourced "may clog pores / may cause breakouts /
may be drying" notes (see profiles.py). Each ingredient is researched once and then reused for 30
days. This script researches the ingredients that appear most in your products first.

Run from the repo root, with the same environment as the API (ANTHROPIC_API_KEY,
AESTHELITY_AI_PROVIDER=anthropic, Google application default credentials):

  python Backend/agent/seed_profiles.py --dry-run               # show what would be researched, no cost
  python Backend/agent/seed_profiles.py --limit 10              # research 10 and stop (try this first)
  python Backend/agent/seed_profiles.py --from-products 150     # the 150 most common ingredients in your products
  python Backend/agent/seed_profiles.py --names "Shea Butter,Coconut Oil"
  python Backend/agent/seed_profiles.py --upgrade --dry-run     # profiles written by an older prompt (costs money to redo)

Basic fillers (water, glycerin, salts, pH adjusters, chelating agents, thickeners, colorants) are
skipped, so the searches go to oils, butters, silicones, fragrance and actives. Add --include-basics
to research them too. The list is BASIC_NAMES below.

Safe to run again: fresh profiles are skipped. Cost comes from web search, so check the count
with --dry-run first.
"""

from __future__ import annotations

import argparse
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
    sys.path.insert(0, str(ROOT / "Backend"))

from Backend.agent.profiles import Profiles, profile_key  # noqa: E402
from Backend.agent.seed_library import SEED_NAMES  # noqa: E402
from Backend.agent.research import _lookup  # noqa: E402
from Backend.ingredient_catalog import name_key  # noqa: E402

BATCH = 8
EXTRA_NAMES = (
    "Butyrospermum Parkii Butter", "Cocos Nucifera Oil", "Isopropyl Myristate", "Lanolin", "Coconut Alcohol",
    "Cetearyl Alcohol", "Petrolatum", "Dimethicone", "Theobroma Cacao Seed Butter", "Linum Usitatissimum Seed Oil",
    "Olea Europaea Fruit Oil", "Simmondsia Chinensis Seed Oil", "Sodium Lauryl Sulfate", "Isopropyl Palmitate",
)


# Ingredients nobody asks about on a skin-concern basis: solvents, salts, pH adjusters, chelators,
# thickeners and bulking powders. Edit this list freely.
BASIC_NAMES = {name_key(n) for n in (
    "Water", "Aqua", "Glycerin", "Sodium Chloride", "Xanthan Gum", "Sodium Hydroxide", "Potassium Hydroxide",
    "Disodium EDTA", "Trisodium EDTA", "Tetrasodium EDTA", "Citric Acid", "Sodium Citrate", "Sodium Lactate",
    "Sodium Gluconate", "Cellulose Gum", "Microcrystalline Cellulose", "Hydroxyethylcellulose", "Carbomer",
    "Acrylates/C10-30 Alkyl Acrylate Crosspolymer", "Ammonium Acryloyldimethyltaurate/VP Copolymer",
    "Sodium Polyacrylate", "Silica", "Mica", "Maltodextrin", "Tapioca Starch", "Sorbitol", "Trehalose",
    "Betaine", "Arginine", "Tetrasodium Glutamate Diacetate", "Trisodium Ethylenediamine Disuccinate",
    "Butylene Glycol", "Propanediol", "Pentylene Glycol", "Dipropylene Glycol", "Methylpropanediol",
)}
_COLORANT = re.compile(r"^ci\s*\d+", re.IGNORECASE)


def is_basic(name: str, record_name: str = "") -> bool:
    return any(name_key(n) in BASIC_NAMES or bool(_COLORANT.match(n.strip())) for n in (name, record_name) if n)


def plan(
    names: tuple[str, ...], reference: Any, *, include_basics: bool = False, include_unlisted: bool = False
) -> tuple[list[dict[str, Any]], list[str], list[str]]:
    """(items to research, names not in the official list, basic names skipped).

    include_unlisted: also research names the official list does not have (for names you type yourself with
    --names). They are saved under their own name, like the ones the AI resolves when someone analyzes a routine."""
    items: dict[str, dict[str, Any]] = {}
    unknown: list[str] = []
    skipped: list[str] = []
    for name in names:
        kind, ids, _ = _lookup(reference, name)
        if kind != "resolved" or len(ids) != 1:
            if include_unlisted and name_key(name):
                key = profile_key(None, name)
                items.setdefault(key, {"key": key, "name": name, "aliases": [], "catalogNames": []})
            else:
                unknown.append(name)
            continue
        record = reference.records[ids[0]]
        if not include_basics and is_basic(name, str(record.get("name") or "")):
            skipped.append(name)
            continue
        key = profile_key(ids[0], "")
        items.setdefault(key, {"key": key, "name": str(record.get("name") or name), "aliases": [name],
                               "catalogNames": []})
    return list(items.values()), unknown, skipped


def most_common(db: Any, reference: Any, count: int) -> tuple[str, ...]:
    seen: Counter[str] = Counter()
    for snapshot in db.collection("products").stream():
        for text in (snapshot.to_dict() or {}).get("ingredients", []) or []:
            if isinstance(text, str) and text.strip():
                seen[text.strip()] += 1
    return tuple(text for text, _ in seen.most_common(count * 4))


def seed(names: tuple[str, ...], reference: Any, profiles: Profiles, *, limit: int | None, dry_run: bool,
         include_basics: bool = False, upgrade: bool = False, include_unlisted: bool = False,
         redo: bool = False, log=print) -> dict[str, int]:
    items, unknown, skipped = plan(names, reference, include_basics=include_basics, include_unlisted=include_unlisted)
    for name in unknown[:20]:
        log(f"  not in the official list, skipped: {name}")
    if skipped:
        log(f"  skipped {len(skipped)} basic ingredients (water, salts, thickeners and similar); "
            "use --include-basics to research them too")
    have = {} if redo else profiles.load([item["key"] for item in items], strict=upgrade)
    todo = [item for item in items if item["key"] not in have]
    stats = {"total": len(items), "fresh": len(have), "researched": 0, "failed": 0}
    log(f"{len(items)} ingredients: {len(have)} already fresh, {len(todo)} to research.")
    if limit is not None:
        todo = todo[:limit]
    if dry_run:
        for item in todo:
            log(f"  would research: {item['name']}")
        return stats
    for start in range(0, len(todo), BATCH):
        _, batch = profiles.ensure(todo[start:start + BATCH], limit=BATCH, strict=upgrade, force=redo)
        stats["researched"] += batch["researched"]
        stats["failed"] += batch["failed"]
        for name, reason in profiles.failures:
            log(f"  failed: {name} ({reason})")
        log(f"  {stats['researched']} researched, {stats['failed']} failed so far")
    return stats


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--names", default="")
    parser.add_argument("--from-products", type=int, default=0, metavar="N")
    parser.add_argument("--upgrade", action="store_true",
                        help="research again the profiles written by an older version of the prompt")
    parser.add_argument("--redo", action="store_true",
                        help="research the listed ingredients again even if they are already fresh (costs money)")
    parser.add_argument("--include-basics", action="store_true", help="also research water, salts, thickeners and similar")
    args = parser.parse_args()
    from Backend.agent.ai_normalization import load_backend_env

    load_backend_env()
    import os

    from Backend.agent.research import FirestoreStore, Researcher
    from Backend.analysis_api import CATALOG_PATH
    from Backend.ingredient_catalog import load_reference_index
    from analysis_engine.product_input import load_alias_catalog

    reference = load_reference_index(load_alias_catalog(CATALOG_PATH))
    if reference is None:
        raise SystemExit("The ingredient reference data is missing. Run the catalog import first.")
    researcher = None if args.dry_run else Researcher.from_environment()
    if researcher is None and not args.dry_run:
        raise SystemExit("Set AESTHELITY_AI_PROVIDER=anthropic and ANTHROPIC_API_KEY (Backend/.env) first.")
    try:
        import firebase_admin
        from firebase_admin import credentials, firestore
    except ImportError as error:
        raise SystemExit("Install Backend/requirements.txt first.") from error
    app = firebase_admin.initialize_app(
        credentials.ApplicationDefault(), {"projectId": os.environ.get("FIREBASE_PROJECT_ID", "aesthelity-2026")})
    db = firestore.client(app=app, database_id=os.environ.get("FIRESTORE_DATABASE_ID", "ogdb"))
    names = tuple(n.strip() for n in args.names.split(",") if n.strip())
    if not names:
        names = most_common(db, reference, args.from_products) if args.from_products else EXTRA_NAMES + SEED_NAMES
    if args.from_products and not args.names:
        items, _, _ = plan(names, reference, include_basics=args.include_basics)
        names = tuple(item["aliases"][0] for item in items[: args.from_products])
    stats = seed(names, reference, Profiles(FirestoreStore(db), researcher), limit=args.limit, dry_run=args.dry_run,
                 include_basics=args.include_basics, upgrade=args.upgrade, include_unlisted=bool(args.names), redo=args.redo)
    print(stats)


if __name__ == "__main__":
    main()
