"""Firestore-backed API for the Aesthelity iOS analysis demo.

Run from the repository root with ``python Backend/analysis_api.py``.
Local demo mode is intentionally loopback-only and skips ID-token verification;
all non-demo runs require a verified Firebase ID token for analysis requests.
"""

from __future__ import annotations

import copy
import hashlib
import json
import os
import sys
import threading
import time
from collections.abc import Mapping
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Mapping
from urllib.parse import parse_qs, unquote, urlparse
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from analysis_engine import AnalysisInputError  # noqa: E402
from analysis_engine.ai_analysis import (  # noqa: E402
    AIAnalysisInputError,
    OpenRouterAnalysisProvider,
    PROMPT_VERSION as ANALYSIS_VERSION,
    analyze_normalized_routine,
)
from analysis_engine.coverage import refresh_check_coverage
from analysis_engine.evaluate import _validate_routine  # noqa: E402
from analysis_engine.product_input import (  # noqa: E402
    _catalog_members,
    _parse_ingredient_row,
    ProductInputError,
    load_alias_catalog,
)
from Backend.agent.explanations import (
    PROMPT_VERSION as EXPLAIN_PROMPT_VERSION,
    AnthropicExplanationProvider,
    FirestoreExplanationCache,
    clean_skin,
    explain_ingredients,
    focus_mode_enabled,
    skin_key,
    subset_for_product,
)
from Backend.agent.allergens import flag_recorded_allergens
from Backend.agent.ai_normalization import load_backend_env
from Backend.agent.manager import AgentTeam
from Backend.agent.matching import (
    AnthropicBestGuessProvider,
    apply_no_rule_tier,
    explain_gray,
    guess_note,
    recognized_mode_enabled,
    summary_note,
)
from Backend.agent.research import FirestoreStore, KnowledgeCache, Researcher, research_note
from Backend.agent.resolve_unmatched import (
    AnthropicResolveProvider,
    ai_resolve_enabled,
    ai_resolved_note,
    apply_ai_resolved,
    describe_unmatched,
    expand_split_rows,
)
from Backend.agent.profiles import Profiles, attach_concerns, profiles_enabled
from Backend.private_data import PrivateDataStore, PrivateDataError
from Backend.authentication import verified_firebase_claims, verified_firebase_uid  # noqa: E402
from Backend.ingredient_alias_store import load_approved_alias_catalog  # noqa: E402
from Backend.analysis_engine_input import (  # noqa: E402
    LIST_STATUSES,
    AnalysisInputAdapterError,
    analysis_normalization,
    analysis_product,
    analysis_routine_normalization,
    canonical_records,
)
from Backend.analysis_reference_store import (  # noqa: E402
    AnalysisReferenceStoreError,
    load_approved_analysis_records,
)
from Backend.agent.ai_normalization import (  # noqa: E402
    PROMPT_VERSION as AI_PROMPT_VERSION,
    OpenRouterNormalizationProvider,
    catalog_issue_status_rows,
    catalog_rows_for_texts,
    coverage_for_rows,
    match_ingredients,
    resolve_rows_with_fallback,
    verified_proposal,
    CORRECTION_POLICY_VERSION,
)
from Backend.agent.anthropic_provider import (  # noqa: E402
    analysis_provider_from_environment,
    normalization_provider_from_environment,
)
from Backend.ingredient_catalog import (  # noqa: E402
    IngredientCatalogError,
    load_reference_index,
    resolve_ingredient_texts,
)
from Backend.ingredient_persistence import (  # noqa: E402
    IngredientPersistenceError,
    persist_matching_result,
)


CATALOG_PATH = ROOT / "Aesthelity" / "Aesthelity" / "Resources" / "SampleData" / "ingredient-aliases.json"
MAX_BODY_BYTES = 1_000_000
MAX_ANALYSIS_PRODUCTS = 50
MAX_ANALYSIS_ROWS = 200
_SUPPORTED_FINDING_OUTCOMES = {"caution", "conflict", "allergen"}


def _valid_firestore_document_id(value: Any) -> bool:
    if not isinstance(value, str) or not value.strip():
        return False
    if "/" in value or value in {".", ".."}:
        return False
    if value.startswith("__") and value.endswith("__"):
        return False
    try:
        return len(value.encode("utf-8")) <= 1500
    except UnicodeEncodeError:
        return False


PRODUCT_FIELDS = (
    "brand",
    "category",
    "subtype",
    "ingredients",
    "ingredient_list_status",
    "is_fictional",
    "name",
    "provenance",
    "source_ref",
    "source_url",
    "spf",
    "verified_on",
)


def _safe_image_url(value: Any) -> str | None:
    if not isinstance(value, str) or not value.strip() or len(value) > 2000:
        return None
    url = urlparse(value.strip())
    if url.scheme != "https" or not url.hostname or url.username or url.password:
        return None
    return value.strip()


def _camel_product(document_id: str, raw: dict[str, Any]) -> dict[str, Any]:
    if raw.get("id") != document_id:
        raise ValueError(f"Product {document_id!r} has a mismatched id field.")
    missing = [field for field in PRODUCT_FIELDS if field not in raw]
    if missing:
        raise ValueError(f"Product {document_id!r} is missing required fields: {', '.join(missing)}.")
    provenance = raw.get("provenance")
    if not isinstance(provenance, dict):
        raise ValueError(f"Product {document_id!r} has invalid provenance.")
    product = {
        "id": document_id,
        "brand": raw["brand"],
        "category": raw["category"],
        "subtype": raw["subtype"],
        "ingredients": raw["ingredients"],
        "ingredientListStatus": raw["ingredient_list_status"],
        "isFictional": raw["is_fictional"],
        "name": raw["name"],
        "provenance": {
            "kind": provenance.get("kind"),
            "verificationMethod": provenance.get("verification_method"),
            "note": provenance.get("note"),
        },
        "sourceRef": raw["source_ref"],
        "sourceUrl": raw["source_url"],
        "spf": raw["spf"],
        "verifiedOn": raw["verified_on"],
    }
    # Optional product photo. Only a plain https URL is passed through; anything else
    # is dropped so the app falls back to its category icon.
    if (image_url := _safe_image_url(raw.get("image_url"))) is not None:
        product["imageUrl"] = image_url
    return product


def _barcode_key(value: Any) -> str | None:
    if not isinstance(value, str) or len(value) not in (12, 13, 14):
        return None
    if not value.isascii() or not value.isdecimal():
        return None
    checksum = sum(int(digit) * (1 if i % 2 == 0 else 3)
                   for i, digit in enumerate(reversed(value)))
    if checksum % 10 != 0:
        return None
    # Treat EAN-13's leading-zero form as the same UPC-A code printed on pack.
    return value[1:] if len(value) == 13 and value.startswith("0") else value


def _barcode_index(products: Mapping[str, dict[str, Any]]) -> dict[str, list[dict[str, Any]]]:
    index: dict[str, list[dict[str, Any]]] = {}
    for product_id, product in products.items():
        value = product.get("barcode")
        if value is None and product_id.startswith("obf-"):
            value = product_id.removeprefix("obf-")
        if key := _barcode_key(value):
            index.setdefault(key, []).append(product)
    return index


PRODUCT_CATEGORIES = frozenset({"cleanser", "serum", "treatment", "moisturizer", "sunscreen", "toner", "mist", "mask"})


def _load_product_snapshot(path: Path) -> tuple[str, dict[str, dict[str, Any]]]:
    """Load an explicitly configured, pre-reviewed catalog once, with no database access."""
    with path.open("rb") as file:
        data = file.read(5_000_001)
    if len(data) > 5_000_000:
        raise ValueError("Catalog snapshot exceeds five megabytes.")
    payload = json.loads(data)
    if not isinstance(payload, dict) or payload.get("contractVersion") != 1:
        raise ValueError("Invalid catalog snapshot contract.")
    version, rows = payload.get("snapshotVersion"), payload.get("products")
    if not isinstance(version, str) or not version.strip() or len(version) > 128:
        raise ValueError("Catalog snapshot must have a version.")
    if not isinstance(rows, list) or not rows or len(rows) > 2_000:
        raise ValueError("Catalog snapshot must contain 1–2,000 products.")
    by_id = {}
    fields = ("name", "brand", "category", "subtype", "source_url", "source_ref", "verified_on")
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("Invalid catalog snapshot product.")
        product_id = row.get("id")
        ingredients, provenance = row.get("ingredients"), row.get("provenance")
        coverage = row.get("ingredient_list_status")
        if (not isinstance(product_id, str) or not product_id.strip() or product_id in by_id
                or "/" in product_id or product_id in {".", ".."}
                or any(not isinstance(row.get(k), str) or not row[k].strip() for k in fields)
                or row["category"] not in PRODUCT_CATEGORIES
                or row.get("is_fictional") is not False
                or coverage not in ("complete", "partial", "unavailable")
                or not isinstance(ingredients, list)
                or (coverage == "unavailable") != (not ingredients)
                or any(not isinstance(s, str) or not s.strip() for s in ingredients)
                or not isinstance(provenance, dict)
                or any(not isinstance(provenance.get(k), str) for k in ("kind", "verification_method", "note"))
                or not provenance["verification_method"].strip()
                or (row.get("spf") is not None and type(row["spf"]) is not int)):
            raise ValueError("Catalog snapshot requires unique, valid, verified real products.")
        source = urlparse(row["source_url"])
        if source.scheme != "https" or not source.hostname or source.username or source.password:
            raise ValueError("Catalog snapshot requires a valid HTTPS source URL.")
        product = _camel_product(product_id, row)
        if row.get("barcode") is not None:
            product["barcode"] = row["barcode"]
        by_id[product_id] = product
    return version.strip(), dict(sorted(by_id.items()))


def _error_body(code: str, message: str, request_id: str | None = None) -> dict[str, Any]:
    return {
        "error": {
            "code": code,
            "message": message,
            "fieldErrors": [],
            "requestID": request_id or str(uuid4()),
        }
    }


def _analysis_provider(server: Any) -> Any:
    """Use an injected provider in tests. Production builds OpenRouter from the environment once."""

    provider = getattr(server, "analysis_provider", None)
    if provider is not None:
        return provider
    provider = analysis_provider_from_environment()
    server.analysis_provider = provider
    return provider


MAX_EXPLAIN_INGREDIENTS = 80
MAX_EXPLAIN_TEXTS = 200
MAX_EXPLAIN_RESOLVED = 300
MAX_EXPLAIN_PRODUCTS = 12


def _explanation_provider(server: Any) -> Any:
    """Injected in tests; otherwise Anthropic when selected, else None (fallback text only)."""

    if hasattr(server, "explanation_provider"):
        return server.explanation_provider
    provider = AnthropicExplanationProvider.from_environment()
    server.explanation_provider = provider
    return provider


def _best_guess_provider(server: Any) -> Any:
    """Injected in tests; otherwise Anthropic when selected, else None (no guessing)."""

    if hasattr(server, "best_guess_provider"):
        return server.best_guess_provider
    provider = AnthropicBestGuessProvider.from_environment()
    server.best_guess_provider = provider
    return provider


def _resolve_provider(server: Any) -> Any:
    """Injected in tests; otherwise Anthropic when selected, else None (no AI identity step)."""

    if hasattr(server, "resolve_provider"):
        return server.resolve_provider
    provider = AnthropicResolveProvider.from_environment()
    server.resolve_provider = provider
    return provider


def _researcher(server: Any) -> Any:
    """Injected in tests; otherwise Anthropic when selected, else None (research off)."""

    if hasattr(server, "researcher"):
        return server.researcher
    researcher = Researcher.from_environment()
    server.researcher = researcher
    return researcher


def _knowledge_store(server: Any) -> Any:
    if hasattr(server, "knowledge_store"):
        return server.knowledge_store
    store = FirestoreStore(server.db)
    server.knowledge_store = store
    return store


def _profiles(server: Any) -> Profiles | None:
    """Web profiles (what an ingredient is, and any pore/breakout/dryness notes). None when off."""

    if hasattr(server, "profiles"):
        return server.profiles
    researcher = _researcher(server) if profiles_enabled() else None
    profiles = Profiles(_knowledge_store(server), researcher) if researcher is not None else None
    server.profiles = profiles
    return profiles


def _knowledge_cache(server: Any) -> KnowledgeCache:
    """One process-wide analysis-knowledge cache, shared by every request this server handles."""

    if getattr(server, "knowledge_cache", None) is None:
        server.knowledge_cache = KnowledgeCache()
    return server.knowledge_cache


def _agent_team(server: Any) -> AgentTeam:
    return AgentTeam(
        guesser=_best_guess_provider(server),
        researcher=_researcher(server),
        store=_knowledge_store(server),
        cache=_knowledge_cache(server),
        background=getattr(server, "background_research", _research_in_background),
    )


def _explanation_cache(server: Any) -> Any:
    if hasattr(server, "explanation_cache"):
        return server.explanation_cache
    cache = FirestoreExplanationCache(server.db)
    server.explanation_cache = cache
    return cache


def _reject_oversized_routine(products: list[dict[str, Any]]) -> None:
    if len(products) > MAX_ANALYSIS_PRODUCTS:
        raise AnalysisInputError("too-many-products", "products cannot exceed 50.")
    row_count = sum(len(product["ingredients"]) for product in products)
    if row_count > MAX_ANALYSIS_ROWS:
        raise AnalysisInputError("too-many-rows", "ingredients cannot exceed 200.")


def _recorded_allergies(allergies: Mapping[str, Any]) -> dict[str, Any]:
    if allergies["status"] == "unknown":
        return {"status": "unknown"}
    return {"status": "known", "ingredientIDs": list(allergies["ingredientIDs"])}


def _mark_unresolved(rows: list[dict[str, Any]], reason: str) -> None:
    for row in rows:
        if row.get("excluded") is True:
            continue
        row["mapping"] = "unmatched"
        row["status"] = "unknown"
        row["ingredientID"] = None
        row["suggestedID"] = None
        row["candidateIDs"] = []
        row["analysisEligible"] = False
        row["reason"] = reason


def _unverified_analysis_row(
    text: str,
    mapping: str,
    *,
    suggested_id: str | None = None,
    candidate_ids: tuple[str, ...] | list[str] = (),
    reason: str = "unverified-ingredient",
) -> dict[str, Any]:
    """A stored row the server will not treat as a confirmed identity."""

    row: dict[str, Any] = {
        "originalText": text,
        "mapping": "unmatched",
        "status": "unknown",
        "ingredientID": None,
        "suggestedID": None,
        "candidateIDs": [],
        "canonicalName": None,
        "analysisEligible": False,
        "tier": None,
        "reason": reason,
    }
    if mapping == "uncertain":
        row.update(mapping="uncertain", status="uncertain", suggestedID=suggested_id)
    elif mapping == "ambiguous":
        row.update(mapping="ambiguous", status="ambiguous", candidateIDs=list(candidate_ids))
    return row


def _row_for_stored_mapping(
    incoming: Mapping[str, Any], resolved: Mapping[str, Any], catalog=None, reference=None
) -> dict[str, Any]:
    """Accept independently verified server identities; retain review holds/conflicts."""
    text, mapping = incoming["original_text"], incoming["mapping"]
    if incoming.get("review_required") is True:
        out = _unverified_analysis_row(text, mapping if mapping != "confirmed" else "unmatched",
                                      suggested_id=incoming.get("suggested_id"),
                                      candidate_ids=incoming.get("candidate_ids") or (),
                                      reason="explicit-identity-review-required")
        out["reviewRequired"] = True
        return out
    resolved_id = resolved.get("ingredientID") if resolved.get("mapping") == "confirmed" else None
    if mapping == "confirmed":
        # A saved AI correction is a proposal again, not a trusted client ID.
        # Re-run the same catalog/text-support policy to avoid repeating AI.
        if resolved_id is None and catalog is not None:
            identity = incoming["ingredient_id"]
            approved = next((item for item in catalog.get("ingredients", []) if item["id"] == identity), None)
            record = reference.records.get(identity) if reference is not None else None
            name = approved["name"] if approved else (record or {}).get("canonicalName")
            accepted = verified_proposal(text, name, catalog, reference)
            if accepted is not None and accepted.get("ingredientID") == identity:
                return catalog_issue_status_rows([accepted])[0]
        if resolved_id is not None and resolved_id == incoming["ingredient_id"]:
            return dict(resolved)
        reason = "conflicting-confirmed-id" if resolved_id is not None else "unconfirmed-ingredient-id"
        out = _unverified_analysis_row(text, "unmatched", reason=reason)
        out.update(reviewRequired=True, claimedIngredientID=incoming["ingredient_id"],
                   serverIngredientID=resolved_id)
        return out
    if resolved_id is not None or resolved.get("excluded") is True or resolved.get("mapping") == "ambiguous":
        return dict(resolved)
    return _unverified_analysis_row(text, mapping, suggested_id=incoming.get("suggested_id"),
                                    candidate_ids=incoming.get("candidate_ids") or ())


def _formulation_entries(
    product: Mapping[str, Any], resolved: list[Mapping[str, Any]]
) -> list[dict[str, Any]]:
    entries: list[dict[str, Any]] = []
    for request_row, resolved_row in zip(product["ingredients"], resolved):
        formulation = request_row.get("formulation")
        if not isinstance(formulation, Mapping) or resolved_row.get("mapping") != "confirmed":
            continue
        ingredient_id = resolved_row.get("ingredientID")
        if not isinstance(ingredient_id, str):
            continue
        vehicle = formulation.get("vehicle")
        concentration = formulation.get("concentrationPercent")
        entries.append({
            "productID": product["productID"],
            "ingredientID": ingredient_id,
            "vehicle": vehicle,
            "concentrationPercent": concentration,
            "formulation": {"vehicle": vehicle, "concentrationPercent": concentration},
        })
    return entries


def _normalization_for_products(
    products: list[dict[str, Any]],
    catalog: Mapping[str, Any],
    reference: Any,
    catalog_version: int,
    db: Any,
    *,
    ai_resolver: Any = None,
    ai_store: Any = None,
    ai_notes: list[dict[str, Any]] | None = None,
    ai_profiles: Any = None,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    built = []
    flat, occurrences = [], []
    # Resolve distinct originals once, with one existing bounded DB fallback budget.
    unique_texts = list(dict.fromkeys(row["original_text"] for product in products for row in product["ingredients"]))
    deterministic = catalog_rows_for_texts(unique_texts, catalog, reference, db=db)
    by_text = dict(zip(unique_texts, deterministic))
    for product in products:
        texts = [row["original_text"] for row in product["ingredients"]]
        rows = []
        for index, incoming in enumerate(product["ingredients"]):
            row = _row_for_stored_mapping(incoming, by_text[incoming["original_text"]], catalog, reference)
            row.update(index=index, originalText=incoming["original_text"])
            rows.append(row)
            flat.append(row)
            occurrences.append({"productID": product["productID"], "rowIndex": index,
                                "nearbyText": texts[max(0, index - 1):index] + texts[index + 1:index + 2]})
        built.append((product, rows, True))
    verified, fallback_status, fallback_model, _run = resolve_rows_with_fallback(
        flat, catalog, reference, provider=ai_resolver, cache=ai_store, occurrences=occurrences)
    offset = 0
    for product, rows, _ in built:
        rows[:] = verified[offset:offset + len(rows)]
        offset += len(rows)
    converted: list[dict[str, Any]] = []
    formulations: list[dict[str, Any]] = []
    for product, rows, matches in built:
        if matches:
            formulations.extend(_formulation_entries(product, rows))
        converted.append(analysis_product(
            product["productID"],
            expand_split_rows(rows),
            catalog,
            list_status=product["listStatus"],
            reference=reference,
        ))
    envelope = analysis_normalization(
        converted,
        catalog_version=catalog_version,
        reference_catalog_version=getattr(reference, "version", None),
        provider_status="ok",
    )
    normalization = analysis_routine_normalization([envelope])
    normalization["verificationProviderStatus"] = fallback_status
    normalization["verificationAttempted"] = any(row.get("fallbackAttempted") for row in verified)
    normalization["verificationModel"] = fallback_model
    normalization["ingredientVerification"] = {
        "contractVersion": 1, "activeCatalogVersion": catalog_version,
        "resolverVersion": CORRECTION_POLICY_VERSION, "providerStatus": fallback_status,
        "referenceCatalogVersion": getattr(reference, "version", None),
        "products": [{"productID": product["productID"], "listStatus": product["listStatus"],
                      "coverage": coverage_for_rows(rows),
                      "status": "ok" if fallback_status == "ok" else (
                          "degraded" if any(row.get("mapping") == "confirmed" for row in rows) else "failed"),
                      "ingredients": catalog_issue_status_rows(rows)} for product, rows, _ in built],
    }
    return normalization, formulations


LIST_CACHE_VERSION = "list-v2"
LIST_CACHE_MAX_BYTES = 900_000  # a Firestore document must stay under 1 MiB


def _list_cache_days() -> int:
    try:
        return max(1, min(365, int(os.environ.get("AESTHELITY_EXPLAIN_CACHE_DAYS", "30"))))
    except ValueError:
        return 30


def _list_cache_key(payload: Mapping[str, Any]) -> str:
    """The same products, ingredient texts and skin type always give the same key."""
    basis = {
        "ids": payload.get("ingredientIDs", []), "texts": payload.get("ingredientTexts", []),
        "products": [[item.get("productID"), item.get("ingredientTexts", [])] for item in payload.get("products", [])],
        "skin": skin_key(clean_skin(payload.get("skin"))),
        "flagged": sorted(payload.get("flagged") or []) if focus_mode_enabled() else None,
    }
    return "listcache-" + hashlib.sha256(json.dumps(basis, sort_keys=True).encode()).hexdigest()[:40]


def _list_cache_version() -> str:
    return f"{LIST_CACHE_VERSION}:{EXPLAIN_PROMPT_VERSION}"


def _list_cache_get(store: Any, key: str) -> dict[str, Any] | None:
    """The saved finished answer, or None (missing, too old, from an older prompt, or no store)."""
    if store is None:
        return None
    try:
        doc = store.get_many([key]).get(key)
        stamp = datetime.fromisoformat(str(doc.get("savedAt"))) if doc else None
    except Exception:
        return None
    if not doc or doc.get("version") != _list_cache_version() or not isinstance(doc.get("body"), dict) or stamp is None:
        return None
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=timezone.utc)
    keep = min(_list_cache_days(), doc["ttlDays"]) if isinstance(doc.get("ttlDays"), int) and doc["ttlDays"] > 0 \
        else _list_cache_days()
    if datetime.now(timezone.utc) - stamp > timedelta(days=keep):
        return None
    return doc["body"]


def _list_cache_put(store: Any, key: str, body: Mapping[str, Any], *, days: int | None = None) -> bool:
    """Save the finished answer. `days` shortens how long it is used (for answers that still contain names
    nothing could identify, which may be identified later)."""
    if store is None:
        return False
    try:
        if len(json.dumps(body)) > LIST_CACHE_MAX_BYTES:
            return False
        store.put(key, {"key": key, "name": "ingredient list", "version": _list_cache_version(),
                        "savedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"), "ttlDays": days,
                        "body": dict(body)})
    except Exception:
        return False
    return True


def _inline_profile_limit() -> int:
    """How many new ingredient profiles may be researched while the app waits (default 0: answer from what is
    saved, and research the rest in the background so the next view has it). AESTHELITY_EXPLAIN_INLINE_PROFILES."""
    try:
        return max(0, min(10, int(os.environ.get("AESTHELITY_EXPLAIN_INLINE_PROFILES", "0"))))
    except ValueError:
        return 0


def _research_in_background(work: Any) -> None:
    def run() -> None:
        try:
            work()
        except Exception as error:
            print(f"Background ingredient research stopped: {type(error).__name__}")

    threading.Thread(target=run, daemon=True).start()


def _preserve_matching_gaps(result, required_gaps, original_coverage):
    """Optional research cannot override verified identity/list gaps.

    Knowledge gaps are deliberately not preserved here: they are recomputed from the final data by
    refresh_check_coverage, so a gap that enrichment actually filled does not stay attached, and one that is
    still open is reported again from the evidence itself."""
    if not required_gaps:
        return result
    present = {finding.get("findingID") for finding in result.get("findings", [])}
    result.setdefault("findings", []).extend(
        finding for finding in required_gaps if finding.get("findingID") not in present)
    result["completeness"] = "incomplete"
    coverage = result.setdefault("coverage", {})
    coverage["status"] = "incomplete"
    for key in ("unknownIngredientCount",):
        coverage[key] = original_coverage.get(key, 0)
    result.pop("displayLabel", None)
    result["summary"] = "The assessment has unresolved identity or ingredient list gaps. Review coverage details."
    return result


def _public_analysis_body(
    result: Mapping[str, Any],
    *,
    catalog_version: int,
    catalog_source: str,
    allergy_status: str | None = None,
) -> dict[str, Any]:
    """Map the engine result onto the #114 response. Coverage-only results are unknown."""

    product_ids = list(result.get("productIDs") or [])
    findings = list(result.get("findings") or [])
    completeness = result.get("completeness")
    supported = any(item.get("outcome") in _SUPPORTED_FINDING_OUTCOMES for item in findings)
    if supported:
        outcome = "findings"
    elif findings or completeness != "complete":
        outcome = "unknown"
        completeness = "incomplete"
    else:
        outcome = "noFindings"
        completeness = "complete"
    if outcome == "unknown":
        if (
            allergy_status == "unknown"
            and not any(item.get("ruleID") == "coverage.allergy-input-unknown" for item in findings)
        ):
            findings.append({
                "findingID": str(uuid4()),
                "ruleID": "coverage.allergy-input-unknown",
                "ruleStatus": "system-coverage",
                "outcome": "unknown",
                "categoryID": "coverage-gap",
                "productIDs": product_ids,
                "ingredientIDs": [],
                "explanation": (
                    "The routine does not say whether allergies were recorded, "
                    "so no allergen result is produced."
                ),
                "reason": "status unknown is not an empty allergy list.",
                "reasonCode": "allergy-status-unknown",
                "limitations": ["Unknown allergy status is not a known empty allergy list."],
            })
        if not findings:
            findings.append({
                "findingID": str(uuid4()),
                "ruleID": "coverage.analysis-incomplete",
                "ruleStatus": "system-coverage",
                "outcome": "unknown",
                "categoryID": "coverage-gap",
                "productIDs": product_ids,
                "ingredientIDs": [],
                "explanation": (
                    "The routine assessment is incomplete, so no conflict-free result is produced."
                ),
                "reason": "The assessment could not be completed with the supplied inputs or references.",
                "reasonCode": "analysis-incomplete",
                "limitations": ["An incomplete assessment is not treated as safe or conflict-free."],
            })
    coverage = dict(result.get("coverage") or {})
    coverage["status"] = completeness
    limited = coverage.get("limitedIngredients") or []
    if limited and not any(item.get("ruleID") == "coverage.analysis-knowledge-limited" for item in findings):
        # ONE finding for every identified ingredient whose checks lack information (older app versions render
        # each finding as a card). Identity is not in question; the per-ingredient detail is in coverage.
        count = len(limited)
        findings.append({
            "findingID": str(uuid4()),
            "ruleID": "coverage.analysis-knowledge-limited",
            "ruleStatus": "system-coverage",
            "outcome": "unknown",
            "categoryID": "coverage-gap",
            "productIDs": sorted({pid for item in limited for pid in item.get("productIDs", [])}),
            "ingredientIDs": [item["ingredientID"] for item in limited],
            "explanation": (f"Analysis information is limited for {count} identified ingredient{'s' if count != 1 else ''}, "
                            "so some checks could not be completed for "
                            f"{'them' if count != 1 else 'it'}. Their identities are not in question."),
            "reason": "Some checks lack information for identified ingredients.",
            "reasonCode": "analysis-knowledge-limited",
            "limitations": ["A check without information is not a safety conclusion."],
        })
    if outcome == "unknown":
        summary = "The assessment is incomplete. Review the coverage details. This is not a safety result."
    elif outcome == "noFindings" and coverage.get("noApplicableRules"):
        summary = "Nothing was flagged, and this is not a safety guarantee."  # the note below says why
    elif outcome == "noFindings":
        summary = (
            "No evidence-backed findings were returned from the approved references. "
            "This is not a safety guarantee."
        )
    else:
        summary = result.get("summary") or (
            "The assessment is incomplete or includes findings. Review the evidence and coverage details."
        )
    note = summary_note(coverage) + ai_resolved_note(coverage) + guess_note(coverage) + research_note(coverage)
    if note:
        summary = summary + note
    body: dict[str, Any] = {
        "contractVersion": 1,
        "ruleVersion": result.get("analysisVersion") or ANALYSIS_VERSION,
        "catalogSource": catalog_source,
        "analysisVersion": result.get("analysisVersion") or ANALYSIS_VERSION,
        "normalizationID": result.get("normalizationID"),
        "normalization": result.get("normalization"),
        "canonicalDataVersion": result.get("canonicalDataVersion"),
        "referenceVersion": result.get("referenceVersion"),
        "analysisProviderStatus": result.get("analysisProviderStatus"),
        "period": result["period"],
        "activeCatalogVersion": catalog_version,
        "outcome": outcome,
        "completeness": completeness,
        "productIDs": list(result.get("productIDs") or []),
        "findings": findings,
        "coverage": coverage,
        "limitations": list(result.get("limitations") or []),
        "summary": summary,
    }
    if result.get("ingredientVerification") is not None:
        body["ingredientVerification"] = result["ingredientVerification"]
    # The green label is only for routines where approved rules ran. "No saved rules apply" has none.
    if outcome == "noFindings" and completeness == "complete" and not coverage.get("noApplicableRules"):
        body["displayLabel"] = "No recorded conflicts"
    return body


class APIHandler(BaseHTTPRequestHandler):
    server_version = "AesthelityAnalysis/1.0"

    def __init__(self, *args: Any, **kwargs: Any):
        self.authenticated_uid: str | None = None
        self.authenticated_claims: Mapping[str, Any] | None = None
        super().__init__(*args, **kwargs)

    def do_GET(self) -> None:
        if self._private_route():
            return
        route = urlparse(self.path)
        if route.path == "/health":
            catalog, catalog_source = load_approved_alias_catalog(
                self.server.db, self.server.catalog
            )
            self._send(200, {
                "status": "ready",
                "contractVersion": 1,
                "activeCatalogVersion": catalog["version"],
                "catalogSource": catalog_source,
                "referenceCatalogVersion": getattr(self._reference_index(), "version", None),
                "firestoreDatabase": self.server.database_id,
            })
        elif route.path == "/api/v1/ingredient-aliases":
            catalog, catalog_source = load_approved_alias_catalog(
                self.server.db, self.server.catalog
            )
            self._send(200, {**catalog, "catalogSource": catalog_source})
        elif route.path.startswith("/api/v1/ingredients/"):
            self._get_ingredient(unquote(route.path.rsplit("/", 1)[-1]))
        elif route.path.startswith("/api/v1/barcodes/"):
            self._get_barcode(unquote(route.path.removeprefix("/api/v1/barcodes/")))
        elif route.path == "/api/v1/products":
            self._list_products()
        elif route.path.startswith("/api/v1/products/"):
            self._get_product(unquote(route.path.rsplit("/", 1)[-1]))
        else:
            self._send(404, _error_body("NOT_FOUND", "Route not found."))

    def do_POST(self) -> None:
        if self._private_route():
            return
        path = urlparse(self.path).path
        if path not in {"/api/v1/analyses", "/api/v1/ingredients/resolve", "/api/v1/ingredient-explanations"}:
            self._send(404, _error_body("NOT_FOUND", "Route not found."))
            return
        if not self._authorized():
            self._send(401, _error_body("UNAUTHENTICATED", "A valid Firebase ID token is required."))
            return
        if self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower() != "application/json":
            self._send(400, _error_body("INVALID_REQUEST", "Content-Type must be application/json."))
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0 or length > MAX_BODY_BYTES:
            self._send(400, _error_body("INVALID_REQUEST", "Request body is empty or too large."))
            return
        try:
            payload = json.loads(self.rfile.read(length))
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send(400, _error_body("INVALID_REQUEST", "Request body must be valid UTF-8 JSON."))
            return
        if not isinstance(payload, dict) or payload.get("contractVersion") != 1:
            self._send(400, _error_body("INVALID_REQUEST", "contractVersion must be 1."))
            return
        if path == "/api/v1/ingredients/resolve":
            self._resolve_ingredients(payload)
            return
        if path == "/api/v1/ingredient-explanations":
            self._explain_ingredients(payload)
            return
        self._analyze_posted_routine(payload)

    def _explain_ingredients(self, payload: dict[str, Any]) -> None:
        """Explain ingredients per product (`products`) and/or in total (`ingredientIDs`, `ingredientTexts`)."""
        ids = payload.get("ingredientIDs", [])
        texts = payload.get("ingredientTexts", [])
        products = payload.get("products", [])
        flagged_texts = payload.get("flagged")
        valid_strings = lambda values: isinstance(values, list) and all(  # noqa: E731
            isinstance(v, str) and v and len(v) <= 200 for v in values)
        if (
            not valid_strings(ids) or not valid_strings(texts) or not isinstance(products, list)
            or (flagged_texts is not None and (not valid_strings(flagged_texts) or len(flagged_texts) > MAX_EXPLAIN_TEXTS))
            or not (ids or texts or products)
            or len(ids) > MAX_EXPLAIN_INGREDIENTS or len(texts) > MAX_EXPLAIN_TEXTS
            or len(products) > MAX_EXPLAIN_PRODUCTS
            or any(
                not isinstance(item, dict) or not isinstance(item.get("productID"), str)
                or not item["productID"] or len(item["productID"]) > 200
                or not valid_strings(item.get("ingredientTexts", ["x"]))
                or len(item.get("ingredientTexts", [])) > MAX_EXPLAIN_TEXTS
                for item in products
            )
        ):
            self._send(400, _error_body(
                "INVALID_REQUEST",
                "Send ingredientIDs, ingredientTexts and/or products "
                f"(up to {MAX_EXPLAIN_PRODUCTS}) with non-empty ingredient strings.",
            ))
            return
        list_key = _list_cache_key(payload)
        saved = _list_cache_get(_knowledge_store(self.server), list_key)
        if saved is not None:
            print("Explanations: served from the saved copy (no AI calls)")
            self._send(200, saved)
            return
        try:
            reference = self._reference_index()
            catalog, _source = load_approved_alias_catalog(self.server.db, self.server.catalog)

            def resolve(values: list[str]) -> tuple[list[str], list[str]]:
                found: list[str] = []
                unmatched: list[str] = []
                if values:
                    for row in resolve_ingredient_texts(values, catalog, reference, db=None):
                        resolved = row.get("ingredientID") or row.get("suggestedID")
                        if resolved:
                            found.append(resolved)
                        else:
                            unmatched.append(row["originalText"])
                return found, unmatched

            requested = list(ids)
            flat_ids, flat_unmatched = resolve(texts)
            requested += flat_ids
            per_product: list[tuple[str, list[str], list[str]]] = []
            for item in products:
                found, unmatched = resolve(item.get("ingredientTexts", []))
                per_product.append((item["productID"], found, unmatched))
            started = time.monotonic()
            profiles = _profiles(self.server) if ai_resolve_enabled() else None
            unmatched_texts = [t for _, _, unmatched in per_product for t in unmatched] + flat_unmatched
            inline = _inline_profile_limit()
            described = describe_unmatched(
                unmatched_texts, catalog=catalog, reference=reference, profiles=profiles,
                store=_knowledge_store(self.server), research_limit=inline,
            ) if ai_resolve_enabled() else {}
            t_unmatched = time.monotonic() - started
            per_product = [
                (product_id, found + [d["id"] for t in unmatched
                                      if (d := described.get(t)) and d["id"] in (reference.records if reference else {})],
                 unmatched)
                for product_id, found, unmatched in per_product
            ]
            for _, found, _ in per_product:
                requested += found
            flagged = None
            if flagged_texts is not None and focus_mode_enabled():
                direct = [v for v in flagged_texts if v in reference.records] if reference else []
                flagged = direct + resolve([v for v in flagged_texts if v not in direct])[0]
            started = time.monotonic()
            body = explain_ingredients(
                requested[:MAX_EXPLAIN_RESOLVED],
                reference,
                provider=_explanation_provider(self.server),
                cache=_explanation_cache(self.server),
                skin=payload.get("skin"),
                flagged=flagged,
            )
            t_explain = time.monotonic() - started
            started = time.monotonic()
            web_profiles = _profiles(self.server) if profiles_enabled() else None
            later = copy.deepcopy({"groups": body.get("groups", [])})  # for the background fill below
            concern_stats = attach_concerns(body, reference, web_profiles, limit=inline)
            t_concerns = time.monotonic() - started
            body["unmatchedTexts"] = flat_unmatched
            body["products"] = []
            for product_id, found, unmatched in per_product:
                shown = {t: described[t] for t in unmatched if t in described}
                entry = {"productID": product_id, **subset_for_product(body, found, [])}
                entry["unmatchedTexts"] = [t for t in unmatched if t not in shown]
                entry["identifiedIngredients"] = [
                    {k: v for k, v in item.items() if k != "kind"}
                    for item in shown.values()
                ]
                body["products"].append(entry)
        except Exception:
            print("Ingredient explanations failed")
            self._send(500, _error_body("INTERNAL_ERROR", "Ingredient explanations could not be loaded."))
            return
        sources: dict[str, int] = {}
        for group in body.get("groups", []):
            for item in group.get("ingredients", []):
                sources[item.get("source", "?")] = sources.get(item.get("source", "?"), 0) + 1
        print(f"Explanations: unmatched names {t_unmatched:.1f}s, explaining {t_explain:.1f}s, "
              f"saved profiles {t_concerns:.1f}s; ingredients by source: "
              + ", ".join(f"{k}={v}" for k, v in sorted(sources.items())))
        self._send(200, body)
        # Save the finished answer so this product list is never built again. Only when nothing is still being
        # researched, so a half-finished answer is never frozen in.
        # A list that fell back to the plain database lines (the AI was down or failed) is never saved,
        # so the next request tries again instead of serving the fallback for 30 days.
        if not concern_stats.get("unresolved", 0) and body.get("providerStatus") == "ok":
            leftover = any(t not in described for t in unmatched_texts)
            _list_cache_put(_knowledge_store(self.server), list_key, body, days=1 if leftover else None)
        if inline == 0:
            _research_in_background(
                lambda: (
                    describe_unmatched(unmatched_texts, catalog=catalog, reference=reference, profiles=profiles,
                                       store=_knowledge_store(self.server)) if profiles is not None else None,
                    attach_concerns(later, reference, web_profiles),
                )
            )

    def _analyze_posted_routine(self, payload: dict[str, Any]) -> None:
        try:
            catalog, catalog_source = load_approved_alias_catalog(
                self.server.db, self.server.catalog
            )
            catalog_version, catalog_ids = _catalog_members(catalog)
            period, allergies, coapplication, products = _validate_routine(payload, catalog_ids)
            _reject_oversized_routine(products)
            reference = self._reference_index()
            ai_notes: list[dict[str, Any]] = []
            normalization, formulations = _normalization_for_products(
                products, catalog, reference, catalog_version, self.server.db,
                ai_resolver=getattr(self.server, "ai_provider", None) or normalization_provider_from_environment(),
                ai_store=_knowledge_store(self.server),
            )
            records = canonical_records(catalog, reference)
            _contract, references = load_approved_analysis_records(self.server.db, 1)
            result = analyze_normalized_routine(
                normalization,
                {
                    "period": period,
                    "recordedAllergies": _recorded_allergies(allergies),
                    "coapplication": coapplication or "unknown",
                    "formulationContext": formulations,
                    "skinProfile": (payload.get("researchContext") or {}).get("skin", {}),
                },
                records,
                references,
                _analysis_provider(self.server),
            )
            if result.get("analysisProviderStatus") not in (None, "ok", "normalization_unavailable"):
                print(f"AI analysis step did not complete: {result.get('analysisProviderStatus')}")
            required_gaps = [dict(finding) for finding in result.get("findings", [])
                             if finding.get("ruleID") == "coverage.unresolved-input"]
            original_coverage = dict(result.get("coverage", {}))
            result = apply_ai_resolved(result, ai_notes, allergy_status=allergies["status"])
            result = _agent_team(self.server).run(
                result, payload=payload, products=products, reference=reference,
                allergy_status=allergies["status"], allow_research=not normalization.get("verificationAttempted"),
            )
            result["verificationProviderStatus"] = normalization["verificationProviderStatus"]
            result["ingredientVerification"] = normalization["ingredientVerification"]
            result = apply_no_rule_tier(result, allergy_status=allergies["status"])
            # Last, so nothing above can hide it: a recorded allergen is always flagged.
            result = flag_recorded_allergens(result, ai_notes, allergies=_recorded_allergies(allergies))
            result = _preserve_matching_gaps(result, required_gaps, original_coverage)
            result = refresh_check_coverage(result)
            if recognized_mode_enabled():
                if result.get("completeness") != "complete":
                    for reason in explain_gray(result, allergy_status=allergies["status"]):
                        print(f"AESTHELITY-WHY-GRAY: {reason}")
        except (
            AnalysisInputError,
            AnalysisInputAdapterError,
            IngredientCatalogError,
            AIAnalysisInputError,
        ) as error:
            code = error.code if isinstance(error, AnalysisInputError) else "INVALID_REQUEST"
            self._send(400, _error_body(code, str(error)))
            return
        except AnalysisReferenceStoreError:
            print("Analysis references unavailable")
            self._send(503, _error_body("SERVICE_UNAVAILABLE", "Analysis is temporarily unavailable."))
            return
        except Exception:
            print("Analysis failed")
            self._send(500, _error_body("INTERNAL_ERROR", "The analysis could not be completed."))
            return
        self._send(200, _public_analysis_body(
            result,
            catalog_version=catalog_version,
            catalog_source=catalog_source,
            allergy_status=allergies["status"],
        ))

    def do_PUT(self) -> None:
        if not self._private_route():
            self._send(404, _error_body("NOT_FOUND", "Route not found."))

    def do_DELETE(self) -> None:
        if not self._private_route():
            self._send(404, _error_body("NOT_FOUND", "Route not found."))

    def _private_route(self) -> bool:
        parsed_url = urlparse(self.path)
        path = parsed_url.path
        if not (path == "/api/v1/users" or path.startswith("/api/v1/users/")):
            return False
        # Private storage NEVER inherits the fictional demo authentication bypass.
        self.authenticated_uid = None
        try:
            verifier = getattr(self.server, "token_verifier", None)
            if verifier is None:
                from firebase_admin import auth
                verifier = lambda token: auth.verify_id_token(
                    token, app=self.server.firebase_app, check_revoked=True)
            uid = verified_firebase_uid(self.headers.get("Authorization"), verifier)
            if not uid:
                raise PrivateDataError(401, "UNAUTHENTICATED", "Sign in is required.")
            parts = path.split("/")
            if len(parts) not in {6, 7} or any(not part for part in parts[1:]):
                raise PrivateDataError(404, "NOT_FOUND", "Route not found.")
            owner, kind = unquote(parts[4]), unquote(parts[5])
            record_id = unquote(parts[6]) if len(parts) == 7 else None
            store = PrivateDataStore(self.server.db)
            # Authorize before parsing a body or performing any database access.
            store.collection(uid, owner, kind)
            is_library_create = self.command == "POST" and kind == "library" and record_id is None
            if self.command == "POST" and not is_library_create:
                raise PrivateDataError(405, "METHOD_NOT_ALLOWED", "Use GET, PUT, or DELETE.")
            payload = None
            if self.command == "PUT" or is_library_create:
                if self.headers.get("Transfer-Encoding") or self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower() != "application/json":
                    raise PrivateDataError(400, "INVALID_REQUEST", "JSON body required.")
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    if not 0 < length <= MAX_BODY_BYTES:
                        raise ValueError()
                    payload = json.loads(self.rfile.read(length))
                except (ValueError, UnicodeError, RecursionError):
                    raise PrivateDataError(400, "INVALID_REQUEST", "Invalid JSON body.") from None
            query = parse_qs(parsed_url.query) if parsed_url.query else None
            result = store.execute(uid, owner, kind, record_id, self.command, payload, query=query)
            status = 201 if is_library_create else 200
            self._send(status, {"contractVersion": 1, **result})
        except PrivateDataError as error:
            self._send(error.status, _error_body(error.code, str(error)))
        except Exception:
            self._send(503, _error_body("SERVICE_UNAVAILABLE", "Private data is temporarily unavailable."))
        return True

    def _authorized(self) -> bool:
        if self.server.demo_mode:
            return True

        # Use an injected verifier when present so tests can run without real
        # Firebase Admin credentials.  Production always falls through to the
        # real SDK with check_revoked=True, matching the stricter policy already
        # used by _private_route so that explicitly-revoked tokens are rejected
        # even before they expire.
        verifier = getattr(self.server, "token_verifier", None)
        if verifier is None:
            def verifier(token: str) -> dict[str, Any]:  # type: ignore[misc]
                from firebase_admin import auth
                return auth.verify_id_token(
                    token, app=self.server.firebase_app, check_revoked=True
                )

        self.authenticated_claims = verified_firebase_claims(
            self.headers.get("Authorization"), verifier
        )
        if self.authenticated_claims is None:
            # Treat SDK/import/configuration errors as unavailable auth. Never
            # let an infrastructure error turn a protected request public.
            self.authenticated_uid = None
            return False
        self.authenticated_uid = str(self.authenticated_claims["uid"])
        return self.authenticated_uid is not None

    def _reference_index(self) -> Any:
        index = getattr(self.server, "reference_index", None)
        if index is None:
            index = load_reference_index(self.server.catalog)
            self.server.reference_index = index
        return index

    def _catalog_status_rows(self, rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
        """Attach issue statuses when AI matching is explicitly opted out."""

        return catalog_issue_status_rows(rows)

    def _resolve_ingredients(self, payload: dict[str, Any]) -> None:
        """AI-primary ingredient matching with catalog grounding.

        Default is AI matching (Scenario 1). Pass ``"ai": false`` for
        deterministic catalog-only lookup. Approved hits stay analysis-eligible;
        CosIng-only hits stay out of analysis under PD-03.

        Request validation (contractVersion already checked in ``do_POST``) runs
        before any AI call or Firestore write.
        """
        catalog, catalog_source = load_approved_alias_catalog(self.server.db, self.server.catalog)
        reference = self._reference_index()

        ai_flag = payload.get("ai", True)
        if ai_flag is not True and ai_flag is not False:
            self._send(400, _error_body("INVALID_REQUEST", "ai must be true or false when provided."))
            return

        texts = payload.get("ingredients")
        if not isinstance(texts, list):
            self._send(400, _error_body("INVALID_REQUEST", "ingredients must be an array of at most 200 strings."))
            return
        try:
            # Shape/size only — no AI and no Firestore writes.
            resolve_ingredient_texts(texts, catalog, reference, db=None)
        except IngredientCatalogError as error:
            self._send(400, _error_body("INVALID_REQUEST", str(error)))
            return

        reviewed = payload.get("reviewedIngredients")
        parsed_review = None
        if reviewed is not None:
            try:
                if not isinstance(reviewed, list) or len(reviewed) != len(texts):
                    raise ProductInputError("reviewedIngredients must match the submitted rows.")
                parsed_review = [_parse_ingredient_row(row, index) for index, row in enumerate(reviewed)]
                if any("index" in row and (type(row["index"]) is not int or row["index"] != index)
                       for index, row in enumerate(reviewed)):
                    raise ProductInputError("Reviewed indices must match the submitted row order.")
                if any(row["original_text"] != text for row, text in zip(parsed_review, texts)):
                    raise ProductInputError("Reviewed originalText must match the submitted rows.")
            except ProductInputError as error:
                self._send(400, _error_body("INVALID_REQUEST", str(error)))
                return

        persist_flag = payload.get("persist", False)
        if persist_flag is not True and persist_flag is not False:
            self._send(400, _error_body("INVALID_REQUEST", "persist must be true or false when provided."))
            return

        source_type = payload.get("sourceType", "manual")
        if "sourceType" in payload and source_type not in {"manual", "catalog"}:
            self._send(400, _error_body("INVALID_REQUEST", "sourceType must be manual or catalog."))
            return

        product_id = payload.get("productID")
        output_format = payload.get("format")
        if output_format is not None and output_format != "analysis-input":
            self._send(400, _error_body("INVALID_REQUEST", "format must be analysis-input when provided."))
            return
        list_status = payload.get("listStatus")
        if list_status is not None:
            if list_status not in LIST_STATUSES:
                self._send(400, _error_body("INVALID_REQUEST", "listStatus must be complete, partial, or unavailable."))
                return
            if list_status == "unavailable" and texts:
                self._send(400, _error_body("INVALID_REQUEST", "An unavailable list cannot have ingredient rows."))
                return

        owner_uid = getattr(self, "authenticated_uid", None)
        if persist_flag is True:
            if source_type not in {"manual", "catalog"}:
                self._send(400, _error_body("INVALID_REQUEST", "sourceType must be manual or catalog."))
                return
            if not _valid_firestore_document_id(product_id):
                self._send(400, _error_body(
                    "INVALID_REQUEST",
                    "productID must be a valid Firestore document ID when persist is true.",
                ))
                return
            # This Firebase custom claim must be set by trusted server tooling;
            # request fields such as sourceType never grant shared write access.
            claims = getattr(self, "authenticated_claims", None)
            if source_type == "catalog" and (
                not claims or claims.get("catalogWriter") is not True
            ):
                self._send(403, _error_body(
                    "FORBIDDEN",
                    "Catalog ingredient writes require an authorized catalog writer.",
                ))
                return
            if source_type == "manual" and not owner_uid:
                if self.server.demo_mode:
                    owner_uid = "demo-user"
                else:
                    self._send(401, _error_body("UNAUTHENTICATED", "A valid Firebase ID token is required to persist manual products."))
                    return

        provider_status = None
        model = None
        prompt_version = None
        run_status = "ok"
        failure_code = None
        if ai_flag is True:
            provider = getattr(self.server, "ai_provider", None) or normalization_provider_from_environment()
            if parsed_review is None:
                rows, provider_status, model, run_status = match_ingredients(
                    texts, catalog, reference, provider=provider, db=self.server.db, cache=_knowledge_store(self.server)
                )
            else:
                rows = catalog_rows_for_texts(texts, catalog, reference, db=self.server.db)
                rows = [{**_row_for_stored_mapping(incoming, row, catalog, reference), "index": index}
                        for index, (incoming, row) in enumerate(zip(parsed_review, rows))]
                rows, provider_status, model, run_status = resolve_rows_with_fallback(
                    rows, catalog, reference, provider=provider, cache=_knowledge_store(self.server))
            prompt_version = AI_PROMPT_VERSION
            if run_status != "ok":
                failure_code = provider_status
                provider_status = provider_status or "ai-unavailable"
        else:
            try:
                rows = self._catalog_status_rows(
                    resolve_ingredient_texts(texts, catalog, reference, db=self.server.db)
                )
            except IngredientCatalogError as error:
                self._send(400, _error_body("INVALID_REQUEST", str(error)))
                return

        if ai_flag is False and parsed_review is not None:
            rows = [{**_row_for_stored_mapping(incoming, row, catalog, reference), "index": index}
                    for index, (incoming, row) in enumerate(zip(parsed_review, rows))]
            rows = catalog_issue_status_rows(rows)
        coverage = coverage_for_rows(rows)
        body = {
            "contractVersion": 1,
            "status": run_status,
            "coverage": coverage,
            "activeCatalogVersion": catalog["version"],
            "catalogSource": catalog_source,
            "referenceCatalogVersion": getattr(reference, "version", None),
            "ingredients": rows,
            "uncertaintyPreserved": any(row.get("mapping") != "confirmed" for row in rows),
        }
        if failure_code is not None:
            body["failureCode"] = failure_code
        if ai_flag is True:
            body["providerStatus"] = provider_status
            body["model"] = model
            body["promptVersion"] = prompt_version

        if persist_flag is True:
            try:
                persisted = persist_matching_result(
                    self.server.db,
                    product_id=product_id,
                    rows=rows,
                    coverage=coverage,
                    source_type=source_type,
                    owner_uid=owner_uid,
                    submitted_ingredients=texts,
                    prompt_version=prompt_version,
                    model=model,
                    provider_status=provider_status,
                    run_status=run_status,
                    failure_code=failure_code,
                    list_status=list_status,
                )
            except IngredientPersistenceError as error:
                code = str(error)
                submitted = texts
                if code == "forbidden":
                    self._send(403, {
                        "contractVersion": 1,
                        "status": "failed",
                        "failureCode": code,
                        "coverage": coverage,
                        "ingredients": rows,
                        "submittedIngredients": submitted,
                        "error": _error_body("FORBIDDEN", "You do not own this product ingredient record.")["error"],
                    })
                    return
                if code == "conflict":
                    self._send(409, {
                        "contractVersion": 1,
                        "status": "failed",
                        "failureCode": code,
                        "coverage": coverage,
                        "ingredients": rows,
                        "submittedIngredients": submitted,
                        "error": _error_body("CONFLICT", "A product ingredient record with a different sourceType already exists.")["error"],
                    })
                    return
                # Scenario 10: never report success; keep submitted rows in the body.
                self._send(503, {
                    "contractVersion": 1,
                    "status": "failed",
                    "failureCode": code,
                    "coverage": coverage,
                    "ingredients": rows,
                    "submittedIngredients": submitted,
                    "error": _error_body("SERVICE_UNAVAILABLE", "Ingredient data could not be saved.")["error"],
                })
                return
            body["persisted"] = persisted

        if output_format == "analysis-input":
            try:
                product = analysis_product(
                    product_id if isinstance(product_id, str) and product_id.strip() else "scanned-product",
                    rows,
                    catalog,
                    list_status=list_status,
                    reference=reference,
                )
            except AnalysisInputAdapterError as error:
                self._send(400, _error_body("INVALID_REQUEST", str(error)))
                return
            body["analysisInput"] = analysis_normalization(
                [product],
                catalog_version=catalog["version"],
                reference_catalog_version=body["referenceCatalogVersion"],
                provider_status="ok",
                model=model,
                prompt_version=prompt_version,
            )
        self._send(200, body)

    def _get_ingredient(self, ingredient_id: str) -> None:
        reference = self._reference_index()
        record = reference.records.get(ingredient_id) if reference and ingredient_id else None
        if record is None:
            self._send(404, _error_body("INGREDIENT_NOT_FOUND", "The ingredient was not found."))
            return
        self._send(200, {
            "contractVersion": 1,
            "referenceCatalogVersion": reference.version,
            "ingredient": {key: value for key, value in record.items() if key not in {"name", "aliasKeys"}},
        })

    def _get_barcode(self, barcode: str) -> None:
        # This route is snapshot-only and never uses the analysis demo bypass.
        verifier = getattr(self.server, "token_verifier", None)
        if verifier is None:
            def verifier(token: str) -> Mapping[str, Any]:
                from firebase_admin import auth
                return auth.verify_id_token(token, app=self.server.firebase_app, check_revoked=True)

        claims = verified_firebase_claims(self.headers.get("Authorization"), verifier)
        firebase = claims.get("firebase") if claims else None
        if not claims or (isinstance(firebase, Mapping) and firebase.get("sign_in_provider") == "anonymous"):
            self._send(401, _error_body("UNAUTHENTICATED", "Sign in is required."))
            return

        key = _barcode_key(barcode)
        if key is None:
            self._send(400, _error_body("INVALID_BARCODE", "Enter a valid retail barcode."))
            return
        # Product document IDs are the scanned barcode digits without padding. This is
        # a single-document lookup and does not require loading a QA snapshot or
        # scanning the products collection.
        try:
            document = self.server.db.collection("products").document(key).get()
            if not document.exists:
                self._send(200, {"contractVersion": 1, "barcodeKey": key, "status": "missing"})
                return
            product = _camel_product(document.id, document.to_dict() or {})
        except Exception as error:
            print(f"Firestore barcode lookup failed: {type(error).__name__}: {error}")
            self._send(500, _error_body("INTERNAL_ERROR", "The barcode product could not be loaded."))
            return

        result = {"contractVersion": 1, "barcodeKey": key}
        result["status"] = "matched" if product["ingredientListStatus"] == "complete" else "partial"
        result["product"] = product
        self._send(200, result)

    def _list_products(self) -> None:
        snapshot = getattr(self.server, "product_snapshot", None)
        if snapshot is not None:
            version, products = snapshot
            self._send(200, {"contractVersion": 1, "snapshotVersion": version, "products": list(products.values())})
            return
        try:
            documents = sorted(self.server.db.collection("products").stream(), key=lambda doc: doc.id)
            products = [_camel_product(document.id, document.to_dict() or {}) for document in documents]
        except Exception as error:
            print(f"Firestore catalog read failed: {type(error).__name__}: {error}")
            self._send(500, _error_body("INTERNAL_ERROR", "The product catalog could not be loaded."))
            return
        self._send(200, {"contractVersion": 1, "products": products})

    def _get_product(self, product_id: str) -> None:
        if not product_id or "/" in product_id:
            self._send(404, _error_body("PRODUCT_NOT_FOUND", "The product was not found."))
            return
        try:
            document = self.server.db.collection("products").document(product_id).get()
            if not document.exists:
                self._send(404, _error_body("PRODUCT_NOT_FOUND", "The product was not found."))
                return
            product = _camel_product(document.id, document.to_dict() or {})
        except Exception as error:
            print(f"Firestore product read failed: {type(error).__name__}: {error}")
            self._send(500, _error_body("INTERNAL_ERROR", "The product could not be loaded."))
            return
        self._send(200, {"contractVersion": 1, "product": product})

    def _send(self, status: int, body: dict[str, Any]) -> None:
        encoded = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(encoded)

    def log_message(self, format: str, *args: Any) -> None:
        print(f"{self.address_string()} {format % args}")


class AnalysisHTTPServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(
        self, address: tuple[str, int], *, db: Any, app: Any, catalog: dict[str, Any],
        database_id: str, demo_mode: bool,
        product_snapshot: tuple[str, dict[str, dict[str, Any]]] | None = None,
    ):
        super().__init__(address, APIHandler)
        self.db = db
        self.firebase_app = app
        self.catalog = catalog
        self.database_id = database_id
        self.demo_mode = demo_mode
        self.reference_index = None
        self.product_snapshot = product_snapshot
        self.product_barcodes = _barcode_index(product_snapshot[1]) if product_snapshot is not None else None


def main() -> None:
    load_backend_env()
    snapshot_file = os.environ.get("AESTHELITY_PRODUCT_SNAPSHOT_PATH")
    if snapshot_file is not None:
        try:
            product_snapshot = _load_product_snapshot(Path(snapshot_file))
        except (OSError, ValueError) as exc:
            raise SystemExit(f"Configured product snapshot could not be loaded: {exc}") from exc
    else:
        product_snapshot = None
    project_id = os.environ.get("FIREBASE_PROJECT_ID", "aesthelity-2026")
    database_id = os.environ.get("FIRESTORE_DATABASE_ID", "ogdb")
    host = os.environ.get("AESTHELITY_API_HOST", "127.0.0.1")
    port = int(os.environ.get("AESTHELITY_API_PORT") or os.environ.get("PORT") or "8765")
    demo_mode = os.environ.get("AESTHELITY_DEMO_MODE", "0").lower() in {"1", "true", "yes"}
    if demo_mode and host not in {"127.0.0.1", "localhost", "::1"}:
        raise SystemExit("AESTHELITY_DEMO_MODE may only bind to loopback.")

    try:
        import firebase_admin
        from firebase_admin import credentials, firestore
    except ImportError as error:
        raise SystemExit("Install Backend/requirements.txt before starting the API.") from error

    catalog = load_alias_catalog(CATALOG_PATH)
    reference_index = load_reference_index(catalog)
    app = firebase_admin.initialize_app(
        credentials.ApplicationDefault(),
        {"projectId": project_id},
    )
    db = firestore.client(app=app, database_id=database_id)
    server = AnalysisHTTPServer(
        (host, port), db=db, app=app, catalog=catalog,
        database_id=database_id, demo_mode=demo_mode, product_snapshot=product_snapshot,
    )
    server.reference_index = reference_index
    if product_snapshot is not None:
        print(f"Product catalog: local snapshot {product_snapshot[0]} ({len(product_snapshot[1])} products)")
    print(f"API listening at http://{host}:{port}")
    print(f"Firestore: project={project_id}, database={database_id}, collection=products")
    print(
        f"Bundled alias fallback version: {catalog['version']}; "
        "active alias source: ingredientAliasCatalogs/active; "
        f"analysis engine: {ANALYSIS_VERSION}"
    )
    if reference_index is None:
        print("Full ingredient catalog: unavailable (Backend/data/cosing_ingredients.json.gz missing or invalid)")
    else:
        print(f"Full ingredient catalog: {reference_index.version}, {len(reference_index.records)} ingredients")
    print("Auth: local demo bypass" if demo_mode else "Auth: Firebase ID token required for analysis")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("Stopping Aesthelity analysis API.")
    finally:
        server.server_close()
        firebase_admin.delete_app(app)


if __name__ == "__main__":
    main()

