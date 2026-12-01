# What the agent sends the app (for the UI team)

Two endpoints return what the agent produced. The Swift types that read them are listed at the end.
Everything here is plain JSON, so the screens can be redesigned freely. The only fixed rules are in "Rules the screen must keep".

## 1. Routine analysis: `POST /api/v1/analyses`

Contract: `docs/AN02.md` and `docs/PL04_API_DATA_CONTRACT.md` (unchanged: findings, `completeness`, `displayLabel`, `coverage`).
Red and green come only from the approved AN-02 rules. The agent adds these fields under `coverage`:

| Field | What it is |
| --- | --- |
| `aiResolvedCount` | How many ingredient names the AI identified because our catalog could not match them |
| `aiResolvedUsedForRulesCount` | How many of those were then checked by the approved rules |
| `aiResolvedIngredients[]` | One entry per name (below) |

Each `aiResolvedIngredients[]` entry:

| Field | Meaning |
| --- | --- |
| `originalText` | The text on the label |
| `resolvedName` | The standard name the AI settled on |
| `referenceID` | Catalog id, or null when only a name was found |
| `confidence` | `exact`, `high`, `medium` or `low` |
| `kind` | `rules` (checked by the approved rules), `unsure-rules` (looks like a rule ingredient but was not used), `catalog` (known ingredient the rules do not cover), `outside` (name only) |
| `usedForRules` | True only for `kind: "rules"` |
| `activeLooking` | True when it looks like an active ingredient the rules do not cover |
| `quiet` | True for parts of a longer glued-together entry; no need to call these out |
| `productIDs` | Products it appears in |
| `webChecked`, `description`, `concerns`, `sources` | Present when the AI also looked it up on the web (see section 2) |

Show a small note near these: "not directly mapped to our catalog, resolved by AI" with the confidence. Gibberish stays a normal coverage gap.

## 2. What's in this product: `POST /api/v1/ingredient-explanations`

The app sends `products: [{productID, ingredientTexts}]` and `skin: {skinType}`. One product per call is fine, and
the backend saves each finished list, so asking again is instant.

Response (real output, shortened to one ingredient; `summary` and `detail` here come from a test stand-in):

```json
{
  "contractVersion": 1,
  "disclaimer": "...",
  "products": [{
    "productID": "P1",
    "overview": "2 ingredients recognized, including 1 active ingredient.",
    "groups": [{
      "groupID": "active",
      "title": "Active ingredients",
      "ingredients": [{
        "id": "retinol",
        "name": "Retinol",
        "summary": "One sentence: what it is for.",
        "detail": "One sentence: how that relates to the person's skin type (may be empty).",
        "source": "ai",
        "focus": true,
        "flagged": false,
        "concerns": {
          "status": "found",
          "items": [{
            "type": "pore-clogging",
            "label": "May clog pores",
            "note": "One calm sentence.",
            "howCommon": "rated 0 to 2",
            "confidence": "medium",
            "source": {"title": "INCIDecoder", "url": "https://www.incidecoder.com/shea",
                       "publisher": "incidecoder.com", "checked": true}
          }],
          "message": "",
          "assessment": null
        }
      }]
    }],
    "unmatchedTexts": ["xqzvkpl"],
    "identifiedIngredients": [{
      "originalText": "LINANOOL", "name": "Linalool", "id": "linalool",
      "summary": "One sentence, or empty.", "confidence": "high", "source": "web",
      "activeLooking": false, "concerns": {"status": "none-found", "items": [], "message": "...", "assessment": null},
      "sources": []
    }]
  }]
}
```

Field notes:

- `groups[].groupID`: `active`, `soothing`, `moisturizing`, `conditioning`, `protective`, `cleansing`, `preservative`, `texture`, `fragrance`, `other`. Use it for icons and ordering.
- `concerns.status`: `found` (a source says it may clog pores, cause breakouts or dry skin; read `items`), `none-found` (we looked and found nothing; `message` has the wording), `not-checked` (no profile yet; show nothing).
- `concerns.items[].type`: `pore-clogging`, `breakouts` or `dryness`. `label` is ready to display. `howCommon` is the source's own words and may be empty.
- `concerns.assessment`: null, or `{publisher, quote, source, disclaimer}`: a safety reviewer's own sentence, word for word. Always show it as that publisher's statement with the `disclaimer`.
- `source.checked`: false means the page could not be opened to confirm the quote; show "(page not verified)".
- `identifiedIngredients[]`: names the catalog could not match that the AI identified. `confidence` is `exact`, `high`, `medium` or `low`; `source` is `web` (looked up) or `ai`.
- `unmatchedTexts`: nothing could identify these (for example random letters).
- `providerStatus` (explanations): `ok` when every ingredient got its written explanation, `partial` or `unavailable` when the AI could not write some or all and the plain database line (`source: "fallback"`) was used instead. The backend does not save a `partial` or `unavailable` answer, so opening it again tries again. The app can show a small "try again" hint.
- `focus` is true for every ingredient unless focus mode is turned on in the backend settings.
- Newly researched ingredients may show `not-checked` the first time; the backend finishes them in the background and a later open shows them.

## Rules the screen must keep

- `outcome: noFindings` with `coverage.noApplicableRules: true` means none of our saved interaction rules apply to this routine, so nothing was checked. There is no `displayLabel`. Show a neutral card ("No saved rules apply"), not the green "No recorded conflicts" one.
- A recorded allergen is always an `allergen` finding (red), including when the AI read a misspelled name as that ingredient. The text says "identified by AI" in that case.
- Red, orange and green come only from analysis findings. Nothing in this page changes a color or a verdict.
- "No recorded conflicts" is not a safety guarantee. Never write "safe", "harmless" or "guaranteed" in the app's own words. A reviewer's sentence may be shown only as a quote with its publisher and disclaimer.
- Show the source link wherever there is a `source.url`.
- AI-resolved names are labelled as resolved by AI, with their confidence.

## Where this lives in the code

- Swift: `Aesthelity/Aesthelity/Services/IngredientExplanationsAPI.swift` (the types), `Features/RoutineAnalysisView.swift` (the screens).
- Backend: `Backend/analysis_api.py` (`_explain_ingredients`), `Backend/agent/` (see `README.md` there; all prompts are in `PROMPTS.md`).
- To see real output: run `AESTHELITY_DEMO_MODE=1 python Backend/analysis_api.py` and open a product in the app, or call the endpoint with a test token.

`coverage.allergyCheck` is added when the person has recorded allergies: `{recordedCount, matchCount, notFoundIDs, allIngredientsIdentified}`. `notFoundIDs` lists the person's own recorded allergy IDs that were not found in the routine. Show one line per ID with a check mark, for example "Your recorded allergy to Linalool was not found in the ingredients list." Matches are shown as findings. Say "some ingredients could not be identified" when `allIngredientsIdentified` is false. Omit the lines when the field is absent.

## Final checks

`Backend/agent/invariants.py` runs after every other step and re-checks the promises on the finished result. Recorded allergens always have a finding. A result is not complete while ingredients are unidentified. The green label only appears on a complete, finding-free result where approved rules ran. Every repair adds a finding, lowers completeness, or removes a label, and is logged as `AESTHELITY-INVARIANT: <reason>`. A repair in the log means an earlier step has a bug worth fixing.

## Who decides a finding

The code decides which approved references apply (`_decide_findings` in `analysis_engine/ai_analysis.py`). One finding is made per reference whose stated conditions the routine meets, and its product and ingredient links come from the reference, not from the model. The model is shown only the references that apply and may only reword a finding. It cannot add, drop or change one. If the model fails, is invalid, or returns nothing, the finding stays with plain text taken from the reference (`ruleStatus: approved`), and the server logs `AI wording step did not complete`. When the model's wording is used, `ruleStatus` is `ai-assisted`. The response fields are unchanged.
