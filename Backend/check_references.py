"""Read-only check: which approved analysis rules does the backend load, and do
their ingredient IDs exist in the active alias catalog? Writes nothing.

Run from the repo root with the .venv active:
    python Backend/check_references.py
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import firebase_admin  # noqa: E402
from firebase_admin import credentials, firestore  # noqa: E402

from Backend.analysis_engine_input import canonical_records  # noqa: E402
from Backend.analysis_reference_store import load_approved_analysis_records  # noqa: E402
from Backend.ingredient_alias_store import load_approved_alias_catalog  # noqa: E402
import json  # noqa: E402

app = firebase_admin.initialize_app(credentials.ApplicationDefault(), {"projectId": "aesthelity-2026"})
db = firestore.client(app=app, database_id="ogdb")
bundled = json.loads((ROOT / "Aesthelity/Aesthelity/Resources/SampleData/ingredient-aliases.json").read_text())
catalog, source = load_approved_alias_catalog(db, bundled)
ids = {r.get("id") for r in canonical_records(catalog)}
print(f"alias catalog: source={source}, canonical ingredients={len(ids)}")

_contract, refs = load_approved_analysis_records(db, 1)
print(f"approved references loaded: {len(refs)}")
for ref in refs:
    crit = ref.get("matchCriteria", {})
    wanted = set(ref.get("canonicalIngredientIDs", [])) | set(crit.get("allIngredientIDs", [])) | set(crit.get("anyIngredientIDs", []))
    missing = sorted(wanted - ids)
    print(f"- {ref['referenceID']} ({ref['allowedOutcome']}): "
          + ("ingredient IDs all in catalog" if not missing else f"IDs NOT in catalog: {missing}"))
firebase_admin.delete_app(app)
