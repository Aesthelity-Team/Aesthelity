# PR #136: Skin Journal integration and verification

Related tracking issue: #43.

## Changes

- Merged `main` into the journal branch without rewriting Mia's commits. Kept both `JournalTests.swift` and `LibraryIntegrationTests.swift` in the Xcode test target.
- Kept the backend's shared private-data allowlist and added `journal` without dropping `library`.
- Removed the sample journal date, trend and entry count from Home and Profile.
- Updated Save, Revert, sign-out, and Settings privacy and deletion copy to explain that the journal is included. The last-save label refers to this phone's record and does not imply whether another device backed up the account.

## Verification

- On the conflict-resolution build, manually created, browsed, edited and deleted journal entries in an iPhone simulator. Verified the empty state.
- With two dedicated QA accounts and the Firebase-backed API running locally: saved entries in two months, recovered a deleted entry with Revert, restored both months after signing into a clean simulator, and verified the other account saw no entries on that same simulator.
- Verified that saving a deletion removed only the intended month from the test account backup. The local backend was used; this is not evidence of a deployed-backend pass.

## Release check

Deploy the backend version that accepts `journal` before shipping the client, then repeat Save and restore with a QA account pointed at the release backend. Keep screenshots from the synthetic accounts separate from the source repository.
