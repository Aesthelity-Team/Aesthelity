# Backend/agent: the Aesthelity AI agent

Everything the AI agent uses lives in this folder. The approved-rules engine and database code stay in `Backend/`.

The agent is built with the AGENT framework: **A**im, **G**ive an identity, **E**quip, **N**arrow the scope, **T**rust in stages.

## A: Aim (the outcome)

> After a person taps Analyze, they get a clear, calm, source-backed result for their routine and skin profile, and no gap that research can honestly answer is left open.

Definition of done: every ingredient is either covered by an approved rule, identified, or researched. Nothing is called "safe". The result is red only from approved rules or the person's own allergens.

## G: Give it an identity

Every prompt is in one plain-text file: `PROMPTS.md`. Edit it to change how the agent behaves; no Python needed.

| Section in `PROMPTS.md` | What it is for |
| --- | --- |
| `shared: soul`, `identity`, `user` | Calm, hedged, honest about gaps; who the agent is and what it never does; who it works for. Added to every job. |
| `lane: explain` | Two short sentences per ingredient (what it is for, and how that relates to the person's skin type) |
| `lane: profile` | Web lookup for one ingredient: description plus pore / breakout / dryness notes |
| `lane: resolve` | Quick identity step for names our catalog could not match |
| `lane: identify` | Best guess for unclear label text from the official list |
| `lane: label` | Web lookup for unclear label text |
| `lane: research` | Interaction and skin-fit notes for one ingredient |

`playbook.py` joins the three shared sections and one lane into each job's prompt. The first line of a lane (`version: research-v2`) is saved with what the agent produces. Change it only when you want old results produced again (that costs money). Changing the wording alone does not re-research anything.

## E: Equip (tools and context)

| File | What it gives the agent |
| --- | --- |
| `research.py` | Web search on trusted sites, source checking, and the ingredient library |
| `matching.py` | The official CosIng list (33,000 ingredients) for recognizing and guessing |
| `explanations.py` | CosIng facts for each ingredient, plus the person's skin type (never concerns) |
| `anthropic_provider.py`, `ai_normalization.py` | The Anthropic connection, shared errors, `.env` loading |
| `seed_library.py` | One-time script that researches ~65 common actives ahead of time, so real users rarely wait (`--dry-run` first) |
| `verify_product_lists.py` | A maintenance script that checks partial product lists (not part of an analysis) |

## N: Narrow the scope (one agent, one lane)

`manager.py` is the manager. It never researches or guesses itself. It runs the lanes in order:

1. **Rules engine** (outside this folder): approved AN-02 rules. The only source of red and of green.
2. **Matching lane** (`matching.py`): recognizes ingredients and reads smudged label text as a labeled best guess.
3. **Research lane** (`research.py`): one small agent per ingredient, in parallel, plus one for unclear labels.
4. **No-rule result** (`matching.py`): always on, so a result is never silently blank.

The explainer (`explanations.py`) runs separately, after the analysis, to write the two sentences per ingredient. It only writes text for flagged ingredients and active ingredients (the app sends the flagged list). Flagged ones get both sentences, actives that nothing flagged get the purpose only, and everything else shows the free database wording. It stores one document per ingredient: the "what it's for" sentence once, plus one skin sentence per skin type (normal, dry, oily, combination, or none), so at most 5 skin sentences per ingredient shared by everyone. Concerns are never sent or stored here.

## T: Trust in stages

- **Stage 1, suggest only.** The agent can only add yellow cautions and fill gaps. It cannot decide red or green. Red is approved rules and the person's allergens only.
- **Stage 2, check everything.** Code, not the AI, checks what the agent reports: the source URL must be one its search returned, the page is fetched and must contain the quote, and banned wording (safe, toxic, cure, diagnose, and so on) is dropped. Pages that cannot be opened keep the link marked "not independently checked" and cap confidence at low.
- **Stage 3, human decides.** Approved rules are written and approved by people. The agent never changes a rule, a catalog entry or a person's data.
- **Stage 4, the heartbeat.** Stored notes are researched again after 30 days, so research stays current.

## How an analysis uses the ingredient library

1. Each ingredient gets a key from the official list, so aliases share one entry.
2. The library (Firestore `ingredientKnowledge`) is checked first. A note under 30 days old is reused with no web search.
3. Only ingredients with no fresh note are researched (up to 6 per analysis, most active first), and the new note replaces the old one.
4. Plain code picks the stored facts that apply: an interaction when both ingredients are in the routine in different products, a skin-fit fact when it names the person's skin type or concern.
5. Only facts marked "caution" become findings. A routine where approved rules ran and nothing was flagged stays green ("No recorded conflicts", never a safety guarantee). A routine where no approved rule applied shows a neutral "No saved rules apply" (complete, no green label).

## Settings (environment variables)

| Setting | What it does | Default |
| --- | --- | --- |
| `AESTHELITY_AI_PROVIDER` | `anthropic` is the only supported provider. Any other value is an error | `anthropic` |
| `ANTHROPIC_API_KEY` | Your key, in the gitignored `Backend/.env` | |
| `ANTHROPIC_NOTES_MODEL` | Research model (Haiku is cheaper and faster, Sonnet more thorough) | claude-haiku-5-5 |
| `ANTHROPIC_ANALYSIS_MODEL` | Model for the rules-gap analysis step. Keep it on Sonnet: Haiku's wording was rejected by the claim check (`unsupported_claim`) and left gaps. | claude-sonnet-5-5 |
| `AESTHELITY_NOTES_MAX_SEARCHES` | Searches per researched ingredient (1 to 8). Web search is billed per search. | 3 |
| `AESTHELITY_RESEARCH_MAX_AGE_DAYS` | Days before a note is researched again | 30 |
| `AESTHELITY_RESEARCH_MAX_INGREDIENTS` | New ingredients researched per analysis | 6 |
| `AESTHELITY_NOTES_DOMAINS` | Trusted sites, comma separated (`*` for any) | built-in list |
| `AESTHELITY_BEST_GUESS=0` | Turns off best-guess label reading | on |
| `AESTHELITY_AI_RESOLVE=0` | Turns off the AI identity step for label text the catalog cannot match | on |
| `AESTHELITY_WEB_PROFILES=0` | Turns off web profiles (description and pore/breakout/dryness notes) | on |
| `AESTHELITY_PROFILE_MAX_AGE_DAYS` | Days before a saved profile is researched again | 365 |
| `AESTHELITY_PROFILE_MAX_PER_REQUEST` | How many new ingredients may be researched on the web in one request (the background pass after the ingredient list is sent) | 4 |
| `AESTHELITY_EXPLAIN_INLINE_PROFILES` | How many new ingredients may be researched while the app waits for "what's in this product". 0 = answer from what is saved and research the rest in the background | 0 |
| `AESTHELITY_EXPLAIN_CACHE_DAYS` | How long a finished "what's in this product" answer is reused before it is built again (one saved copy per product list and skin type, in `ingredientKnowledge`, key `listcache-...`). Answers with names nothing could identify are reused for 1 day. | 30 |
| `AESTHELITY_EXPLAIN_FOCUS=1` | Cost-saving mode: only flagged and active ingredients get a written description | off |
| `AESTHELITY_RECOGNIZED_MODE=0` | Turns off the recognized-ingredient tier (ingredients on the full official list that no approved rule covers no longer keep a result gray) | on |

Web search is on by default for Console organizations. If research never finds anything, check that an admin has not turned it off at Settings > Capabilities in the Claude Console.

## Keeping cost down

- Only active, fragrance and allergen ingredients are researched. Water, glycerin and similar fillers never are.
- A note is reused for 30 days by everyone, so the cost is paid once per ingredient.
- Run `python Backend/agent/seed_library.py --dry-run`, then `--limit 10`, then the full run, to fill the library before real users arrive.
- Explanations are written only for flagged and active ingredients and cached per ingredient and skin type.
- Haiku is the default for research, explanations and label reading. The rules-analysis step stays on Sonnet because Haiku's explanations were rejected by the claim check.

## Tests

`python -m unittest discover -s tests/backend` (offline; the AI is replaced by fakes).
Research and seeding: `test_research.py`. Matching: `test_matching.py`, `test_best_guess.py`. Explanations: `test_explanations.py`.

## AI identity step (unmatched names)

Label text our catalog cannot match (trade names, common names, typos) is sent to the AI before the rules run
(`resolve_unmatched.py`, prompt `lane: resolve` in `PROMPTS.md`). The AI only identifies; the approved rules still decide.

- Names the AI places on an approved ingredient (medium or high confidence) are judged by the rules. Low confidence is shown and stays a gap.
- Other identifications are shown in the summary with their confidence and "not in our catalog" where that applies. A skin active our rules do not cover says its interactions were not checked.
- Text that is not an ingredient (random letters) stays a gap.
- Answers are remembered in `ingredientKnowledge` (keys `resolve-...`), so a name is asked about once.
- Server log: `AI resolve: texts=N, asked=N, reused=N, answered=N (...)`, or the reason it did not run.

## Web profiles: description and pore / breakout / dryness notes

For an ingredient the agent searches trusted sites (`lane: profile` in `PROMPTS.md`, code in `profiles.py` and `research.py`)
and records: the standard name and other names, which catalog name it matches, a one-sentence description, and any
note that a page says the ingredient may clog pores, cause breakouts or be drying. Code opens every page and keeps a
claim only when its quote is on the page. Profiles are reused for 365 days and never change a finding or a color.

- Names the quick identity step cannot place on the catalog get this web second look. A match to the catalog is used
  (an approved ingredient only when the source quote was confirmed). Otherwise the standard name found on the web is
  shown, with its description, and marked "not in our catalog".
- `POST /api/v1/ingredient-explanations` now describes every ingredient (focus mode is off). Each ingredient card has
  `concerns`: `{"status": "found" | "none-found" | "not-checked", "items": [{"type", "label", "note", "confidence",
  "source": {"title", "url", "publisher", "checked"}}], "message"}`. Each product has `identifiedIngredients` (names
  our catalog could not match, with `name`, `summary`, `confidence`, `source` "web" or "ai", `concerns`) and
  `unmatchedTexts` for names nothing could identify.
- At most `AESTHELITY_PROFILE_MAX_PER_REQUEST` new ingredients are researched per request, so lines fill in over the
  first few views. To fill the library ahead of time: `python Backend/agent/seed_profiles.py --dry-run`, then
  `--from-products 150`. Basic fillers (water, salts, thickeners, colorants) are skipped unless you add `--include-basics`.
- A profile can also carry an `assessment`: a safety reviewer's own sentence (CIR, EU SCCS, FDA) about using the
  ingredient in cosmetics, copied word for word and kept only when the page was opened and the quote is on it. The card
  shows it as that source's statement with a "not about your skin, use your own judgment" line. It never changes a
  color, a finding or the "No recorded conflicts" label. Profiles saved before this have none until redone.
- Comedogenic ratings are disputed, so each note keeps the hedged wording and the limits the source gives.

Where the prompts are: all in `PROMPTS.md`.

Profile prompt versions: the `profile` lane in `PROMPTS.md` is now `profile-v2` (the description says what the ingredient does in
skin care, and each pore/breakout/dryness note can carry `howCommon`, only when the source gives a rating or frequency).
Profiles written by `profile-v1` stay in use, so nothing is researched again by surprise. To redo them with the new
prompt on purpose: `python Backend/agent/seed_profiles.py --upgrade --dry-run`, then run it without `--dry-run`.
