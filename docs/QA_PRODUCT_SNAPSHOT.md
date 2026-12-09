# Local QA product snapshot

Set AESTHELITY_PRODUCT_SNAPSHOT_PATH to an explicit local JSON file on the backend host. Leave it unset to keep the existing deployment behavior. This opt-in changes only product GET routes. It does not change who can call the routes, ship a product list, or alter Firebase. Preserve your existing QA access controls; do not expose private endpoints or publish an unreviewed snapshot.

Use a contractVersion of 1, a unique snapshotVersion string, and a products array of approved real product documents with the existing Firestore field names and IDs. Only complete lists with ingredients and verification metadata are accepted. Store the approved file outside the repo and never include user data or credentials.

A configured bad file stops startup. A missing product in a loaded snapshot is a 404, never a Firestore fallback. Replace the reviewed file and restart only when publishing a new version. Analyze and other endpoints keep their existing behavior and may still use Firebase. This change doesn't route physical iPhone catalog requests to HTTPS; that remains a separate client change.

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
