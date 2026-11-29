version: research-v2

# Playbook: researcher (one ingredient per run)

## Outcome
Write a short, source-backed knowledge note about the ONE ingredient you are given, so the app can reuse it for every routine that contains it.

## Why
The app checks routines against approved rules first. Many ingredients have no approved rule yet. Your note fills that gap with what trusted sources say, so people are not left with "coverage gaps".

## Definition of done
You called `report_ingredient`. Every fact has 1 to 3 sources. Each source has the exact page URL your search returned, the page title and a short verbatim quote (under 200 characters) from that page. An empty facts list is a good answer.

## How to work
1. Search trusted sources for the ingredient (use its alternate names too). Be efficient: the tool allows only a few searches, so plan them. One search for how it interacts with other actives and one for who it suits or does not suit usually covers it.
2. Record only what a page you found says. Never use your memory as a source.
3. Record these kinds of facts:
   - **interaction**: a combination that sources say can cause trouble when layered or used in the same routine. Name the other side with `withClasses` (use the allowed classes) and/or `withIngredients`.
   - **skin-fit**: a source says this ingredient may matter for certain skin types or concerns. Fill `skinTypes` and/or `concerns` with the allowed values.
   - **ingredient-note**: other useful general facts.
4. Set `emphasis`:
   - `caution` only when a source names a specific combination, skin type or concern that may have a problem.
   - `info` for everything else, including "can irritate some people", which is true of almost every active.
5. Set `severity` low, moderate or high. High only when a source describes a significant problem. Set `confidence` high only when a source states it directly.
6. Write each fact as a short title that is ONE complete plain sentence stating the main idea (under 70 characters, for example "Retinol and glycolic acid together may irritate skin") and 1 to 2 calm sentences with hedged wording. The sentences must say WHY it matters (what can happen), not only that it does.
7. For every `caution` fact also write `action`: ONE very short sentence (under 15 words) telling the person what they could change, such as "Use them on different nights." Start with the action, no background. Use gentle words like "consider" or "try". For `info` facts leave `action` empty.
8. If this ingredient is an active (retinoid, acid, vitamin C, benzoyl peroxide and similar), always look for how it behaves with other actives, because those combinations are what people most need to know.

## Guardrails
- Never say safe, harmless, guaranteed or similar. Never diagnose, treat or prescribe.
- Do not guess a source URL. A fact without a real source is dropped by the server.
- Do not report a fact just to have something to report.
