# Deploying the API to Google Cloud Run

These commands were written without access to `gcloud`, so they are **untested**.
Run them one at a time and read each result. Project and database names come from
`analysis_api.py` defaults (`aesthelity-2026`, `ogdb`).

## One-time setup
```bash
gcloud config set project aesthelity-2026
gcloud services enable run.googleapis.com cloudbuild.googleapis.com \
  artifactregistry.googleapis.com secretmanager.googleapis.com

# Store the Anthropic key in Secret Manager (never in code or the image).
printf %s "PASTE_KEY_HERE" | gcloud secrets create anthropic-api-key --data-file=-

# A dedicated identity for the service.
gcloud iam service-accounts create aesthelity-api
SA=aesthelity-api@aesthelity-2026.iam.gserviceaccount.com
gcloud projects add-iam-policy-binding aesthelity-2026 \
  --member="serviceAccount:$SA" --role="roles/datastore.user"
gcloud secrets add-iam-policy-binding anthropic-api-key \
  --member="serviceAccount:$SA" --role="roles/secretmanager.secretAccessor"
```
`roles/datastore.user` is the Firestore read/write role. Your Firebase token
verification uses the same identity; if Firebase Auth checks fail after deploy,
check the service account's permissions first.

## Deploy (from the repo root, where the Dockerfile is)
```bash
gcloud run deploy aesthelity-api --source . --region us-west1 \
  --service-account "$SA" --allow-unauthenticated \
  --min-instances 0 --max-instances 2 --concurrency 20 --timeout 160 \
  --set-env-vars AESTHELITY_AI_PROVIDER=anthropic,FIREBASE_PROJECT_ID=aesthelity-2026,FIRESTORE_DATABASE_ID=ogdb,AESTHELITY_AI_DAILY_CALL_LIMIT=300 \
  --set-secrets ANTHROPIC_API_KEY=anthropic-api-key:latest
```
- `--timeout 160` must stay longer than the app's 150s wait for an analysis. The other time limits are listed in
  `Backend/agent/timeouts.py`.
- `--allow-unauthenticated` only lets requests reach the server. The analysis and
  private-data routes still require a valid Firebase ID token.
- **Some GET routes are public by design today** (`/health`, `/api/v1/ingredient-aliases`,
  `/api/v1/products`, `/api/v1/ingredients/...`). `/health` reveals the database
  id and catalog versions. Decide as a team whether that is acceptable once it is
  on the internet.
- `--max-instances 2` plus `AESTHELITY_AI_DAILY_CALL_LIMIT` (per instance, per UTC
  day) bound worst-case spend: at most 600 model calls a day.
- Smoke test: `curl https://YOUR-SERVICE-URL/health`.

## Spend controls on the Anthropic side
Load a small prepaid balance, keep auto-reload off, and look for a spending limit in
the Console's billing/limits settings. Use a key created just for this project so
it can be revoked on its own.

## The iOS app does not accept this URL yet
Setting `AesthelityAPIBaseURL` in `Info.plist` to the Cloud Run `https://` address is
necessary but not enough. These places currently require `http` on loopback only,
so they will reject it, and each needs to allow your exact HTTPS host (not any host):
- `Services/BackendAnalysisAPI.swift` `baseURL()` (products, analyses)
- `Services/IngredientAliasCatalogService.swift` `baseURL()`
- `ProtectedAPIConfiguration.baseURL()` (account data)
- `Services/IngredientResolveAPI.swift` uses `baseURL()` from the same pattern; check it too.
`AuthenticatedAPIClient` already accepts HTTPS.

## Rotate the old key
`Backend/.env` held an OpenRouter key. Rotate it if the repo or zip was shared anywhere,
and keep `.env` out of zips, git, and the image (`.dockerignore` excludes it).
