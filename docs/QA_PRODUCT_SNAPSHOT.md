# Local QA product snapshot

Set AESTHELITY_PRODUCT_SNAPSHOT_PATH to an explicit local JSON file on the backend host. Leave it unset to keep the existing deployment behavior. This opt-in changes the product GET routes and enables barcode lookup. Existing catalog routes keep their access policy. Preserve your existing QA access controls; do not expose private endpoints or publish an unreviewed snapshot.

Use a contractVersion of 1, a unique snapshotVersion string, and a products array of approved real product documents with the existing Firestore field names and IDs. Every record requires product verification metadata. Complete and partial lists require ingredients. Use an empty list with unavailable coverage. Store the approved file outside the repo and never include user data or credentials.

A configured bad file stops startup. A missing product in a loaded snapshot is a 404, never a Firestore fallback. Replace the reviewed file and restart only when publishing a new version. Analyze and other endpoints keep their existing behavior and may still use Firebase.

## App behavior in this branch

Library, Explore, and the routine picker use one in-memory catalog. The app
coalesces simultaneous loads, reuses successful results for fifteen minutes,
and allows at most one attempt per minute per session. It keeps the last
results on refresh failure. Nonempty searches include all matching products.
On browse screens, reviewed real products are prioritized and other entries
remain available under More products.

A physical-device Debug build with the protected HTTPS base URL configured
uses its normal Firebase account token for catalog GETs; it does not send
tokens to the simulator loopback path. The server's existing access policy is
unchanged. Without a configured snapshot the backend retains its old catalog
behavior, including live catalog reads.

The targeted verifier reads only explicitly supplied product IDs. It refuses
to apply reviewed proposals to records whose ingredients, name, brand, status
or captured snapshot version have changed. The existing product IDs remain
unchanged. Run the verifier's tests offline before using it with live data.

## Barcode lookup

The authenticated barcode GET uses an in-memory index of the configured
snapshot. Store explicit barcode metadata in the optional `barcode` field
as a digit string. When that field is absent, an `obf-` ID supplies the code
only if its full suffix passes retail barcode validation. The app and server
keep leading zeros and compare the same 14-digit key. Duplicate keys are
ambiguous. An absent snapshot makes lookup unavailable.

## Physical iPhone barcode QA

Use a QA build with the existing protected HTTPS configuration and sign in to
your own authorized QA account. Confirm the approved snapshot version with
the QA operator. Scan straight from the package or select Enter Barcode and
type the digits printed below the bars.

| Check | Expected behavior | Capture |
| --- | --- | --- |
| Match a CeraVe Foaming Facial Cleanser package bearing EAN-13 `3606000537750`. Scan it and hold the package in view until the result opens. | The review shows CeraVe Foaming Facial Cleanser and the reviewed catalog coverage. Preview capture stops on acceptance. One uncached lookup returns the existing product ID. | Package and digits, review screenshot, and the sanitized request count and product ID. |
| Scan a real package whose code is absent from the snapshot or a reviewed partial entry if one is available. | An unknown code shows Product not found. A partial entry opens its exact product and shows Incomplete ingredient coverage. Scan Ingredients opens the ingredient scanner. Add Product Manually opens manual entry. | Package digits and the fallback screen. |
| Enable airplane mode and turn Wi-Fi off. Use an uncached valid barcode. Then restore connectivity and select Scan Again or Try Again. | The offline attempt shows Lookup unavailable. The explicit retry returns the expected match or no-match result. A recent exact match for the same account and endpoint can be reused for up to five minutes. | Offline and retry screens, plus the retry request count. |
| Deny camera permission and open Scan Barcode. Use Enter Barcode for the same verified CeraVe package. | The camera screen offers Settings and manual barcode entry. Valid manual digits open the same product. Change the final digit to verify the Invalid barcode message. | Permission, manual match, and invalid-code screens. |

Leave the match without saving and confirm the Library has no new entry. If
explicit-save QA is approved for the test account, tap Save Product and
verify a single Library item under the original catalog ID. Capture only
sanitized logs. Never include Firebase tokens or the protected base URL.
