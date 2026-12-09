"""AI-primary ingredient matching for #98 with catalog grounding.

AI proposes identities; the shared catalog resolver verifies exact names and
conservative unique spelling corrections independently of confidence wording.

Transport is OpenRouter's OpenAI-compatible API. Mia's analysis_engine code is
not modified; this module owns the #98 matching prompt and response validation.
"""

from __future__ import annotations

import json
import hashlib
import os
import re
import time
from collections.abc import Mapping, Sequence
from http.client import HTTPResponse, IncompleteRead
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

from Backend.agent.timeouts import AI_CALL_SECONDS
from Backend.ingredient_catalog import (name_key, resolve_ingredient_texts, correction_name_owners, supported_correction)
from Backend.agent.prompts.ingredient_matching_v2 import (
    FIELDS,
    PROMPT,
    PROMPT_VERSION,
    SCHEMA,
)


DEFAULT_BASE_URL = "https://openrouter.ai/api/v1"
DEFAULT_MODEL = "nvidia/nemotron-3.5-super-vl:free"
DEFAULT_FALLBACK_MODEL = "google/gemma-4-31b-it:free"
# Lined up with the other limits in Backend/agent/timeouts.py. The app gives up on most calls at 30s;
# this budget leaves room for auth, reference reads, and response handling, and it is shared by every
# model/format attempt plus the chunked body read.
DEFAULT_TIMEOUT = AI_CALL_SECONDS
PROVIDER_DEADLINE_SECONDS = AI_CALL_SECONDS
_READ_CHUNK_BYTES = 8192
MAX_RESPONSE_BYTES = 1_000_000
OPENAI_HOST_MARKERS = ("api.openai.com",)
MATCH_STATUSES = ("identified", "tentative", "unknown", "non-ingredient")
COVERAGE_VALUES = ("complete", "partial", "unknown")

# Re-exported so callers can use one module for the #98 AI step.
__all__ = [
    "COVERAGE_VALUES",
    "DEFAULT_BASE_URL",
    "DEFAULT_FALLBACK_MODEL",
    "DEFAULT_MODEL",
    "MATCH_STATUSES",
    "PROMPT_VERSION",
    "ProviderError",
    "OpenRouterNormalizationProvider",
    "apply_ai_normalization",
    "catalog_issue_status_rows",
    "coverage_for_rows",
    "empty_ai_failure_rows",
    "ground_ai_suggestions",
    "load_backend_env",
    "match_ingredients",
    "validate_matching_output",
]


_FENCE = re.compile(r"^```(?:json)?\s*|\s*```$", re.IGNORECASE)


class ProviderError(RuntimeError):
    """Only sanitized failure codes belong here."""


def load_backend_env(path: str | Path | None = None) -> bool:
    """Load Backend/.env into os.environ for keys that are not already set.

    Values are never logged or returned.
    """

    env_path = Path(path) if path is not None else Path(__file__).resolve().parent.parent / ".env"
    if not env_path.is_file():
        return False
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in {"'", '"'}:
            value = value[1:-1]
        if key and key not in os.environ:
            os.environ[key] = value
    return True


def _extract_json(text: str) -> Any:
    if not isinstance(text, str) or not text.strip():
        raise ProviderError("provider_invalid_response")
    stripped = _FENCE.sub("", text.strip()).strip()
    try:
        return json.loads(stripped)
    except ValueError:
        start, end = stripped.find("{"), stripped.rfind("}")
        if start >= 0 and end > start:
            try:
                return json.loads(stripped[start : end + 1])
            except ValueError:
                pass
        raise ProviderError("provider_invalid_response") from None


def validate_matching_output(output: Any, count: int) -> list[dict[str, Any]]:
    """Validate a v2 matching JSON object.

    Requires ``{"ingredients": [...]}`` with exactly ``count`` rows, sequential
    indices ``0..count-1``, statuses in identified|tentative|unknown, and the
    field invariants in ``Backend/agent/prompts/ingredient_matching_v2.py``. Raises
    ``ProviderError("provider_invalid_response")`` on any violation.
    """

    if not isinstance(output, dict) or set(output) != {"ingredients"}:
        raise ProviderError("provider_invalid_response")
    rows = output["ingredients"]
    if not isinstance(rows, list) or len(rows) != count:
        raise ProviderError("provider_invalid_response")
    cleaned: list[dict[str, Any]] = []
    for index, row in enumerate(rows):
        if not isinstance(row, dict) or set(row) != set(FIELDS):
            raise ProviderError("provider_invalid_response")
        if type(row["index"]) is not int or row["index"] != index:
            raise ProviderError("provider_invalid_response")
        if row["status"] not in MATCH_STATUSES:
            raise ProviderError("provider_invalid_response")
        for key in ("normalizedName", "bestGuess", "explanation"):
            value = row[key]
            if value is not None and (not isinstance(value, str) or not value.strip() or len(value) > 500):
                raise ProviderError("provider_invalid_response")
        if row["explanation"] is None:
            raise ProviderError("provider_invalid_response")
        status = row["status"]
        if status == "identified":
            valid = row["normalizedName"] is not None and row["bestGuess"] is None
        elif status == "tentative":
            valid = row["normalizedName"] is None
        else:
            valid = row["normalizedName"] is None and row["bestGuess"] is None
        if not valid:
            raise ProviderError("provider_invalid_response")
        cleaned.append({
            "index": index,
            "status": status,
            "normalizedName": row["normalizedName"].strip() if isinstance(row["normalizedName"], str) else None,
            "bestGuess": row["bestGuess"].strip() if isinstance(row["bestGuess"], str) else None,
            "explanation": row["explanation"].strip(),
        })
    return cleaned


def coverage_for_rows(rows: Sequence[Mapping[str, Any]]) -> str:
    """Matching coverage for the supplied list (Scenario 4), aligned with #99.

    Verified catalog identities (mapping == "confirmed") count as identified.
    Analysis knowledge and full-label attestation are independent.

    complete: every supplied row is confirmed
    partial:  at least one confirmed and at least one non-confirmed
    unknown:  empty list, or no confirmed rows
    """

    rows = [row for row in rows if row.get("excluded") is not True]
    if not rows:
        return "unknown"
    confirmed = 0
    for row in rows:
        if row.get("mapping") == "confirmed":
            confirmed += 1
    if confirmed == len(rows):
        return "complete"
    if confirmed == 0:
        return "unknown"
    return "partial"


def catalog_issue_status_rows(rows: Sequence[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Attach #98 issue statuses when AI matching is explicitly opted out.

    Catalog resolver rows reuse a ``status`` field for resolved/ambiguous/
    unknown kinds; overwrite it with the issue statuses used for coverage.
    """

    enriched: list[dict[str, Any]] = []
    for row in rows:
        out = dict(row)
        mapping = out.get("mapping")
        if mapping == "confirmed":
            out["status"] = "identified"
            out["normalizedName"] = out.get("canonicalName")
            out["bestGuess"] = None
            out["explanation"] = out.get("reason") or f"{out.get('tier') or 'loaded'}-catalog match"
        elif mapping == "uncertain":
            out["status"] = "tentative"
            out["normalizedName"] = None
            out["bestGuess"] = out.get("canonicalName") or out.get("suggestedID")
            out["explanation"] = out.get("reason") or "reference-catalog-only"
        elif mapping == "ambiguous":
            candidates = ", ".join(out.get("candidateIDs") or []) or "none"
            out["status"] = "tentative"
            out["normalizedName"] = None
            out["bestGuess"] = None
            out["explanation"] = f"ambiguous: {candidates}"
            out["reason"] = out.get("reason") or f"ambiguous: {candidates}"
        else:
            out["status"] = "unknown"
            out["normalizedName"] = None
            out["bestGuess"] = None
            out["explanation"] = out.get("reason") or "not_in_catalog"
        enriched.append(out)
    return enriched


def _base_row(index: int, text: str) -> dict[str, Any]:
    return {
        "index": index,
        "originalText": text,
        "status": "unknown",
        "mapping": "unmatched",
        "normalizedName": None,
        "bestGuess": None,
        "explanation": None,
        "matchedOn": None,
        "source": None,
        "ingredientID": None,
        "suggestedID": None,
        "candidateIDs": [],
        "canonicalName": None,
        "tier": None,
        "analysisEligible": False,
        "reason": "not_in_catalog",
    }


def empty_ai_failure_rows(texts: Sequence[str], *, failure_code: str = "ai-unavailable") -> list[dict[str, Any]]:
    """Build unknown rows that preserve every submitted string (Scenario 10).

    Used when the provider fails validation or transport. Callers must set
    top-level ``status: failed`` and must not present the run as complete.
    """

    rows: list[dict[str, Any]] = []
    for index, text in enumerate(texts):
        row = _base_row(index, text)
        if not name_key(text):
            row["reason"] = "empty_input"
            row["explanation"] = "empty_input"
        else:
            row["reason"] = failure_code
            row["explanation"] = failure_code
        rows.append(row)
    return rows


def _apply_catalog_hit(
    row: dict[str, Any],
    resolved: Mapping[str, Any],
    *,
    original_text: str,
    index: int,
    explanation: str,
    matched_on: str,
) -> dict[str, Any]:
    out = dict(resolved)
    out["index"] = index
    out["originalText"] = original_text
    out["matchedOn"] = matched_on
    out["source"] = resolved.get("source") or "ai"
    out["explanation"] = explanation
    out["bestGuess"] = None
    if resolved.get("mapping") == "confirmed":
        out["status"] = "identified"
        out["normalizedName"] = resolved.get("canonicalName")
        out["reason"] = resolved.get("reason") or "Verified catalog identity"
    else:
        # A Firestore-only ID without a loaded canonical name stays tentative.
        out["status"] = "tentative"
        out["normalizedName"] = None
        out["bestGuess"] = resolved.get("canonicalName") or resolved.get("suggestedID")
        out["reason"] = (
            f"ai-identified + reference-catalog-only ({resolved.get('suggestedID')}); {explanation}"
        )
    return out


def _tentative_row(
    index: int,
    original_text: str,
    *,
    best_guess: str | None,
    explanation: str,
    reason: str,
) -> dict[str, Any]:
    row = _base_row(index, original_text)
    row.update(
        status="tentative",
        mapping="uncertain",
        bestGuess=best_guess,
        explanation=explanation,
        reason=reason,
        matchedOn="ai-tentative",
        source="ai",
        suggestedID=None,
        ingredientID=None,
        analysisEligible=False,
    )
    return row


def _unknown_row(index: int, original_text: str, *, explanation: str, reason: str) -> dict[str, Any]:
    row = _base_row(index, original_text)
    row.update(
        status="unknown",
        mapping="unmatched",
        explanation=explanation,
        reason=reason,
        matchedOn=None,
        source="ai",
    )
    return row


CORRECTION_POLICY_VERSION = "catalog-text-support-v2"
MAX_AI_FALLBACK_ROWS = 24


def verified_proposal(text, proposal, approved_catalog, reference):
    """Verify intrinsic text support; context/model confidence cannot grant identity.

    Stage-one exact names/aliases and one-edit corrections win. AI may propose
    up to two edits in one word of at least ten letters, but the entire loaded
    catalog must have exactly one identity at that distance. Numbers, all other
    tokens and chemical qualifiers remain unchanged. Proposals themselves must
    be exact catalog names/aliases, never fuzzy-grounded inventions.
    """
    original = resolve_ingredient_texts([text], approved_catalog, reference)[0]
    if original.get("mapping") == "confirmed" or original.get("excluded"):
        return original
    if original.get("mapping") == "ambiguous" or not isinstance(proposal, str):
        return None
    hit = resolve_ingredient_texts([proposal], approved_catalog, reference)[0]
    if hit.get("mapping") != "confirmed" or str(hit.get("matchedOn", "")).startswith("verified-spelling-correction"):
        return None
    identity = supported_correction(text, correction_name_owners(approved_catalog, reference), max_edits=2)
    if identity is None or identity != hit["ingredientID"]:
        return None
    hit.update(originalText=text, matchedOn="ai-supported-correction", resolutionMethod="ai-supported-correction",
               correction={"originalText": text, "canonicalName": hit["canonicalName"], "policy": CORRECTION_POLICY_VERSION},
               reason=f"Corrected from {text}")
    return hit


def ground_ai_suggestions(
    texts: Sequence[str],
    suggestions: Sequence[Mapping[str, Any]],
    approved_catalog: Mapping[str, Any],
    reference: Any,
    *,
    db: Any = None,
) -> list[dict[str, Any]]:
    """Use server-verified exact identities or unique supported corrections.

    AI proposes names; catalog membership alone never verifies the input.
    The shared resolver also protects later analysis when it re-reads originals.
    """
    if len(texts) != len(suggestions):
        raise ProviderError("provider_invalid_response")
    # One bounded resolver call for the whole submission, never per fuzzy candidate.
    originals = resolve_ingredient_texts(list(texts), approved_catalog, reference, db=db)
    grounded = []
    for index, (text, ai_row, original) in enumerate(zip(texts, suggestions, originals)):
        explanation = ai_row["explanation"]
        if original.get("excluded") is True:
            grounded.extend(catalog_issue_status_rows([original]))
            continue
        if original.get("mapping") in {"confirmed", "uncertain"} and (
            original.get("ingredientID") or original.get("suggestedID")
        ):
            hit = _apply_catalog_hit({}, original, original_text=text, index=index,
                                     explanation=original.get("reason") or "Verified catalog identity",
                                     matched_on=original.get("matchedOn") or "name")
            hit["source"] = original.get("source")
            grounded.append(hit)
            continue
        if not name_key(text) or ai_row["status"] in {"unknown", "non-ingredient"}:
            grounded.append(_unknown_row(index, text, explanation=explanation,
                                         reason="empty_input" if not name_key(text) else (
                                             "ai-packaging-classification-unverified" if ai_row["status"] == "non-ingredient" else explanation)))
            continue
        proposal = ai_row.get("normalizedName") or ai_row.get("bestGuess")
        accepted = verified_proposal(text, proposal, approved_catalog, reference)
        if accepted is not None:
            grounded.append(_apply_catalog_hit({}, accepted, original_text=text, index=index,
                                               explanation=accepted.get("reason") or explanation,
                                               matched_on=accepted.get("matchedOn") or "name"))
            continue
        reason = "ai-tentative: unsupported or ambiguous identity"
        if original.get("mapping") == "ambiguous":
            reason = "ai-identified-ambiguous: " + ", ".join(original.get("candidateIDs") or [])
        elif proposal:
            # Local grounding only: unsupported proposals must not multiply DB reads.
            proposed = resolve_ingredient_texts([proposal], approved_catalog, reference, db=None)[0]
            if proposed.get("mapping") == "ambiguous":
                reason = "ai-identified-ambiguous: " + ", ".join(proposed.get("candidateIDs") or [])
            elif proposed.get("mapping") == "unmatched":
                reason = "ai-suggestion-not-in-catalog"
        grounded.append(_tentative_row(index, text, best_guess=proposal,
                                       explanation=explanation, reason=reason))
    return grounded


def _schema_rejected(error: HTTPError) -> bool:
    try:
        snippet = error.read(4000).decode("utf-8", "replace").lower()
    except Exception:
        return error.code in {400, 404, 422}
    return error.code in {400, 404, 422} and (
        "response_format" in snippet or "json_schema" in snippet or "json_object" in snippet or "schema" in snippet
    )


class OpenRouterNormalizationProvider:
    """OpenAI-compatible client, defaulting to OpenRouter, with a model fallback."""

    def __init__(
        self,
        *,
        api_key: str,
        model: str,
        fallback_model: str | None = DEFAULT_FALLBACK_MODEL,
        base_url: str = DEFAULT_BASE_URL,
        timeout: float = DEFAULT_TIMEOUT,
        deadline_seconds: float | None = None,
        transport: Any = None,
    ):
        self.api_key = api_key
        self.model = model
        self.fallback_model = fallback_model
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        if deadline_seconds is None:
            self.deadline_seconds = min(float(timeout), PROVIDER_DEADLINE_SECONDS)
        else:
            self.deadline_seconds = max(0.0, float(deadline_seconds))
        self.last_model = model
        self._default_transport = transport is None
        self._transport = transport or self._http_post

    @classmethod
    def from_environment(cls) -> "OpenRouterNormalizationProvider":
        load_backend_env()
        api_key = os.environ.get("OPENROUTER_API_KEY") or os.environ.get("OPENAI_API_KEY", "")
        model = os.environ.get("AESTHELITY_NORMALIZATION_MODEL") or DEFAULT_MODEL
        fallback = os.environ.get("AESTHELITY_NORMALIZATION_FALLBACK_MODEL") or DEFAULT_FALLBACK_MODEL
        base_url = (
            os.environ.get("OPENROUTER_BASE_URL")
            or os.environ.get("OPENAI_BASE_URL")
            or DEFAULT_BASE_URL
        )
        return cls(api_key=api_key, model=model, fallback_model=fallback, base_url=base_url)

    def _is_openai_host(self) -> bool:
        host = self.base_url.lower()
        return any(marker in host for marker in OPENAI_HOST_MARKERS)

    def _formats(self) -> list[str]:
        if self._is_openai_host():
            return ["json_schema"]
        return ["json_schema", "json_object", "plain"]

    def _headers(self) -> dict[str, str]:
        headers = {
            "Authorization": f"Bearer {self.api_key}",
            "Content-Type": "application/json",
        }
        if "openrouter.ai" in self.base_url.lower():
            headers["HTTP-Referer"] = "https://github.com/Aesthelity-Team/Aesthelity"
            headers["X-Title"] = "Aesthelity"
        return headers

    def _attempt_timeout(self, deadline: float) -> float:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProviderError("provider_unavailable")
        return min(self.timeout, remaining)

    def _call_transport(
        self,
        url: str,
        body: dict[str, Any],
        deadline: float,
    ) -> tuple[int, bytes]:
        timeout = self._attempt_timeout(deadline)
        headers = self._headers()
        if self._default_transport:
            return self._http_post(url, body, headers, timeout, deadline)
        return self._transport(url, body, headers, timeout)

    def _tighten_read_timeout(self, response: Any, deadline: float) -> None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProviderError("provider_unavailable")
        fp = getattr(response, "fp", None)
        raw = getattr(fp, "raw", None) if fp is not None else None
        sock = getattr(raw, "_sock", None) if raw is not None else None
        settimeout = getattr(sock, "settimeout", None)
        fileno = getattr(sock, "fileno", None)
        if not callable(settimeout) or not callable(fileno):
            return
        try:
            descriptor = fileno()
        except OSError:
            return
        if isinstance(descriptor, int):
            try:
                # A zero timeout is non-blocking and would not wait for a chunk.
                settimeout(max(remaining, 0.001))
            except OSError:
                return

    def _read_bounded(self, response: Any, deadline: float) -> bytes:
        """Read at most MAX_RESPONSE_BYTES + 1, stopping at `deadline`.

        HTTPResponse.read(n) blocks until n bytes or EOF, so a slow chunked
        body never trips a per-socket idle timeout. read1() returns after one
        chunk and the monotonic check applies between chunks.
        """

        parts: list[bytes] = []
        total = 0
        limit = MAX_RESPONSE_BYTES + 1
        streamed = isinstance(response, HTTPResponse)
        while total < limit:
            if time.monotonic() >= deadline:
                raise ProviderError("provider_unavailable")
            self._tighten_read_timeout(response, deadline)
            requested = min(_READ_CHUNK_BYTES, limit - total)
            try:
                if streamed:
                    chunk = response.read1(requested)
                else:
                    chunk = response.read(requested)
            except TimeoutError:
                raise ProviderError("provider_unavailable") from None
            except IncompleteRead:
                raise ProviderError("provider_unavailable") from None
            if not isinstance(chunk, (bytes, bytearray)):
                raise ProviderError("provider_invalid_response")
            if time.monotonic() >= deadline:
                raise ProviderError("provider_unavailable")
            if not chunk:
                break
            if len(chunk) > requested:
                parts.append(bytes(chunk[: limit - total]))
                break
            parts.append(bytes(chunk))
            total += len(chunk)
            if not streamed and len(chunk) < requested:
                break
        return b"".join(parts)

    def _http_post(
        self,
        url: str,
        payload: dict[str, Any],
        headers: dict[str, str],
        timeout: float,
        deadline: float | None = None,
    ) -> tuple[int, bytes]:
        if deadline is None:
            budget = self.deadline_seconds
            if timeout > 0:
                budget = min(budget, timeout)
            deadline = time.monotonic() + budget
        elif time.monotonic() >= deadline:
            raise ProviderError("provider_unavailable")
        request = Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            method="POST",
            headers=headers,
        )
        try:
            with urlopen(request, timeout=timeout) as response:
                return response.status, self._read_bounded(response, deadline)
        except TimeoutError:
            raise ProviderError("provider_unavailable") from None
        except HTTPError as error:
            if error.code == 429:
                raise ProviderError("provider_rate_limited") from None
            if _schema_rejected(error):
                raise ProviderError("provider_schema_unsupported") from None
            raise ProviderError("provider_unavailable") from None
        except URLError:
            raise ProviderError("provider_unavailable") from None

    def complete_messages(
        self,
        messages: Sequence[Mapping[str, str]],
        *,
        schema: Mapping[str, Any],
        schema_name: str,
        model: str | None = None,
    ) -> Any:
        """Run a structured chat request using this provider's shared transport."""
        if not self.api_key:
            raise ProviderError("provider_unconfigured")
        if not messages:
            raise ProviderError("provider_invalid_request")

        models = [model or self.model]
        if self.fallback_model and self.fallback_model not in models:
            models.append(self.fallback_model)

        deadline = time.monotonic() + self.deadline_seconds
        last_error: ProviderError | None = None
        for selected_model in models:
            for response_format in self._formats():
                if time.monotonic() >= deadline:
                    raise ProviderError("provider_unavailable")
                request_messages = [dict(message) for message in messages]

                if response_format != "json_schema":
                    system_index = next(
                        (i for i, message in enumerate(request_messages)
                         if message.get("role") == "system"),
                        None,
                    )
                    schema_instruction = (
                        "\nReturn only a JSON object matching this schema: "
                        + json.dumps(schema, ensure_ascii=False)
                    )
                    if system_index is None:
                        request_messages.insert(
                            0, {"role": "system", "content": schema_instruction}
                        )
                    else:
                        request_messages[system_index]["content"] += schema_instruction

                body: dict[str, Any] = {
                    "model": selected_model,
                    "messages": request_messages,
                    "temperature": 0,
                }
                if self._is_openai_host():
                    body["store"] = False

                elif "openrouter.ai" in self.base_url.lower():
                    body["provider"] = {
                        "data_collection": "deny",
                        "zdr": True,
                    }

                if response_format == "json_schema":
                    body["response_format"] = {
                        "type": "json_schema",
                        "json_schema": {
                            "name": schema_name,
                            "strict": True,
                            "schema": dict(schema),
                        },
                    }
                elif response_format == "json_object":
                    body["response_format"] = {"type": "json_object"}

                try:
                    url = f"{self.base_url}/chat/completions"
                    status, raw = self._call_transport(url, body, deadline)
                    if not 200 <= status < 300 or len(raw) > MAX_RESPONSE_BYTES:
                        raise ProviderError("provider_invalid_response")

                    envelope = json.loads(raw)
                    choice = envelope["choices"][0]
                    message = choice["message"]
                    if (
                        choice.get("finish_reason") not in {"stop", "end_turn", None}
                        or message.get("refusal")
                    ):
                        raise ProviderError("provider_incomplete_or_refused")

                    content = message.get("content")
                    if isinstance(content, list):
                        content = "".join(
                            part.get("text", "") if isinstance(part, dict) else str(part)
                            for part in content
                        )

                    result = _extract_json(content)
                    self.last_model = selected_model
                    return result
                except ProviderError as error:
                    last_error = error
                    if str(error) in {
                        "provider_rate_limited",
                        "provider_unavailable",
                    }:
                        break
                except (URLError, TimeoutError, OSError):
                    last_error = ProviderError("provider_unavailable")
                    break
                except (ValueError, KeyError, IndexError, TypeError, AttributeError):
                    last_error = ProviderError("provider_invalid_response")

        raise last_error or ProviderError("provider_unavailable")

    def _complete(
        self,
        texts: Sequence[str],
        model: str,
        fmt: str,
        deadline: float,
        contexts: Sequence[Mapping[str, Any]] | None = None,
    ) -> Any:
        system = PROMPT
        if fmt != "json_schema":
            system = PROMPT + "\nReturn only a JSON object matching this schema: " + json.dumps(SCHEMA, ensure_ascii=False)
        body: dict[str, Any] = {
            "model": model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": json.dumps(
                    [{"index": i, "text": t, **({"occurrences": contexts[i]["occurrences"]} if contexts is not None else {})}
                     for i, t in enumerate(texts)], ensure_ascii=False
                )},
            ],
            "temperature": 0,
        }
        if self._is_openai_host():
            body["store"] = False
        if fmt == "json_schema":
            body["response_format"] = {
                "type": "json_schema",
                "json_schema": {"name": "ingredient_matching_v2", "strict": True, "schema": SCHEMA},
            }
        elif fmt == "json_object":
            body["response_format"] = {"type": "json_object"}
        url = f"{self.base_url}/chat/completions"
        status, raw = self._call_transport(url, body, deadline)
        if len(raw) > MAX_RESPONSE_BYTES:
            raise ProviderError("provider_invalid_response")
        try:
            envelope = json.loads(raw)
            choice = envelope["choices"][0]
            message = choice["message"]
            if choice.get("finish_reason") not in {"stop", "end_turn", None} or message.get("refusal"):
                if choice.get("finish_reason") not in {"stop", "end_turn"}:
                    raise ProviderError("provider_incomplete_or_refused")
            content = message.get("content")
            if isinstance(content, list):
                content = "".join(
                    part.get("text", "") if isinstance(part, dict) else str(part) for part in content
                )
            return _extract_json(content)
        except ProviderError:
            raise
        except (ValueError, KeyError, IndexError, TypeError, AttributeError):
            raise ProviderError("provider_invalid_response") from None

    def resolve(self, texts: list[str]) -> Any:
        return self._resolve_request(texts)

    def resolve_batch(self, items) -> Any:
        return self._resolve_request([item["text"] for item in items], contexts=items)

    def _resolve_request(self, texts: list[str], contexts=None) -> Any:
        if not self.api_key or not self.model:
            raise ProviderError("provider_unconfigured")
        models = [self.model]
        if self.fallback_model and self.fallback_model != self.model:
            models.append(self.fallback_model)
        deadline = time.monotonic() + self.deadline_seconds
        last_error: ProviderError | None = None
        for model in models:
            for fmt in self._formats():
                if time.monotonic() >= deadline:
                    raise ProviderError("provider_unavailable")
                try:
                    output = validate_matching_output(
                        (self._complete(texts, model, fmt, deadline, contexts=contexts) if contexts is not None
                         else self._complete(texts, model, fmt, deadline)),
                        len(texts),
                    )
                    self.last_model = model
                    return {"ingredients": output}
                except ProviderError as error:
                    last_error = error
                    code = str(error)
                    if code == "provider_unconfigured":
                        raise
                    if code in {"provider_rate_limited", "provider_unavailable"}:
                        break
                    continue
                except (URLError, TimeoutError, OSError):
                    last_error = ProviderError("provider_unavailable")
                    break
        raise last_error or ProviderError("provider_unavailable")


def catalog_rows_for_texts(texts, approved_catalog, reference, *, db=None):
    """One deterministic lookup per distinct original, then restore every row."""
    unique = list(dict.fromkeys(texts))
    resolved = dict(zip(unique, resolve_ingredient_texts(unique, approved_catalog, reference, db=db)))
    return catalog_issue_status_rows([{**resolved[text], "index": index, "originalText": text}
                                     for index, text in enumerate(texts)])


def match_ingredients(
    texts: Sequence[str],
    approved_catalog: Mapping[str, Any],
    reference: Any,
    *,
    provider: Any,
    db: Any = None,
    cache: Any = None,
) -> tuple[list[dict[str, Any]], str, str | None, str]:
    """Catalog first, then one bounded unresolved-only AI batch; keep verified rows."""
    rows = catalog_rows_for_texts(list(texts), approved_catalog, reference, db=db)
    return resolve_rows_with_fallback(rows, approved_catalog, reference, provider=provider, cache=cache)


def resolve_rows_with_fallback(rows, approved_catalog, reference, *, provider, cache=None, occurrences=None):
    """Resolve only eligible rows, restoring order, duplicates and associations.

    Cache scope is text-only because acceptance requires intrinsic text support,
    never contextual inference. Cache hits are re-grounded; raw provider answers,
    unknowns and failures are never cached. Catalog/prompt/policy versions revoke
    prior entries. One batch (at most 24 distinct texts) shares the provider's
    existing 20-second deadline. No retries are added by this orchestration.
    """
    out = [dict(row) for row in rows]
    model = getattr(provider, "last_model", None) or getattr(provider, "model", None)
    material = {"approved": approved_catalog, "reference": getattr(reference, "version", None),
                "referenceFingerprint": getattr(reference, "identity_fingerprint", None),
                "policy": CORRECTION_POLICY_VERSION, "prompt": PROMPT_VERSION}
    version = hashlib.sha256(json.dumps(material, sort_keys=True).encode()).hexdigest()
    for row in out:
        row.setdefault("resolverVersion", CORRECTION_POLICY_VERSION)
        row.setdefault("resolutionCatalogVersion", version)
        row.setdefault("resolutionMethod", row.get("matchedOn") or "unresolved")
    memory = {}
    if cache is not None:
        memory = getattr(cache, "_validated_identity_memory", None)
        if memory is None:
            memory = {}
            setattr(cache, "_validated_identity_memory", memory)
    groups = {}
    for index, row in enumerate(out):
        if (row.get("mapping") not in {"unmatched", "uncertain"} or row.get("excluded") or
                row.get("reviewRequired") or not name_key(row.get("originalText", ""))):
            continue
        key = " ".join(row["originalText"].casefold().split())
        groups.setdefault(key, []).append(index)
    keys = {key: "identity-" + hashlib.sha256((version + key).encode()).hexdigest() for key in groups}
    pending, items = [], []
    def apply(key, hit, *, cached_hit=False):
        for index in groups[key]:
            row = dict(hit)
            row.update(index=rows[index]["index"], originalText=rows[index]["originalText"],
                       resolverVersion=CORRECTION_POLICY_VERSION, resolutionCatalogVersion=version,
                       resolutionMethod=hit.get("resolutionMethod") or hit.get("matchedOn") or "catalog")
            if row.get("correction"):
                row["correction"] = {**row["correction"], "originalText": row["originalText"]}
            if cached_hit:
                row["resolutionCacheHit"] = True
            out[index] = catalog_issue_status_rows([row])[0]
    # Already validated in-process results free batch slots without DB reads.
    remaining = []
    for key in groups:
        doc = memory.get(keys[key])
        text = rows[groups[key][0]]["originalText"]
        hit = verified_proposal(text, doc.get("canonicalName"), approved_catalog, reference) if doc else None
        if hit is not None and hit.get("mapping") == "confirmed":
            apply(key, hit, cached_hit=True)
        else:
            remaining.append(key)
    selected = remaining[:MAX_AI_FALLBACK_ROWS]
    cached = {}
    if cache is not None and selected:
        try:
            reader = getattr(cache, "get_identities", None) or cache.get_many
            cached = reader([keys[key] for key in selected])
        except Exception:
            pass
    for key in selected:
        doc = cached.get(keys[key])
        first = groups[key][0]
        text = rows[first]["originalText"]
        hit = verified_proposal(text, doc.get("canonicalName"), approved_catalog, reference) if isinstance(doc, Mapping) and doc.get("version") == version and doc.get("scope") == "intrinsic-text-only" else None
        if hit is not None and hit.get("mapping") == "confirmed":
            apply(key, hit, cached_hit=True)
            memory[keys[key]] = dict(doc)
            continue
        pending.append(key)
        owners = [occurrences[index] if occurrences is not None else {"productID": "review", "rowIndex": rows[index]["index"]}
                  for index in groups[key]]
        items.append({"index": len(items), "text": text, "occurrences": owners})
    if not items:
        status = "fallback_budget_exceeded" if len(remaining) > MAX_AI_FALLBACK_ROWS else "ok"
        return out, status, model, ("ok" if status == "ok" else "degraded")
    try:
        if provider is None:
            raise ProviderError("provider_unconfigured")
        raw = provider.resolve_batch(items) if callable(getattr(provider, "resolve_batch", None)) else provider.resolve([item["text"] for item in items])
        suggestions = validate_matching_output(raw if not isinstance(raw, list) else {"ingredients": raw}, len(items))
        grounded = ground_ai_suggestions([item["text"] for item in items], suggestions, approved_catalog, reference, db=None)
        writes = {}
        for key, hit in zip(pending, grounded):
            apply(key, hit)
            if hit.get("mapping") == "confirmed" and cache is not None:
                try:
                    doc = {"version": version, "scope": "intrinsic-text-only", "canonicalName": hit["canonicalName"],
                           "originalText": rows[groups[key][0]]["originalText"], "ingredientID": hit["ingredientID"],
                           "resolutionMethod": hit.get("resolutionMethod"), "policy": CORRECTION_POLICY_VERSION,
                           "catalogVersion": approved_catalog.get("version"), "referenceCatalogVersion": getattr(reference, "version", None),
                           "promptVersion": PROMPT_VERSION}
                    memory[keys[key]] = doc
                    if len(memory) > 1024:
                        memory.pop(next(iter(memory)), None)
                    writes[keys[key]] = doc
                except Exception:
                    pass
        if writes:
            try:
                writer = getattr(cache, "put_identities", None)
                if callable(writer):
                    writer(writes)
                else:
                    for key, doc in writes.items():
                        cache.put(key, doc)
            except Exception:
                pass
        status = "fallback_budget_exceeded" if len(remaining) > MAX_AI_FALLBACK_ROWS else "ok"
    except Exception as error:
        status = str(error) if isinstance(error, ProviderError) else "provider_unavailable"
        for key in pending:
            for index in groups[key]:
                out[index].update(reason="ai-unavailable", explanation="AI backup unavailable; retry verification.")
    for key in pending:
        for index in groups[key]:
            out[index]["fallbackAttempted"] = True
            out[index]["fallbackStatus"] = status
    for key in remaining[MAX_AI_FALLBACK_ROWS:]:
        for index in groups[key]:
            out[index].update(reason="fallback-budget-exceeded", explanation="Verification batch limit reached; retry unresolved rows.")
    run_status = "ok" if status == "ok" else ("degraded" if any(row.get("mapping") == "confirmed" for row in out) else "failed")
    return out, status, getattr(provider, "last_model", None) or model, run_status


def apply_ai_normalization(
    rows: list[dict[str, Any]],
    approved_catalog: Mapping[str, Any],
    reference: Any,
    *,
    provider: Any,
    db: Any = None,
) -> tuple[list[dict[str, Any]], str, str | None, int]:
    """Compatibility wrapper around ``match_ingredients`` using row originalText.

    Returns ``(rows, provider_status, model, attempted_count)``. Prefer
    ``match_ingredients`` for new call sites.
    """

    texts = [str(row.get("originalText") or "") for row in rows]
    matched, provider_status, model, _run_status = match_ingredients(
        texts, approved_catalog, reference, provider=provider, db=db
    )
    return matched, provider_status, model, len(texts)
