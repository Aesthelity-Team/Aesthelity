"""Offline tests for the tool-using analysis agent. No network."""

from __future__ import annotations

import copy
import json
import os
import unittest
from unittest import mock

from analysis_engine.ai_analysis import AIAnalysisProviderError, analyze_normalized_routine
from Backend.agent.anthropic_provider import (
    AnthropicAnalysisProvider,
    AnthropicClient,
    DailyCallBudget,
)
from test_anthropic_provider import CANONICAL, REFERENCES, ROUTINE, normalization

FINDING = {"assessment": "findings", "findings": [{
    "referenceIDs": ["aad-exfoliation-retinoid-sensitivity"],
    "outcome": "caution",
    "productIDs": ["night-serum"],
    "ingredientIDs": ["retinol", "glycolic-acid"],
    "explanation": "Retinol and glycolic acid together can leave skin more irritated.",
    "reason": "Both speed up how skin renews itself. You could consider using them on different nights.",
}]}


def use(name, args=None, use_id=None):
    return {"type": "tool_use", "id": use_id or f"toolu_{name}", "name": name, "input": args or {}}


def reply(*blocks, stop_reason="tool_use"):
    return json.dumps({"model": "claude-test", "stop_reason": stop_reason, "content": list(blocks)}).encode()


class ScriptedTransport:
    """Returns one scripted reply per call and records every request."""

    def __init__(self, *replies):
        self.replies = list(replies)
        self.calls = []

    def __call__(self, url, payload, headers, timeout):
        self.calls.append(copy.deepcopy(payload))
        if not self.replies:
            raise AssertionError("agent made more calls than scripted")
        return 200, self.replies.pop(0)


def provider(transport, limit=100):
    return AnthropicAnalysisProvider(AnthropicClient(
        api_key="k", model="claude-test", max_tokens=512,
        budget=DailyCallBudget(limit), transport=transport,
    ))


def run(transport):
    with mock.patch.dict(os.environ, {"AESTHELITY_AGENT_MODE": "1"}):
        with mock.patch("Backend.agent.anthropic_provider.load_backend_env"):
            return analyze_normalized_routine(normalization(), ROUTINE, CANONICAL, REFERENCES, provider(transport))


class AgentLoopTests(unittest.TestCase):
    def test_agent_looks_up_data_with_tools_then_submits_a_validated_finding(self):
        transport = ScriptedTransport(
            reply(use("get_routine_products"), use("get_recorded_allergies")),
            reply(use("get_approved_references", {"ingredient_ids": ["retinol", "glycolic-acid"]})),
            reply(use("routine_analysis", FINDING)),
        )
        result = run(transport)
        finding = result["findings"][0]
        self.assertEqual(finding["outcome"], "caution")
        self.assertEqual(finding["severity"], "moderate")
        self.assertEqual(finding["evidence"][0]["referenceID"], "aad-exfoliation-retinoid-sensitivity")
        self.assertEqual(result["analysisProviderStatus"], "ok")
        self.assertEqual(len(transport.calls), 3)
        # The first request carries no routine data: the model has to fetch it.
        first = transport.calls[0]
        self.assertNotIn("retinol", json.dumps(first["messages"]))
        self.assertEqual({t["name"] for t in first["tools"]},
                         {"get_routine_products", "get_recorded_allergies", "get_approved_references", "routine_analysis"})
        # Tool results are sent back to the model.
        results = transport.calls[1]["messages"][-1]["content"]
        self.assertEqual([r["type"] for r in results], ["tool_result", "tool_result"])
        self.assertIn("night-serum", results[0]["content"])

    def test_submitting_before_reading_the_references_is_refused_then_allowed(self):
        transport = ScriptedTransport(
            reply(use("routine_analysis", FINDING)),
            reply(use("get_routine_products"), use("get_approved_references")),
            reply(use("routine_analysis", FINDING)),
        )
        result = run(transport)
        refusal = transport.calls[1]["messages"][-1]["content"][0]
        self.assertTrue(refusal["is_error"])
        self.assertEqual(result["findings"][0]["outcome"], "caution")

    def test_unknown_tool_gets_an_error_result_and_does_not_end_the_run(self):
        transport = ScriptedTransport(
            reply(use("delete_everything")),
            reply(use("get_routine_products"), use("get_approved_references")),
            reply(use("routine_analysis", FINDING)),
        )
        result = run(transport)
        self.assertTrue(transport.calls[1]["messages"][-1]["content"][0]["is_error"])
        self.assertEqual(result["findings"][0]["outcome"], "caution")

    def test_invented_reference_in_the_final_answer_is_still_rejected(self):
        bad = copy.deepcopy(FINDING)
        bad["findings"][0]["referenceIDs"] = ["made-up-reference"]
        transport = ScriptedTransport(
            reply(use("get_routine_products"), use("get_approved_references")),
            reply(use("routine_analysis", bad)),
        )
        result = run(transport)
        # The invented reference is rejected, but the rules still decided the caution.
        self.assertEqual(result["analysisWordingStatus"], "invalid_response")
        [finding] = [f for f in result["findings"] if f["outcome"] == "caution"]
        self.assertEqual(finding["ruleID"], "aad-exfoliation-retinoid-sensitivity")
        self.assertEqual(finding["ruleStatus"], "approved")

    def test_turn_cap_fails_closed(self):
        loop = [reply(use("get_routine_products")) for _ in range(10)]
        result = run(ScriptedTransport(*loop))
        self.assertEqual(result["analysisWordingStatus"], "invalid_response")
        self.assertTrue([f for f in result["findings"] if f["outcome"] == "caution"])

    def test_text_only_reply_fails_closed(self):
        transport = ScriptedTransport(reply({"type": "text", "text": "Looks fine!"}, stop_reason="end_turn"))
        result = run(transport)
        self.assertNotEqual(result["analysisWordingStatus"], "ok")
        self.assertNotEqual(result["outcome"], "noFindings")

    def test_every_turn_is_charged_to_the_daily_budget(self):
        transport = ScriptedTransport(
            reply(use("get_routine_products")),
            reply(use("get_approved_references")),
            reply(use("routine_analysis", FINDING)),
        )
        with mock.patch.dict(os.environ, {"AESTHELITY_AGENT_MODE": "1"}):
            with mock.patch("Backend.agent.anthropic_provider.load_backend_env"):
                limited = provider(transport, limit=2)
                with self.assertRaises(AIAnalysisProviderError) as caught:
                    limited.generate({"period": "pm", "products": [], "approvedReferences": []})
        self.assertEqual(str(caught.exception), "rate_limited")

    def test_agent_mode_is_off_by_default(self):
        env = {k: v for k, v in os.environ.items() if k != "AESTHELITY_AGENT_MODE"}
        transport = ScriptedTransport(reply(use("routine_analysis", FINDING)))
        with mock.patch.dict(os.environ, env, clear=True):
            with mock.patch("Backend.agent.anthropic_provider.load_backend_env"):
                result = analyze_normalized_routine(normalization(), ROUTINE, CANONICAL, REFERENCES, provider(transport))
        self.assertEqual(len(transport.calls), 1)
        self.assertEqual(result["findings"][0]["outcome"], "caution")


if __name__ == "__main__":
    unittest.main()
