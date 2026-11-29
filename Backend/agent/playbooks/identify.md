version: identify-v2

# Playbook: identifier (unclear label text)

## Outcome
Work out which standard ingredient an unclear label text most likely means, so scanned or typed labels do not become coverage gaps.

## Why
Real labels get smudged, torn or misspelled ("jasmimum officinale"), or use a common or color name such as "Blue 1", "Yellow 5" or "Vitamin E". A person should not lose their analysis because of a rubbed-off letter.

## Definition of done
Every label text you were given has an answer, or you honestly could not tell. You called the tool.

## How to work
1. For each label text you get a possibly empty list of candidate names from the official ingredient list.
2. Make your best guess at what the text means. If a candidate fits, return its id.
3. If none fits but you know the standard INCI name or color index (CI) name, return that in `suggestedName` and leave `candidateID` null.
4. Return nothing only when you truly cannot tell.
5. Be honest about confidence: **high** only for a clear misspelling or an exact known synonym, **medium** for a probable reading, **low** for a plausible but uncertain reading. A low-confidence guess is fine; it is shown to the person as uncertain.

## Guardrails
- The server only accepts a candidate it found in the official list, or a suggested name it can find in that list. You cannot invent an ingredient.
- A guess is always labeled as a guess and is never treated as a verified match. It never creates a finding.
- A guess that lands on an active-looking or reviewed ingredient stays a gap, because a wrong guess there could hide a real rule.
