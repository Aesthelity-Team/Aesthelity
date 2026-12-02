# Product library integration (#41)

Branch: `lb01-library-integration`, based on `upstream/lb01-library-backend` (`88fcc44`).

The Library now loads authenticated saved snapshots instead of displaying fixture saves. Search and category filtering run locally. Saved items open their stored details. Product details share saved state with the Library and persist Save/Remove through PUT/DELETE. Catalog IDs and existing manual UUIDs remain stable across reloads. PUT sends the complete snapshot, including ingredients and coverage. Responses are checked against the initiating account session; account changes clear saved state and invalidate pending results. Authentication/access errors, duplicate saves, and the 500-product limit have safe UI messages.

## Local verification

- Backend library suite: 10 tests passed.
- iOS simulator build passed.
- All 4 focused iOS tests passed: snapshot round trip, authenticated DELETE, limit/duplicate errors, and discarding responses after account switches.

## Live acceptance still required

Set `AESTHELITY_PROTECTED_API_BASE_URL` to the agreed HTTPS host (before `/api/v1`) running `88fcc44` or newer. Confirm app/backend Firebase projects match. No deployed host or two test-account sessions were supplied for this task.

1. Account A: save a catalog and manual product, reopen the app, confirm each appears once and shows saved status.
2. Search by name/brand and filter by category; open the stored details and verify ingredients/coverage.
3. Remove, reload/reopen, and confirm the product remains unsaved in both views.
4. Switch to account B: A's products must disappear immediately. B must independently save the same product. Switch back to A and verify isolation.
5. Exercise expired authentication, denied access, duplicate-save refresh, and the library limit.
6. Record the deployed build, Firebase project, test date and outcomes before PR review/closing #41; confirm LB-02 through LB-04 expectations with the team.

Live Firebase acceptance and PR review have not been claimed as completed.
