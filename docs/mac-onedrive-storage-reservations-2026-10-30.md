# OneDrive storage reservations, 30 October 2026

Development Build30/r30. Installed signed Build29 and the production NTFS driver remain unchanged. Full Linux parity/acceptance remains incomplete; WebDAV excluded.

## Implemented scope

Native Microsoft login and configured OneDrive/SharePoint backend profiles now resolve the same actual Graph drive ID into the same hashed `onedrive:` storage namespace. Different drives stay distinct even if item IDs coincide. `CloudStorageRoot` validates only explicitly supported provider namespaces; a Google client refuses an otherwise valid OneDrive root proof and vice versa.

The configured-profile resolver verifies the drive and root folder, resolves an explicit root-folder ID/relative path, follows actual parent IDs within that drive, and rechecks names/parents/drive IDs. Case aliases use OneDrive's case-insensitive comparison; wire path components are percent-encoded separately. Missing or inconsistent identity, nonfolder/deleted/remote items, orphan/cyclic or changed ancestry and unsupported regions/authentication/encoding modes refuse this new reservation path. This does not add shared shortcut traversal.

Microsoft documents [drive identity and retrieval](https://learn.microsoft.com/en-us/graph/api/drive-get?view=graph-rest-1.0), [item references](https://learn.microsoft.com/en-us/graph/api/resources/itemreference?view=graph-rest-1.0), [driveItem metadata](https://learn.microsoft.com/en-us/graph/api/driveitem-get?view=graph-rest-1.0) and [relative item addressing/encoding](https://learn.microsoft.com/en-us/graph/onedrive-addressing-driveitems). Configured root/drive choices correspond to [rclone's OneDrive options](https://rclone.org/onedrive/).

The private native lease reads only an allowed token rotation from its private snapshot. Google/OneDrive dispatch is tied to the immutable validated provider; OneDrive credentials cannot pass through the Google-specific resolver. Metadata HTTP uses the selected fixed HTTPS provider endpoint, no redirects/cookies/disk credential cache, no arbitrary endpoint or token query parameter, bounded decoded data and cancellable waits. The existing read-only backend stat performs ordinary saved-token refresh before metadata resolution and preserves the account pin on commit/reopen.

Native OneDriveClient.storageRoot verifies root/folder facets and parent drive ID, crosschecks Graph's drive metadata, then rechecks the root and account. It neither changes the existing legacy native account-tag format nor migrates old History/checkpoints. New queue admission must retain/revalidate the canonical drive claim in addition to that legacy account tag; legacy ambiguous account adoption is not implicitly authorized.

CommanderTransferClientFactory.storageReservation now dispatches Google/configured OneDrive/native Microsoft independently. The former googleReservation entry delegates to the general method. Actual canonical root prefixes are retained; missing reconstructible paths reserve the whole actual storage. In particular, many native legacy checkpoints still lack paths, so fine-grained native folder concurrency is not claimed yet. Production Root queue admission, foreground reservation integration and recovery arbitration remain open.

## Executed evidence

Artifacts beneath `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `onedrive-storage-identity-r3.log`: 18 groups, exit0: ten existing Google groups plus eight OneDrive groups. Own injected Graph metadata covers root/path/case/native aliases, distinct drive IDs, projections, incorrect/deleted/remote/nonfolder and changed/cyclic/orphan ancestry, bounds/cancellation, encoded fixed API resources, provider isolation and private refresh/pin reopen. No network traffic in this suite.
- `onedrive-storage-identity-r2.log` initially refused the newly added own lease fixture because it omitted required drive_type (`cloud_drive_incomplete`). Production validation was retained; the synthetic fixture was corrected to personal and r3 passed. This failure was not counted as acceptance.
- `onedrive-storage-native-r2.log`: 33 groups, exit0, through injected Microsoft URLProtocol and memory tokens. Existing copy/replacement/read/token lifecycle regressions plus native drive/account/root proof, cross-client/backend namespace equivalence, persisted refresh, changed/missing/invalid/deleted/remote roots, wrong/changed drive and oversized metadata refusal. This is not a live personal Microsoft account or real Keychain acceptance.
- `onedrive-storage-client-r1.log`: four focused client groups, exit0. General factory Google/OneDrive canonical root/account/provider checks, alias and whole-storage conflict behavior, response-account race, size guard and exact cancellation. No real transfers.
- `onedrive-storage-lease-regression-r1.log`: 13 existing lease/pin/rebind/privacy groups, exit0.
- `catalyst-onedrive-storage-r30.log`: Catalyst test build succeeded, exit0. Generated clone extension was detached and its strict ad-hoc signature verified; native launch showed the existing own local panes and empty queue. No production driver/app replacement or new permissions.
- `onedrive-storage-readonly-r1.log`: UNAVAILABLE: no uniquely selectable configured OneDrive backend profile in that process context. No account selected and no new authentication started. This does not imply the native application's Microsoft account is absent or disconnected; the new live resolver remains unaccepted.
- `onedrive-storage-source-hashes-r1.json` records source versions.

## Outstanding goal scope

Dropbox, iCloud and remote-server canonical storage resolvers; actual production cloud queue/foreground/recovery integration; native path reconstruction/legacy-account handling; remaining cloud/Linux/DnD matrix and relevant real-account/device acceptance remain open. Earlier bounded evidence is preserved and no full case status is promoted. No commit/push/release/installation occurred in this continuation, no personal files were changed and the computer was not restarted.

Subsequent bounded Dropbox/multi-storage continuation: [mac-dropbox-storage-reservations-2026-10-30.md](mac-dropbox-storage-reservations-2026-10-30.md). Earlier outstanding lists are chronological; production queue integration and full acceptance remain open.
