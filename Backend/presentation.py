"""Display rules for analysis results: colors, legend text, and fixed notices.

NOT wired into the API response. The /api/v1/analyses response shape is locked by
contract tests and fixtures, so adding fields there is a contract change for the
team to decide. Until then this module is the tested source of truth the iOS app
should mirror: color from each finding's ``outcome``, the legend, the AI
disclaimer, and the severe-reaction note.

Everything here is deterministic code, not model output, so the AI disclaimer,
the severe-reaction note, and the color rules cannot be dropped or reworded by
the model. It only adds fields; it never changes outcomes or findings.

COLOR_KEY is the legend text for the app's "what do the colors mean" screen. It is
deliberately NOT included in API responses: the green label's wording must never
appear in an incomplete result (an existing test enforces that), and a legend is
static UI copy anyway.

Color rules (by finding outcome)
    conflict, allergen -> red    ("Severe")
    caution            -> yellow ("Moderate")
    unknown            -> gray   ("Incomplete", a coverage gap, never green)
    no findings        -> green  ("No recorded conflicts", not a safety guarantee)
"""

from __future__ import annotations

import copy
from collections.abc import Mapping
from typing import Any

DISCLAIMER = (
    "This was written by an AI from approved references and the information you "
    "shared. It is general information, not medical advice. If something doesn't "
    "improve, please check with a doctor or licensed professional."
)
SEVERE_NOTE = (
    "If you have a severe reaction or irritation, please see a doctor or licensed professional."
)
COLOR_KEY = [
    {
        "color": "red",
        "label": "Severe",
        "meaning": "A conflict or a recorded allergen. Worth a closer look before using these products.",
    },
    {
        "color": "yellow",
        "label": "Moderate",
        "meaning": "A caution. Worth keeping in mind; the details explain why.",
    },
    {
        "color": "green",
        "label": "No recorded conflicts",
        "meaning": "Nothing was found in our approved references. This is not a guarantee of safety.",
    },
    {
        "color": "gray",
        "label": "Incomplete",
        "meaning": "We couldn't fully check part of this routine, so this is not a green light.",
    },
]

_FINDING_STYLE = {
    "conflict": ("red", "severe"),
    "allergen": ("red", "severe"),
    "caution": ("yellow", "moderate"),
    "unknown": ("gray", "incomplete"),
}
_RANK = {"red": 0, "yellow": 1, "gray": 2, "green": 3}


def finding_style(outcome: Any) -> tuple[str, str]:
    """Return (color, label). Anything unrecognized is gray, never green."""

    return _FINDING_STYLE.get(outcome, ("gray", "incomplete"))


def annotate_for_display(body: Mapping[str, Any]) -> dict[str, Any]:
    """Return a copy of an analysis response body with display fields added."""

    result = copy.deepcopy(dict(body))
    colors: list[str] = []
    for finding in result.get("findings") or []:
        color, label = finding_style(finding.get("outcome"))
        finding["displayColor"] = color
        finding["displaySeverity"] = label
        if color == "red":
            finding["severeNote"] = SEVERE_NOTE
        colors.append(color)

    if result.get("outcome") == "noFindings" and result.get("completeness") == "complete":
        overall = "green"
    elif colors:
        overall = min(colors, key=_RANK.__getitem__)
    else:
        overall = "gray"

    result["displayColor"] = overall
    result["disclaimer"] = DISCLAIMER
    return result
