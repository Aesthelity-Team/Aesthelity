"""User-scoped product library storage for LB-01 (save, status, list, remove).

Stores saved products at ``users/{uid}/library/{productID}`` via Firebase Admin
SDK. All operations require a verified Firebase ID token whose ``uid`` matches
the route owner. Duplicate entries for the same product are prevented across
both document IDs and referenced ``productPath`` / ``catalogID`` identifiers,
and each user's library is capped at ``MAX_LIBRARY_RECORDS`` (500) saved items.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from datetime import datetime, timezone
from typing import Any

from Backend.private_data import PrivateDataError, segment, validate_private_payload


LIBRARY_COLLECTION = "library"
MAX_LIBRARY_RECORDS = 500
MAX_INGREDIENTS = 200
MAX_TAGS = 50
ALLOWED_SOURCE_TYPES = frozenset({"catalog", "manual"})
ALLOWED_LIST_STATUSES = frozenset({"complete", "partial", "unavailable"})


def _validate_optional_str(
    data: Mapping[str, Any],
    keys: tuple[str, ...],
    *,
    max_len: int,
    allow_empty: bool = False,
) -> str | None:
    for key in keys:
        if key not in data or data[key] is None:
            continue
        value = data[key]
        if not isinstance(value, str):
            raise PrivateDataError(400, "INVALID_REQUEST", f"{key} must be a string.")
        if not allow_empty and not value.strip():
            raise PrivateDataError(400, "INVALID_REQUEST", f"{key} cannot be empty.")
        if len(value) > max_len:
            raise PrivateDataError(400, "INVALID_REQUEST", f"{key} exceeds maximum length.")
        return value
    return None


def _product_segment(value: Any) -> str:
    checked = segment(value)
    if checked != checked.strip():
        raise PrivateDataError(400, "INVALID_REQUEST", "Invalid product identifier.")
    return checked


def _extract_explicit_product_ids(data: Mapping[str, Any]) -> list[str]:
    found: list[str] = []
    for key in ("productID", "productId", "id"):
        if key not in data or data[key] is None:
            continue
        value = data[key]
        if not isinstance(value, str):
            raise PrivateDataError(400, "INVALID_REQUEST", f"{key} must be a string.")
        found.append(_product_segment(value))
    return found


def resolve_product_id(data: Mapping[str, Any], url_record_id: str | None) -> str:
    """Resolve and validate the canonical library product ID."""
    explicit_ids = _extract_explicit_product_ids(data)
    if len(set(explicit_ids)) > 1:
        raise PrivateDataError(
            400,
            "INVALID_REQUEST",
            "Conflicting product identifiers in library item.",
        )
    explicit_id = explicit_ids[0] if explicit_ids else None

    if url_record_id is not None:
        canonical = _product_segment(url_record_id)
        if explicit_id is not None and explicit_id != canonical:
            raise PrivateDataError(
                400,
                "INVALID_REQUEST",
                "Product ID in payload must match the URL record ID.",
            )
        return canonical

    if explicit_id is not None:
        return explicit_id

    catalog_id = _validate_optional_str(data, ("catalogID", "catalogId"), max_len=128)
    if catalog_id is not None:
        return _product_segment(catalog_id)

    product_path = data.get("productPath") or data.get("product_path")
    if isinstance(product_path, str) and product_path.strip():
        return _product_segment(product_path.rsplit("/", 1)[-1])

    raise PrivateDataError(400, "INVALID_REQUEST", "A valid productID is required.")


def validate_library_data(
    payload: Any,
    owner: str,
    url_record_id: str | None = None,
) -> tuple[str, dict[str, Any]]:
    """Validate and normalize a library item's envelope and ``data`` payload."""
    data = validate_private_payload(
        payload, owner, invalid_message="Invalid library item data."
    )
    if not data:
        raise PrivateDataError(400, "INVALID_REQUEST", "Library item data cannot be empty.")

    product_id = resolve_product_id(data, url_record_id)

    _validate_optional_str(data, ("name",), max_len=200)
    _validate_optional_str(data, ("title",), max_len=200)
    _validate_optional_str(data, ("brand",), max_len=200, allow_empty=True)
    _validate_optional_str(data, ("subtitle",), max_len=300, allow_empty=True)
    _validate_optional_str(data, ("category",), max_len=100)
    _validate_optional_str(data, ("notes",), max_len=2000, allow_empty=True)
    _validate_optional_str(data, ("catalogID", "catalogId"), max_len=128)

    source_type = data.get("sourceType")
    if "productPath" in data and "product_path" in data and data["productPath"] != data["product_path"]:
        raise PrivateDataError(
            400,
            "INVALID_REQUEST",
            "Conflicting productPath values in library item.",
        )
    if source_type is not None:
        if not isinstance(source_type, str) or source_type not in ALLOWED_SOURCE_TYPES:
            raise PrivateDataError(
                400,
                "INVALID_REQUEST",
                "sourceType must be catalog or manual.",
            )
        product_path = data.get("productPath") or data.get("product_path")
        if isinstance(product_path, str):
            expected_prefix = "products/" if source_type == "catalog" else f"users/{owner}/products/"
            if not product_path.startswith(expected_prefix):
                raise PrivateDataError(
                    400,
                    "INVALID_REQUEST",
                    "productPath does not match sourceType.",
                )

    for status_key in ("ingredientListStatus", "ingredient_list_status"):
        if status_key in data and data[status_key] is not None:
            status_val = data[status_key]
            if not isinstance(status_val, str) or status_val not in ALLOWED_LIST_STATUSES:
                raise PrivateDataError(
                    400,
                    "INVALID_REQUEST",
                    "ingredientListStatus must be complete, partial, or unavailable.",
                )
    if (
        data.get("ingredientListStatus") is not None
        and data.get("ingredient_list_status") is not None
        and data["ingredientListStatus"] != data["ingredient_list_status"]
    ):
        raise PrivateDataError(
            400,
            "INVALID_REQUEST",
            "Conflicting ingredientListStatus values in library item.",
        )

    if "ingredients" in data and data["ingredients"] is not None:
        ingredients = data["ingredients"]
        if (
            not isinstance(ingredients, list)
            or len(ingredients) > MAX_INGREDIENTS
            or any(not isinstance(item, str) or not item.strip() or len(item) > 500 for item in ingredients)
        ):
            raise PrivateDataError(
                400,
                "INVALID_REQUEST",
                f"ingredients must be an array of at most {MAX_INGREDIENTS} non-empty strings.",
            )

    for bool_key in ("isFictional", "is_fictional"):
        if bool_key in data and data[bool_key] is not None and type(data[bool_key]) is not bool:
            raise PrivateDataError(400, "INVALID_REQUEST", f"{bool_key} must be a boolean.")

    if "spf" in data and data["spf"] is not None:
        if type(data["spf"]) is not int or data["spf"] < 0:
            raise PrivateDataError(400, "INVALID_REQUEST", "spf must be a non-negative integer.")

    if "tags" in data and data["tags"] is not None:
        tags = data["tags"]
        if (
            not isinstance(tags, list)
            or len(tags) > MAX_TAGS
            or any(not isinstance(tag, str) or not tag.strip() or len(tag) > 64 for tag in tags)
        ):
            raise PrivateDataError(
                400,
                "INVALID_REQUEST",
                f"tags must be an array of at most {MAX_TAGS} non-empty strings.",
            )

    return product_id, dict(data)


def _canonical_dedup_tokens(record_id: str, data: Mapping[str, Any]) -> dict[str, str]:
    tokens: dict[str, str] = {"id": record_id.strip().casefold()}
    explicit = data.get("productID") or data.get("productId") or data.get("id")
    if isinstance(explicit, str) and explicit.strip():
        tokens["productID"] = explicit.strip().casefold()
    product_path = data.get("productPath") or data.get("product_path")
    if isinstance(product_path, str) and product_path.strip():
        normalized_path = product_path.strip().casefold()
        tokens["productPath"] = normalized_path
        if normalized_path.startswith("products/"):
            tokens.setdefault("catalogID", normalized_path.split("/", 1)[1])
    catalog_id = data.get("catalogID") or data.get("catalogId")
    if isinstance(catalog_id, str) and catalog_id.strip():
        tokens["catalogID"] = catalog_id.strip().casefold()
    return tokens


def _conflicts_with_existing(
    candidate_id: str,
    candidate_data: Mapping[str, Any],
    existing_docs: list[Any],
) -> tuple[bool, bool]:
    """Check existing library documents for exact or cross-ID duplicates.

    Returns ``(same_id_exists, duplicate_elsewhere)``.
    """
    candidate_tokens = _canonical_dedup_tokens(candidate_id, candidate_data)
    candidate_id_fold = candidate_tokens["id"]
    same_id_exists = False

    for doc in existing_docs:
        doc_id = doc.id
        doc_dict = doc.to_dict() or {}
        doc_data = doc_dict.get("data") if isinstance(doc_dict.get("data"), Mapping) else {}
        doc_tokens = _canonical_dedup_tokens(doc_id, doc_data)

        if doc_id == candidate_id:
            same_id_exists = True
            continue

        # Any other document sharing the same case-folded productID, productPath,
        # or catalogID would create a duplicate library entry.
        if doc_tokens["id"] == candidate_id_fold:
            return same_id_exists, True
        if candidate_tokens.get("productPath") and doc_tokens.get("productPath") == candidate_tokens["productPath"]:
            return same_id_exists, True
        if candidate_tokens.get("catalogID") and doc_tokens.get("catalogID") == candidate_tokens["catalogID"]:
            return same_id_exists, True
        if candidate_tokens.get("catalogID") and doc_tokens["id"] == candidate_tokens["catalogID"]:
            return same_id_exists, True
        if doc_tokens.get("catalogID") and doc_tokens["catalogID"] == candidate_id_fold:
            return same_id_exists, True

    return same_id_exists, False


def _run_in_transaction(db: Any, callback: Callable[[Any | None], Any]) -> Any:
    """Execute ``callback(transaction)`` atomically when Firestore supports it."""
    tx_factory = getattr(db, "transaction", None)
    if not callable(tx_factory):
        return callback(None)

    transaction = tx_factory()
    # Support FakeTransaction-style objects used in unit tests.
    if hasattr(transaction, "commit") and not hasattr(transaction, "_max_attempts"):
        result = callback(transaction)
        transaction.commit()
        return result

    try:
        from google.cloud.firestore_v1 import transactional
    except ImportError:
        from firebase_admin import firestore as admin_firestore

        transactional = admin_firestore.transactional

    @transactional
    def _runner(tx: Any) -> Any:
        return callback(tx)

    return _runner(transaction)


def _list_docs(collection: Any, transaction: Any | None) -> list[Any]:
    if transaction is not None:
        getter = getattr(collection, "get", None)
        if callable(getter):
            try:
                return list(getter(transaction=transaction))
            except TypeError:
                pass
    return list(collection.stream())


def _get_doc(ref: Any, transaction: Any | None) -> Any:
    if transaction is not None:
        try:
            return ref.get(transaction=transaction)
        except TypeError:
            pass
    return ref.get()


def _set_doc(ref: Any, value: dict[str, Any], transaction: Any | None) -> None:
    if transaction is not None and hasattr(transaction, "set"):
        transaction.set(ref, value)
        return
    ref.set(value)


def _delete_doc(ref: Any, transaction: Any | None) -> None:
    if transaction is not None and hasattr(transaction, "delete"):
        transaction.delete(ref)
        return
    ref.delete()


def _public_record(doc_id: str, raw: Mapping[str, Any] | None) -> dict[str, Any]:
    raw_dict = dict(raw or {})
    product_id = raw_dict.get("productID") or doc_id
    return {
        "id": doc_id,
        "ownerUID": raw_dict.get("ownerUID"),
        "productID": product_id,
        "data": raw_dict.get("data", {}),
        "savedAt": raw_dict.get("savedAt") or raw_dict.get("updatedAt"),
        "updatedAt": raw_dict.get("updatedAt"),
    }


def _matches_query(
    record: Mapping[str, Any],
    *,
    product_filter: str | None,
    category_filter: str | None,
    search_query: str | None,
) -> bool:
    data = record.get("data") if isinstance(record.get("data"), Mapping) else {}
    if product_filter:
        needle = product_filter.strip().casefold()
        candidates = (
            record.get("id"),
            record.get("productID"),
            data.get("productID"),
            data.get("productId"),
            data.get("catalogID"),
            data.get("catalogId"),
        )
        if not any(isinstance(c, str) and c.strip().casefold() == needle for c in candidates):
            return False

    if category_filter:
        cat_needle = category_filter.strip().casefold()
        category = data.get("category")
        if not isinstance(category, str) or category.strip().casefold() != cat_needle:
            return False

    if search_query:
        q = search_query.strip().casefold()
        if q:
            fields = (
                record.get("id"),
                record.get("productID"),
                data.get("name"),
                data.get("title"),
                data.get("brand"),
                data.get("category"),
                data.get("subtitle"),
                data.get("catalogID"),
                data.get("catalogId"),
            )
            if not any(isinstance(f, str) and q in f.casefold() for f in fields):
                return False

    return True


class LibraryStore:
    """User-scoped saved-product library operations for LB-01."""

    def __init__(self, db: Any):
        self.db = db

    def collection(self, actor: str | None, owner: str) -> Any:
        if not actor:
            raise PrivateDataError(401, "UNAUTHENTICATED", "Sign in is required.")
        if actor != owner:
            raise PrivateDataError(403, "FORBIDDEN", "Access denied.")
        segment(owner)
        return self.db.collection("users").document(owner).collection(LIBRARY_COLLECTION)

    def execute(
        self,
        actor: str | None,
        owner: str,
        record_id: str | None,
        method: str,
        payload: Any = None,
        query: Mapping[str, list[str]] | None = None,
    ) -> dict[str, Any]:
        collection = self.collection(actor, owner)
        assert actor is not None

        if record_id is None:
            if method == "GET":
                return self.list_items(collection, query=query)
            if method == "POST":
                return self.create_item(collection, actor, owner, payload)
            raise PrivateDataError(
                405,
                "METHOD_NOT_ALLOWED",
                "Use GET or POST on the library collection, or include a product ID.",
            )

        canonical_id = _product_segment(record_id)
        if method == "GET":
            return self.get_item(collection, canonical_id)
        if method == "PUT":
            return self.save_item(collection, actor, owner, canonical_id, payload)
        if method == "DELETE":
            return self.remove_item(collection, canonical_id)
        raise PrivateDataError(405, "METHOD_NOT_ALLOWED", "Use GET, PUT, or DELETE.")

    def list_items(
        self,
        collection: Any,
        *,
        query: Mapping[str, list[str]] | None = None,
    ) -> dict[str, Any]:
        params = query or {}
        product_filter = (params.get("productId") or params.get("productID") or [None])[0]
        category_filter = (params.get("category") or [None])[0]
        search_query = (params.get("q") or [None])[0]

        records = [
            _public_record(doc.id, doc.to_dict())
            for doc in collection.stream()
        ]
        filtered = [
            record
            for record in records
            if _matches_query(
                record,
                product_filter=product_filter,
                category_filter=category_filter,
                search_query=search_query,
            )
        ]
        # Newest saves first, deterministic tie-breaker by product ID.
        filtered.sort(key=lambda item: item["id"])
        filtered.sort(key=lambda item: str(item.get("savedAt") or ""), reverse=True)
        return {
            "records": filtered,
            "count": len(filtered),
            "savedProductIDs": [item["id"] for item in filtered],
        }

    def get_item(self, collection: Any, product_id: str) -> dict[str, Any]:
        doc = collection.document(product_id).get()
        if not doc.exists:
            raise PrivateDataError(404, "NOT_FOUND", "Library product not found.")
        return {
            "saved": True,
            "record": _public_record(doc.id, doc.to_dict()),
        }

    def create_item(
        self,
        collection: Any,
        actor: str,
        owner: str,
        payload: Any,
    ) -> dict[str, Any]:
        product_id, validated_data = validate_library_data(payload, owner, url_record_id=None)
        ref = collection.document(product_id)

        def _tx(transaction: Any | None) -> dict[str, Any]:
            existing_docs = _list_docs(collection, transaction)
            same_id_exists, duplicate_elsewhere = _conflicts_with_existing(
                product_id, validated_data, existing_docs
            )
            if same_id_exists or duplicate_elsewhere:
                raise PrivateDataError(
                    409,
                    "ALREADY_SAVED",
                    "This product is already saved in your library.",
                )
            if len(existing_docs) >= MAX_LIBRARY_RECORDS:
                raise PrivateDataError(
                    400,
                    "LIBRARY_LIMIT_EXCEEDED",
                    f"Library cannot exceed {MAX_LIBRARY_RECORDS} saved products.",
                )
            now = datetime.now(timezone.utc).isoformat()
            stored = {
                "ownerUID": actor,
                "productID": product_id,
                "data": validated_data,
                "savedAt": now,
                "updatedAt": now,
            }
            _set_doc(ref, stored, transaction)
            return {
                "created": True,
                "alreadySaved": False,
                "saved": True,
                "record": _public_record(product_id, stored),
            }

        return _run_in_transaction(self.db, _tx)

    def save_item(
        self,
        collection: Any,
        actor: str,
        owner: str,
        product_id: str,
        payload: Any,
    ) -> dict[str, Any]:
        canonical_id, validated_data = validate_library_data(payload, owner, url_record_id=product_id)
        ref = collection.document(canonical_id)

        def _tx(transaction: Any | None) -> dict[str, Any]:
            existing_docs = _list_docs(collection, transaction)
            same_id_exists, duplicate_elsewhere = _conflicts_with_existing(
                canonical_id, validated_data, existing_docs
            )
            if duplicate_elsewhere:
                raise PrivateDataError(
                    409,
                    "ALREADY_SAVED",
                    "This product is already saved in your library.",
                )

            existing_snapshot = _get_doc(ref, transaction)
            is_existing = bool(existing_snapshot.exists or same_id_exists)
            if not is_existing and len(existing_docs) >= MAX_LIBRARY_RECORDS:
                raise PrivateDataError(
                    400,
                    "LIBRARY_LIMIT_EXCEEDED",
                    f"Library cannot exceed {MAX_LIBRARY_RECORDS} saved products.",
                )
            now = datetime.now(timezone.utc).isoformat()
            if is_existing:
                existing_raw = existing_snapshot.to_dict() or {}
                saved_at = existing_raw.get("savedAt") or existing_raw.get("updatedAt") or now
                already_saved = True
                created = False
            else:
                saved_at = now
                already_saved = False
                created = True

            stored = {
                "ownerUID": actor,
                "productID": canonical_id,
                "data": validated_data,
                "savedAt": saved_at,
                "updatedAt": now,
            }
            _set_doc(ref, stored, transaction)
            return {
                "created": created,
                "alreadySaved": already_saved,
                "saved": True,
                "record": _public_record(canonical_id, stored),
            }

        return _run_in_transaction(self.db, _tx)

    def remove_item(self, collection: Any, product_id: str) -> dict[str, Any]:
        ref = collection.document(product_id)

        def _tx(transaction: Any | None) -> dict[str, Any]:
            snapshot = _get_doc(ref, transaction)
            existed = bool(snapshot.exists)
            if existed:
                _delete_doc(ref, transaction)
            return {
                "deleted": True,
                "removed": existed,
                "saved": False,
                "id": product_id,
            }

        return _run_in_transaction(self.db, _tx)
