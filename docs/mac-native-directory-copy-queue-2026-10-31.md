# Native directory copy queue, 31 October 2026

Continuation toward macOS/Linux parity, WebDAV excluded. New native OneDrive
directory copies from supported Google/OneDrive/Dropbox clients now use the
application queue, including Replace and Google native-style export trees.
Recursive moves and unsupported provider traversal remain foreground; their
queue admission is not silently enabled.

Later continuation: [incoming directory moves, source retention and Cancel](mac-native-directory-move-queue-2026-10-31.md)
adds explicit queue authority for supported path-backed sources to native
OneDrive. Other recursive provider shapes remain separate open work; the
historical remaining-work statements below are not claims about that later code.

## Authority and frozen source

The outer job saves the actual source storage proof, including provider namespace,
canonical/alias scopes and directory/parent IDs. Before a complete private
download exists, a queue request resolves the source and requires those exact
admitted scopes. An absent proof cannot grant queue authority. The source is
read-only, and the job's private cache is also reserved against other writers.

After the nested read-only download has a completed content checkpoint with
matching outer endpoint/account/path/version/name/role, request construction
keeps the original source read footprint. The live account binding still must
match. It no longer resolves a source directory that may have been renamed or
removed after download. This local phase marker never grants byte ownership:
the executor separately checks every frozen byte and typed target capability
before provider mutation. Thus source edits/removal do not change the immutable
queue request or reassign it to a new same-name source object.

Target parent and mutable destination-leaf scopes remain resolved at the existing
publication boundaries. Typed nested upload/replacement progress now reaches
the queue as complete tree byte/file totals, rather than one file's current
progress. A local-only cross-copy recovery reader verifies the exact outer job
intent and reads only its corresponding nested tree progress. It never contacts
a provider or starts an operation.

## Private journal compatibility

The r260 unclean-index recovery case exposes that outer cross-cloud job.json was
written0644 inside its private parent, while the strict progress reader requires
0600 metadata. The saved failed queue records CommanderPrivateStore.Failure,
and direct stat confirms0644 on the outer job versus0600 on the nested upload.
This is an actual failed recovery result, not an acceptance pass.

New cross-cloud manifests are written using the private fsynced store, with
bounded metadata. Native progress recovery is selected only for the new exact
private-cache reservation shape. Legacy flat-copy requests have no such claim,
so they retain their existing metadata permission/recovery behavior. No existing
legacy file is chmod-repaired or adopted through the strict reader.

## Actual evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`. All tests
use generated files, actual factory/queue/client implementations and controlled
HTTPS/source transports. No live account or desktop gesture is implied.

- r257 is explicitly stopped before runtime to fix an optional History assertion;
  exit143 is not a test result.
- r258 runtime baseline exits1 because native directory-copy recovery is not
  admitted to the durable queue.
- r259 exits0 for six queue groups: new copy, replacing copy, pause/reopen, frozen
  source removed, frozen source changed, and Google native-style export. Each
  has exact aggregate byte/file counters and read-only source semantics.
- r260 passes the first two then exits1 for the actual journal-permission issue
  in the added unclean-index progress recovery case.
- r261 corrected runner exits0 for all six. A source account change after freeze
  still refuses without target mutation. An owned running-index/older-hint
  simulation reopens paused with restored totals and no source/native requests.
  It is display recovery coverage, not an actual process kill.

Every successful group persists queue completion into History before cleanup,
reopens History and performs typed target Undo. Frozen source absence or later
revision remains unchanged. Missing source proof is ineligible and refuses
request creation. No native folder DELETE occurs.

## Remaining work

Recursive move queue authority, other provider traversal/identity protocols, full native Google original moves
and remaining reference/manual cases remain open. Transfer totals during initial
source download can remain indeterminate until exports are materialized. The
existing move-publication child SIGKILL and copy task/index-reopen checks have
different scopes and are not substituted for each other. Visible UI/account and
device-dependent gates remain explicit. No manual158-case status is promoted by
these backend counts, and production installation remains gated.

The r262 final focused runner exits0 for all six groups. It additionally replaces
the source root with a byte-identical new directory before any frozen download:
request creation refuses with zero provider writes, and restoring only the
original generated directory permits normal admission. A separately prepared
legacy flat-copy manifest is explicitly made0644; progress recovery returns nil
through the legacy shape without rejecting its permissions. The normal pane
producer now admits supported native directory copies, including replacing an
existing folder, while recursive move producers remain foreground.

The r265 cleanup archives38 exact closed CloudDownload-kill fixtures from
terminal r244/r253 logs, verifies all regular-file SHA256 values and symlink
targets against their archives and again before raw removal. Logical bytes
354610322 become481618 archive bytes. Only generated closed fixtures are
affected; current tests and personal files are untouched.

The r263 final default checkpoint/download runner exits0 with186 PASS lines
including summary lines; r264 broader cloud-client/restart runner exits0 with91
PASS lines. r266 Catalyst build-for-testing exits0. The prepared, never-launched
QA clone is reused, extension-detached and ad-hoc deep/strict signed/verified
(`catalyst-test-clone-r266.json`, superseding r255). CUA still reports locked.
The installed app/NTFS are unchanged, and no manual ledger status is promoted.

The next recursive move gate must handle actual source directory IDs and alias
footprints through source retention. Copy's frozen read-only scope shortcut is
not used to weaken move source authority; moves remain foreground until their
stronger protocol and tests are complete.

## Application-queue process loss (r268–r269)

The r268 focused runner finishes all eight groups, including two new actual
subprocess SIGKILL cases for new and replacing directory copies. The child opens
the persisted application queue and resumes the same paused request. The
controlled native transport saves its simulated server state and kills only
that generated test child after the final directory publication commits, before
its callback returns. The parent checks the expected SIGKILL termination and
persisted commit marker, then reopens the queue and provider state independently.

For the new-copy case the generated source directory is removed after the kill;
for replacement it is modified. Reopening performs no source/native requests,
keeps the same queue ID paused, and explicit resume completes without further
native publication writes. Both cases check original frozen target bytes,
aggregate counters, durable History completion/cleanup and typed Undo. These
are actual application-process interruptions over a simulated provider, not a
Mac restart, desktop drag, or live Microsoft-account test. The focused log has
all eight PASS groups and no remaining test process; its launching tool's exit
record was lost through output truncation, so no unobserved exit code is claimed.

The same compiled runner's default regression r269 has an observed exit0 and
188 PASS lines including summaries. Production files still match the r266 QA
build hashes; only test code changed, so that app is not rebuilt unnecessarily.
No manual acceptance status is promoted. A fresh CUA inventory after the user's
unlock report still explicitly reports locked/automatic unlock failed; the
expired Microsoft approval page is not treated as a successful login. Production
installation remains gated by the outstanding acceptance work.
