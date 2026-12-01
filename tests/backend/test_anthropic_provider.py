"""Offline tests for the Anthropic provider, display layer, and provider selection.

No network: every call goes through an injected fake transport.
"""

from __future__ import annotations

import copy
import json
import os
import unittest
from unittest import mock

from analysis_engine.ai_analysis import (
    AIAnalysisProviderError,
    analyze_normalized_routine,
)
from Backend.agent.ai_normalization import ProviderError
from Backend.agent.anthropic_provider import (
    AnthropicAnalysisProvider,
    AnthropicClient,
    AnthropicNormalizationProvider,
    DailyCallBudget,
    ai_provider_name,
    analysis_provider_from_environment,
    normalization_provider_from_environment,
)
from Backend.presentation import (
    COLOR_KEY,
    DISCLAIMER,
    SEVERE_NOTE,
    annotate_for_display,
    finding_style,
)


def envelope(tool_name, data, stop_reason="tool_use", model="claude-test"):
    return json.dumps({
        "id": "msg_test",
        "type": "message",
        "role": "assistant",
        "model": model,
        "stop_reason": stop_reason,
        "content": [{"type": "tool_use", "id": "toolu_test", "name": tool_name, "input": data}],
    }).encode("utf-8")


class FakeTransport:
    def __init__(self, status=200, body=b"", error=None):
        self.status = status
        self.body = body
        self.error = error
        self.calls = []

    def __call__(self, url, payload, headers, timeout):
        self.calls.append((url, copy.deepcopy(payload), dict(headers), timeout))
        if self.error:
            raise self.error
        return self.status, self.body


def client(transport, *, model="claude-test", limit=100, api_key="test-key"):
    return AnthropicClient(
        api_key=api_key,
        model=model,
        max_tokens=512,
        budget=DailyCallBudget(limit),
        transport=transport,
    )


class NormalizationProviderTests(unittest.TestCase):
    def test_resolve_sends_single_tool_call_and_returns_validated_rows(self):
        rows = {"ingredients": [
            {"index": 0, "status": "identified", "normalizedName": "Retinol", "bestGuess": None, "explanation": "Clear INCI name."},
            {"index": 1, "status": "tentative", "normalizedName": None, "bestGuess": "Ascorbic Acid", "explanation": "Vit C is shorthand."},
        ]}
        transport = FakeTransport(body=envelope("ingredient_matching_v2", rows, model="claude-haiku-5-5"))
        provider = AnthropicNormalizationProvider(client(transport))

        result = provider.resolve(["Retinol", "Vit C"])

        self.assertEqual([r["status"] for r in result["ingredients"]], ["identified", "tentative"])
        self.assertEqual(provider.last_model, "claude-haiku-5-5")
        url, payload, headers, _timeout = transport.calls[0]
        self.assertEqual(url, "https://api.anthropic.com/v1/messages")
        self.assertEqual(headers["x-api-key"], "test-key")
        self.assertIn("anthropic-version", headers)
        self.assertEqual(payload["tool_choice"], {"type": "auto"})
        self.assertIn("ingredient_matching_v2", payload["system"])
        self.assertNotIn("temperature", payload)
        self.assertEqual(json.loads(payload["messages"][0]["content"])[1], {"index": 1, "text": "Vit C"})

    def test_wrong_row_count_is_rejected_as_invalid_response(self):
        bad = {"ingredients": [
            {"index": 0, "status": "unknown", "normalizedName": None, "bestGuess": None, "explanation": "Unreadable."},
        ]}
        provider = AnthropicNormalizationProvider(client(FakeTransport(body=envelope("ingredient_matching_v2", bad))))
        with self.assertRaises(ProviderError) as caught:
            provider.resolve(["a", "b"])
        self.assertEqual(str(caught.exception), "provider_invalid_response")


class ClientFailureTests(unittest.TestCase):
    def call(self, transport, **kwargs):
        return client(transport, **kwargs).call_tool(
            system="s", user_text="u", schema={"type": "object"}, tool_name="t"
        )

    def test_missing_key_is_unconfigured_and_makes_no_request(self):
        transport = FakeTransport(body=envelope("t", {}))
        with self.assertRaises(ProviderError) as caught:
            self.call(transport, api_key="")
        self.assertEqual(str(caught.exception), "provider_unconfigured")
        self.assertEqual(transport.calls, [])

    def test_refusal_and_truncation_fail_closed(self):
        for reason in ("refusal", "max_tokens"):
            with self.assertRaises(ProviderError) as caught:
                self.call(FakeTransport(body=envelope("t", {}, stop_reason=reason)))
            self.assertEqual(str(caught.exception), "provider_incomplete_or_refused")

    def test_response_without_the_tool_call_is_invalid(self):
        body = json.dumps({"stop_reason": "end_turn", "content": [{"type": "text", "text": "hi"}]}).encode()
        with self.assertRaises(ProviderError) as caught:
            self.call(FakeTransport(body=body))
        self.assertEqual(str(caught.exception), "provider_invalid_response")

    def test_non_json_and_non_2xx_are_invalid(self):
        with self.assertRaises(ProviderError):
            self.call(FakeTransport(body=b"not json"))
        with self.assertRaises(ProviderError):
            self.call(FakeTransport(status=500, body=b"{}"))

    def test_network_errors_are_unavailable(self):
        with self.assertRaises(ProviderError) as caught:
            self.call(FakeTransport(error=TimeoutError()))
        self.assertEqual(str(caught.exception), "provider_unavailable")

    def test_daily_call_cap_blocks_the_next_call(self):
        transport = FakeTransport(body=envelope("t", {"ok": True}))
        ai = client(transport, limit=2)
        for _ in range(2):
            ai.call_tool(system="s", user_text="u", schema={"type": "object"}, tool_name="t")
        with self.assertRaises(ProviderError) as caught:
            ai.call_tool(system="s", user_text="u", schema={"type": "object"}, tool_name="t")
        self.assertEqual(str(caught.exception), "provider_rate_limited")
        self.assertEqual(len(transport.calls), 2)


CANONICAL = [
    {"id": "retinol", "canonicalName": "Retinol", "classes": ["retinoid"]},
    {"id": "glycolic-acid", "canonicalName": "Glycolic Acid", "classes": ["aha", "exfoliant"]},
    {"id": "benzoyl-peroxide", "canonicalName": "Benzoyl Peroxide", "classes": ["acne-treatment"]},
    {"id": "tretinoin", "canonicalName": "Tretinoin", "classes": ["retinoid"]},
]
REFERENCES = [{
    "referenceID": "aad-exfoliation-retinoid-sensitivity",
    "referenceVersion": 1,
    "reviewStatus": "approved",
    "source": {"title": "How to safely exfoliate at home", "publisher": "AAD", "url": "https://example.org/aad", "accessedOn": "2026-11-13"},
    "claim": "Retinol or benzoyl peroxide may increase sensitivity; exfoliating may worsen irritation.",
    "canonicalIngredientIDs": ["retinol", "benzoyl-peroxide", "tretinoin"],
    "canonicalIngredientClasses": ["exfoliant"],
    "matchCriteria": {"anyIngredientIDs": ["retinol", "benzoyl-peroxide", "tretinoin"], "allIngredientClasses": ["exfoliant"]},
    "conditions": ["an active and an exfoliant are both present"],
    "allowedOutcome": "caution",
    "severity": "moderate",
    "categoryID": "ingredient-combination",
    "limitations": ["This is a possibility, not a universal contraindication."],
}]


def normalization():
    def row(i, text, name):
        return {"index": i, "originalText": text, "status": "matched", "canonicalName": name,
                "proposedName": None, "reason": "test normalization"}
    return {
        "contractVersion": 1,
        "normalizationID": "normalization-test",
        "promptVersion": "ingredient-normalization-v1",
        "providerStatus": "ok",
        "products": [{
            "productID": "night-serum",
            "listStatus": "complete",
            "ingredients": [row(0, "Retinol", "Retinol"), row(1, "Glycolic Acid", "Glycolic Acid")],
        }],
    }


ROUTINE = {"period": "pm", "recordedAllergies": {"status": "known", "ingredientIDs": []}}


class AnalysisProviderEndToEndTests(unittest.TestCase):
    """The model's output must still pass the existing reference validator."""

    def setUp(self):
        # These tests cover the single-call path, whatever Backend/.env enables locally.
        patcher = mock.patch.dict(os.environ, {"AESTHELITY_AGENT_MODE": "0"})
        patcher.start()
        self.addCleanup(patcher.stop)

    def run_analysis(self, model_output):
        transport = FakeTransport(body=envelope("routine_analysis", model_output))
        provider = AnthropicAnalysisProvider(client(transport))
        result = analyze_normalized_routine(normalization(), ROUTINE, CANONICAL, REFERENCES, provider)
        return result, transport

    def test_supported_finding_passes_validation_and_takes_severity_from_the_reference(self):
        output = {"assessment": "findings", "findings": [{
            "referenceIDs": ["aad-exfoliation-retinoid-sensitivity"],
            "outcome": "caution",
            "productIDs": ["night-serum"],
            "ingredientIDs": ["retinol", "glycolic-acid"],
            "explanation": "Retinol and glycolic acid together can leave skin more irritated.",
            "reason": "Both speed up how skin renews itself. You could consider using them on different nights.",
        }]}
        result, transport = self.run_analysis(output)
        finding = result["findings"][0]
        self.assertEqual(finding["outcome"], "caution")
        self.assertEqual(finding["severity"], "moderate")
        self.assertEqual(finding["evidence"][0]["referenceID"], "aad-exfoliation-retinoid-sensitivity")
        sent = json.loads(transport.calls[0][1]["messages"][0]["content"])
        self.assertIn("period", sent)

    def test_unsupported_claim_wording_is_still_rejected_by_the_validator(self):
        output = {"assessment": "findings", "findings": [{
            "referenceIDs": ["aad-exfoliation-retinoid-sensitivity"],
            "outcome": "caution",
            "productIDs": ["night-serum"],
            "ingredientIDs": ["retinol", "glycolic-acid"],
            "explanation": "This routine is safe to use.",
            "reason": "Fine.",
        }]}
        result, _ = self.run_analysis(output)
        self.assertEqual([f["outcome"] for f in result["findings"] if f["outcome"] == "caution"], [])

    def test_provider_failure_maps_to_the_existing_error_codes(self):
        cases = {
            FakeTransport(status=200, body=b"x"): "invalid_response",
            FakeTransport(error=TimeoutError()): "unavailable",
        }
        for transport, code in cases.items():
            provider = AnthropicAnalysisProvider(client(transport))
            with self.assertRaises(AIAnalysisProviderError) as caught:
                provider.generate({"period": "pm"})
            self.assertEqual(str(caught.exception), code)
        provider = AnthropicAnalysisProvider(client(FakeTransport(), api_key=""))
        with self.assertRaises(AIAnalysisProviderError) as caught:
            provider.generate({})
        self.assertEqual(str(caught.exception), "not_configured")


class ProviderSelectionTests(unittest.TestCase):
    def test_anthropic_is_the_default_and_openrouter_must_be_asked_for(self):
        with mock.patch("Backend.agent.anthropic_provider.load_backend_env"):
            with mock.patch.dict(os.environ, {"AESTHELITY_AI_PROVIDER": "anthropic", "ANTHROPIC_API_KEY": "k"}):
                self.assertIsInstance(normalization_provider_from_environment(), AnthropicNormalizationProvider)
                analysis = analysis_provider_from_environment()
                self.assertIsInstance(analysis, AnthropicAnalysisProvider)
                self.assertEqual(analysis.model, "claude-sonnet-5-5")
            env = {k: v for k, v in os.environ.items() if k != "AESTHELITY_AI_PROVIDER"}
            env["ANTHROPIC_API_KEY"] = "k"
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(ai_provider_name(), "anthropic")
                self.assertIsInstance(analysis_provider_from_environment(), AnthropicAnalysisProvider)
            with mock.patch.dict(os.environ, {**env, "AESTHELITY_AI_PROVIDER": "openrouter"}, clear=True):
                self.assertEqual(ai_provider_name(), "openrouter")
                self.assertNotIsInstance(analysis_provider_from_environment(), AnthropicAnalysisProvider)

    def test_an_unknown_provider_name_is_an_error_not_a_silent_switch(self):
        with mock.patch("Backend.agent.anthropic_provider.load_backend_env"):
            with mock.patch.dict(os.environ, {"AESTHELITY_AI_PROVIDER": "anthropik"}):
                with self.assertRaises(ValueError):
                    ai_provider_name()


class PresentationTests(unittest.TestCase):
    def body(self, outcome, findings, completeness="complete"):
        return {"outcome": outcome, "completeness": completeness, "findings": findings}

    def test_color_rules(self):
        self.assertEqual(finding_style("conflict"), ("red", "severe"))
        self.assertEqual(finding_style("allergen"), ("red", "severe"))
        self.assertEqual(finding_style("caution"), ("yellow", "moderate"))
        self.assertEqual(finding_style("unknown"), ("gray", "incomplete"))
        self.assertEqual(finding_style("surprise"), ("gray", "incomplete"))

    def test_no_findings_is_green_but_incomplete_is_gray_never_green(self):
        clean = annotate_for_display(self.body("noFindings", []))
        self.assertEqual(clean["displayColor"], "green")
        gap = annotate_for_display(self.body("unknown", [{"outcome": "unknown"}], completeness="incomplete"))
        self.assertEqual(gap["displayColor"], "gray")
        empty_but_incomplete = annotate_for_display(self.body("noFindings", [], completeness="incomplete"))
        self.assertEqual(empty_but_incomplete["displayColor"], "gray")

    def test_worst_finding_sets_the_overall_color_and_only_red_gets_the_severe_note(self):
        result = annotate_for_display(self.body("findings", [{"outcome": "caution"}, {"outcome": "allergen"}]))
        self.assertEqual(result["displayColor"], "red")
        yellow, red = result["findings"]
        self.assertNotIn("severeNote", yellow)
        self.assertEqual(red["severeNote"], SEVERE_NOTE)

    def test_disclaimer_is_always_present_the_legend_stays_out_of_responses_and_input_is_not_mutated(self):
        original = self.body("findings", [{"outcome": "caution"}])
        snapshot = copy.deepcopy(original)
        result = annotate_for_display(original)
        self.assertEqual(result["disclaimer"], DISCLAIMER)
        self.assertNotIn("colorKey", result)
        self.assertEqual([k["color"] for k in COLOR_KEY], ["red", "yellow", "green", "gray"])
        self.assertEqual(original, snapshot)


if __name__ == "__main__":
    unittest.main()
