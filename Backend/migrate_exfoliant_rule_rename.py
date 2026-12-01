"""One-time Firestore migration for the rule rename.

Adds the approved reference `irritation.active-with-exfoliant` and retires the
old `irritation.retinol-benzoyl-peroxide-with-exfoliant`, so that a live
retinol + glycolic analysis returns only the new rule ID, once.

Unlike seed_analysis_references.py (which stops if any document exists and never
removes an old one), this script only touches those two documents.

Defaults to a dry run. Needs Firestore write access (a teammate with credentials):

    ANALYSIS_DATA_EDITOR="your-name" python -m Backend.migrate_exfoliant_rule_rename --apply

By default the old document is kept but marked `reviewStatus: "retired"` (the
analysis loader only reads `approved` documents, so it stops being used and the
history stays). Pass --delete to remove it instead.
"""

from __future__ import annotations

import argparse
import os
from typing import Any

OLD_ID = "irritation.retinol-benzoyl-peroxide-with-exfoliant"
NEW_ID = "irritation.active-with-exfoliant"
COLLECTION = "analysisReferences"


def new_record() -> dict[str, Any]:
    from Backend.seed_analysis_references import REFERENCES

    matches = [r for r in REFERENCES if r["referenceID"] == NEW_ID]
    if len(matches) != 1:
        raise SystemExit(f"{NEW_ID} must appear exactly once in seed_analysis_references.REFERENCES")
    return matches[0]


def plan(old_doc: dict[str, Any] | None, new_doc: dict[str, Any] | None, *, delete: bool) -> list[tuple[str, str]]:
    """What to do, as (action, referenceID) pairs. Pure, so it is easy to test."""
    steps: list[tuple[str, str]] = []
    if new_doc is None:
        steps.append(("create", NEW_ID))
    elif new_doc.get("reviewStatus") != "approved":
        steps.append(("overwrite-as-approved", NEW_ID))
    if old_doc is not None:
        if delete:
            steps.append(("delete", OLD_ID))
        elif old_doc.get("reviewStatus") != "retired":
            steps.append(("retire", OLD_ID))
    return steps


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apply", action="store_true", help="Write the changes. Without this flag, only preview.")
    parser.add_argument("--delete", action="store_true", help="Delete the old document instead of marking it retired.")
    args = parser.parse_args()

    project_id = os.environ.get("FIREBASE_PROJECT_ID", "aesthelity-2026")
    database_id = os.environ.get("FIRESTORE_DATABASE_ID", "ogdb")
    editor = os.environ.get("ANALYSIS_DATA_EDITOR", "").strip()
    if args.apply and not editor:
        raise SystemExit("Set ANALYSIS_DATA_EDITOR to your authorized team identity.")

    import firebase_admin
    from firebase_admin import credentials, firestore

    app = firebase_admin.initialize_app(credentials.ApplicationDefault(), {"projectId": project_id})
    try:
        db = firestore.client(app=app, database_id=database_id)
        old_ref = db.collection(COLLECTION).document(OLD_ID)
        new_ref = db.collection(COLLECTION).document(NEW_ID)
        old_snap, new_snap = old_ref.get(), new_ref.get()
        steps = plan(
            old_snap.to_dict() if old_snap.exists else None,
            new_snap.to_dict() if new_snap.exists else None,
            delete=args.delete,
        )

        print(f"Target: project={project_id}, database={database_id}")
        if not steps:
            print("Nothing to do: the new rule is approved and the old one is already gone or retired.")
        for action, ref_id in steps:
            print(f"  {action}: {COLLECTION}/{ref_id}")
        if not args.apply:
            print("Dry run only. No Firestore documents were written.")
            return

        now = firestore.SERVER_TIMESTAMP
        batch = db.batch()
        for action, _ in steps:
            if action in ("create", "overwrite-as-approved"):
                batch.set(new_ref, {**new_record(), "updatedAt": now, "updatedBy": editor})
            elif action == "retire":
                batch.set(
                    old_ref,
                    {"reviewStatus": "retired", "replacedBy": NEW_ID, "updatedAt": now, "updatedBy": editor},
                    merge=True,
                )
            elif action == "delete":
                batch.delete(old_ref)
        batch.commit()
        print("Done. Verify: run a retinol + glycolic acid analysis; it must return only "
              f"{NEW_ID}, with one caution.")
    finally:
        firebase_admin.delete_app(app)


if __name__ == "__main__":
    main()
