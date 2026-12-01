"""The finished "what's in this product" answer is saved, so the same product list is built only once."""

from __future__ import annotations

import threading
import unittest
from datetime import datetime, timedelta, timezone
from unittest import mock

from Backend import analysis_api as api
from Backend.agent.explanations import InMemoryExplanationCache
from Backend.agent.research import InMemoryStore
from test_authenticated_analysis import _make_server, _request
from test_explanations import FakeProvider

BODY = {"contractVersion": 1, "products": [{"productID": "p1", "groups": []}], "disclaimer": "x"}
PAYLOAD = {"contractVersion": 1, "products": [{"productID": "p1", "ingredientTexts": ["Glycerin", "Retinol"]}],
           "skin": {"skinType": "Oily"}}


class KeyTests(unittest.TestCase):
    def test_the_same_request_gives_the_same_key_and_a_different_one_gives_another(self):
        other = {**PAYLOAD, "products": [{"productID": "p1", "ingredientTexts": ["Glycerin"]}]}
        self.assertEqual(api._list_cache_key(PAYLOAD), api._list_cache_key(dict(PAYLOAD)))
        self.assertNotEqual(api._list_cache_key(PAYLOAD), api._list_cache_key(other))
        self.assertNotEqual(api._list_cache_key(PAYLOAD), api._list_cache_key({**PAYLOAD, "skin": {"skinType": "Dry"}}))


class StoreTests(unittest.TestCase):
    def test_saved_answers_come_back_until_they_are_too_old_or_from_an_older_prompt(self):
        store = InMemoryStore()
        self.assertTrue(api._list_cache_put(store, "k", BODY))
        self.assertEqual(api._list_cache_get(store, "k"), BODY)
        store.items["k"]["savedAt"] = (datetime.now(timezone.utc) - timedelta(days=31)).isoformat()
        self.assertIsNone(api._list_cache_get(store, "k"))
        api._list_cache_put(store, "k", BODY)
        store.items["k"]["version"] = "list-v0:old"
        self.assertIsNone(api._list_cache_get(store, "k"))

    def test_a_list_saved_by_the_previous_cache_version_is_not_served(self):
        """Older fallback lists (list-v1) must not come back after the version bump."""
        store = InMemoryStore()
        api._list_cache_put(store, "k", BODY)
        store.items["k"]["version"] = f"list-v1:{api.EXPLAIN_PROMPT_VERSION}"
        self.assertNotEqual(store.items["k"]["version"], api._list_cache_version())
        self.assertIsNone(api._list_cache_get(store, "k"))

    def test_an_answer_with_unidentified_names_lives_one_day(self):
        store = InMemoryStore()
        api._list_cache_put(store, "k", BODY, days=1)
        store.items["k"]["savedAt"] = (datetime.now(timezone.utc) - timedelta(days=2)).isoformat()
        self.assertIsNone(api._list_cache_get(store, "k"))

    def test_no_store_or_a_failing_store_is_never_an_error(self):
        self.assertFalse(api._list_cache_put(None, "k", BODY))
        self.assertIsNone(api._list_cache_get(None, "k"))

        class Broken:
            def get_many(self, keys):
                raise RuntimeError("down")

            def put(self, key, doc):
                raise RuntimeError("down")

        self.assertIsNone(api._list_cache_get(Broken(), "k"))
        self.assertFalse(api._list_cache_put(Broken(), "k", BODY))

    def test_a_huge_answer_is_not_saved(self):
        self.assertFalse(api._list_cache_put(InMemoryStore(), "k", {"x": "a" * 1_000_000}))


class EndpointTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = _make_server(demo_mode=False)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def post(self):
        return _request(self.server, "POST", "/api/v1/ingredient-explanations", body=PAYLOAD, token="valid-token")

    def test_the_second_open_is_served_from_the_saved_copy_without_any_ai_call(self):
        self.server.knowledge_store = InMemoryStore()
        self.server.explanation_cache = InMemoryExplanationCache()
        first_provider = FakeProvider()
        self.server.explanation_provider = first_provider
        with mock.patch.dict("os.environ", {"AESTHELITY_WEB_PROFILES": "0", "AESTHELITY_AI_RESOLVE": "0"}):
            status, first = self.post()
            self.assertEqual(status, 200)
            self.assertTrue(first_provider.calls)
            self.assertTrue(any(k.startswith("listcache-") for k in self.server.knowledge_store.items))
            # Empty the per-ingredient copies and break the AI: only the saved finished answer can still answer.
            self.server.explanation_cache = InMemoryExplanationCache()
            self.server.explanation_provider = FakeProvider(error=RuntimeError("must not be called"))
            status, second = self.post()
        self.assertEqual(status, 200)
        self.assertEqual(second, first)

    def test_an_answer_with_ingredients_still_being_researched_is_not_saved(self):
        self.server.knowledge_store = InMemoryStore()
        self.server.explanation_cache = InMemoryExplanationCache()
        self.server.explanation_provider = FakeProvider()
        with mock.patch.dict("os.environ", {"AESTHELITY_WEB_PROFILES": "1", "AESTHELITY_AI_RESOLVE": "0"}), \
                mock.patch.object(api, "_profiles", return_value=_NeverReady()):
            status, _ = self.post()
        self.assertEqual(status, 200)
        self.assertFalse(any(k.startswith("listcache-") for k in self.server.knowledge_store.items))

    def test_a_list_that_fell_back_to_database_lines_is_not_saved_and_says_so(self):
        self.server.knowledge_store = InMemoryStore()
        self.server.explanation_cache = InMemoryExplanationCache()
        self.server.explanation_provider = FakeProvider(error=RuntimeError("AI is down"))
        with mock.patch.dict("os.environ", {"AESTHELITY_WEB_PROFILES": "0", "AESTHELITY_AI_RESOLVE": "0"}):
            status, body = self.post()
            self.assertEqual(status, 200)
            self.assertEqual(body["providerStatus"], "unavailable")
            self.assertFalse(any(k.startswith("listcache-") for k in self.server.knowledge_store.items))
            # The next request tries the AI again, and once it works the answer is saved.
            self.server.explanation_provider = FakeProvider()
            status, body = self.post()
        self.assertEqual(body["providerStatus"], "ok")
        self.assertTrue(any(k.startswith("listcache-") for k in self.server.knowledge_store.items))


class _NeverReady:
    """A profile source that has nothing saved and cannot research (so cards stay unresolved)."""
    researcher = None

    def load(self, keys, strict=False):
        return {}

    def ensure(self, items, limit=None, strict=False):
        return {}, {"reused": 0, "researched": 0, "failed": 0, "skipped": len(items)}


if __name__ == "__main__":
    unittest.main()
