# Durable native OneDrive tree publication, 30 October 2026

Development toward the full Linux goal, not complete parity or a release.
WebDAV remains excluded. The installed signed/notarized Build29 is unchanged.
The new backend is opt-in and is not yet selected by normal browser producers.

That statement describes the original r114 implementation below. The 31-Oct
continuation selects typed new-directory uploads and replacements in the normal
native receive path; live acceptance is still separate. See
[typed replacement and rollback](mac-native-tree-replacement-2026-10-31.md).

## Implemented

`PendingCloudUpload.Job` has an optional versioned native-tree flag. Old jobs
omit it, retain their old semantics and remain readable. Only explicit new native
OneDrive directory intents can set version1. Existing Google, configured
OneDrive, Dropbox, iCloud and server-folder producers are not silently redirected.

The new native executor creates a nonce-named private root through the exclusive
Graph creation primitive, records its actual provider ID in a small fsynced
header, and checkpoints individual child intents/IDs/versions in separate private
files. It does not repeatedly encode the complete tree after each file. Files
and directories first use nonce names below that proved root. Verified children
are renamed to their final names inside it; the root itself is published last.
Empty directories, hidden files and Unicode names participate in the content
manifest. Recovery validates object IDs, parent/drive/kind, saved versions and
complete content, including the publication phase after a lost rename response.
A same-name/same-byte replacement with a different provider ID is refused.

A lost child upload response can be reconciled only through its already saved
nonce intent under this job's proved private root; a final target is never
adopted on content equality. An unconfirmed root creation has no saved root ID
and is deliberately refused without another creation request or invented
completion. That root and the original are retained for recovery. This is not a
claim of automatic success after every ambiguous provider outcome.

Queue requests reserve the actual destination parent as well as the final leaf,
because the private root is its sibling. The existing authority callback is
passed before mutations and local source retention. The job's intent/account
binding, receipt, durable History-before-cleanup and acknowledgement remain owned
by the application session. Reopening a completed queue/history pair deduplicates
the same receipt and refuses a conflicting receipt for that ID.

## Private local payloads

`CommanderPrivateStore.linkFile` gives an already-private staged file its nonce
upload name through a descriptor-bound hardlink, avoiding another full copy and
preserving the inode/mtime used by resumable native upload sessions. Both stores
and all traversed source directories are bound without following symlinks;
existing unrelated files are never replaced. Links stay below the private job;
the user's original was separately copied during existing upload preparation.
The method flushes the file and destination directory and uses close-on-exec
handles. Recreating a missing cache link preserves its staged source identity.
Independent native workers now inherit the host's persistent upload-session
root, without inheriting an active upload/account callback.

Local anchors are checked before creating any remote root. Directory validation
does not put a store.lock inside a user payload namespace: a legitimate source
folder named store.lock must work too. The source is traversed from the existing
private job anchor rather than opening a second store inside its data folder.

## Actual evidence

Artifacts below `ntfs/NTFS3G/.build-native/acceptance-20261030`:

- `native-tree-queue-r114.log`: seven native tree scenarios returned0. Actual
  OneDriveClient, factory, queue, private stores and History run over injected
  HTTPS URLProtocol/server state and own local files.
- `native-tree-full-regression-r115.log`: full checkpoint runner returned0,
  adding unconfirmed-root refusal and same-byte/different-ID publication
  refusal to the previous interrupted-upload, extra-child, changed-private-data,
  malformed-entry and lost-publication-response cases.
- `native-tree-anchors-full-r116.log`: full checkpoint runner returned0, also
  proving source/cache directory aliases fail before any provider mutation and
  can resume after restoring only the owned test anchor.
- `native-tree-legacy-client-r116.log`: complete pre-existing cloud client/restart
  runner returned0, including its controlled actual SIGKILL cases. This verifies
  old-format compatibility, not actual process-kill coverage of the new native
  tree protocol.
- `native-tree-valid-name-r117.log`: final focused native runner returned0,
  with fourteen previous flat/download groups and twelve native-tree groups,
  including a valid source folder named store.lock. Eleven tree scenarios finish
  with exact recursive bytes and unchanged original; the unconfirmed-root case
  instead requires a failed job, no replay/completion and unchanged original.
- `private-payload-anchor-r117.log`: seventeen private-store/History groups pass,
  including actual store reopen, exact link bytes/inodes, idempotence/relinking,
  traversal/symlink/retargeting/substitution refusal and the existing three owned
  History publication SIGKILL boundaries. Those kills are not tree-upload kills.

The r112 added test initially failed to compile because an asynchronous read was
inside a synchronous assertion closure. The corrected r113 run then exposed a
wrong test assumption: acceptCloud stores cloud receipt IDs separately from local
transfer IDs. The final test checks actual fsynced History across reopen and
conflicting-receipt refusal rather than asserting that local-ID set. Both failed
logs are retained and are not acceptance passes.

These are queue-object reopen and controlled URLSession cancellation/server-
response tests, not a native GUI restart, live Microsoft-account outage, physical
NTFS/NAS or a full manual Linux acceptance sequence. No account permissions,
personal file changes or host restart occurred.

## Required before browser admission

The normal browser still uses the existing flat-file guard. Do not remove it
merely because these backend tests pass. Remaining requirements include:

- visible browser acceptance of aggregate byte/file progress for trees (the
  backend progress continuation below is verified separately);
- live/browser acceptance of native folder Undo and move/replacement behavior
  (core copy/local-move Undo and actual own-process recovery are now verified in
  the linked31-October continuation; cross-provider/replacement matrices remain);
- large-file upload-session integration within a tree and native GUI restart
  acceptance; the core process-death protocol is covered separately below;
- avoiding repeated full sibling listings/version walks for large trees before
  claiming large-folder performance;
- equivalent provider-ID/alias authority and durable folder behavior for Google,
  Dropbox and the remaining supported connections;
- actual browser producer admission, visible pause/restart/resume and external
  drag-and-drop acceptance, and all remaining non-WebDAV ledger cases.

The full158-case ledger remains incomplete. No installation, commit/push or
release is implied by this report.

The [31 October request-scope/final-proof report](mac-native-tree-performance-2026-10-31.md)
removes the quadratic sibling walks, measures direct and actual queue scope,
and corrects late same-byte child ownership and source-retention cases. Live
throughput and large-file/browser admission gates remain incomplete.

The later [31 October folder Undo continuation](mac-native-folder-undo-2026-10-31.md)
implements and tests non-destructive native folder Undo, local tree-move Undo
and actual own-process publication/Undo SIGKILL recovery against persisted
simulated provider state. It supersedes the earlier backend-only Undo and
no-actual-tree-process-kill limitations for that bounded scope. Live Microsoft,
GUI/browser producer, large-file and large-tree performance gates remain open.

## Build, current environment and cleanup

`catalyst-native-tree-engine-r118.log` returned build-for-testing exit0. The
never-launched clone at `ui-20261030-r103/Products/OpenCommander.app` was rebuilt
with the opt-in backend, superseding r110 at that path. Its generated extension
was detached without registration, its own UI-root resource restored, and ad-hoc
deep/strict signature validation passed. The executable/source hashes are in
`catalyst-test-clone-r118.json`. The browser's flat-file admission guard remains
unchanged; this build does not expose the new tree protocol as finished UI.

A fresh CUA inventory still explicitly reported a locked Mac. No native mouse,
real-account tree upload or installation is inferred. An upstream fetch again
confirmed Linux reference `4f8a05db4085697646bb1a543f1fc9591d18f62e`.

Free space fell below250MiB after the build. Removed284,326,861 bytes of this
project's closed regenerable compiler cache only. Also archived88 closed own
CloudDownload test roots from the two explicitly recorded completed runners,
verifying their complete member sets/UIDs/modes/symlink targets/every file hash
and stable originals before removal. Forty-eight closed single-file generated
Mach-O test builds were likewise archived with complete SHA256 verification;
the latest native-checkpoint and History test binaries remain. Sources, Products,
SourcePackages, evidence and personal files were preserved. Manifests are
`compiler-cache-cleanup-r118.json`,
`completed-download-fixtures-r118/manifest.json` and
`closed-test-binaries-r118/manifest.json`. This recovered some space, but only
about645MiB remained at the final observation. System swap was about6.4GiB in
use; it was not altered. Future compiler-heavy runs should be sequential on
this constrained host. No computer restart was performed.

## Aggregate progress continuation r119–r122

Typed native trees now report one aggregate byte total and regular-file count
through upload, verification and publication. Verification downloads do not add
to copied bytes; empty directories add no files and zero-byte files still count.
Progress after queue reopen derives completed files from private per-node
receipts. Existing final-receipt replay immediately reports complete totals
without a provider mutation. These counters are display state, never authority
to delete a source or acknowledge completion.

`native-tree-progress-tests-r122.log` exits0: fourteen preceding flat/download
groups and fourteen typed-tree groups with actual native clients and an injected
HTTPS transport. Assertions cover stable totals throughout the transfer,
zero-byte-only trees, pause after the first completed file, no lost completed
counters on queue-object reopen, and zero-write completed-receipt replay. Earlier
r119/r121 compile failures are retained; they are not passes. r118 remains the
last prepared Catalyst clone and predates these changes. This is not a visible
GUI restart, actual native tree process-kill, live Microsoft tree or large-file
chunk-upload acceptance. Folder Undo, performance and browser admission gates
above remain open.
