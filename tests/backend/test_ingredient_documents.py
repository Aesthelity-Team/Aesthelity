"""Research and explanations are saved on the ingredient's own document."""

import unittest

from Backend.agent.explanations import FirestoreExplanationCache
from Backend.agent.research import FirestoreStore


class Snap:
    def __init__(self, data):
        self.exists = data is not None
        self._data = data

    def to_dict(self):
        return self._data


class Doc:
    def __init__(self, db, path):
        self.db, self.path = db, path

    def get(self):
        return Snap(self.db.rows.get(self.path))

    def set(self, data):
        self.db.rows[self.path] = dict(data)

    def update(self, data):
        if self.path not in self.db.rows:
            raise KeyError("NotFound")
        self.db.rows[self.path].update(data)


class Db:
    def __init__(self, rows=None):
        self.rows = dict(rows or {})

    def collection(self, name):
        return type("C", (), {"document": lambda _s, doc_id: Doc(self, (name, doc_id))})()


GLYCOLIC = {"id": "glycolic-acid", "aliases": ["Hydroxyacetic Acid"], "tier": "approved"}


class ResearchOnIngredientDocument(unittest.TestCase):
    def test_note_is_saved_in_the_research_field_and_other_fields_survive(self):
        db = Db({("ingredients", "glycolic-acid"): dict(GLYCOLIC)})
        store = FirestoreStore(db)
        store.put("ref-glycolic-acid", {"version": "research-v2", "facts": [{"title": "x"}]})
        row = db.rows[("ingredients", "glycolic-acid")]
        self.assertEqual(row["research"]["facts"], [{"title": "x"}])
        self.assertEqual((row["tier"], row["aliases"]), ("approved", ["Hydroxyacetic Acid"]))
        self.assertEqual(store.get_many(["ref-glycolic-acid"])["ref-glycolic-acid"]["version"], "research-v2")

    def test_no_stub_document_is_created_for_a_missing_ingredient(self):
        db = Db()
        FirestoreStore(db).put("ref-unknown", {"facts": []})
        self.assertNotIn(("ingredients", "unknown"), db.rows)
        self.assertIn(("ingredientKnowledge", "ref-unknown"), db.rows)  # old place, as before
        self.assertEqual(FirestoreStore(db).get_many(["ref-unknown"]), {"ref-unknown": {"facts": []}})

    def test_ingredient_without_research_is_a_miss(self):
        db = Db({("ingredients", "glycolic-acid"): dict(GLYCOLIC)})
        self.assertEqual(FirestoreStore(db).get_many(["ref-glycolic-acid"]), {})

    def test_other_keys_stay_in_the_old_collection(self):
        db = Db()
        store = FirestoreStore(db)
        store.put("label-aqua", {"x": 1})
        self.assertEqual(db.rows[("ingredientKnowledge", "label-aqua")], {"x": 1})
        self.assertEqual(store.get_many(["label-aqua"]), {"label-aqua": {"x": 1}})


class ExplanationOnIngredientDocument(unittest.TestCase):
    ENTRY = {"promptVersion": "explain-v3", "summary": "An exfoliating acid.", "skinNotes": {"dry": "Go slowly."}}

    def test_explanation_is_saved_in_the_explanation_field(self):
        db = Db({("ingredients", "glycolic-acid"): dict(GLYCOLIC)})
        cache = FirestoreExplanationCache(db)
        cache.put_many({"glycolic-acid": self.ENTRY})
        row = db.rows[("ingredients", "glycolic-acid")]
        self.assertEqual(row["explanation"]["summary"], "An exfoliating acid.")
        self.assertEqual(row["tier"], "approved")
        self.assertEqual(cache.get_many(["glycolic-acid"])["glycolic-acid"]["summary"], "An exfoliating acid.")

    def test_skin_notes_are_merged_on_the_same_document(self):
        db = Db({("ingredients", "glycolic-acid"): dict(GLYCOLIC)})
        cache = FirestoreExplanationCache(db)
        cache.put_many({"glycolic-acid": self.ENTRY})
        cache.put_many({"glycolic-acid": {**self.ENTRY, "skinNotes": {"oily": "Fine most days."}}})
        notes = db.rows[("ingredients", "glycolic-acid")]["explanation"]["skinNotes"]
        self.assertEqual(set(notes), {"dry", "oily"})

    def test_older_explanation_in_the_old_collection_is_still_read(self):
        db = Db({("ingredientExplanations", "glycolic-acid"): dict(self.ENTRY)})
        self.assertEqual(FirestoreExplanationCache(db).get_many(["glycolic-acid"])["glycolic-acid"]["summary"],
                         "An exfoliating acid.")

    def test_missing_ingredient_document_falls_back_without_a_stub(self):
        db = Db()
        FirestoreExplanationCache(db).put_many({"new-thing": self.ENTRY})
        self.assertNotIn(("ingredients", "new-thing"), db.rows)
        self.assertIn(("ingredientExplanations", "new-thing"), db.rows)


class ReimportKeepsResearch(unittest.TestCase):
    def test_import_writes_with_merge_so_research_and_explanations_survive(self):
        import contextlib
        import io

        from Backend.import_ingredient_catalog import write_documents

        calls = []

        class Batch:
            def set(self, reference, payload, merge=False):
                calls.append(merge)

            def commit(self):
                pass

        class Database:
            def batch(self):
                return Batch()

            def collection(self, name):
                return type("C", (), {"document": lambda _s, doc_id: (name, doc_id)})()

        with contextlib.redirect_stdout(io.StringIO()):
            write_documents(Database(), [("ingredients", "water", {"id": "water"})])
        self.assertEqual(calls, [True])


if __name__ == "__main__":
    unittest.main()
