"""Offline tests for AI-researched notes (the second tier)."""

from __future__ import annotations

import threading
import unittest

from Backend import ai_notes as n
from test_authenticated_analysis import _make_server, _request

PAGE = "Retinol can increase skin sensitivity to the sun and may irritate when combined with exfoliating acids."
QUOTE = "Retinol can increase skin sensitivity to the sun"
URL = "https://www.aad.org/retinol"


def request(**extra):
    base = {
        "period": "pm",
        "products": [
            {"productID": "a", "name": "Serum", "ingredients": ["Retinol", "Water"]},
            {"productID": "b", "name": "Toner", "ingredients": ["Glycolic Acid", "Water"]},
        ],
        "skin": {"skinType": "dry", "concerns": ["sensitivity-and-redness"]},
        "allergens": [],
    }
    return {**base, **extra}


def note(**extra):
    base = {"kind": "interaction", "emphasis": "caution", "title": "Retinol with an acid toner",
            "text": "Using retinol with an exfoliating acid may irritate some people.",
            "productIDs": ["a", "b"], "ingredients": ["Retinol", "Glycolic Acid"], "confidence": "high",
            "sources": [{"url": URL, "title": "AAD", "quote": QUOTE}]}
    return {**base, **extra}


fetch_ok = lambda url: PAGE  # noqa: E731


class ValidateTests(unittest.TestCase):
    def check(self, notes, seen=(URL,), fetch=fetch_ok, req=None):
        return n.validate_notes({"notes": notes}, req or request(), set(seen), fetch)

    def test_a_note_with_a_checked_source_is_kept_at_its_confidence(self):
        out = self.check([note()])
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["confidence"], "high")
        self.assertTrue(out[0]["sources"][0]["checked"])

    def test_a_link_the_search_never_returned_is_dropped(self):
        self.assertEqual(self.check([note()], seen=()), [])

    def test_a_quote_not_on_the_page_drops_the_source_and_the_note(self):
        self.assertEqual(self.check([note()], fetch=lambda u: "Unrelated page about sunscreen and moisturizer"), [])

    def test_an_unfetchable_page_keeps_the_link_but_caps_confidence(self):
        def broken(url):
            raise ValueError("blocked")

        out = self.check([note()], fetch=broken)
        self.assertEqual(out[0]["confidence"], "low")
        self.assertFalse(out[0]["sources"][0]["checked"])

    def test_banned_wording_and_bad_shapes_are_dropped(self):
        bad = [note(text="This combination is not safe."), note(kind="verdict"), note(sources=[]),
               note(sources=[{"url": "http://x.example", "title": "t", "quote": QUOTE}])]
        self.assertEqual(self.check(bad), [])

    def test_unknown_product_ids_are_removed_not_trusted(self):
        out = self.check([note(productIDs=["a", "zzz"])])
        self.assertEqual(out[0]["productIDs"], ["a"])


class RequestTests(unittest.TestCase):
    def test_cache_key_ignores_order_but_not_skin_profile(self):
        a = n.clean_request({"products": [{"productID": "1", "name": "x", "ingredientTexts": ["A", "B"]},
                                          {"productID": "2", "name": "y", "ingredientTexts": ["C"]}],
                             "skin": {"skinType": "dry", "concerns": []}})
        b = n.clean_request({"products": [{"productID": "2", "name": "y", "ingredientTexts": ["C"]},
                                          {"productID": "1", "name": "x", "ingredientTexts": ["B", "A"]}],
                             "skin": {"skinType": "dry", "concerns": []}})
        c = n.clean_request({"products": [{"productID": "2", "name": "y", "ingredientTexts": ["C"]},
                                          {"productID": "1", "name": "x", "ingredientTexts": ["B", "A"]}],
                             "skin": {"skinType": "oily", "concerns": []}})
        self.assertEqual(n.cache_key(a), n.cache_key(b))
        self.assertNotEqual(n.cache_key(a), n.cache_key(c))

    def test_invalid_requests_are_rejected(self):
        for payload in ({}, {"products": []}, {"products": [{"productID": "1", "name": "x", "ingredientTexts": []}]},
                        {"products": [{"productID": "1", "ingredientTexts": ["A"]}], "allergens": "x"}):
            with self.subTest(payload=payload), self.assertRaises(ValueError):
                n.clean_request(payload)


class AgentTests(unittest.TestCase):
    def test_pause_turn_is_continued_and_urls_are_collected(self):
        calls = []
        answers = [
            {"stop_reason": "pause_turn", "content": [
                {"type": "web_search_tool_result", "content": [{"type": "web_search_result", "url": URL + "#frag"}]}]},
            {"stop_reason": "tool_use", "content": [
                {"type": "tool_use", "name": "report_notes", "input": {"notes": [note()]}}]},
        ]

        def post(body):
            calls.append(body)
            return answers[len(calls) - 1]

        req = n.clean_request({"products": [{"productID": "a", "name": "S", "ingredientTexts": ["Retinol"]}]})
        raw, seen = n.run_agent(req, post)
        self.assertEqual(len(raw["notes"]), 1)
        self.assertIn(URL, seen)
        self.assertIn("allowed_domains", calls[0]["tools"][0])

    def test_missing_report_raises(self):
        with self.assertRaises(n.NotesError):
            n.run_agent(request(), lambda body: {"stop_reason": "max_tokens", "content": []})


class Researcher:
    def __init__(self):
        self.calls = 0

    def research(self, req):
        self.calls += 1
        return {"contractVersion": 1, "promptVersion": n.PROMPT_VERSION, "generatedAt": "now",
                "disclaimer": n.DISCLAIMER, "notes": []}


class EndpointTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = _make_server()
        cls.server.notes_researcher = Researcher()
        cls.server.notes_cache = n.InMemoryNotesCache()
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def post(self, body, token="valid-token"):
        return _request(self.server, "POST", "/api/v1/ai-notes", body=body, token=token)

    def payload(self):
        return {"contractVersion": 1, "period": "pm",
                "products": [{"productID": "a", "name": "Serum", "ingredientTexts": ["Retinol", "Water"]}],
                "skin": {"skinType": "dry", "concerns": []}, "allergens": []}

    def test_requires_a_valid_token(self):
        self.assertEqual(self.post(self.payload(), token=None)[0], 401)

    def test_second_identical_request_comes_from_the_cache(self):
        first = self.post(self.payload())
        second = self.post(self.payload())
        self.assertEqual((first[0], second[0]), (200, 200))
        self.assertFalse(first[1]["fromCache"])
        self.assertTrue(second[1]["fromCache"])
        self.assertEqual(self.server.notes_researcher.calls, 1)

    def test_bad_payload_is_a_400(self):
        self.assertEqual(self.post({"products": []})[0], 400)

    def test_unconfigured_research_is_a_503_not_a_crash(self):
        server = _make_server()
        server.notes_researcher = None
        server.notes_cache = n.InMemoryNotesCache()
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            status, _ = _request(server, "POST", "/api/v1/ai-notes", body=self.payload())
            self.assertEqual(status, 503)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
