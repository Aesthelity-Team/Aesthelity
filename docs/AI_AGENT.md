# Aesthelity AI Agent: How It Works and How to Run It

The app now checks a routine against our approved rules first, then lets an AI agent research whatever the rules could not cover, and shows everything in one analysis.

## What changed

When someone taps Analyze, the backend works in this order:

1. **Approved AN-02 rules** (the database) run first. They are the only source of red and the green "No recorded conflicts" result.
2. **Exact matching** maps label ingredients to the catalog, including names in parentheses.
3. **Best guess** reads smudged or misspelled label text, picks only from real catalog names, and labels each guess with its confidence.
4. **AI research** looks up what trusted sources say about ingredients the rules could not cover, tailored to the person's skin type, concerns and listed allergens.
5. **No-rule check** shows a neutral "No saved rules apply" (complete, no green label) when no approved rule applied, so a routine nothing was checked against is never green.

Before this work, those gaps just showed as "coverage gaps". Now research resolves the ones it can, and the findings appear in the same list, tagged "AI-researched from trusted sources".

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

1. In the Claude Console, turn on web search for your organization. Without it the research step quietly fails and the gaps stay.
2. Put these in the gitignored `Backend/.env` (never commit it):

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

The first analysis of a routine takes about 30 seconds to a minute because it researches. Repeating the same routine and profile comes from cache and is fast. The result is saved and reloads automatically; **Analyze again** re-runs it.

## Settings and known limits

| Setting | What it does | Default |
| --- | --- | --- |
| `ANTHROPIC_NOTES_MODEL` | Model used for research. Haiku is faster, Sonnet is more thorough. | claude-sonnet-5-5 |
| `AESTHELITY_NOTES_MAX_SEARCHES` | Web searches per research run (1 to 8). Fewer is faster and cheaper. | 4 |
| `AESTHELITY_NOTES_DOMAINS` | Comma-separated trusted sites to search. `*` removes the limit. | Built-in list (PubMed, AAD, DermNet NZ, FDA and others) |
| `AESTHELITY_BEST_GUESS=0` | Turns off best-guess label reading. | On |

Known limits:

- Research costs time and tokens on the first run of each routine and profile. Web searches are billed separately.
- AI findings stop at yellow. A stronger "avoid" needs an approved rule.
- The backend is not deployed yet; the app talks to a local server.
- Changing how gaps are shown (partial lists and insufficient evidence no longer appear as plain gaps) should be approved by Guarav and the professor.
