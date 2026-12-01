# Aesthelity AI Agent: How It Works and How to Run It

The app now checks a routine against our approved rules first, then lets an AI agent research whatever the rules could not cover, and shows everything in one analysis.

## What changed

When someone taps Analyze, the backend works in this order (the full map is in `Backend/agent/README.md`):

1. **Approved AN-02 rules** (the database) run first. They are the only source of red and the green "No recorded conflicts" result.
2. **Matching** maps label ingredients to the official list, including names in parentheses, and reads smudged or misspelled label text as a labeled best guess.
3. **Research** checks the ingredient library first. A note under 30 days old is reused with no web search. Only new or old ingredients are researched, by a small agent per ingredient that searches trusted sites. The new note replaces the old one.
4. **Picking what applies** is plain code. An interaction counts only when both ingredients are in the routine in different products. A skin note counts only when it names the person's skin type or a concern. Only facts marked "caution" become findings, so a routine with nothing specific to flag stays green.
5. **No-rule check** shows a neutral "No saved rules apply" (complete, no green label) when no approved rule applied, so a routine nothing was checked against is never green.

Ingredient explanations are separate and now have two sentences: what the ingredient is for, and how that relates to the person's skin type. To save storage, each ingredient has one stored document with the "what it's for" sentence once, plus one skin sentence per skin type (at most 5). Concerns are not sent or stored for explanations. To keep cost and clutter down, only flagged ingredients and active ingredients are explained; the rest are listed by name. Actives that nothing flagged get one sentence, so the list never worries the reader more than the result does.

## What the colors mean and what the AI may not do

| Color | Meaning | Who can produce it |
| --- | --- | --- |
| Red | Conflict or a listed allergen | Approved rules and the skin profile only |
| Yellow | Caution | Approved rules, or AI research (capped here) |
| Green | "No recorded conflicts" (not a safety guarantee) | Approved rules only, and only when rules actually ran |
| Gray | Incomplete check | Anything that could not be resolved |
| Neutral | "No saved rules apply" (nothing was checked, not a safety guarantee) | The no-rule check |

The AI is held to these rules:

- Every claim needs a source link that the web search actually returned. The server opens the page and checks the quoted text is really there. Pages it cannot open stay marked "not independently checked" and are limited to low confidence.
- Wording like "safe", "toxic", "cure" or a diagnosis is dropped.
- Active-looking or approved-tier ingredients are never resolved by a guess.
- Unknown allergy status, a product with no ingredient list, or a failed research run stays gray.
- Allergens come only from the skin profile.

## How to run it

1. Web search is on by default. If research never finds anything, check an admin has not turned it off at Settings > Capabilities in the [Claude Console](https://platform.claude.com/settings/capabilities).
2. Copy `.env.example` to `Backend/.env` (gitignored, never commit it) and fill in at least these:

   ```
   AESTHELITY_AI_PROVIDER=anthropic
   ANTHROPIC_API_KEY=your-key
   ```

3. Install and start the backend from the repo root:

   ```
   python -m pip install -r Backend/requirements.txt
   python Backend/analysis_api.py
   ```

4. Run the app, sign in, open a routine and tap **Analyze routine**.
5. Run the backend tests with `python -m unittest discover -s tests/backend -p 'test_*.py'`.

The first analysis of a routine takes about 30 seconds to a minute because it researches. To avoid that for real users, fill the library ahead of time: `python Backend/agent/seed_library.py --dry-run`, then `--limit 10`, then the full run (about 65 common actives, roughly 200 web searches).

The result screen now leads with one sentence verdict, then up to three "what to change first" cards (red first, then orange). Every finding uses the same layout: a short bold headline, **What you could try**, **Why it matters** (the longer explanation, not bold), and **Source**, named in full with what kind of source it is (for example "American Academy of Dermatology · medical society"). The full details add the evidence quote and a bold **View source** button. Product names are shown, never IDs. The skin-type line and the full list of findings with sources sit below, and the ingredient details are collapsed. Repeating the same routine and profile comes from cache and is fast. The result is saved and reloads automatically; **Analyze again** re-runs it.

## Settings and known limits

| Setting | What it does | Default |
| --- | --- | --- |
| `ANTHROPIC_NOTES_MODEL` | Research model. Haiku is cheaper and faster, Sonnet is more thorough. | claude-haiku-5-5 |
| `ANTHROPIC_ANALYSIS_MODEL` | Model for the rules-gap analysis step. Stays on Sonnet: Haiku's wording was rejected by the claim check and left gaps. | claude-sonnet-5-5 |
| `AESTHELITY_NOTES_MAX_SEARCHES` | Web searches per researched ingredient (1 to 8). Billed per search. | 3 |
| `AESTHELITY_RESEARCH_MAX_AGE_DAYS` | Days before a stored note is researched again | 30 |
| `AESTHELITY_RESEARCH_MAX_INGREDIENTS` | New ingredients researched per analysis | 6 |
| `AESTHELITY_NOTES_DOMAINS` | Comma-separated trusted sites. `*` removes the limit. | Built-in list (PubMed, AAD, DermNet NZ, FDA and others) |
| `AESTHELITY_BEST_GUESS=0` | Turns off best-guess label reading | On |
| `AESTHELITY_RECOGNIZED_MODE=0` | Turns off the recognized-ingredient tier (ingredients on the full official list with no approved rule) | On |

Known limits:

- The first analysis that includes a new ingredient is slower because it researches. After that the note is reused for everyone.
- AI findings stop at yellow. A stronger "avoid" needs an approved rule.
- The agent never says a routine is safe. Green means "No recorded conflicts", not a guarantee.
- The backend is not deployed yet; the app talks to a local server.
- Changing how gaps are shown (partial lists and insufficient evidence no longer appear as plain gaps) should be approved by Guarav and the professor.
