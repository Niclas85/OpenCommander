# Dropbox storage reservations, 30 October 2026

Bounded development continuation, WebDAV excluded. Full Linux acceptance remains incomplete. Installed Developer-ID Build29 and its NTFS driver are unchanged. No commit, push, publication or installation in this continuation.

## Change

The configured Dropbox client now resolves actual home, team and shared namespace IDs into hashed physical storage claims. An operation retains every intersecting namespace, including nested mounted shares and reverse parent aliases. Two team views of the same shared folder can have different paths; verified object IDs and namespace IDs unify their claims without serializing unrelated siblings. Accessible but unmounted namespaces are supported without mounting them. Ancestor or legacy opaque paths reserve all reachable mounted storage. Raw aliases are bounded at4096 and effective scopes at1024; a source/destination queue request is bounded at2048 remote claims. Redundant claims coalesce; unsupported or oversized proofs refuse without silently dropping scopes. Singular compatibility APIs refuse proofs requiring multiple claims.

The checkpoint adapter retains these claims and recomputes them before execution. Changed alias mappings stop the existing journal before provider mutation. Queue/coordinator conflict lookup groups namespaces to avoid a full cross-product across unrelated claims.

Dropbox metadata uses only fixed read-only RPC endpoints, ephemeral HTTP with no cookies/cache/redirect forwarding, bounded replies and cancellation. Only an exact get_metadata HTTP409 path/not_found response means absence. Authentication, permission, server and malformed replies remain failures. The sharing catalog is paginated and revalidated, along with account/root and every observed mapping, including absence. No tokens or raw account IDs enter the root proof. Normal saved-token refresh is committed even when subsequent metadata resolution fails; the account pin remains unchanged.

Storage configuration is checked before the backend is initialized. Configurations using shared_folders/shared_files, impersonation, custom encoding or invalid namespaces refuse here. This matters because the backend shared_folders mode can mount folders automatically. The resolver also requires a full-Dropbox sharing capability; App Folder tokens cannot safely use this resolver. These restrictions apply to the new storage-proof path; they are not a claim of completed production queue admission.

## Executed evidence

Artifacts under ntfs/NTFS3G/.build-native/acceptance-20261030/:

- dropbox-storage-identity-r5.log:32 groups, exit0. Existing Google/OneDrive coverage, four multi-alias groups, nine Dropbox resolver groups and an actual URLSession RPC fixture group. Personal/team/direct/nested/unmounted/two-view aliases, account/catalog/path races, bounds, cancellation, credential isolation, token refresh and failure-finalization reopen are covered. Transport tests use an injected URLProtocol, no network or real credentials.
- dropbox-storage-readonly-r1.log: PASS against the uniquely selected existing production Dropbox connection. Private lease, ordinary saved-token refresh, read-only metadata resolution and proof validation; no content transfer, new login, permissions or sharing mutation. This is not a live copy/move/DnD acceptance.
- dropbox-storage-lease-regression-r1.log:13 lease/pin/rebinding/privacy groups, exit0.
- dropbox-storage-peer-regression-r1.log:6 independent-client/factory groups, exit0; synthetic transport and memory tokens.
- dropbox-storage-card-regression-r1.log:4 common-card control/removal/reopen groups, exit0; own fixtures only.
- dropbox-storage-client-r1.log:4 focused adapter/factory groups, exit0, including full alias retention and lossy singular-API refusal.
- multi-storage-queue-r3.log:26 scheduler groups, exit0; actual multi-namespace conflict blocking, independent sibling progress, immutable claims, bounded admission and receipt/restart regressions. Synthetic transport and own fixtures only.
- multi-storage-coordinator-r1.log:9 groups, exit0, shared local/cloud slots and conflict arbitration including concurrent acquisition. Synthetic cloud only.
- multi-storage-checkpoint-r2.log:19 adapter groups plus52 download groups, exit0. Actual adapters retain multi-scope claims; alias drift refuses before upload mutation and retains journal/claim ownership. These precede the final Dropbox resolver refinements; no live cloud mutation claimed.
- catalyst-dropbox-storage-r31.log: TEST BUILD SUCCEEDED, exit0. Separate product directory; generated clone extension detached; strict ad-hoc signature verified. The build system removed the older generated product path when changing output location; its already-running test process remains stale and must be closed before a fresh native launch. Production /Applications app is unaffected.
- The computer-control service still reports the Mac locked despite the user's unlock reply. No new mouse input, modifier drag, external app or native launch acceptance is claimed for r31. Existing plain local drag and earlier bounded receipts remain as recorded.
- dropbox-storage-source-hashes-r1.json pins the final source/test versions. Initial scheduler fixture expected a cloud: prefix instead of cloud-; the fixture assertion was corrected and the actual queue retested, without weakening validation. Earlier identity runs r1-r4 are superseded by r5.

## Remaining goal

Production Root cloud queue admission, foreground reservations and recovery arbitration still require integration. Canonical path traversal through provider shortcuts, native legacy path/account handling, iCloud/remote storage resolution and native backend concurrency remain open. Full live cloud interruption/replacement/DnD, external-app modifiers/hover/scroll, unavailable devices/accounts and the remaining Linux inventory are not certified by these foundation tests. Case counts stay53 native_verified/97 partial/8 environment_required, complete=false. Installation follows the relevant acceptance; a successful compile alone is insufficient.

## Primary references

Dropbox documents the [path-root modes](https://docs.dropboxapi.com/riviera/docs/technical-reference/path-root-header-modes), [account root information](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/users/get-current-account), [metadata RPC](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/get-metadata) and [sharing catalog](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/sharing/list-folders). Folder metadata can lack a path for an unmounted share; get_metadata does not describe namespace roots, so the resolver uses a bounded read-only root listing. The sharing endpoint explicitly excludes App Folder permission apps. The backend [Dropbox documentation](https://rclone.org/dropbox/) and [implementation](https://github.com/rclone/rclone/blob/master/backend/dropbox/dropbox.go) explain root_namespace and shared-folder mounting behavior; OpenCommander's preflight refuses the side-effectful projection before backend initialization.

Subsequent application-owner/receipt boundary work: [mac-cloud-session-ownership-2026-10-30.md](mac-cloud-session-ownership-2026-10-30.md). Browser producer admission remains outstanding.
