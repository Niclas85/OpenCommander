# Native cross-cloud directory publication, 31 October 2026

Continuation toward macOS/Linux parity; WebDAV excluded. Production Build29 and
NTFS remain untouched. The new tests use actual source/SDK implementations over
generated files and a controlled HTTPS provider, not a live Dropbox/OneDrive
account or a desktop restart.

## Implemented path

New directory moves into native OneDrive, including replacement, now opt into the typed
recursive uploader from `PendingCrossCloudMove.prepare`. The existing browser
foreground move/explicit recovery path calls this executor. Queue eligibility
for recursive cross-cloud jobs is not yet changed. Foreground folder copy is now
implemented separately in the read-only copy continuation linked below.

The uploader first owns a per-job `.OpenCommander-Cross-<UUID>` directory. The
outer move saves a separate fsynced `native-publication-v1.json` before renaming
that directory to the visible name. The record binds the outer job, nested
upload and complete typed ownership receipt; it never discovers ownership from
visible names or matching bytes. A lost final rename reply is recovered from
the same actual provider ID, parent, drive, child-version digest and exact bytes.

The completed record preserves the original Undo nonce and descendant proof,
rebasing only the actual root name/version confirmed after the outer rename.
The inner upload receipt deliberately still names its private root. A recovery
with the outer intent bypasses that obsolete inner name check; a missing or
mismatched intent cannot silently adopt a fresh baseline. Completion is also
fsynced and checked on replay. No native directory DELETE is sent.

Source retention begins only after confirmed publication, through the existing
shared move helper and typed destination verifier. Undo restores the source and
retains the complete native destination under its saved nonce.

Before a new native directory job is created, known source storage aliases and
the target path are resolved in actual provider namespaces. Folded component
prefix checks reject a target inside an aliased source subtree, even when the
configured profile/display identity differs. Account bindings are reread before
saving the outer job. The authority callback is also forwarded to the typed
uploader and checked before the final conditional, non-overwriting rename.

## Actual evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r230 exits1: the old path completes a directory move without a typed native
  ownership receipt, so recoverable native folder Undo is missing. This is a
  runtime negative baseline, not a passing acceptance case.
- r231 exits0 for normal move, lost publication reply, and same-byte foreign
  child substitution after the final rename. Each reopens the original intent,
  preserves hidden/Unicode/empty content and completes recoverable Undo.
- r232 exits0 for those three plus an alias-cycle refusal. It also refuses a
  changed outer publication job ID and removal of the outer native format with
  zero source/target writes. Restoring only owned test metadata permits resume.

Lost reply coverage uses an actually committed simulated server rename and a
cancelled held callback, followed by independent clients and intent reopen. It
is not an actual child-process kill; that boundary remains separate coverage.
The source is still visible when the reply is lost. A substituted native child
with identical bytes refuses source retention until only the generated test
state is restored. The alias cycle is refused before durable job creation.

The new source file is part of the checkpoint runner's default and checkpoint-
only sequences, so existing CI also executes it. No remote CI result is claimed.

## Remaining work

Recursive folder-copy admission, full
queue recovery/progress and real process-loss boundaries remain open. Google
native-document export semantics must remain separate from destructive original
source authority. Stable source identity for non-native path-backed providers,
live account/UI acceptance, remaining manual Linux cases and device-dependent
checks also remain open. No manual158-case status is promoted by these backend
tests. Production installation/release remains gated on relevant acceptance.

The r230 saved-job inspection independently confirms the baseline source is
already retained while `uploaded.current.folderRetirement` is absent; the
combined assertion failure was not inferred from a log string alone.
`native-cross-directory-baseline-inspection-r230.json` records the own fixture.

The r233 default runner exits0 with166 PASS lines including summary lines, and
r234 broader cloud-client/restart regression exits0 with91 PASS lines. r235
Catalyst build-for-testing exits0. The same never-launched QA output is reused,
its generated extension detached and its ad-hoc deep/strict signature verified
(`catalyst-test-clone-r235.json`). The installed production app is unchanged.
CUA still explicitly reports a locked Mac, so no live/mouse check is claimed.

## Replacing directory continuation

New cross-cloud directory moves that replace a native OneDrive directory or
regular file now select the typed `PendingCloudReplacement` pipeline. The outer
job saves the old target's full native ID/version map before the source transfer,
with a stable before/after check around its original content read. A replacing
job requires that saved map, including its original root tag.

Before a fresh inner replacement is staged, the old target must still match
that original full map. The inner prepared replacement must have the same map,
including if the source download took long enough for the target to change.
Reopening an inner replacement checks its typed mode and complete original map
against the outer job before any provider mutation. It cannot adopt a new
same-byte descendant baseline. Authority callbacks also reach the inner typed
uploader. Both old/new typed capabilities survive source retention and History.

The r237 runtime baseline exits1 because the old replacing move loses both typed
capabilities. r238 reuses that binary and independently exits1 because replacing
an old child's ID with the same name/bytes after outer prepare is accepted. Own
saved-job inspection confirms absent old/new capabilities and absent outer
version maps; the source is already retained in those red fixtures.

The r239 corrected runner exits0 for replace, lost final publication reply, and
changed old descendant refusal/retry. Each reopens the original job and History,
restores the exact source and old destination with Undo, retains the entire new
tree under its saved nonce, and repeats Undo without additional provider writes.
The held-reply case is a committed simulated server rename plus cancellation;
it is not an actual process kill. No native directory DELETE is used.

The r240 guarded runner exits0 for eight groups, adding replacement of an old
regular file, missing outer old-version-map refusal, and refusal when a cached
inner replacement no longer matches the outer map. Those refusals perform zero
source/target writes, and restoring only the generated test state permits retry.

The r241 attempt adds a real subprocess but fails its test-root guard before
the intended kill: Foundation resolves this host's `/private/tmp` spelling as
`/tmp`, while POSIX realpath retains `/private/tmp`. A direct Foundation/POSIX
probe confirms that distinction. The test helper now uses the same physical
POSIX authority convention as the engine; symlinked roots are still rejected.
r241 is not a passing process-loss result.

The corrected r242 runner exits0 for nine groups, including an actual owned
subprocess SIGKILL after the simulated provider commits the replacing native
publication and before its callback. The child validates an own UUID root and
synthetic-only profile/context, reopens the saved outer intent and persisted
provider state, and is killed only at the exact guarded rename boundary.
The marker and provider snapshot are fsynced before SIGKILL. A fresh parent
provider/client/intent reopen requires the marker, one published root, the old
backup and still-visible source before recovery. It then completes source
retention, reopens History, performs two-sided Undo and verifies exact old/new/
source bytes and mutation-free repeated Undo. This is an actual process death
over a simulated provider, not a live cloud outage or a computer restart.

The r243 cleanup compresses only38 closed owned CloudDownload-kill fixtures
explicitly named in terminal r225/r233 logs. Every regular file's SHA256 and
every symlink target is checked against the archive and rechecked before raw
fixture removal; archives and a per-file manifest are retained. Logical bytes
354610321 compress to481544 bytes. No personal file or active fixture is touched.

The r244 final default runner exits0 with171 PASS lines including summaries;
r245 broader cloud-client/restart regression exits0 with91 PASS lines. r246
Catalyst build-for-testing exits0. The reused never-launched QA clone is
extension-detached and ad-hoc deep/strict signed/verified; its source/executable
hashes are in `catalyst-test-clone-r246.json`, superseding r235. No runner
aggregate count changes the53 native_verified/97 partial/8 environment_required
manual ledger. CUA still reports locked. The installed production app and NTFS
activation remain untouched; folder copy/queue admission and other listed gates
remain unfinished.

Foreground recursive copy, including native Google-style exports, replacing
copy, historical frozen-payload replay and native drive root, is now implemented
in [native cross-directory copies](mac-native-cross-directory-copy-2026-10-31.md). Queue admission/progress and the explicitly listed acceptance gates remain open.
