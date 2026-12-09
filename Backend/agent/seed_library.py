"""Fill the ingredient library ahead of time so real users rarely wait for web research.

The first person to analyze a new active ingredient pays for web search and waits about 30
seconds. Running this once researches the common actives, irritants and fragrance allergens
up front. After that, analyses reuse the stored notes (30 days) and make no web calls.

Run from the repo root, with the same environment as the API (ANTHROPIC_API_KEY,
AESTHELITY_AI_PROVIDER=anthropic, Google application default credentials):

  python Backend/agent/seed_library.py --dry-run        # list what would be researched, no cost
  python Backend/agent/seed_library.py --limit 10       # research 10 and stop (try this first)
  python Backend/agent/seed_library.py                  # research everything missing or older than 30 days

Safe to run again: fresh notes are skipped, so a second run only fills gaps and refreshes
old notes. It uses the same research agent, source checks and model settings as the app
(Haiku by default). Costs come from web search, so check the count with --dry-run first.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
    sys.path.insert(0, str(ROOT / "Backend"))

from Backend.agent import playbook  # noqa: E402
from Backend.agent.research import Knowledge, _fresh, _now, routine_ingredients
from Backend.agent.evidence import verified_claims  # noqa: E402

BATCH = 8

# Common actives, irritants and fragrance allergens. Names are matched against the official
# CosIng list, so spelling variants are fine. Plain fillers (water, glycerin) are left out on
# purpose: they are never researched.
SEED_NAMES = (
    # retinoids and similar
    "Retinol", "Retinal", "Retinyl Palmitate", "Adapalene", "Bakuchiol",
    # acids
    "Glycolic Acid", "Lactic Acid", "Mandelic Acid", "Salicylic Acid", "Azelaic Acid", "Gluconolactone",
    "Lactobionic Acid", "Tartaric Acid", "Malic Acid", "Citric Acid", "Pyruvic Acid",
    # vitamin C and brighteners
    "Ascorbic Acid", "Ascorbyl Glucoside", "Sodium Ascorbyl Phosphate", "Magnesium Ascorbyl Phosphate",
    "Tetrahexyldecyl Ascorbate", "Tranexamic Acid", "Kojic Acid", "Alpha-Arbutin", "Niacinamide",
    # acne and peroxide
    "Benzoyl Peroxide", "Sulfur", "Zinc PCA",
    # barrier, hydration and soothing
    "Panthenol", "Ceramide NP", "Sodium Hyaluronate", "Urea", "Squalane", "Allantoin",
    "Centella Asiatica Extract", "Copper Tripeptide-1",
    # sunscreen filters
    "Zinc Oxide", "Titanium Dioxide", "Butyl Methoxydibenzoylmethane", "Octocrylene", "Homosalate",
    "Benzophenone-3", "Ethylhexyl Salicylate",
    # irritants and essential oils
    "Alcohol Denat.", "Hamamelis Virginiana Water", "Menthol", "Camphor", "Melaleuca Alternifolia Leaf Oil",
    "Lavandula Angustifolia Oil", "Mentha Piperita Oil", "Citrus Limon Peel Oil",
    # fragrance and its common allergens
    "Parfum", "Linalool", "Limonene", "Citral", "Geraniol", "Eugenol", "Coumarin", "Cinnamal",
    "Benzyl Alcohol", "Hydroxycitronellal",
    # preservatives people react to
    "Phenoxyethanol", "Methylisothiazolinone", "Methylchloroisothiazolinone", "DMDM Hydantoin",
)


def plan(names: tuple[str, ...], reference: Any) -> tuple[dict[str, dict[str, Any]], list[str]]:
    """(library entries to research, names that are not in the official list)."""
    products = [{"productID": f"seed-{i}", "ingredients": [{"originalText": name}]} for i, name in enumerate(names)]
    entries = routine_ingredients(products, reference, [])
    entries = {key: {**entry, "notable": True} for key, entry in entries.items() if entry["resolved"]}
    found = {name for entry in entries.values() for name in entry["aliases"]}
    return entries, [name for name in names if name not in found]


def seed(
    names: tuple[str, ...], reference: Any, researcher: Any, store: Any, *,
    limit: int | None = None, dry_run: bool = False, now: Any = _now, log: Any = print,
) -> dict[str, int]:
    entries, unknown = plan(names, reference)
    version = playbook.load("research").version
    docs = store.get_many(list(entries)) if store is not None else {}
    when = now()
    todo = {key: entry for key, entry in entries.items() if not (_fresh(docs.get(key), version, when) and verified_claims(docs[key].get("facts", []), entry["name"]))}
    stats = {"total": len(entries), "fresh": len(entries) - len(todo), "unknown": len(unknown),
             "researched": 0, "failed": 0}
    for name in unknown:
        log(f"  not in the official list, skipped: {name}")
    log(f"{len(entries)} ingredients: {stats['fresh']} already fresh, {len(todo)} to research.")
    if limit is not None:
        todo = dict(list(todo.items())[:limit])
    if dry_run:
        for entry in todo.values():
            log(f"  would research: {entry['name']}")
        return stats
    knowledge = Knowledge(store, researcher, now=now)
    keys = list(todo)
    for start in range(0, len(keys), BATCH):
        batch = {key: todo[key] for key in keys[start:start + BATCH]}
        _, batch_stats = knowledge.facts_for(batch, limit=len(batch))
        stats["researched"] += batch_stats["researched"]
        stats["failed"] += batch_stats["failed"]
        log(f"  {stats['researched']} researched, {stats['failed']} failed so far")
    return stats


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true", help="only list what would be researched")
    parser.add_argument("--limit", type=int, default=None, help="research at most this many ingredients")
    parser.add_argument("--names", default="", help="comma-separated names instead of the built-in list")
    args = parser.parse_args()
    from Backend.agent.ai_normalization import load_backend_env

    load_backend_env()
    names = tuple(n.strip() for n in args.names.split(",") if n.strip()) or SEED_NAMES

    import os

    from Backend.agent.research import FirestoreStore, Researcher
    from Backend.analysis_api import CATALOG_PATH
    from analysis_engine.product_input import load_alias_catalog
    from Backend.ingredient_catalog import load_reference_index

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
    stats = seed(names, reference, researcher, FirestoreStore(db), limit=args.limit, dry_run=args.dry_run)
    print(stats)


if __name__ == "__main__":
    main()
