"""Anthropic Messages API providers for ingredient matching (#98) and AI analysis.

Drop-in replacements for the OpenRouter providers. They expose the same methods
the rest of the backend already calls:

* ``AnthropicNormalizationProvider.resolve(texts)`` -> ``{"ingredients": [...]}``
* ``AnthropicAnalysisProvider.generate(context)``   -> analysis JSON dict

Structured output is requested through a single tool (tool_choice auto, because
newer models reject a forced choice), so the model must return JSON that matches the same schemas the OpenRouter path already uses. Everything
the model returns still goes through the existing validators (catalog grounding
for ingredients, reference validation for findings), so this module adds a
transport, not a new source of truth.

Failure behavior matches the old providers: any error raises a sanitized
``ProviderError`` / ``AIAnalysisProviderError`` code, and callers already turn
that into an "unknown / coverage gap" result instead of guessing.

Select it with ``AESTHELITY_AI_PROVIDER=anthropic``. The API key is read from
``ANTHROPIC_API_KEY`` and must stay on the server.
"""

from __future__ import annotations

import json
import os
import threading
from collections.abc import Callable
from datetime import datetime, timezone
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

from analysis_engine.ai_analysis import (
    AIAnalysisProviderError,
    OpenRouterAnalysisProvider,
    _SCHEMA as ANALYSIS_SCHEMA,
)
from Backend.agent.ai_normalization import (
    OpenRouterNormalizationProvider,
    ProviderError,
    load_backend_env,
    validate_matching_output,
)
from Backend.agent.prompts.ingredient_matching_v2 import (
    PROMPT as MATCHING_PROMPT,
    SCHEMA as MATCHING_SCHEMA,
)
from Backend.agent.analysis_agent import run_agent
from Backend.agent.timeouts import AI_CALL_SECONDS
from Backend.agent.prompts.routine_analysis_v2 import PROMPT as ANALYSIS_PROMPT

API_URL = "https://api.anthropic.com/v1/messages"
API_VERSION = "2023-06-01"
DEFAULT_NORMALIZATION_MODEL = "claude-haiku-5-5"
DEFAULT_ANALYSIS_MODEL = "claude-sonnet-5-5"
# Lined up with the other limits in Backend/agent/timeouts.py.
DEFAULT_TIMEOUT_SECONDS = AI_CALL_SECONDS
MAX_RESPONSE_BYTES = 1_000_000
NORMALIZATION_MAX_TOKENS = 4096
ANALYSIS_MAX_TOKENS = 2048
DEFAULT_DAILY_CALL_LIMIT = 300

Transport = Callable[[str, dict[str, Any], dict[str, str], float], tuple[int, bytes]]


class DailyCallBudget:
    """Per-process daily cap on model calls, to bound spend while practicing.

    Cloud Run runs one counter per instance, so also cap ``--max-instances``.
    """

    def __init__(self, limit: int):
        self.limit = limit
        self._day: str | None = None
        self._count = 0
        self._lock = threading.Lock()

    def charge(self) -> None:
        today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
        with self._lock:
            if self._day != today:
                self._day = today
                self._count = 0
            if self._count >= self.limit:
                raise ProviderError("provider_rate_limited")
            self._count += 1


def _limit_from_environment() -> int:
    try:
        value = int(os.environ.get("AESTHELITY_AI_DAILY_CALL_LIMIT", DEFAULT_DAILY_CALL_LIMIT))
    except ValueError:
        return DEFAULT_DAILY_CALL_LIMIT
    return value if value >= 1 else DEFAULT_DAILY_CALL_LIMIT


_SHARED_BUDGET = DailyCallBudget(_limit_from_environment())


class AnthropicClient:
    """Forced-tool structured calls to the Anthropic Messages API."""

    def __init__(
        self,
        *,
        api_key: str,
        model: str,
        max_tokens: int,
        base_url: str = API_URL,
        timeout: float = DEFAULT_TIMEOUT_SECONDS,
        budget: DailyCallBudget | None = None,
        transport: Transport | None = None,
    ):
        self.api_key = api_key
        self.model = model
        self.last_model = model
        self.max_tokens = max_tokens
        self.base_url = base_url
        self.timeout = timeout
        self.budget = budget if budget is not None else _SHARED_BUDGET
        self._transport = transport or self._http_post

    def call_tool(
        self,
        *,
        system: str,
        user_text: str,
        schema: dict[str, Any],
        tool_name: str,
    ) -> dict[str, Any]:
        if not self.api_key:
            raise ProviderError("provider_unconfigured")
        self.budget.charge()
        # Newer models reject a forced tool_choice, so use "auto" and instruct the
        # model to answer only through the tool. If it does not call the tool, the
        # response is treated as invalid below and the analysis fails closed.
        system = (
            f"{system}\n\nReturn your answer only by calling the `{tool_name}` tool. "
            "Do not write any other text."
        )
        body = {
            "model": self.model,
            "max_tokens": self.max_tokens,
            "system": system,
            "messages": [{"role": "user", "content": user_text}],
            "tools": [
                {
                    "name": tool_name,
                    "description": "Return the result as structured data.",
                    "input_schema": schema,
                }
            ],
            "tool_choice": {"type": "auto"},
        }
        try:
            envelope = self.post_messages(body, charge=False)
        except ProviderError:
            raise
        try:
            stop_reason = envelope.get("stop_reason")
            if stop_reason in {"refusal", "max_tokens"}:
                raise ProviderError("provider_incomplete_or_refused")
            for block in envelope["content"]:
                if (
                    isinstance(block, dict)
                    and block.get("type") == "tool_use"
                    and block.get("name") == tool_name
                    and isinstance(block.get("input"), dict)
                ):
                    self.last_model = envelope.get("model") or self.model
                    return block["input"]
        except ProviderError:
            raise
        except (ValueError, KeyError, TypeError, AttributeError):
            raise ProviderError("provider_invalid_response") from None
        raise ProviderError("provider_invalid_response")

    def post_messages(
        self, body: dict[str, Any], *, timeout: float | None = None, charge: bool = True
    ) -> dict[str, Any]:
        """POST one Messages request and return the parsed envelope (used by the agent loop)."""
        if not self.api_key:
            raise ProviderError("provider_unconfigured")
        if charge:
            self.budget.charge()
        body = {"model": self.model, "max_tokens": self.max_tokens, **body}
        headers = {
            "x-api-key": self.api_key,
            "anthropic-version": API_VERSION,
            "content-type": "application/json",
        }
        try:
            status, raw = self._transport(self.base_url, body, headers, timeout or self.timeout)
        except ProviderError:
            raise
        except (URLError, TimeoutError, OSError):
            raise ProviderError("provider_unavailable") from None
        if not 200 <= status < 300 or len(raw) > MAX_RESPONSE_BYTES:
            raise ProviderError("provider_invalid_response")
        try:
            envelope = json.loads(raw)
        except ValueError:
            raise ProviderError("provider_invalid_response") from None
        if not isinstance(envelope, dict):
            raise ProviderError("provider_invalid_response")
        return envelope

    @staticmethod
    def _http_post(
        url: str, payload: dict[str, Any], headers: dict[str, str], timeout: float
    ) -> tuple[int, bytes]:
        request = Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            method="POST",
            headers=headers,
        )
        try:
            with urlopen(request, timeout=timeout) as response:
                data = response.read(MAX_RESPONSE_BYTES + 1)
                return response.status, data
        except HTTPError as error:
            if error.code == 429:
                raise ProviderError("provider_rate_limited") from None
            if error.code in {401, 403}:
                # A rejected key is a configuration problem, not an outage.
                raise ProviderError("provider_unconfigured") from None
            raise ProviderError("provider_unavailable") from None
        except (URLError, TimeoutError, OSError):
            raise ProviderError("provider_unavailable") from None


class AnthropicNormalizationProvider:
    """Ingredient-name matching. Same interface as OpenRouterNormalizationProvider.resolve."""

    def __init__(self, client: AnthropicClient):
        self.client = client

    @property
    def model(self) -> str:
        return self.client.model

    @property
    def last_model(self) -> str:
        return self.client.last_model

    @classmethod
    def from_environment(cls) -> "AnthropicNormalizationProvider":
        load_backend_env()
        return cls(
            AnthropicClient(
                api_key=os.environ.get("ANTHROPIC_API_KEY", ""),
                model=os.environ.get("ANTHROPIC_NORMALIZATION_MODEL") or DEFAULT_NORMALIZATION_MODEL,
                max_tokens=NORMALIZATION_MAX_TOKENS,
            )
        )

    def resolve(self, texts: list[str]) -> Any:
        return self._resolve_items([{"index": i, "text": text} for i, text in enumerate(texts)])

    def resolve_batch(self, items) -> Any:
        return self._resolve_items(items)

    def _resolve_items(self, items) -> Any:
        raw = self.client.call_tool(
            system=MATCHING_PROMPT, user_text=json.dumps(items, ensure_ascii=False),
            schema=MATCHING_SCHEMA, tool_name="ingredient_matching_v2",
        )
        return {"ingredients": validate_matching_output(raw, len(items))}


class AnthropicAnalysisProvider:
    """Evidence-grounded analysis. Same interface as OpenRouterAnalysisProvider.generate."""

    def __init__(self, client: AnthropicClient):
        self.client = client

    @property
    def model(self) -> str:
        return self.client.model

    @classmethod
    def from_environment(cls) -> "AnthropicAnalysisProvider":
        load_backend_env()
        return cls(
            AnthropicClient(
                api_key=os.environ.get("ANTHROPIC_API_KEY", ""),
                model=os.environ.get("ANTHROPIC_ANALYSIS_MODEL") or DEFAULT_ANALYSIS_MODEL,
                max_tokens=ANALYSIS_MAX_TOKENS,
            )
        )

    def generate(self, context: dict[str, Any]) -> Any:
        try:
            if agent_mode_enabled():
                return run_agent(
                    self.client,
                    system=ANALYSIS_PROMPT,
                    context=context,
                    final_tool_name="routine_analysis",
                    final_schema=ANALYSIS_SCHEMA,
                )
            return self.client.call_tool(
                system=ANALYSIS_PROMPT,
                user_text=json.dumps(context, ensure_ascii=False),
                schema=ANALYSIS_SCHEMA,
                tool_name="routine_analysis",
            )
        except ProviderError as error:
            mapped_code = {
                "provider_unconfigured": "not_configured",
                "provider_rate_limited": "rate_limited",
                "provider_incomplete_or_refused": "refused",
                "provider_invalid_response": "invalid_response",
            }.get(str(error), "unavailable")
            raise AIAnalysisProviderError(mapped_code) from None


def agent_mode_enabled() -> bool:
    """Tool-using agent loop instead of one prompt. Off unless AESTHELITY_AGENT_MODE=1."""
    load_backend_env()
    return os.environ.get("AESTHELITY_AGENT_MODE", "").strip().lower() in {"1", "true", "yes", "on"}


SUPPORTED_PROVIDERS = ("anthropic", "openrouter")


def ai_provider_name() -> str:
    """Which AI service to use. Anthropic unless AESTHELITY_AI_PROVIDER says otherwise.

    The Dockerfile and the Cloud Run docs both use anthropic, so the code default matches them.
    A value we do not know is an error, not a silent switch to another service.
    """
    load_backend_env()
    name = (os.environ.get("AESTHELITY_AI_PROVIDER") or "anthropic").strip().lower()
    if name not in SUPPORTED_PROVIDERS:
        raise ValueError(
            f"AESTHELITY_AI_PROVIDER={name!r} is not supported. Use one of: {', '.join(SUPPORTED_PROVIDERS)}."
        )
    return name


def normalization_provider_from_environment() -> Any:
    if ai_provider_name() == "anthropic":
        return AnthropicNormalizationProvider.from_environment()
    return OpenRouterNormalizationProvider.from_environment()


def analysis_provider_from_environment() -> Any:
    if ai_provider_name() == "anthropic":
        return AnthropicAnalysisProvider.from_environment()
    return OpenRouterAnalysisProvider.from_environment()
