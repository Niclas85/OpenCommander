# Persisted Google directory authority — 30 October 2026

Linux reference was fetched again and remains `4f8a05db4085697646bb1a543f1fc9591d18f62e`. The previous continuation made progress through real replacing-move/Undo acceptance and offline cleanup; this continuation strengthens the identity of a queued cloud destination before execution. It does not complete the full parity goal or native throughput work.

## Correction

The existing Google metadata resolver checked an actual path, including shortcuts/ambiguous names, but queue reservations retained only the storage namespace and path components. Deleting/recreating a parent folder under the same name could therefore produce an equal request projection. Account/root-name equality alone does not prove the same destination directory.

The resolver now returns the actual resolved directory ID even for a configured root with no terminal entry. Terminal files and verified absent leaves retain their actual parent ID, without claiming to be directories. Those IDs are validated and persisted in queue remote claims. Execution's existing request revalidation now detects a changed directory/parent before provider writes.

For a mutable upload/replacement leaf, its own directory ID is omitted from the claim: replacing that leaf can legitimately change its object/type. Its parent remains bound. Parent/root/source-directory claims retain the resolved directory ID as well; read-only folder claims do not lose it. Claims still conflict by physical namespace/path, so two different IDs at the same path do not become independent writable slots.

Google queue admission refuses missing root/directory authority rather than inventing an identity from the profile UUID. Optional fields keep existing completed receipt fingerprints readable. Older unanchored unfinished Google requests are not silently upgraded into a new destination: changed request authority refuses execution while retaining their original checkpoint.

A regular incoming file replacing a previous **folder** still needs recursive authority. That browser case remains on the guarded foreground path. It cannot bypass active/paused/unacknowledged queue ownership merely because the incoming file is regular. Its busy reason persists/localizes across reopen/language change; arbitrary private error text is not accepted as a persisted message key.

## Evidence

Artifacts below `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `cloud-directory-authority-identity-r1.log`: 38 groups, exit 0. Google fixtures prove equal path/storage components with a replaced actual parent ID, configured-root directory IDs, rejection of forged file/absent-directory IDs, and existing root/entry/shortcut/ambiguity/Dropbox/OneDrive resolver coverage.
- `cloud-directory-authority-checkpoint-r4.log`: 31 checkpoint/session groups plus 52 download groups, exit 0. The new real-factory case persists a paused upload, closes/reopens its queue, renames its own simulated-provider directory aside and creates a new empty directory at the exact same path. Parent authority changes while path/namespace remain equal. Retry fails with zero provider mutations and unchanged source. Restoring the actual original directory permits the same job to finish with exact bytes. The provider transport is injected; the directory rename/inode substitution, private stores and state machines are real local operations. This is not a live Google folder deletion/recreation test.
- The final factory fixtures additionally refuse missing configured-root authority. Busy failure Codable/localization in German and English and private-message refusal are covered. Existing receipt, History/cleanup, source access, account and SIGKILL cases remain included.
- Checkpoint r1 failed to compile because the new test called a nonexistent convenience `pause` method. It was corrected to the existing `control(id, .pause)` API. r2/r3 passed intermediate revisions; r4 is the final source regression. No failed compile is counted as acceptance.
- `catalyst-cloud-directory-authority-r44.log` and `catalyst-cloud-directory-authority-r45.log`: TEST BUILD SUCCEEDED, exit 0. r45 includes final mutable-leaf/read-directory handling and the guarded folder fallback. The regenerated extension was detached and the separate native clone strictly ad-hoc signed; no extension was registered or enabled.
- `cloud-directory-authority-source-hashes-r1.json` pins the final source and relevant tests/verifier.

## Bounded actual native/live check

The same own UUID native fixture and already-authorized Google account were used. The r44 clone reopened all four earlier completed receipts, whose optional directory fields were absent, without replaying them. A new own `OpenCommander-DirectoryAnchor-…txt` file was copied into the existing own Google QA folder through the actual browser/queue UI. Its request contains a nonempty actual parent provider ID and it completed with durable History/cleanup and unchanged source bytes.

`google-queue-directory-authority-native-r1.json` and `google-queue-directory-anchor-readback-r1.log` (exit 0) record an independent new-process readback. It verifies that the persisted request namespace/components/**parent ID** equal the actual Google API entry proof, agrees with backend parent/listing identity and downloads the exact original bytes. The verifier performs no provider writes. This proves the new metadata travels through the actual native producer, durable request and provider metadata boundary; it does not substitute for live directory substitution during a pending transfer.

## Remaining limits

The new check binds/revalidates authority before worker execution. A concurrent directory change inside a later provider operation still needs explicit backend object-ID targeting/phase validation and live acceptance. Recursive shortcut/share authority, the remaining provider/producer paths, native configuration-lease serialization and performance, and external/pre-held-modifier/hover/scroll drag combinations remain open. There is no claim of an atomic cross-filesystem/cloud transaction.

Only completed own portable fixtures were archived, individually content/hash verified and removed to recover build space. Manifest: `completed-directory-authority-fixtures-7e34c72b-64ff-4d0b-8fdb-8e9e1f0de55f/manifest.json` (225 own fixture roots). Active native fixture, account configuration, source files, personal files and installed app were preserved.

Ledger counts remain 53 native_verified / 97 partial / 8 environment_required, complete=false. WebDAV remains excluded. No production installation, commit, push, release, personal-file deletion, new account permissions or computer restart occurred.

Final r45 launch: the actual native Transfers panel shows all five prior completed cloud cards at100%, including the new parent-bound receipt; Pause all and Resume all are disabled. The queue file retains all five acknowledged completions, with no transfer replay. This is additional backward/new-field receipt compatibility evidence, not a new provider operation or the outstanding live directory-substitution test.

## Publication/retention boundary checks (r46)

The queued executor now re-resolves the immutable admitted storage request after provider work before publishing completion. Local-to-cloud moves (including replacements and reopened nested retention journals) also run that check immediately before source retention and before constructing the completed Undo payload. Equal uploaded bytes in a different directory no longer authorize retaining the local source or publishing success. The callback defaults preserve legacy callers; this change specifically protects the queued paths.

`cloud-mid-write-authority-r1.log` exits 0: 34 checkpoint groups plus 52 download/publication groups. Three new actual-factory/synthetic-transport regressions replace the provider directory after the upload write and clone its exact bytes/backup names into a different inode. Copy, move and replacing-move all fail without a success receipt, while the original local source and uploaded bytes remain exact. This is a deterministic provider-boundary simulation, not a live Google directory swap or atomic provider-ID-targeted write. The native Catalyst r46 build also succeeds.

The earlier remaining-limit statement is narrowed by these boundary checks, not removed: a backend write can still resolve a changed display path between a check and its I/O. Direct object-ID targeting and its live acceptance remain open. No whole ledger case is promoted by these three tests.

Native internal Escape cancellation was checked in r45 with the guarded mouse driver: the canceled drag left the 40-byte source exact and the target absent. A matching non-canceled drag at the same endpoints copied exact bytes into the right pane, and native Undo removed only that copy. The first two attempts were blocked before any input by the covering own TextEdit document; after raising and closing that unchanged own document through the UI, the third gesture ran successfully. Evidence: `guarded-cancel-drag-native-r1.json`, `guarded-cancel-drag-r3.log`, `guarded-cancel-control-copy-r1.log`. This does not certify external, pre-held-modifier or hover/scroll combinations.

Final r47 adds a non-cancel-inheriting bounded authority read: a late Cancel after verified provider publication cannot discard its success receipt. Source retention still explicitly checks cancellation before rename. The new regression cancels the real queue from the synthetic metadata response during that final read and requires verified completion plus History acknowledgment. `cloud-mid-write-authority-r2.log` exits 0: **35 checkpoint + 52 download groups**. `cloud-mid-write-client-r1.log` also exits 0 including actual child-kill recovery boundaries. Final native build `catalyst-cloud-mid-write-r47.log` succeeds and the isolated extension is detached before strict ad-hoc signature verification.

A new 52-byte own Google file was copied through the native r46 queue with the publication boundary check, completing with a real acknowledged History receipt (job `040766C8-47E9-4F1E-990C-714F279D9C3C`). The UI reports52/52bytes,1/1file and1min11s active. The independent existing-account verifier exits0, checks actual Google/API/backend directory and item identity, and downloads exact original bytes with zero provider writes. Evidence: `google-queue-phase-boundary-native-r1.json`, `google-queue-phase-boundary-monitor-r1.log`, `google-queue-phase-boundary-readback-r1.log`. The prior r44 directory manifest/results are preserved separately in the own native fixture. This is successful normal-path live acceptance; the concurrent directory swap remains simulated.

Only the90 exact own fixture roots named by the two passed mid-write logs were individually archived, content/SHA verified twice and removed. Cleanup manifest: `completed-mid-write-fixtures-0ae5520f-cec4-4c88-9f07-4fded509befc/manifest.json`. Active native fixture, credentials, installed app and personal files were untouched.

## Native Finder combinations in final r47

The own `OpenCommander-MacUITest-External-r47-40099870-abc0-49ce-b99e-7add2812fab0` Finder fixture was opened through the real Finder Go to Folder dialog. Only own fixture windows were repositioned with the previously authorized guarded mouse driver to expose both endpoints. All three accepted driver calls exit0:

- OpenCommander → Finder plain drag: exact40-byte copy arrives; original source remains.
- Finder → OpenCommander with Command applied after lift: exact49-byte target arrives and the Finder source path is absent. Native OpenCommander Undo restores the exact original source and removes the target.
- Finder → OpenCommander with Option applied after lift while the global mode is Move: both exact49-byte files remain, proving Copy overrides the mode. Native Undo removes only the target; the Finder source remains exact. Global mode restored to Copy.

Evidence: `external-finder-native-r47-r1.json`, `guarded-finder-export-r47-r1.log`, `guarded-finder-command-import-r47-r1.log`, `guarded-finder-option-import-r47-r1.log`. Pre-held modifiers, other apps, recursive/cloud exports, hover and scroll are not inferred. No installed production app, user files or account grants changed. The final r47 app also reopened the existing Google connection and its own QA-folder navigation without another login. The installation/release gate and full158-case completion are still open.

The later cross-profile producer and final retention-boundary behavior are documented in `mac-cloud-cross-admission-2026-10-30.md`:39 checkpoint groups; actual same-account Google alias move/Pause/app restart/Resume/two-sided Undo and two independent readbacks pass. Final r50 avoids a redundant helper completion traversal while retaining before-retention and queue-final validation. This supersedes earlier wording about an additional helper completion check; backend atomic ID targeting and the remaining provider/recursive paths stay open.
