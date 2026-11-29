# Backend/agent: the Aesthelity AI agent

Everything the AI agent uses lives in this folder. The approved-rules engine and database code stay in `Backend/`.

The agent is built with the AGENT framework: **A**im, **G**ive an identity, **E**quip, **N**arrow the scope, **T**rust in stages.

## A: Aim (the outcome)

> After a person taps Analyze, they get a clear, calm, source-backed result for their routine and skin profile, and no gap that research can honestly answer is left open.

Definition of done: every ingredient is either covered by an approved rule, identified, or researched. Nothing is called "safe". The result is red only from approved rules or the person's own allergens.

## G: Give it an identity

Plain-text files. Edit them to change how the agent behaves; no Python needed.

| File | What it is |
| --- | --- |
| `identity/soul.md` | How it behaves: calm, hedged, honest about gaps, never says "safe" |
| `identity/identity.md` | Who it is, its lanes, and what it must never do |
| `identity/user.md` | Who it works for: people with a skin profile, and the Aesthelity team |
| `playbooks/research.md` | The researcher's job, step by step |
| `playbooks/label.md` | The label reader's job (web lookup for unclear label text) |
| `playbooks/identify.md` | The identifier's job (best guess from the official list) |
| `playbooks/explain.md` | The explainer's job (two sentences per ingredient; the second is by skin type only) |

`playbook.py` joins soul + identity + user + one playbook into each lane's prompt. The first line of a playbook (`version: research-v1`) is saved with what the agent produces. Change it when you change what the agent should produce, so old notes get researched again.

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
2. The library is checked first: the `research` field on the ingredient's own document in Firestore `ingredients` (for example `ingredients/glycolic-acid`). A note under 30 days old is reused with no web search.
3. Only ingredients with no fresh note are researched (up to 6 per analysis, most active first), and the new note replaces the old one.
4. Plain code picks the stored facts that apply: an interaction when both ingredients are in the routine in different products, a skin-fit fact when it names the person's skin type or concern.
5. Only facts marked "caution" become findings. A routine with nothing specific to flag stays green ("No recorded conflicts", never a safety guarantee).

## Settings (environment variables)

| Setting | What it does | Default |
| --- | --- | --- |
| `AESTHELITY_AI_PROVIDER` | `anthropic` turns the agent on | |
| `ANTHROPIC_API_KEY` | Your key, in the gitignored `Backend/.env` | |
| `ANTHROPIC_NOTES_MODEL` | Research model (Haiku is cheaper and faster, Sonnet more thorough) | claude-haiku-5-5 |
| `ANTHROPIC_ANALYSIS_MODEL` | Model for the rules-gap analysis step. Keep it on Sonnet: Haiku's wording was rejected by the claim check (`unsupported_claim`) and left gaps. | claude-sonnet-5-5 |
| `AESTHELITY_NOTES_MAX_SEARCHES` | Searches per researched ingredient (1 to 8). Web search is billed per search. | 3 |
| `AESTHELITY_RESEARCH_MAX_AGE_DAYS` | Days before a note is researched again | 30 |
| `AESTHELITY_RESEARCH_MAX_INGREDIENTS` | New ingredients researched per analysis | 6 |
| `AESTHELITY_NOTES_DOMAINS` | Trusted sites, comma separated (`*` for any) | built-in list |
| `AESTHELITY_BEST_GUESS=0` | Turns off best-guess label reading | on |
| `AESTHELITY_RECOGNIZED_MODE=0` | Turns off the recognized-ingredient tier (ingredients on the full official list that no approved rule covers no longer keep a result gray) | on |
| `AESTHELITY_NAME_CLEANUP=0` | Turns off reading messy label names another way (a stuck-on percentage, accents, a name split by a dash, a comma split in a chemical name). A cleaned name must still match an official name exactly, and a slash only counts when every part is the same ingredient | on |

Everything about one ingredient lives on its document in `ingredients/<id>`: its names and aliases, its `research` notes and sources, and its plain-language `explanation` with the skin-type notes. Older notes in `ingredientKnowledge` and `ingredientExplanations` are still read, and nothing new is written there unless an ingredient has no document. Re-running the ingredient importer keeps these fields (it merges instead of replacing).

To see which ingredient names on your real products are not recognized yet, run `python -m Backend.agent.unmatched_report` (read-only; add `--csv unmatched.csv` for the full list). It also shows names that a safe cleanup fixes (a comma split in two, a percentage stuck on, accents, two names joined with a slash or "and"), and lists close matches for likely misspellings. Those suggestions are for a person to confirm and are never saved automatically.

Everyday names and common misspellings the official list does not have ("Shea Butter", "XANTHAM GUM") go in `Backend/data/extra_aliases.json`. The file ships with a proposed list and does nothing until a teammate reviews it and fills in `reviewedBy`. Ingredients in the approved catalog cannot be listed there, and a name already used by another ingredient is skipped.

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
