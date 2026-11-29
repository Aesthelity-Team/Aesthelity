"""Safe cleanups for messy ingredient names found on product labels.

Each function only proposes another way to read a name ("Octisalate 5%" -> "Octisalate").
Nothing here decides a match. The caller accepts a reading only if it exactly matches an
official ingredient name, so a cleanup can never invent an ingredient.
"""

from __future__ import annotations

import re
import unicodedata


def name_key(value: str) -> str:
    """Same exact-name key as the catalog: lower case, letters and digits only, one space between words."""
    return " ".join("".join(char.lower() if char.isalnum() else " " for char in value).split())


MAX_LOCANT = 20
MAX_CANDIDATES = 12

_LEADING_LOCANT = re.compile(r"^(\d+)-(?=[A-Za-z])")
_PERCENT = re.compile(r"\s*\(?\d+(?:[.,]\d+)?\s*%\)?")
_BRACKETS = re.compile(r"\s*\[[^\]]*\]")
_INSIDE = re.compile(r"[(\[]([^()\[\]]+)[)\]]")
_HEADING = re.compile(r"(?i)^\s*(?:ingr[eé]dients?|ingredientes?|inhaltsstoffe|zutaten|composition|inci)\s*[:：]\s*")
_AND = re.compile(r"(?i)\s+\(and\)\s+|\s+(?:and|&|et|und|y)\s+|\s*\+\s*|\s*;\s*")


def _ascii(value: str) -> str:
    return unicodedata.normalize("NFKD", value).encode("ascii", "ignore").decode("ascii")


def _squash(value: str) -> str:
    """Letters and digits only, lower case: spaces, hyphens and accents stop mattering."""
    return "".join(char for char in _ascii(value).lower() if char.isalnum())


def prepare(text: str, cut_sentences: bool = True) -> tuple[str, list[str]]:
    """Remove accents, a label heading ("Ingredients:") and trailing sentences. Returns (text, steps)."""
    value, steps = text.strip(), []
    plain = _ascii(value)
    if plain != value and plain.strip():
        value, steps = plain, steps + ["removed accents"]
    headed = _HEADING.sub("", value)
    if headed != value and headed.strip():
        value, steps = headed, steps + ["removed a label heading"]
    if cut_sentences and re.search(r"\.\s", value):
        first = value.split(". ")[0].strip()
        if first:
            value, steps = first, steps + ["kept the text before a full stop"]
    return value, steps


def split_parts(text: str) -> list[str]:
    """Two or more ingredients written as one entry ("A and B"), or [] when it is just one."""
    parts = [part.strip(" ,.") for part in _AND.split(prepare(text)[0]) if part and part.strip(" ,.")]
    return parts if len(parts) > 1 else []


def cleanup_candidates(text: str) -> list[tuple[str, str]]:
    """Other ways to read a messy label name, as (rule, cleaned text). Order is the order tried.

    Each candidate is only a suggestion: the report keeps it only if it exactly matches an
    official ingredient name, so a cleanup can never invent a match.
    """
    found: list[tuple[str, str]] = []

    def add(rule: str, value: str) -> None:
        value = " ".join(value.split()).strip(" ,;.")
        if (len(found) < MAX_CANDIDATES and value and name_key(value) and name_key(value) != name_key(text)
                and all(value != v for _, v in found)):
            found.append((rule, value))

    base, steps = prepare(text)
    if steps:
        add(" and ".join(steps), base)
    stripped = _PERCENT.sub("", base)
    if stripped != base:
        add("removed a percentage", stripped)
    if re.search(r"\s-\s|\s-(?=\w)|(?<=\w)-\s", base):
        add("joined a name split by a dash", re.sub(r"\s*-\s*", "", base))
        add("closed spaces around a dash", re.sub(r"\s*-\s*", "-", base))
    if re.search(r"-0-", base):
        add("zero read as the letter O", base.replace("-0-", "-O-"))
    if re.match(r"0-(?=[A-Za-z])", base):
        add("zero read as the letter O", "O-" + base[2:])
    if re.search(r"-01$", base):
        add("zero and one read as the letters OL", base[:-2] + "OL")
    locant = _LEADING_LOCANT.match(base)
    if locant and int(locant.group(1)) <= MAX_LOCANT:  # real chemical numbering, not "5000-..." or a code
        number = int(locant.group(1))
        for first in range(1, number):
            add("comma split in a chemical name", f"{first},{base}")
    outer = _BRACKETS.sub("", _INSIDE.sub(" ", stripped))
    parts = [part for part in re.split(r"\s*/\s*", outer) if part.strip()]
    if len(parts) > 1:
        for part in parts:
            add("two names joined with a slash", part)
    for inner in _INSIDE.findall(stripped):
        for part in re.split(r"\s*[,/]\s*", inner):
            add("used the name in brackets", part)
    if outer.strip() != base:
        add("removed the bracketed part", outer)
    return found


# Readings that are only trustworthy when every part of the entry is accounted for. The live
# matcher handles the slash case itself and skips the rest.
_LOOSE_RULES = ("two names joined with a slash", "used the name in brackets", "removed the bracketed part",
                "kept the text before a full stop")


def safe_candidates(text: str) -> list[tuple[str, str]]:
    """The readings the live matcher may try: they change the spelling but never drop a name."""
    return [(rule, value) for rule, value in cleanup_candidates(text)
            if not any(loose in rule for loose in _LOOSE_RULES)]


def slash_parts(text: str) -> list[str]:
    """Parts of "INCI name / common name" written as one entry, or [] when there is no slash."""
    stripped = _PERCENT.sub("", prepare(text, cut_sentences=False)[0])
    outer = _BRACKETS.sub("", _INSIDE.sub(" ", stripped))
    parts = [part.strip() for part in re.split(r"\s*/\s*", outer) if part.strip()]
    return parts if len(parts) > 1 else []
