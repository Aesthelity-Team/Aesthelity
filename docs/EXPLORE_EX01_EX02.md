# EX-01–EX-02: Explore search and product links (#44)

Branch: `ex01-explore`. Scope: issue [#44](https://github.com/Aesthelity-Team/Aesthelity/issues/44).
Expanded recommendations, additional topics, and personalization remain under [#50](https://github.com/Aesthelity-Team/Aesthelity/issues/50).

## Implemented

- Six existing guides live in `Aesthelity/Aesthelity/Resources/ExploreGuides.json`.
  Their wording, source labels, and related product choices are preserved from main.
- Guide and tip UUIDs are persistent. Keep them when editing existing records.
- The loader rejects invalid JSON, an empty catalog, duplicate guide/tip/link IDs,
  and blank title, category, summary, or full content.
- Search runs locally against title, category, summary, source, tag, body, and tips.
  Matching ignores case and surrounding whitespace. No search API or new backend is required.
- Guide cards show titles, categories, and summaries. Scope pills work without a query.
  An unmatched query shows the existing clear-search empty state.
- All guide entry points render the selected guide's actual title, summary, full content,
  and tips. SPF titles no longer open an unrelated hard-coded example.
- Related links store the existing product registry's UUIDs, resolve strictly by ID,
  and retain the original product selection. A missing ID produces a disabled unavailable
  card, never a title-based guess or generated product.
- Returning from product detail goes back to the selected guide; returning from the guide
  preserves the Explore query and scope.
- The featured card displays the first bundled guide's real title and metadata.

## Editing the bundle

Each guide has `id`, `title`, `readTime`, `source`, `category`, `tag`, `summary`,
`fullContent`, `keyTips` (each with a unique UUID/title/subtitle), and `relatedProductIDs`.
Link IDs currently refer to the established UUIDs in `ProductDatabase`, not display titles
or the backend's separate string `catalogId`. Tests verify all shipped links resolve.

Add a new guide with a new UUID, or edit an existing guide without replacing its UUID.
Add only product IDs that resolve in the shared registry. Run the Explore tests after edits.
A failed bundle load displays an unavailable message rather than sample replacement guides.

## Verification

Verified on December 4, 2026 with Xcode's iPhone 18 Pro simulator (iOS 27.0):
**462 tests passed, 0 failures** (460 unit tests and both Explore UI journeys).
The focused catalog/search stage passed three tests; the navigation/link stage passed
all eight Explore unit tests. The final run included the full unit target to check
the shared article model against existing behavior.


Focused unit coverage lives in `ExploreGuideTests`; UI acceptance coverage lives in
`ExploreUITests`. The UI journeys use guest mode and do not require a backend.

Run from the repository root, choosing an installed simulator:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test \
  -project Aesthelity/Aesthelity.xcodeproj -scheme Aesthelity \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:AesthelityTests \
  -only-testing:AesthelityUITests/ExploreUITests \
  -parallel-testing-enabled NO
```

For manual review:
1. Enter as a guest, open Explore, and confirm cards include category and summary.
2. Select Guides with a blank query; search by title, category, or body text.
3. Search for Vitamin C & Sun Protection. Open it and confirm its own full content.
4. Open Daily UV Defense SPF 50 from Related Products. Return to the guide, then Explore.
   The query and scope should remain.
5. Search for a nonexistent topic and clear it to recover the guide list.

## Team decisions before content approval

The engineering flow can be tested now. This work does not establish editorial approval.
The following decisions require the content/design owners, including the co-owner of #44,
rather than silently substituting new advice or product recommendations:

1. **Content and sources:** Who approves the six existing guides? Their source labels
   (for example, “Research Hub” and “Skin Intelligence”) are not source citations.
   Provide approved wording and traceable references, or explicitly decide these are
   demonstration content and how that should be presented.
2. **Product selection:** Should Explore link to the existing seeded product records,
   the explicitly fictional demo catalog, or verified live catalog products?
   This branch preserves the existing choices. If live catalog products are selected,
   agree the canonical IDs and unavailable/offline behavior before migrating the links.
3. **Design/content split:** Confirm Liza's guide/card copy and layout review, and keep
   new recommendation behavior under #50 to avoid duplicate implementation.

Do not treat #44 as content-approved or close it solely because code tests pass.
No new clinical claims, external references, or product endorsements were authored here.
