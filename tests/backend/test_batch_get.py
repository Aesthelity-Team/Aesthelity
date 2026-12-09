"""Saved ingredient data is read in one round trip, with a safe fallback."""

from __future__ import annotations

import unittest

from Backend.agent.explanations import FirestoreExplanationCache
from Backend.agent.research import FirestoreStore, batch_get


class Snap:
    def __init__(self, key, data):
        self.id, self._data, self.exists = key, data, data is not None

    def to_dict(self):
        return self._data


class Doc:
    def __init__(self, db, key):
        self.db, self.key = db, key

    def get(self):
        self.db.single_reads += 1
        return Snap(self.key, self.db.data.get(self.key))


class Collection:
    def __init__(self, db):
        self.db = db

    def document(self, key):
        return Doc(self.db, key)


class FakeDb:
    def __init__(self, data, *, batch=True):
        self.data, self.single_reads, self.batch_calls = data, 0, 0
        if batch:
            self.get_all = self._get_all

    def collection(self, name):
        return Collection(self)

    def _get_all(self, refs):
        self.batch_calls += 1
        return [Snap(ref.key, self.data.get(ref.key)) for ref in refs]


class BatchGetTests(unittest.TestCase):
    def test_many_documents_are_read_in_one_call(self):
        db = FakeDb({"a": {"x": 1}, "b": {"x": 2}})
        self.assertEqual(batch_get(db, "c", ["a", "b", "missing", "a"]), {"a": {"x": 1}, "b": {"x": 2}})
        self.assertEqual((db.batch_calls, db.single_reads), (1, 0))

    def test_without_a_batch_call_it_falls_back_to_one_at_a_time(self):
        db = FakeDb({"a": {"x": 1}}, batch=False)
        self.assertEqual(batch_get(db, "c", ["a", "b"]), {"a": {"x": 1}})
        self.assertEqual(db.single_reads, 2)

    def test_a_failing_batch_falls_back_and_never_raises(self):
        db = FakeDb({"a": {"x": 1}})
        db.get_all = lambda refs: (_ for _ in ()).throw(RuntimeError("down"))
        self.assertEqual(batch_get(db, "c", ["a"]), {"a": {"x": 1}})

    def test_both_stores_use_it(self):
        db = FakeDb({"a": {"x": 1}})
        self.assertEqual(FirestoreStore(db).get_many(["a"]), {"a": {"x": 1}})
        self.assertEqual(FirestoreExplanationCache(db).get_many(["a"]), {"a": {"x": 1}})
        self.assertEqual(db.batch_calls, 2)

    def test_no_keys_makes_no_call(self):
        db = FakeDb({})
        self.assertEqual(batch_get(db, "c", []), {})
        self.assertEqual(db.batch_calls, 0)


if __name__ == "__main__":
    unittest.main()


class IdentityCacheBudgetTests(unittest.TestCase):
    def test_verification_cache_failure_never_falls_back_to_per_document_reads(self):
        from unittest.mock import Mock
        db = Mock()
        db.get_all.side_effect = TimeoutError()
        store = FirestoreStore(db)
        self.assertEqual(store.get_identities(["identity-one", "identity-two"]), {})
        db.get_all.assert_called_once()
        self.assertEqual(db.get_all.call_args.kwargs, {"timeout": 2, "retry": None})
        self.assertFalse(db.collection.return_value.document.return_value.get.called)
        store.put_identities({"identity-one": {"ingredientID": "water"}})
        db.batch.return_value.commit.assert_called_once_with(timeout=2, retry=None)
