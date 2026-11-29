"""Tool-using analysis agent.

Instead of receiving one large prompt, Claude is given tools and decides what to
look up before it submits an answer:

* ``get_routine_products``      - products, list status and matched canonical ingredients
* ``get_recorded_allergies``    - what the person has recorded (unknown / none / specific)
* ``get_approved_references``   - approved interaction rules and evidence, optionally
                                  narrowed to ingredient IDs
* ``routine_analysis``          - the final structured answer (ends the run)

Safety properties (all enforced here, not by the prompt):

* Tools only read the request's own validated context. The model never passes a user
  id, so it cannot reach another account's data.
* The final answer is refused until the product and reference tools have been used.
* The run is bounded by a turn cap and an overall deadline; hitting either fails
  closed. Every model turn is charged to the shared daily call budget.
* The final answer is still validated by ``_validate_model_output`` before anything is
  shown, exactly as in the single-call path.
"""

from __future__ import annotations

import json
import time
from typing import Any

from Backend.agent.ai_normalization import ProviderError

DEFAULT_MAX_TURNS = 6
DEFAULT_DEADLINE_SECONDS = 24.0
REQUIRED_BEFORE_SUBMIT = ("get_routine_products", "get_approved_references")

AGENT_ADDENDUM = """
You work as an agent with tools. Do not guess at data; look it up.
1. Call `get_routine_products` to see the routine and the matched ingredients.
2. Call `get_recorded_allergies` to see what the person recorded.
3. Call `get_approved_references` (pass ingredient_ids to narrow it) to read the approved rules.
4. Decide which approved references apply, then finish by calling `routine_analysis`.
Only use ingredient IDs, product IDs and reference IDs that the tools returned.
If a tool returns an error, fix the call or finish with assessment `insufficient_evidence`.
""".strip()


def _tool(name: str, description: str, properties: dict[str, Any] | None = None) -> dict[str, Any]:
    return {
        "name": name,
        "description": description,
        "input_schema": {"type": "object", "properties": properties or {}, "additionalProperties": False},
    }


def build_tools(final_tool_name: str, final_schema: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        _tool("get_routine_products",
              "Return the routine's period, products, list status and matched canonical ingredients."),
        _tool("get_recorded_allergies",
              "Return the person's recorded allergy status: unknown, or known with ingredient IDs."),
        _tool("get_approved_references",
              "Return approved interaction references. Optionally narrow to the given canonical ingredient IDs.",
              {"ingredient_ids": {"type": "array", "items": {"type": "string"}}}),
        {"name": final_tool_name,
         "description": "Submit the final structured assessment. Ends the analysis.",
         "input_schema": final_schema},
    ]


class AgentTools:
    """Read-only tools bound to one request's validated context."""

    def __init__(self, context: dict[str, Any]):
        self.context = context
        self.called: list[str] = []

    def run(self, name: str, args: dict[str, Any]) -> dict[str, Any]:
        self.called.append(name)
        ctx = self.context
        if name == "get_routine_products":
            return {
                "period": ctx.get("period"),
                "coapplication": ctx.get("coapplication", "unknown"),
                "formulationContext": ctx.get("formulationContext", []),
                "products": ctx.get("products", []),
            }
        if name == "get_recorded_allergies":
            return {"recordedAllergies": ctx.get("recordedAllergies")}
        if name == "get_approved_references":
            refs = ctx.get("approvedReferences", [])
            wanted = args.get("ingredient_ids")
            if isinstance(wanted, list) and wanted:
                ids = {value for value in wanted if isinstance(value, str)}
                refs = [
                    ref for ref in refs
                    if ids & set(ref.get("canonicalIngredientIDs", []))
                    or ids & set(ref.get("matchCriteria", {}).get("anyIngredientIDs", []))
                    or ids & set(ref.get("matchCriteria", {}).get("allIngredientIDs", []))
                    or ref.get("canonicalIngredientClasses")  # class-based rules stay visible
                ]
            return {"approvedReferences": refs}
        raise KeyError(name)


def run_agent(
    client: Any,
    *,
    system: str,
    context: dict[str, Any],
    final_tool_name: str,
    final_schema: dict[str, Any],
    max_turns: int = DEFAULT_MAX_TURNS,
    deadline_seconds: float = DEFAULT_DEADLINE_SECONDS,
) -> dict[str, Any]:
    """Run the tool loop and return the model's final tool input (unvalidated)."""
    if not client.api_key:
        raise ProviderError("provider_unconfigured")
    tools = AgentTools(context)
    tool_defs = build_tools(final_tool_name, final_schema)
    messages: list[dict[str, Any]] = [{
        "role": "user",
        "content": json.dumps({"task": "Assess this routine using your tools.", "period": context.get("period")}),
    }]
    system = f"{system}\n\n{AGENT_ADDENDUM}"
    started = time.monotonic()
    for _ in range(max_turns):
        remaining = deadline_seconds - (time.monotonic() - started)
        if remaining <= 0:
            raise ProviderError("provider_unavailable")
        envelope = client.post_messages(
            {"system": system, "messages": messages, "tools": tool_defs, "tool_choice": {"type": "auto"}},
            timeout=min(client.timeout, remaining),
        )
        if envelope.get("stop_reason") in {"refusal", "max_tokens"}:
            raise ProviderError("provider_incomplete_or_refused")
        content = envelope.get("content")
        if not isinstance(content, list):
            raise ProviderError("provider_invalid_response")
        uses = [b for b in content if isinstance(b, dict) and b.get("type") == "tool_use"]
        if not uses:
            raise ProviderError("provider_invalid_response")
        results: list[dict[str, Any]] = []
        for block in uses:
            name, args, use_id = block.get("name"), block.get("input"), block.get("id")
            if not isinstance(args, dict) or not isinstance(use_id, str):
                raise ProviderError("provider_invalid_response")
            if name == final_tool_name:
                missing = [t for t in REQUIRED_BEFORE_SUBMIT if t not in tools.called]
                if not missing:
                    client.last_model = envelope.get("model") or client.model
                    return args
                results.append({"type": "tool_result", "tool_use_id": use_id, "is_error": True,
                                "content": f"Call {', '.join(missing)} before submitting."})
                continue
            try:
                data = tools.run(name, args)
                results.append({"type": "tool_result", "tool_use_id": use_id,
                                "content": json.dumps(data, ensure_ascii=False)})
            except KeyError:
                results.append({"type": "tool_result", "tool_use_id": use_id, "is_error": True,
                                "content": f"Unknown tool {name!r}."})
        messages.append({"role": "assistant", "content": content})
        messages.append({"role": "user", "content": results})
    raise ProviderError("provider_invalid_response")
