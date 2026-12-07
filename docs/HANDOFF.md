# Aesthelity developer handoff

Tracking: [#46: Offline resilience and handoff](https://github.com/Aesthelity-Team/Aesthelity/issues/46). The QA46 simulator build used `c05c5496028a6abd7412a97d519ca7293f000cc4`. On December 7, 2026 (UTC), the handoff checkout, its `origin/main` reference and the remote `refs/heads/main` all resolved to that commit.

**Start here:** The local smoke test below needs Xcode and a simulator, not an account or backend. For the full screen inventory, 16 captures and the remaining iPhone checks, see the [screen-by-screen QA matrix](QA46_SCREEN_MATRIX.md). The simulator stayed connected; authenticated recovery has no result yet.

## 1. Run the app locally

1. Check out a current copy of the repository on macOS. In Xcode, install a supported iOS Simulator runtime if needed.
2. Open `Aesthelity/Aesthelity.xcodeproj`, select the `Aesthelity` scheme and an iPhone simulator, then press **⌘R**. To run the configured test plan, press **⌘U**.
3. Start with fictional inputs: complete or skip the skin profile, open Home, and create a named routine using Retinol Night Serum and Exfoliating Treatment. Reopen the routine and check that both steps remain in order after relaunch.
4. For local-only QA, keep the protected API URL empty and leave the backend and tunnels off. Do not use a personal account, write to shared Firebase, or erase an existing simulator. For cloud checks use separate QA accounts and an explicitly approved endpoint.

## 2. Know where things live

| Area | Start here |
| --- | --- |
| SwiftUI client, routine builder, profile and journal | [Aesthelity](../Aesthelity/) |
| Python API and protected requests | [Backend setup and API notes](../Backend/README.md) |
| Shared data and account-backed storage | [Firestore setup](FIRESTORE_SETUP.md), [schema](FIRESTORE_SCHEMA.md), [private data](PD03.md) |
| Integrated onboarding, routine and analysis walkthrough | [QA-02](QA02.md) |
| Journal CRUD, two-account separation, backup and restore | [PR #136 QA](PR136_JOURNAL_QA.md) |

## 3. Run the targeted simulator smoke test

From the repository root, select Xcode and check the available iPhone device types and runtimes. This run used Xcode 27.2 (27B52) and iOS 27.0. Choose an existing dedicated QA simulator, or create one using identifiers from these lists. Creating a simulator gives it its own data directory.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun simctl list devicetypes
xcrun simctl list runtimes
xcrun simctl list devices available
# For a new device, use the installed identifiers, for example
UDID=$(xcrun simctl create "Aesthelity QA46" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)
# Alternatively set UDID to the dedicated QA device listed above.
RUN=$(mktemp -d /private/tmp/aesthelity-qa46.XXXXXX)
xcodebuild test -project Aesthelity/Aesthelity.xcodeproj \
  -scheme Aesthelity -destination "id=$UDID" \
  -derivedDataPath "$RUN/derived" -resultBundlePath "$RUN/journeys.xcresult" \
  -parallel-testing-enabled NO \
  -only-testing:AesthelityUITests/IntegrationJourneyUITests \
  CODE_SIGN_IDENTITY=- AESTHELITY_PROTECTED_API_BASE_URL=
xcrun xcresulttool get test-results summary --path "$RUN/journeys.xcresult"
xcrun xcresulttool export attachments --path "$RUN/journeys.xcresult" --output-path "$RUN/attachments"
```

The test action builds, installs and launches the SwiftUI app. Xcode resolves Swift packages on the first build. The empty build setting selects the local failure path even if a developer has an HTTPS override. The tests reset their isolated profile and routine stores at first launch. They omit those reset flags when reopening the app, so a passing relaunch checks persisted data.

1. Select **Dry** and **Barrier repair**, finish setup and check Profile. This checks that Home and Profile agree on the saved setup. The second journey uses Skip and checks that draft choices were discarded.
2. From Home, create **QA completed journey**. Add **Retinol Night Serum** first and **Exfoliating Treatment** second, then save. Open **View analysis** to inspect the bundled layering guidance. The skipped journey uses Gentle Gel Cleanser and Incomplete Mask Demo to exercise uncertain layering.
3. Run personal analysis twice. Check the error, enabled action and absence of an all-clear or stale result. This exercises retry while the protected service is unavailable to the client.
4. Terminate and relaunch with the same test stores. Open the routine editor and check its name and both numbered steps. This checks on-device persistence across a process restart.

## Results for #46

| Scope | Expected | Observed | Status |
| --- | --- | --- | --- |
| Current local build, completed profile | Saved selections, two named products in order after relaunch | Profile, routine name and both numbered steps matched after restart. Completed journey took 58.298 s. | Passed |
| Current local build, skipped profile | Discard draft choices and retain partial routine | Profile remained skipped, uncertain layering appeared, and both steps persisted. Skipped journey took 49.491 s. | Passed |
| Current local build, blank protected URL | Explain failure, allow another attempt and preserve inputs | Both journeys ran analysis twice. The action remained enabled and the app showed neither a result nor an all-clear. The completed journey displayed “Your session could not be verified. Please sign in again.” | Passed |
| Earlier CI, same source SHA | Build, unit tests and all UI tests pass | Build and unit steps passed. Both focused journeys passed. The full UI step failed. | Failed (full UI) |
| Current local full suite | All unit and UI cases pass | Only the focused journeys were selected. | Not run |
| Device-only network loss and reconnect | Offline indication, previously loaded data and recovery after reconnect | Connectivity was left enabled throughout the simulator run. | Not run |
| Authenticated backend interruption and retry | Retained routine and fresh analysis after service restoration | Gaurav is running the live recovery checks separately. No recovery result recorded yet. See #124 below. | In progress |
| Release account backup and restore | QA account restores journal on a clean device | PR #136 exercised a local API on an earlier build. The release environment was outside this run. | Not run |
| New engineer follows the handoff | A second engineer can build and run the journeys from a clean checkout | Independent walkthrough pending. | Not run |

The current focused result bundle reports **2 passed, 0 failed, 0 skipped** on iPhone 18 Pro, iOS 27.0 (24A434). It retains four screenshots. In the completed journey the retry control is labeled **Analyze routine**. The error text describes the signed-out session and the surrounding text explains the missing secure connection.

**Build `c05c5496`, iOS 27.0 — after the second analysis attempt.** The screen still offers analysis, explains that the routine remains on this device and says no assessment was generated.

![Unavailable analysis and enabled Analyze routine action](evidence/qa46/analysis-retry.png)

**Build `c05c5496`, iOS 27.0 — Home after relaunch.** The completed journey passed again in 59.331 s using the same build. After rebooting the simulator and launching with both isolated stores and no reset flags, Home showed the saved routine and both fictional products in order. This settled Home capture replaces a test attachment taken during a screen transition.

![QA completed journey on Home with Retinol Night Serum followed by Exfoliating Treatment](evidence/qa46/routine-after-relaunch.png)

## Earlier evidence

- **Verified on merged `main` (`c05c549`):** [GitHub Actions on iPhone 18 Pro](https://github.com/Aesthelity-Team/Aesthelity/actions/runs/47512424708/job/145650496305) built the app, passed the unit-test step, and passed both focused `IntegrationJourneyUITests`. Those two tests cover completed and skipped profile setup, safe analysis retry with the protected URL empty, and the saved routine surviving relaunch.
- **Not a green UI suite:** The full UI run failed, including a routine-editor test failure and a simulator-clone boot timeout. Do not treat the focused pass as a full regression pass.
- **Earlier local run interrupted:** The Mac disconnected during compilation; no complete local test result was recorded. Actual network loss, authenticated recovery, and deployed journal backup/restore remain unverified.

## Proposed owners

GitHub lists Gaurav, Belle and Najih as co-assignees. The [Sprint 4 backlog](https://docs.google.com/document/d/1Uf5pEzhm-nxdr5JydmArnO4SUiSm-h2_g7giYfofR9o/edit) proposes Gaurav lead backend recovery and the technical handoff, Najih own iOS offline and retry states, and Belle verify AI recovery and the demo. Confirm this split with the team. Keep [#124](https://github.com/Aesthelity-Team/Aesthelity/issues/124) separate from the docs change.

## QA backend access and #124

The [backend setup](../Backend/README.md#authenticated-ios-account-operations-29) describes the HTTPS base URL, Firebase token verification and local demo configuration. [Firestore setup](FIRESTORE_SETUP.md) documents credential handling. The default backend targets shared data. A loopback demo skips authentication and cannot verify account-backed recovery. For release sequencing and account transfers, see [BE-03 acceptance](../acceptance/be03/README.md) and [journal QA](PR136_JOURNAL_QA.md#release-check).

**Testing in progress.** [PR #127](https://github.com/Aesthelity-Team/Aesthelity/pull/127) merged a shared 20-second provider deadline. [Issue #124](https://github.com/Aesthelity-Team/Aesthelity/issues/124) was reopened. Gaurav is running the live recovery checks as a separate follow-up. No authenticated recovery result or timing is recorded in this handoff yet. The earlier QA-02 run observed a responsive health route while retries still timed out.

- [ ] **Gaurav, proposed** — identify the approved QA target, account and interruption window. Start the agreed test service and get a successful authenticated baseline with the fictional routine. Record build, runtime and elapsed time.
- [ ] **Najih, proposed** — stop only the agreed test service started for the run. Capture the error, retry control and retained routine. Restore the service and verify its health route.
- [ ] **Belle, proposed** — time a retry of the unchanged routine from tap to fresh result or timeout. Record what the user saw and attach sanitized evidence. A health response alone leaves recovery unverified.
- [ ] **Najih, proposed** — separately test device-only network loss, offline messaging, saved data and reconnect on a dedicated device.
- [ ] **Gaurav and incoming reviewer, proposed** — verify release journal compatibility and authorized Save/restore, then follow this handoff from a clean checkout.
