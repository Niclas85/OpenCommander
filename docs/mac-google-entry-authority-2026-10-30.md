# Google entry-path authority, 30 October 2026

Bounded continuation of the application-lifetime cloud queue work. Full Linux parity/158-case acceptance is incomplete; WebDAV excluded. Production signed/notarized Build29 and its NTFS driver remain installed.

## Implemented

The Google metadata resolver can now describe an existing final file or folder, or an explicitly absent final name, while validating every existing ancestor as an actual folder. A missing intermediate ancestor is never treated as an upload destination. Missing final-name listings are bounded and repeated after ancestor revalidation; duplicate names, pagination/incomplete search, newly appearing targets, changed/deleted metadata and unproven shortcuts refuse. Configured root prefixes are composed inside the private native lease without changing its saved account identity.

CloudStorageRoot carries bounded informational existence, actual entry/parent IDs and directory kind for this specific terminal API lookup. These values validate as a consistent group; an absent entry cannot claim an object ID. Physical reservation scopes remain the same when an upload changes a verified absent name into a file. The ordinary folder-root resolver stays strict. App-data-folder scope projections refuse before metadata reads instead of being mistaken for ordinary Drive storage.

The new native storage-entry operation crosschecks the backend's parent/listing view against the API parent/entry, exact name and kind, then repeats the API proof. Backend export aliases that look absent through a raw API filename cannot be silently accepted. Positive contradictory IDs always refuse. rclone's root stat is special: it synthesizes an empty-name/empty-path directory with unknown size and no ID. Only this exact virtual-root shape is recognized; parent identity still comes from the pinned configuration and complete API-resolved path. A named directory with missing ID is not accepted as a synthetic root. The private runtime environment excludes inherited backend overrides.

CommanderTransferClientFactory.storageReservations now uses this exact entry operation for known Google paths. It no longer merely appends those strings to the configured-root proof. Account identity is checked before and after the independent-client call; invalid relative paths refuse before transport. Opaque legacy paths, native Microsoft path reconstruction, other providers and shortcut/export projection support remain separate open requirements. No new browser producer was migrated in this continuation: legacy foreground operations do not yet gain queue ownership from these foundation changes.

## Executed evidence

Artifacts under ntfs/NTFS3G/.build-native/acceptance-20261030/:

- google-entry-identity-r7.log:37 groups, exit0 (32 previous provider/multi-storage groups plus five entry/backend/lease groups). Own injected metadata covers file/folder/missing terminal state, complete ancestry, ambiguity/absence races, identity/kind/name changes, unresolved shortcuts, app-data projections, backend/API mismatch and exact synthetic-root handling. No network/accounts in this suite.
- google-entry-client-r3.log:six focused client/factory groups, exit0, including fixed storage-entry routing, root-prefix retention, traversal refusal and account race. It predates the final factory switch; the full regression below covers that switch.
- google-entry-checkpoint-r2.log:24 checkpoint/session/client groups plus52 download-publication groups, exit0. Updated fake backend returns complete entry proofs and actual adapters use them; previous exact bytes, independent client, alias drift, completion/History/cleanup and actual process-kill cases remain covered. Final subsequent production change only rejects app-data scope projections and recognizes the verified virtual-root shape; those branches are covered by the current identity suite and live check.
- google-entry-live-r7.log:three PASS groups against the single existing production Google connection with its saved-token binding. A unique disposable text file was uploaded, downloaded and byte-compared, renamed with stable provider ID and destination physical claim, downloaded/compared again, then moved to provider Trash with use-trash forced. A separate authenticated metadata read verified that exact object ID was trashed. Complete entry API/backend view/revalidation was used before and after creation and rename. No other remote files, sharing/permissions, new login or account registration changed. Local own fixture/intent evidence is retained at the log's GOOGLE_ENTRY_OWNED_FIXTURE root.
- google-entry-live-r4.log was an earlier successful bounded API-path/readback/rename/trash check before backend-view crosschecking was added; r7 is the final live proof.
- Live r1-r3 stopped at the local fixture boundary before account selection: Cocoa standardization rewrote /private/tmp to /tmp. The harness now verifies the supplied physical spelling with realpath, while CommanderPrivateStore still walks components with O_NOFOLLOW. No safety check for another directory was bypassed.
- Live r5/r6 refused before uploading: the original additional backend check incorrectly expected a provider ID on the synthesized root stat. Sanitized diagnostics and primary source confirmed its actual virtual shape; handling was corrected and positive-ID mismatch/named missing-ID tests retained. These refused runs are not passes. Their owned local intents are only prepared; no remote transfer began.
- Initial identity r1 failed to compile because the test's nonthrowing assertion closure contained a throwing read; the read was moved outside the assertion. Initial full adapter r1 failed because its fixture attempted to mutate immutable root components; the fixture now reconstructs the proof. Neither production model immutability nor validation was weakened.

Native builds and final source manifest are recorded below once the current build completes. No native UI sequence, new mouse drag, external application combination or restart of the computer was executed here. The computer-control service again reports the Mac locked. No production installation, commit/push or release occurred.

## Remaining scope

Actual browser producer admission and end-to-end recovery, security-scoped move-source lifetime, shortcut/native-document export alias authority, native Microsoft/Dropbox path authority, iCloud/remote canonical namespaces and native backend concurrency remain open. Local/default legacy workflows are not replaced by a claimed complete queue migration. Remaining real cloud/GUI/device/Linux cases and installation acceptance are still required. Ledger counts remain53 native_verified/97 partial/8 environment_required, complete=false.

## Primary references

The [Google Drive backend documentation](https://rclone.org/drive/) describes configured roots, scope projections, shortcuts and document export names. The [rclone StatJSON implementation](https://github.com/rclone/rclone/blob/master/fs/operations/lsjson.go) synthesizes the opened root from fs.NewDir rather than a provider directory object. This corroborates the ID-less shape observed in the live check; authority is not inferred from a fabricated root ID.

## Final continuation evidence

- google-entry-live-r8.log:four PASS groups, exit0. Repeats the complete backend/API/readback/rename/verified-Trash sequence with current source, then starts a separate process using the same retained owned intent. That fresh process reloads the saved production profile, private pin and ordinary credentials without login; binding hash, provider namespace and canonical configured-root hash match. It performs no content mutation. This is real credential/configuration reopen evidence, not a native application-window restart or a claim of permanent access after server revocation.
- catalyst-google-entry-r34.log through catalyst-google-entry-r37.log: successful Catalyst builds, exit0. r37 includes final scope guard, per-entry factory handoff and backend view handling. Generated QA extension detached and strict ad-hoc signature verified; no driver registration/activation or native launch.
- google-entry-source-hashes-r2.json records final production/test/helper source. Earlier r1 is preserved as a chronological source snapshot.
- New direct run fixture phases are only executed with --run-owned-fixture; the script's subsequent --check-reopen phase is read-only. Failed earlier preflights did not touch remote data.

Encoded backend names and recursive shortcut/mutation authority also remain open alongside native-document export aliases. Known-path API validation does not certify the storage touched recursively by every legacy folder operation. The next producer migration must preserve security-scoped source access for queued moves and avoid handing the same journal to both browser recovery and the session.

Subsequent bounded local cloud-source access and actual internal-pane modifier-drag evidence: [mac-local-cloud-source-access-2026-10-30.md](mac-local-cloud-source-access-2026-10-30.md). Aggregate completion is unchanged.

Subsequent real Google regular-file browser admission and actual native pause/app-restart/resume/readback evidence: [mac-cloud-browser-admission-2026-10-30.md](mac-cloud-browser-admission-2026-10-30.md). This supersedes the earlier no-producer-admission limitation for that bounded path only.

Subsequent persisted directory authority and equal-name parent-replacement regression/native API proof: [mac-cloud-directory-authority-2026-10-30.md](mac-cloud-directory-authority-2026-10-30.md). Backend phase/object-ID targeting and the full goal remain incomplete.
