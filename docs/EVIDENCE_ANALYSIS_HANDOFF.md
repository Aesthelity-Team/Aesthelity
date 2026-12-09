# Analysis knowledge coverage handoff

**Status: local checkpoint for review. Not pushed, not merged, not deployed.**
**Branch:** `codex/analysis-knowledge-coverage` • **Base:** `401364b` (team `codex/ingredient-lifecycle`)

## What changed

An identified ingredient stays **Identified**. Whether its checks had enough information is decided from actual records, not from catalog tier:

| Source | Counts as knowledge for |
| --- | --- |
| Reviewed approved-catalog classification (`tier != reference`) | interactions (the reviewed rules match on these classes) |
| A reviewed analysis rule that names the ingredient ID | interactions |
| Source-verified research claims (`ingredientKnowledge/ref-<id>`) | the claim kind only: interaction or matching skin-fit |
| CosIng identity, functions, web profiles | nothing (identity/general information only) |

- `analysis_engine/coverage.py` reports each check as assessed / partial / not_assessed / unavailable / not_applicable, with `requested`. An unrequested skin check is never a gap. `coverage.limitedIngredients` lists each distinct ingredient with all products, the checks lacking information and a reason (`no-knowledge-record`, `not-yet-researched`, `provider-unavailable`, `rule-check-unavailable`). `coverage.assessmentLevel` is `full`, `limited` or `minimal`.
- Knowledge gaps are recomputed from the final data after enrichment. `_preserve_matching_gaps` keeps only identity and list gaps, so a stale blanket gap cannot survive and an open one cannot be dropped.
- The public response carries **one** aggregated `coverage.analysis-knowledge-limited` finding instead of one per row, so older app builds show one card.
- The app groups limited information into one summary ("All ingredient identities were confirmed. Analysis information is limited for 3 ingredients.") and shows supported findings above it. The heading says "Routine checked with some limitations" or, when a core check did not run, "We couldn't fully check this routine". Gap cards are never titled "Unknown". Older saved analyses with per-row cards collapse into the same summary.

## Reads, writes and caching

`KnowledgeCache` (`Backend/agent/research.py`) is one per backend process (`server.knowledge_cache`).

| Entry | Key | Kept | Notes |
| --- | --- | --- | --- |
| Found knowledge doc | (research playbook version, `ref-<id>`) | 10 min (`AESTHELITY_KNOWLEDGE_CACHE_SECONDS`) | Freshness is still checked by the doc's own `researchedAt` (30 days). |
| Missing doc | same | 2 min | The same absent doc is not refetched on every request. |
| Research that verified nothing | same | 6 h in memory (`AESTHELITY_RESEARCH_EMPTY_RETRY_HOURS`) | **Never written**: it adds no reusable knowledge. |
| Failed library read | not cached | — | An outage is not proof of no knowledge; research is skipped for that request. |
| Failed research provider | process-wide backoff | 60 s | No retries per row; later requests try again. |

A restart empties the cache. In-flight research for the same key is coalesced, and only the run that produced a result writes it. A fresh document is not researched again just because it lacks one claim kind. Research is per ingredient, not per check. Stored documents hold ingredient facts and provenance only (`provenance: ai-research-source-verified`, never "reviewed"). They hold no skin profile, allergies or product IDs, so personal conclusions are never cached globally. Research deferred by ingredient verification runs once in the background.

Measured with the counting fake store in `tests/backend/test_knowledge_coverage.py`. "Reads" means documents requested, which is how Firestore bills a batch:

| Case | Knowledge doc reads | Research calls | Knowledge writes |
| --- | --- | --- | --- |
| Cold: SLS (stored), PG, SA (reference), Retinol (active), Water, Glycerin | 4 in 1 batch (no Water/Glycerin, nothing unrelated) | 3 (PG, SA, Retinol) | 0 (nothing verified) |
| Warm repeat of the same routine (same process) | 0 | 0 | 0 |
| One ingredient in 4 products | 1 for it | 1 | 1 |
| Stale doc, unchanged claims | 1 | 1 | 1 (refreshes `researchedAt`, otherwise every later request would research) |
| HTTP repeat through `/api/v1/analyses` | 3, then 0 | 1 (PG), then 0 | 0, then 0 |

**Retained and not measured here:** the per-request alias-catalog document read, the `analysisContracts/v1` read and the approved `analysisReferences` query (deliberately uncached so approvals apply on the next request), auth/user-data operations, and identity-verification cache reads. No collection scans were added.

## What was verified

| Check | Result |
| --- | --- |
| Backend suite (`python3 -m unittest discover -s tests/backend`) | 477 run: 470 pass, 1 skipped. 6 failures + 1 error are the barcode/snapshot tests and the missing local `firebase_admin`, which fail identically on `401364b`. |
| New `test_knowledge_coverage` | 20 pass, using fixtures, fake researchers and a counting store. |
| iOS `AesthelityTests` on the iPhone 16 Pro simulator | 694 pass. 6 barcode/scanner failures reproduce on `401364b`. The app target builds. |

Not done: no device install, no visual check of the new card, no live AI provider, no shared Firestore, no deployment.

## Before release

1. Deploy the backend (a restart starts with an empty process cache) and rebuild the app.
2. On a signed-in Debug build, check: a reference ingredient with stored evidence, one without, a supported warning beside limited information, and a genuinely unidentified ingredient. The summary should expand to show ingredients, products, checks and next steps, and warnings should stay above it.
3. Existing saved analyses do not need reanalysis to display correctly. They keep their stored completeness, and analyzing again gives the new per-check coverage.
