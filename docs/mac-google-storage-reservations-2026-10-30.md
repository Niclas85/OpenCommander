# Google storage identity and reservations, 30 October 2026

Development Build30/r29 only; installed signed Build29 remains unchanged. Overall acceptance is incomplete and WebDAV excluded.

Follow-up: [OneDrive storage reservations](mac-onedrive-storage-reservations-2026-10-30.md) adds native/configured Microsoft identity; the remaining-provider note below describes the earlier Google-only stage.

## Implemented path

Saved profile IDs and account pins authorize a connection but cannot identify overlapping storage. `CloudStorageRoot` separately binds the current private configuration identity to a provider namespace and canonical root components. The Google resolver obtains the actual My Drive/shared-drive root ID and hashes it for the namespace, resolves configured root-folder IDs and relative folders, walks real folder ancestry, then rechecks observed IDs/names/parents. Different profiles rooted at the same folder converge; disjoint siblings remain distinguishable. Shared-drive queries use the actual drive corpus/ID.

Metadata comes from Google's documented [files.get](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get), [files.list](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/list) and [File fields](https://developers.google.com/workspace/drive/api/reference/rest/v3/files). A location's display name, local profile UUID or token digest is never substituted for provider storage.

Duplicate/paginated/incomplete results, inaccessible or unproven ancestry, cycles, changed metadata, shortcuts and unsupported projections/authentication variants refuse this new reservation path. Existing foreground file operations are not redirected to this resolver yet. This is an explicit outstanding integration boundary, not a claim that every Google/shared-folder variant is accepted.

The native bridge keeps the bearer token inside its private configuration lease, uses only fixed HTTPS Google API GETs, refuses redirects, disables cookies/disk cache, bounds decoded responses and observes cancellation/deadlines. Provider bodies and tokens are not logged or included in root proofs. A read-only rclone root stat performs the ordinary saved-token refresh first; only the permitted private token rotation is committed through the existing persistent account pin. External configuration drift refuses. This does not create a new login, grant or account.

CloudFileClient validates the returned root against configuration identity before/after transport. CommanderTransferClientFactory.googleReservation uses a fresh independent client, verifies the account, prefixes relative paths with actual canonical root components, and reserves the whole actual storage when the checkpoint has no reconstructible path. Unsupported providers have no invented fallback. The checkpoint executor already recomputes requests before mutation, so changed canonical claims refuse rather than silently altering an admitted operation.

## Executed evidence

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `google-storage-identity-r4.log`: ten groups, exit0. Own synthetic metadata covers My Drive/root aliases/siblings, shared drives, actual corpus constraints, projections/auth-option rejection, escaped literal names, ambiguous/incomplete listings, changed ancestry, cycles/orphans, cancellation/size/malformed response refusal, credential-free output, private lease source drift, normal token rotation preserving the account anchor, and fixed API/redirect policy. HTTP policy tests perform no network traffic.
- `google-storage-checkpoint-r2.log`: 14 checkpoint groups plus 52 download groups, exit0. Includes injected actual canonical reservation aliases, independent siblings and account/root proof refusal, plus existing Pending state machines/publication regressions. These are owned fixtures/synthetic transports, not live transfers.
- `google-storage-client-r3.log`: three focused groups, exit0. Canonical alias/current-account checks, account change during response, oversized root proof and exact independent request cancellation. This focused mode does not claim the download matrix was rerun.
- `google-storage-lease-regression-r2.log`: existing lease/rebind/rotation/privacy regressions, exit0.
- `catalyst-google-storage-r29.log`: Catalyst test build succeeded, exit0. Separate clone's FSKit module was detached; its ad-hoc signature was verified before launch. Native launch showed the existing owned local panes and empty queue. Production driver/app were not replaced.
- `google-storage-readonly-r1.log`: first real metadata attempt refused with an expired access token. This was not evidence of lost persistent login; the implementation was corrected to use normal backend refresh.
- `google-storage-readonly-r2.log`: real existing production Google connection, fresh helper process, root stat/normal saved-token refresh followed by canonical metadata resolution passed, exit0; canonical depth0. No file transfer, new sign-in, content mutation or permission expansion. Personal names, root IDs, configuration paths and credentials were not printed. This is bounded live root resolution, not complete Google cloud/DnD acceptance.
- `google-storage-runtime-regression-r1.log`: existing runtime/private child, sanitized errors, browser routing, configuration identity and environment-refusal checks passed, exit0.
- `google-storage-source-hashes-r1.json` binds the relevant source versions.

The storage identity suite is included in CI. The test runner's optional `--storage-identity-only` selects the three explicitly labelled client checks; the default still runs the full checkpoint/download matrix.

## Remaining work

Root still admits real cloud transfers through the older foreground path; production queue admission, foreground reservations and recovery-prompt arbitration remain open. Equivalent canonical storage resolvers for native OneDrive, Dropbox, iCloud and remote servers are still needed. No DEBUG fixture is described as production integration. Full external/modifier DnD, complete Linux parity and relevant live-device/account cases remain open; no install, commit, push or release occurred in this continuation.

Subsequent bounded Dropbox/multi-storage continuation: [mac-dropbox-storage-reservations-2026-10-30.md](mac-dropbox-storage-reservations-2026-10-30.md). Earlier outstanding lists are chronological; production queue integration and full acceptance remain open.

Subsequent bounded Google entry/API/backend authority work: [mac-google-entry-authority-2026-10-30.md](mac-google-entry-authority-2026-10-30.md). Browser producer admission and the full goal remain incomplete.
