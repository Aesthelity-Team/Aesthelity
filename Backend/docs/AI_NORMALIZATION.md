# #98 ingredient matching (AI-primary)

Canonical documentation: **`Backend/README.md` → Ingredient resolution (#98)**.

## Prompt and schema

Versioned in `Backend/agent/prompts/ingredient_matching_v2.py`:

- `PROMPT_VERSION`: `ingredient-matching-v2`
- Model statuses: `identified` | `tentative` | `unknown`
- Fields: `index`, `status`, `normalizedName`, `bestGuess`, `explanation`

The backend validates every index, grounds names against the approved + CosIng
catalogs, and never lets AI-stated uncertainty become `confirmed`.

## Transport

`Backend/agent/anthropic_provider.py` calls the Anthropic Messages API.
Set `ANTHROPIC_API_KEY` in gitignored `Backend/.env`. `ai_normalization.py` only
validates and grounds what the model returns. Never log or commit key values.

## Persistence and #99

- Persist: `Backend/ingredient_persistence.py` → `productIngredients` + masters
- #99 adapter: `Backend/analysis_engine_input.py` (`bestGuess` → `proposedName`)

Unit tests use a fake provider and `FakeFirestore`.
