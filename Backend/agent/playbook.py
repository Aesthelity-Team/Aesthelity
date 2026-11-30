"""Builds each AI job's system prompt from the one file PROMPTS.md in this folder.

A job's prompt = the three `## shared:` sections (soul, identity, user) + its own `## lane: <name>` section.
The first line of a lane, `version: name-v1`, is stored with anything the AI produces. Change it only when you
want old results produced again, so old results are researched again (that costs money).
"""

from __future__ import annotations

import re
from functools import lru_cache
from pathlib import Path
from typing import NamedTuple

HERE = Path(__file__).resolve().parent
PROMPTS_FILE = HERE / "PROMPTS.md"
SHARED = ("soul", "identity", "user")
_SECTION = re.compile(r"(?m)^## (shared|lane): (\S+)[ \t]*$")


class Playbook(NamedTuple):
    system: str
    version: str


@lru_cache(maxsize=None)
def _sections() -> dict[tuple[str, str], str]:
    text = PROMPTS_FILE.read_text(encoding="utf-8")
    matches = list(_SECTION.finditer(text))
    out: dict[tuple[str, str], str] = {}
    for n, match in enumerate(matches):
        end = matches[n + 1].start() if n + 1 < len(matches) else len(text)
        out[(match.group(1), match.group(2))] = text[match.end():end].strip()
    return out


@lru_cache(maxsize=None)
def load(lane: str) -> Playbook:
    """lane is a `## lane:` name in PROMPTS.md: research, label, identify, resolve, profile or explain."""
    sections = _sections()
    if ("lane", lane) not in sections:
        raise ValueError(f"PROMPTS.md has no '## lane: {lane}' section")
    first, _, rest = sections[("lane", lane)].partition("\n")
    if not first.startswith("version:"):
        raise ValueError(f"The '{lane}' section of PROMPTS.md must start with a 'version:' line")
    version = first.split(":", 1)[1].strip()
    shared = [sections[("shared", name)] for name in SHARED]
    return Playbook("\n\n".join([*shared, rest.strip()]), version)
