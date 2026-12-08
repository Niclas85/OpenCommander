# Independent deletion during cloud payload — 28 October 2026

> Latest continuation: **Build29 is installed**, with the large-tree memory fix,
> actual repeated Dropbox parallel deletion/Undo, exact12000-file checkpoint
> recovery and post-install NTFS checks. See
> [Build29 live acceptance](mac-dropbox-parallel-memory-2026-10-28.md).
> The earlier build chronology below is retained as historical evidence.

WebDAV remains excluded. This is incremental JOB-12 coverage, not completion
of the 158-case Linux ledger. **Build28 is installed, launched and post-install NTFS-tested.**
Build27 is retained as a recoverable app backup.

## Production change

Local↔online copy/move declares an immutable local read/write reservation.
Local copy sources reserve reads, move sources reserve writes, exports reserve
the original destination directory; the cloud configuration, app support and
temporary staging remain protected. Lexical and resolved-parent spellings,
fixed macOS path aliases, case/Unicode equivalents, ancestors and numbered
conflict-name families are compared conservatively. Invalid intents fail closed.
These comparisons do not replace inode, byte, account or write-permission checks.

During these scoped foreground operations a selected local file can be queued
for durable deletion. Independent deletion can execute, retains recovery/Undo,
and updates the transfer panel without replacing the original cloud Cancel or
progress lifetime. Protected deletions visibly wait and may be cancelled/paused.
Other new queued copy/move operations and unscoped foreground mutations remain
gated. This is not generalized parallel foreground cloud-job scheduling.

## Actual evidence

- `tests/run-transfer-queue-tests.sh`: exit0, including real independent
  deletion/recovery while the foreground gate is held, source/target waiting,
  independent copy still gated, cancellation, pause, release and explicit resume.
  Final case/Unicode-aware run:
  `/tmp/opencommander-b28-deletion-queue-r3-20261028.log`.
- Native `testIndependentDeletionDuringPartialCloudPayloadPreservesProtectedPathsAndUndo`:
  passed56.215s, exit0. A DEBUG-only owned synthetic download wrote exactly24/48
  payload bytes and waited; the visible progress reported24/48. Native UI Trash
  deleted an independent local file while those partial bytes remained unchanged
  and the original cloud Cancel stayed present. A selected destination sibling
  queued but was not deleted, then its card was cancelled. Releasing the hold
  published exact48-byte content to the original target. Native History Undo
  removed the published copy, then restored exact deleted source bytes. Protected
  sibling content remained unchanged throughout.
  `/tmp/opencommander-b28-independent-delete-native-r2-20261028.log`, result
  `ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_12-20-52-+0100.xcresult`.
  That isolated binary preceded the additional conservative case/Unicode
  comparison. The final case/Unicode-aware source has now also passed this
  same native case56.018s within the successful complete39-case rerun
  (`/tmp/opencommander-b28-full-native-20261028.log`).
- First native attempt failed due to matching both the app's Touch Bar Trash
  and the confirmation-sheet Trash. The test now explicitly targets the sheet.
  Failure preserved in `independent-delete-native-20261028.log`; not a pass.
- Real deletion process-death/recovery regression and file-drop regression:
  exit0, `/tmp/opencommander-b28-deletion-crash-20261028.log` and
  `/tmp/opencommander-b28-file-drop-20261028.log`.
- Initial cloud-client compile was invalidated by editing a shared source during
  compilation. It exited1; retained in `cloud-client-20261028.log`. The repeat
  uses frozen sources (`cloud-client-r2-20261028.log`); no failed run counted.

Cloud-client restart suite passed87 groups (including intentional owned child
SIGKILL and fresh-process reconciliation), queue37 and Swift safety41, each
exit0. Logs: `/tmp/opencommander-b28-cloud-client-r2-20261028.log`,
`/tmp/opencommander-b28-deletion-queue-r3-20261028.log`,
`/tmp/opencommander-b28-swift-safety-20261028.log`.
Full39-case native regression passed39/39,0 failures,938.482s, exit0:
`/tmp/opencommander-b28-full-native-20261028.log`, result
`ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_12-22-27-+0100.xcresult`.
Fresh Release build, signing/notarization, installation and post-install checks
are complete as recorded below.
The synthetic payload overlap does not certify real Dropbox deletion during
local payload copy, live provider latency, or the full original JOB-12 matrix.

## Storage

Only regenerable Qt packages in the owned disposable
`/private/tmp/OpenCommander-LinuxCoreQA312-edhQld/venv` and pip download cache
were removed with the user's prior cleanup permission. Existing loopback-server
Python dependencies remain; a future original Linux Qt reference rerun must
reinstall its pinned Qt dependencies. Free space was observed7.3GiB afterwards.
No personal files or other projects were deleted; other running simulators were
not stopped. No computer restart.

## Prepared distribution candidate

Fresh Release28 build exited0 (`/tmp/opencommander-b28-release-build-20261028.log`).
The full app copy, including writable `NTFSModuleV2`/`openntfs2`, was Developer-ID
signed in `.build-native/developer-id-signed-20261028-b28/OpenCommander.app`.
Apple notarization Accepted: `f2c80c35-fd53-4197-b78e-e784a0971e12`; ticket stapled.
Complete distribution gate exited0 in
`/tmp/opencommander-b28-distribution-r2-20261028.log`. The first gate invocation
lacked `DEVELOPER_DIR` for its internal `xcrun stapler`, so it exited1; explicitly
selecting the installed Xcode for the repeat passed all checks. No app source or
signed candidate was altered to bypass that validation. No private signing/API
key was printed, bundled or exposed to end users. The accepted candidate was subsequently installed as recorded below.


## Actual installation and post-install verification

The production UI had no foreground progress/cancel operation, German language,
Copy mode0, left `/`, right the original local iCloud Drive path, no open
transfer panel. Saved production queue contained0 jobs; no owned test disk image
was attached. CUA raised only the installed app and sent ordinary Command-Q;
the process exited normally. The clone test app was already terminated.

Installed `/Applications/OpenCommander.app`, version1.3 Build28. Previous27:
`.build-native/App-before-b28-20261028.fx5TW5/OpenCommander.previous`.
Full installed distribution gate exited0 in
`/tmp/opencommander-installed28-distribution-20261028.log`. Main and FSKit
executable bytes matched the accepted signed candidate exactly. Installed app
launched as PID15240; German, Copy mode0 and original left/right paths persisted.

`/tmp/opencommander-installed28-fskit-20261028.log`, exit0: fresh64MiB test image
only, actual Unicode read/write/create/copy/replace/rename/delete/truncate/fsync,
exact timestamps and independent Apple readonly reopen/persistence verification.
Own fixture `.build-native/fskit-fixture.HlHPCv/test.ntfs`; disk6 ejected both times.
`/tmp/opencommander-installed28-ntfs-transfer-20261028.log`, exit0: Foundation
and durable file/tree operations plus real paused NTFS transfer, full device
detach/reattach, exact-byte resume. Fixture
`/private/tmp/OpenCommander-NTFS-Queue-sqTvJ3`; disk6 ejected, fixture retained.
No physical Elements or NAS transfer is inferred from these image results.

In the actual installed app, the existing Google online location loaded718
entries and its folder tree without a new login. Screenshot showed real file
rows; CUA's AX table omitted those row elements despite the visible listing, so
an AX-only zero-row count was not treated as a failed/empty listing. Existing
ambiguous duplicate-name warning remains; no personal duplicates were renamed,
removed or copied. Online pane closed afterwards, restoring left `/`; right
original local iCloud folder and Copy mode0 preserved. No account rebind, new
permissions, old-job migration or personal-file mutation occurred in this
post-install check. Normal installed app left open.

The whole158-case ledger remains incomplete53 native_verified/97 partial/
8 environment_required. Remaining generalized foreground cloud scheduling,
real provider and external-application matrices, direct iCloud sign-in and
physical Elements/NAS prerequisites remain in scope. This tested incremental
release does not mark the overall goal complete. No commit/push/new GitHub
release was performed in this continuation.
