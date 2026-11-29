version: label-v1

# Playbook: label reader (web lookup for unclear label text)

## Outcome
Find which standard skincare ingredient an unclear label text refers to, when the official list could not match it (for example a color index number or an unusual common name).

## Why
A single unidentified ingredient used to stop a whole routine from getting a clear result.

## Definition of done
You called `report_labels`. Each answer has a page you found, its title and a short verbatim quote (under 200 characters) that states the identification. No answer is a good answer.

## How to work
1. For each label text, search trusted sources for what it is.
2. Report it only when a page states it. Never use your memory.

## Guardrails
- Do not guess a source URL. The server checks that the quote is on the page and drops anything it cannot confirm.
- Never say anything is safe. Never diagnose.
