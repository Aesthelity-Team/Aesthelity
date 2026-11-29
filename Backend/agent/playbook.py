"""Builds each lane's system prompt from the plain-text files in this folder.

A lane's prompt = identity/soul.md + identity/identity.md + identity/user.md + its own
playbooks/<lane>.md. Editing those files changes how the agent behaves; no Python needed.
The first line of a playbook, `version: name-v1`, is stored with anything the agent
produces. Change it when you change what the agent should produce, so old results are
researched again.
"""

from __future__ import annotations

from functools import lru_cache
from pathlib import Path
from typing import NamedTuple

HERE = Path(__file__).resolve().parent
IDENTITY_FILES = ("soul.md", "identity.md", "user.md")


class Playbook(NamedTuple):
    system: str
    version: str


@lru_cache(maxsize=None)
def load(lane: str) -> Playbook:
    """lane is a file name in playbooks/ without .md: research, label, identify or explain."""
    text = (HERE / "playbooks" / f"{lane}.md").read_text(encoding="utf-8")
    first, _, rest = text.partition("\n")
    if not first.startswith("version:"):
        raise ValueError(f"playbooks/{lane}.md must start with a 'version:' line")
    version = first.split(":", 1)[1].strip()
    identity = [(HERE / "identity" / name).read_text(encoding="utf-8").strip() for name in IDENTITY_FILES]
    return Playbook("\n\n".join([*identity, rest.strip()]), version)
