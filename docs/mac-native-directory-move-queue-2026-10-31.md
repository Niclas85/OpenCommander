# Incoming native directory moves and interruption, 31 October 2026

Continuation toward macOS/Linux parity, WebDAV excluded. Supported path-backed
Google/OneDrive/Dropbox directories can now enter the application queue when
moving to native OneDrive, including Replace. The normal online-pane producer
uses the same path. Native Google originals with unknown export sizes are still
refused before retirement; exported bytes confer no authority over originals.
Recursive moves to other provider implementations remain separate open work.

## Stable source authority

New jobs carry nativeMoveQueueVersion1, original provider source identity and
resolved source/root-parent storage proofs. Before source retirement the actual
source storage entry must equal the admitted entry. Queue reservations bind the
logical parent and actual canonical source parent, original source scopes and
the private payload cache. Actual parent IDs and account/configuration binding
are rechecked at start, publication and completion.

After a lost retention reply, absence of the original name is insufficient.
The nested move must match the outer source proof, endpoint/account/path/tag,
content and destination capability. Its exact nonce-named retained object must
retain the original provider ID, descendant ID/revision digest, canonical parent
and content. Only then can the immutable queue request keep its original scope
while the source name legitimately differs. A replacement root or child with
identical bytes still refuses before writes. The source-retention intent is now
private0600 and fsynced before changing the original name.

Alias routes keep their admitted namespace footprint. Moves conservatively
reserve the whole aliased namespace while holding its objects; these are
exclusion locks, not ownership or new access permissions. Canonical logical and
physical parent IDs remain pinned. A newly introduced namespace cannot silently
inherit the job's authority. The controlled alias fixture verifies locking and
recovery; it does not establish every live provider shortcut configuration.

## Cancel and verified completion

An early Cancel stops the upload, preserves the visible source and creates no
success receipt. Removing its cancelled card preserves the owned checkpoint;
an explicit retry can recover that checkpoint. Reopening never starts it alone.

If source retirement committed before Cancel's callback, the queue invokes an
endpoint-specific reconciler in an uncancelled read context. It cannot upload,
publish, or start another source retirement. PendingOnlineMove explicitly
disallows retirement on this path. A verified existing move gets one durable
completion receipt and Undo; no native/source mutation is repeated.

An ambiguous or changed retained source instead produces a recoverable failed
job. Its cancellationRecoveryRequired marker persists with the reservations;
repeated idle Cancel and card removal cannot discard it. Retry after restoring
only the generated original succeeds and clears that marker on completion.
The card projection disables idle Cancel/Remove for this state while retaining
Retry. Existing local/ordinary cancellation behavior is unchanged.

These checks remain boundary observations, not an atomic provider transaction
against arbitrary concurrent external writers. Verification uses the existing
tree/API limits. A verified receipt, not a progress callback, grants History.

## Actual evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- r286 is a test compilation failure from async expressions in a synchronous
  assertion. It is corrected before runtime and is not counted as a pass.
- r287 executes the baseline and exits1: native directory move queue recovery
  is not admitted.
- r288 exits0 for seven initial queue groups: new/replacing moves, upload pause,
  lost source-retention reply and retained child/root/namespace substitution.
- r289 completes ten groups, then its child guard fails because it incorrectly
  expects only one source mutation. CloudFileClient also makes its existing
  recovery copy before rename. No process-kill pass is claimed for that run.
- r290 validates that recovery copy and actual rename, then passes twelve
  groups including two actual own-subprocess SIGKILL cases. It exits1 on the new
  late-Cancel regression: committed retirement loses completion/Undo.
- r291 corrected runner exits0 for thirteen groups, including late Cancel with
  no repeated source/native mutation.
- r292 exits0 for fifteen groups. Adds early Cancel plus explicit checkpoint
  retry, and changed retained child during Cancel: failed/reserved state,
  repeated-Cancel refusal, independent queue reopen without provider requests,
  restoration of the generated original and successful explicit retry/Undo.

The two actual-kill groups cover new and replacing targets. A guarded child
opens the persisted application queue, saves simulated native server state and
the actual generated source transport mutation log, then kills only itself
after physical fixture source rename commits and before its callback. The
parent verifies SIGKILL, exact saved journal and private mode, same queue ID,
paused reopen, no automatic provider reads and no repeated publication or
retention. Every successful group checks aggregate counters, exact hidden/
Unicode/empty trees, durable History/cleanup and two-sided replay-safe Undo.

All provider accounts/transports here are controlled fixtures. No live account,
Mac restart, physical disk write or desktop gesture is implied. No manual
158-case ledger status is promoted. Broader regression/build checks and the
remaining native/manual acceptance gates remain required before installation.

The r293 default checkpoint/download runner exits0 with208 PASS lines including
summary lines. r294 card tests exit0 (five groups plus summary), including the
unresolved-recovery controls. r295 general queue suite exits0 (27 groups plus
summary). The r296 standalone cloud-client compile exposes an adapter dependency:
the queue reservation helper had been placed in the independent online journal
engine. It is moved unchanged to a PendingCrossCloudMove extension in the queue
adapter file. No queue dependency is added to the standalone engine or its test
runner. The corrected r297 client/restart suite exits0 with91 PASS lines.

A fresh read-only hardware check finds no Elements volume in the complete
diskutil plist, no SMB mount and a timeout on192.168.0.22:445. The already
authorized mouse driver's read-only inspection reports com.apple.loginwindow
as the front app. It sends no mouse input. These observations keep device and
visible UI acceptance open rather than counting them as software failures or
passes.

The r298 repetition of the default runner exits1 late in download-kill coverage
with NSCocoaError640/ENOSPC. The simultaneous QA build r299 exits74 because it
cannot create the package manifest JSON. Neither is counted as passed. After
both terminal sessions are observed, only the own QA compiler module cache is
removed, and r300 archives197 exact logged, closed generated download-kill
fixtures (1806620066 logical bytes to2452124 archive bytes). All archived regular
data/hardlinks and symlink targets are verified against the raw fixtures again
before removal. r301 similarly compresses47 exact logged closed checkpoint test
binaries (716669848 to239543169 bytes), verifies decompressed/raw SHA256 before
removal, and preserves the current compiled M0xHr8 runner. No personal file,
running app, production product or current runner is removed. About2.3GiB is
then available; the runtime repetition and QA build are run sequentially.

The r302 current compiled default repetition exits0 with208 PASS lines including
summaries. The r303 Catalyst build-for-testing exits0. Its isolated, reused,
never-launched QA app is extension-detached and ad-hoc deep/strict verified;
`catalyst-test-clone-r303.json` records current source/executable/debug-library
hashes and supersedes r284. The installed production app remains1.3 Build29.
`continuation-r304.json` records all terminal sessions and outstanding gates.
CLOUD-03 gains this bounded software evidence only; manual ledger counts remain
53 native_verified /97 partial /8 environment_required, complete=false.
