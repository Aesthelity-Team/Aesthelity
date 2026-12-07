# EX-01–EX-02: AAD article cards and on-device import (#44)

Branch: `ex01-explore`. Issue: [#44](https://github.com/Aesthelity-Team/Aesthelity/issues/44).

## Current product decision

The team selected [AAD's Basic skin care listing](https://www.aad.org/public/everyday-care/skin-care-basics/care).
Explore displays article titles, the publisher, the category, and **Read more on AAD**.
Tapping a card opens that exact article in Apple's in-app Safari browser.

This replaces the old sample guide bodies and guide-specific product recommendations.
The search bar shows AAD guides and catalog products together in All scope. The Guides
and Products pills narrow the results; there is no separate ingredient search or result section. AAD article cards do not imply
AAD endorses products in Aesthelity.

## How it works without a backend

1. The iPhone immediately loads its last successful article catalog, or the bundled fallback.
2. On opening Explore, `ExploreGuideStore` refreshes a catalog older than 24 hours.
3. `AADArticleImporter` downloads the public listing with `URLSession`. SwiftSoup 2.14.5,
   pinned in the Xcode project's Swift Package references, parses the HTML locally.
4. The selector `main .card-deck a.card-title[href]` extracts article titles and URLs only.
   Navigation, ads, descriptions, images, article bodies, and website scripts are not imported.
5. Validated results replace the displayed list and are saved atomically on the phone.
6. Search runs locally over title, category, and publisher. Opening a full article needs internet.

There is no Python process, JavaScript execution, server job, backend endpoint, API key,
or authentication requirement. The importer never sends account or routine information.

## Refresh, caching, and failure behavior

- Pull down to refresh manually. A failed request also shows a Retry action.
- Automatic successful refreshes are limited to once per 24 hours. Automatic failed requests
  have a one-minute cooldown so switching tabs does not produce a request loop.
- Cache: the app's caches directory, `ExploreAAD/articles-v1.json`. This is public metadata,
  independent of sign-in. If the OS removes it, the bundled list remains available.
- The fallback contains 12 title/link records. Three baby/child-focused entries are replaced
  with verified AAD articles about dry skin, oily skin, and choosing a moisturizer. The same
  selection applies to refreshed and cached catalogs. Other articles retain their order and IDs.
  It contains no article descriptions, images, bodies, or product links.
- Empty/changed page markup, network failures, invalid responses, and invalid catalogs
  preserve the last good cards. A cache-write failure keeps the new list for the current
  session and explains that it could not be saved.
- A catalog includes a schema version and fetch date. Corrupt, future-dated, or incompatible
  cache data falls back to the bundled catalog.
- Stable UUIDs derive from canonical article URLs using SHA-256. Title changes, fragments,
  and tracking query parameters do not produce duplicate entries.
- Links must be HTTPS, on `www.aad.org`, and directly below the selected listing path,
  or match one of the three explicitly selected replacement URLs. Credentials, custom ports,
  unrelated domains, and non-article links are rejected.
- Downloads have timeouts and a 2 MiB limit; imported catalogs are capped at 100 articles.
- If AAD changes its HTML structure or article paths, update the parser and tests in an app release.
  AAD's external website and full articles are not available offline.

## Product catalog search in Explore

Explore now uses the existing `ProductCatalogStore`, the same catalog source used by the
catalog screen and routine picker, instead of searching the older sample registry.

- `ProductCatalogSearch` supplies matching to both Explore and `ProductCatalogView`.
  Queries match product names, brands, raw/display categories, subtypes, ingredient names,
  and SPF labels, ignoring surrounding whitespace and using localized matching.
- All scope displays only guide and product sections for one query. Products
  scope also browses the available catalog with a blank query.
- Results open the exact catalog product with its original catalog ID, ingredients,
  completeness, provenance, and routine snapshot. Returning preserves the query and scope.
- Articles and products load concurrently so a slow AAD response does not block the catalog.
  Pull-to-refresh updates both; the separate catalog label and refresh button are hidden.
  Loading/error feedback is retained.
- Before a live catalog is available, Explore uses the explicitly labeled bundled fictional
  catalog. A successful live result replaces that fallback completely, including an empty
  catalog. Failed refreshes retain the last loaded products.
- Current source, retained by user decision: the existing development loader calls
  `GET /api/v1/products` on the localhost backend (default `http://127.0.0.1:8765`).
  The backend reads Firestore's products collection. No deployed endpoint, new backend code,
  authentication change, or network configuration change is part of this task.
- Real-device access to a deployed catalog is separate work: localhost on an iPhone refers
  to that iPhone. Catalog integration was verified with controlled records and simulator
  journeys, not against a deployed production service.

## Tests and review

Verified December 7, 2026 on the iPhone 17 simulator (iOS 27.0): **500 unit checks and four
Explore UI journeys passed, with zero failures**. The regular suite intentionally skips the
opt-in live AAD check. The separate earlier eight-test importer run enabled it and fetched
AAD's real listing successfully. UI tests retain AAD-card and product-search screenshots.

`ExploreGuideTests` covers title extraction, entity decoding, relative URLs, stable identities,
duplicate and unrelated links, unsafe URLs, changed markup, response validation, bundled data,
and local search. `ExploreGuideStoreTests` covers persistence, freshness, offline behavior,
invalid results, corrupt caches, cancellation, failed writes, and overlapping refresh requests.

`ExploreProductSearchTests` covers shared catalog matching, live record/detail identity,
combined guide/product queries, authoritative empty results, bundled-source isolation,
and last-loaded products after refresh failure. Existing `DemoCatalogTests` also exercise
the catalog screen against the shared matcher.

`ExploreUITests` uses bundled data and disables automatic network refresh for repeatability.
It verifies title/publisher/Read more presentation, the exact original article URL,
in-app browser presentation, search preservation after dismissal, empty-search recovery,
combined guide/product results, and exact catalog-product navigation and return.
The browser test does not require the external article's body to finish loading.

Run the unit target and Explore UI journeys from the repository root with an installed simulator:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test \
  -project Aesthelity/Aesthelity.xcodeproj -scheme Aesthelity \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:AesthelityTests \
  -only-testing:AesthelityUITests/ExploreUITests \
  -parallel-testing-enabled NO
```

A live importer test is opt-in. Prefix the command with `TEST_RUNNER_AAD_LIVE_IMPORT=1`
(which forwards `AAD_LIVE_IMPORT=1` into the test host), and select
`-only-testing:AesthelityTests/ExploreGuideTests`. The live test then runs alongside the
deterministic importer tests. Regular runs skip the live test and use a small synthetic
HTML fixture matching the listing's structure, so they do not depend on AAD being online.

Manual checks:
1. Open Explore normally while online; confirm AAD titles appear and refresh completes.
2. Search for Face washing 101, tap Read more, and confirm the original aad.org page.
3. Dismiss the browser; the search should remain.
4. Relaunch offline. Saved titles should still be searchable; retry should preserve them.
5. Restore connectivity and pull to refresh.
6. With the existing development backend running, search for a catalog name, brand, or
   ingredient in All scope. Confirm both applicable guide and product sections appear.
7. Switch to Products, open a result, check its ingredients, and return to the same search.
8. Stop the test backend and refresh products. Confirm the previous catalog remains and a
   retry message appears. Do not expect a localhost catalog to load on an unrelated phone.

## Remaining team review

Review the AAD card presentation with Liza. Baby/child-focused articles are excluded per
the requested content adjustment; their slots use the three selected AAD skin-care articles.
The remaining listing content is unchanged.
Expanded topics and personalization remain under [#50](https://github.com/Aesthelity-Team/Aesthelity/issues/50).
