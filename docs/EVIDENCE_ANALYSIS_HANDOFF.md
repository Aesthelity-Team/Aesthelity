# Ingredient analysis coverage handoff

**Status: local checkpoint for review. Not ready to merge or deploy.**
**Branch:** `evidence-analysis-coverage` • **Base:** `8818d27` (team `codex/ingredient-lifecycle`)

## What changed

Aesthelity now tracks **ingredient identity** separately from **which checks had enough information**. A reference-catalog match can remain **Identified** even if interaction or skin-profile guidance is limited. Recorded-allergen coverage is about the user’s explicitly recorded allergens, not a prediction of other allergies. A skipped check is not a safety conclusion.

- The analysis response reports coverage for identity, recorded allergens, interactions, and skin-profile guidance. It lists unidentified rows and the checks affected by evidence gaps. The existing analysis screen groups coverage-only messages into one expandable card and leaves supported findings visible on their own.
- The backend checks applicable rules, reviewed references, and reusable research by ingredient and claim. Research must be tied to checked source text and the relevant ingredient and partner or profile before it counts. A URL, a nearby quote, an empty response, or an unavailable provider cannot close a gap.
- Live research remains bounded and can be deferred when ingredient verification already used part of the request time. No new route or Firestore catalog migration is included. Barcode lookup, the scanner UI, and the separate scanner/AI checkout are out of scope.

For review: start with [coverage calculation](../analysis_engine/coverage.py), [claim validation](../Backend/agent/evidence.py), [API response](../Backend/analysis_api.py), and [coverage card](../Aesthelity/Aesthelity/Theme/AppComponents.swift).

## What was verified

| Check | Result |
| --- | --- |
| New backend evidence cases | **6 passed** with fixtures, including a local HTTP check. Covered recognized ingredients with or without evidence, a supported warning alongside a gap, a genuinely unidentified row, and rejected unrelated or unsupported claims. |
| Swift presentation contract | **2 passed** in the macOS test harness. Verified grouped coverage, separate warnings, and legacy response decoding. This is not an iPhone or visual UI test. |
| Wider backend suite | **457 tests:** 18 failures, 2 errors, 1 skipped. The parent at `8818d27` ran **451 tests:** 6 failures, 1 error, 1 skipped. The six barcode/snapshot failures and missing local `firebase_admin` error reproduce on the parent. **12 failures and 1 error are additional on this checkpoint.** |

The additional failures cover analysis outcome and completeness expectations, endpoint response contracts, and research cache/seed behavior. The additional lifecycle error is a missing `analysisKnowledgeGapCount` in a preserved-gap regression. Some tests may need contract updates, but don’t assume all of them do: one concrete case to check is whether an unrequested skin-profile check can incorrectly make a result incomplete. No live AI provider, shared Firestore, physical device, or deployment was used in these checks.

Run from the repository root with the backend dependencies installed:

```sh
PYTHONPATH=tests/backend AESTHELITY_LIVE_AI_TEST=0 \
  python3 -m unittest -v test_evidence_coverage

PYTHONPATH=tests/backend AESTHELITY_LIVE_AI_TEST=0 \
  python3 -m unittest discover -s tests/backend
```

## Before release

1. Triage the additional failures against the parent. Fix behavior or update a test only after confirming the intended contract. In particular, verify that preserved identity and list gaps survive optional research, an unrequested check does not incorrectly downgrade the result, supported warnings remain visible, and rejected research never counts as evidence.
2. Once those regressions are resolved, run the backend suite and the iOS app and test targets. Then use a signed-in Debug build pointed at the same updated QA backend. Check one identified reference ingredient with evidence, one without evidence, one supported warning alongside a coverage gap, and one genuinely unidentified ingredient.
3. On device, verify that the summary expands to show the affected ingredients and checks, warnings stay separate, and an unavailable check never reads as safe. Record the app/backend revisions and the result of each case. Keep this work separate from scanner changes and leave the shared team branches untouched until review.
