# Class demo

Use the signed-in build after #118 and #119 land. Rehearse against the HTTPS backend with `AESTHELITY_AI_ANALYSIS=1` and the protected API base URL configured in Xcode. Keep Firebase authentication enabled.

## Click path

| Step | Taps | Expected screen |
| --- | --- | --- |
| Sign in as A | **Home** → select an existing routine → **View analysis** → **Sign in** → complete sign-in → **Back**. If Home has no routine, create the PM routine in the next step first. | **Routine analysis** reappears after sign-in. **Back** returns to the routine on Home. |
| A · Set up | **Home** → **PM** → **Create routine** or **Edit routine** → name it **Evidence demo** → **Add product** → select **Retinol Night Serum (Fictional)** → **Add product**. Repeat for **Exfoliating Treatment (Fictional)** → **Save routine** or **Save changes**. | Home shows both products in the PM routine. |
| A · Analyze | **Home** → **PM** → **View analysis** → **Analyze routine** → scroll to the caution card. | Retinol and glycolic acid caution with the American Academy of Dermatology evidence title, publisher, and claim. A coverage warning may accompany the finding. |
| E · Recorded allergy | Prepare an AM fixture with a product listing linalool and linalool recorded as an allergy. **Home** → **AM** → **View analysis** → **Analyze routine** → scroll to the finding. | Allergen finding with the linalool evidence from *Contact Dermatitis*. Requires the approved reference `allergy.recorded-linalool` on the backend and a client that supplies recorded allergies. |
| F · Complete list | Prepare an AM fixture with exactly water, glycerin, and niacinamide and explicitly record no allergies. **Home** → **AM** → **View analysis** → **Analyze routine**. | **No recorded conflicts** when the deployed backend returns a complete `noFindings` result. If the result is incomplete, expect **We couldn’t fully check this routine**. |
| G · Partial list | **Home** → **AM** → **Create routine** or **Edit routine** → **Add product** → select **Incomplete Mask Demo (Fictional)** → **Add product** → **Save routine** or **Save changes** → **View analysis** → **Analyze routine**. Keep only the mask in this fixture. | **We couldn’t fully check this routine**, with the coverage explanation for the partial ingredient list. |
| Reload A | With the PM inputs unchanged, force-quit and reopen the app → **Home** → **PM** → **View analysis** → **Load saved analysis**. | **Saved analysis loaded. Rules may have changed since this assessment.** The historical caution and evidence reappear. Use a pre-existing saved analysis under the no-Firestore-writes rule. In a rehearsal where writes are permitted, tap **Save analysis to account** after analyzing A and wait for **Analysis saved to your account.** before quitting. |

The checked-out iOS client sends recorded-allergy status as unknown for personal analyses. Verify the merged client supports the E and F inputs before rehearsing those cases. Ingredient-avoidance preferences do not populate recorded allergies.

**Network fallback.** “The live request is taking too long. Here’s the analysis we saved during rehearsal.” Have A’s saved result open before presenting and keep a local screenshot of the loaded result and its evidence. If the endpoint is reachable, use **Home → PM → View analysis → Load saved analysis**. If the endpoint is down, show the screenshot.

## Simulator and HTTPS rehearsal

- After Gaurav merges both PRs, run `git fetch upstream && git checkout main && git pull --ff-only`.
- Use two distinct Firebase Auth test users in the backend project. Record their emails in a local note only.
- Set `AESTHELITY_PROTECTED_API_BASE_URL` to Gaurav’s ngrok HTTPS origin in Xcode. Verify `GET /health`, the project and database configuration, and that the backend has `AESTHELITY_AI_ANALYSIS=1`. Build and launch on the iPhone 18 Pro simulator.
- With Gaurav on the call, record pass/fail and a screenshot for A, E, F, and G, then capture the saved-analysis reload, B’s HTTP 403 with no analysis payload, the sign-in prompt for an expired or bad token, and the friendly error during a backend outage. Keep credentials and tokens out of screenshots. Use the [live acceptance checklist](../acceptance/be03/README.md) for request details.

## Proposed evidence for review

**Evidence demo** already matches `irritation.retinol-benzoyl-peroxide-with-exfoliant` through retinol and the glycolic acid exfoliant class. **Coverage demo** deliberately uses a product with no verified list. Vitamin C with niacinamide can be an optional example of an uncovered pairing. The current contract has no positive compatibility outcome for an approved reference.

A third routine can demonstrate a new source using verified adapalene gel 0.1% and a glycolic acid exfoliant. Confirm the active ingredient catalog can resolve adapalene and the request carries formulation evidence before scheduling this for class. The bundled alias catalog has no adapalene entry, the fictional catalog has no adapalene product, and the current iOS request does not send per-ingredient formulation. The backend can evaluate this condition when an ingredient row carries its verified vehicle and concentration. The draft below follows the seed reference shape and is pending team review.

```json
{
  "referenceID": "irritation.adapalene-gel-with-glycolic-acid",
  "referenceVersion": 1,
  "reviewStatus": "draft",
  "source": {
    "title": "Differin Gel 0.1% Drug Facts",
    "publisher": "U.S. Food and Drug Administration",
    "url": "https://www.accessdata.fda.gov/drugsatfda_docs/label/2024/020380Orig1s021lbl.pdf",
    "accessedOn": "2026-11-18"
  },
  "claim": "The Differin Gel 0.1% label warns that glycolic acid products may worsen irritation during use.",
  "canonicalIngredientIDs": ["adapalene", "glycolic-acid"],
  "canonicalIngredientClasses": [],
  "matchCriteria": {
    "allIngredientIDs": ["adapalene", "glycolic-acid"],
    "formulations": [
      {"ingredientID": "adapalene", "vehicle": "gel", "concentrationPercent": 0.1}
    ]
  },
  "conditions": ["The routine includes verified adapalene gel 0.1% and a glycolic acid product."],
  "incompleteWhenContextMissing": true,
  "allowedOutcome": "caution",
  "severity": "moderate",
  "categoryID": "ingredient-combination",
  "limitations": ["The cited Drug Facts label is for Differin Gel 0.1%.", "The label describes possible irritation during use."]
}
```
