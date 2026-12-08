# Typed native directory replacement, 31 October 2026

Continuation toward Linux parity; WebDAV excluded. Production Build29 and NTFS
are unchanged. All tests here use generated files, fake credentials and a
controlled HTTPS provider, not a live Microsoft account.

## Implemented behavior

A new native directory replacement retains the exact old destination, publishes
the incoming tree through its typed restartable publisher, and carries both
identities into History. The new tree keeps its saved exclusive publication and
descendant-version proof. A new optional `NativeReplacementProof` binds the old
object ID, root version, actual drive and descendant digest. New native directory
jobs require the original saved version map even for direct recovery; removing
that map cannot fall back to name/content discovery.

The queue supports these typed replacements, including local replacing moves.
Byte/file progress and local display recovery use the nested upload checkpoint.
The old and new content are verified before retaining a local move source.
History persists both sides before journal cleanup; independent decoding and
reopening preserve that capability. Old records without the optional new field
retain their existing semantics.

Undo conditionally renames the new tree to its saved recovery nonce, then
conditionally restores the saved old ID. It checks the complete expected
contents and descendant versions on both sides. It never recursively deletes
either tree. Repeating an already completed Undo only reads. Local moves restore
and verify their source before the cloud swap. Concurrent duplicate Undo for the
same nonce is refused before it can mutate anything.

The normal local receive path now selects this protocol for an incoming native
OneDrive directory when the user chooses Replace, whether the previous target is
a directory or a file. Copy/paste, F5 and local/external file drops share that
receive path. Other providers' directory queue admission and the flat-file over
directory guarded foreground path are not silently redirected.

## Confirmed Undo rollback defect and durable correction

The initial seven replacement scenarios pass in r184. A new r185 fault test then
returns HTTP500 before restoring the old name during Undo. The new tree correctly
rolls back, but its own resulting root eTag differs from the original capability,
so a fresh Undo refuses. The baseline exits1 after the explicit successful-own-
rollback marker; it is not an acceptance pass.

The corrected protocol fsyncs an intent in a separate private `NativeUndo` journal
before rolling the new tree back. The record binds a SHA256 identity of endpoint,
account, current/previous objects and both proofs. It is not an upload cache.
An original-name version different from the published baseline is admitted only
through this matching rollback record. Complete object/parent/drive/content and
descendant proofs still run before the returned version is confirmed and fsynced.
Further original-name versions beyond that confirmation refuse. A lost rollback reply is reconciled from that
durable intent, not a newly adopted object or descendant baseline.

Tests inject an owned Undo root; production uses its private application journal.
Independent native workers inherit the persistent root. The private store uses
nonblocking leases, root/leaf checks and fsynced atomic metadata writes. A wrong
record identity refuses without provider mutation and does not clear the recovery
intent. Original and recovery data remain available after failure.

Microsoft documents that a folder's eTag does not track descendant-derived
changes, so a root conditional rename alone is insufficient proof of the tree.
The complete descendant map and post-operation readback are intentional.
[Microsoft Graph driveItem reference](https://learn.microsoft.com/en-us/graph/api/resources/driveitem?view=graph-rest-1.0)

## Actual evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- r183 and r186 are compile failures corrected before runtime; neither is a pass.
- r184 exits0 for seven initial cases, before the rollback correction.
- r185 exits1 for the confirmed failed retry after an own rollback.
- r187 exits0 for eight corrected cases, before actual child-process coverage.
- r188 exits0 for nine cases including an actual own-process SIGKILL.
- r189 exits0 for the final nine groups, also checking corrupted rollback identity
  and concurrent duplicate Undo refusal.
- r191 exits0 for checkpoint41, native Graph37 PASS lines including its summary,
  replacement identity7, typed tree replacement9 and cross-copy6. The new copy
  case also refuses a missing old-tree map and a changed History previous-ID
  pointer before provider writes. r190 is the preceding passing full run.
- r192 broader legacy cloud/client/restart regression exits0 with91 PASS lines.
- r193 file-operation safety runner exits0 with44 PASS lines.
- r194 Catalyst build-for-testing exits0. The additional QA clone has its
  generated filesystem extension detached and its ad-hoc deep/strict signature
  verified. Native launch/mouse checks were not attempted after the fresh CUA
  inventory explicitly reported a locked Mac. The running older clone and the
  installed production application were not replaced.
- r196 final focused runner exits0 for all nine groups, explicitly requiring
  complete overall byte/file totals for the nested replacement queue operation.

The nine typed groups cover copy, local replacing move, paused upload/queue reopen,
replacement of an old regular file, changed old descendant version, same-byte new
descendant ID substitution, lost second Undo reply, server500 with own rollback
and successful retry, and process death after committed rollback before callback.
Each finishes with exact old/new/source bytes, one reopened History row and
idempotent two-sided Undo, with zero provider DELETE operations. Refusal cases
preserve the original and foreign data.

The actual child loads the fsynced History and persisted fake-provider state. It
gets server500 on the old-name restore, fsyncs the rollback intent, commits the
new tree's rollback, persists the server state and is SIGKILLed before callback or
local returned-version confirmation. A fresh process reopens that state. A wrong
rollback identity first refuses with no writes; restoring only the owned metadata
allows exact recovery, followed by mutation-free repeated Undo. This is an actual
process-loss boundary over a simulated provider, not a GUI restart or live outage.

## Remaining acceptance

The native live-account surface remains dependent on the personal Microsoft
sign-in/Authenticator step. The complete external-program/hover/scroll/conflict
matrix, other providers' recursive queue authority, full locale inventory and
remaining manual Linux reference cases are separate gates. No full158-case sign-
off, physical Elements/NAS pass, production install or public release is claimed.
The Linux ref was fetched again and remains
`4f8a05db4085697646bb1a543f1fc9591d18f62e`.

## Retirement race continuation

A further controlled-provider case inserts an external child immediately after
the conditional Undo retirement rename. Undo refuses the changed tree and rolls
the same root back to its original name, preserving the concurrent child and the
old destination backup. The second attempt still refuses without writes while
that child remains. When the simulated external actor withdraws only its own
child, all saved descendant IDs, versions and bytes are exact again.

The r198 red baseline then fails with `cloud_undo_changed`: the inner retirement
rollback, unlike the outer two-sided replacement rollback, did not journal its
own root version transition. The correction persists the same identity-bound
rollback intent before that conditional rename too. Full descendant verification
remains required before a later root version is accepted. If saving the intent
fails, the rename is not sent and the retained recovery name is reported.

This remains a controlled HTTPS/provider test with generated files, not a live
OneDrive account test. The latest CUA inventory still reports a locked Mac even
after the user's unlock message. Microsoft displays an expired approval request;
no fresh authentication request or lock-screen input was sent.

The r199 focused runner exits0 for all ten typed replacement groups. The r200
checkpoint regression exits0 with103 PASS lines (including summary lines),
covering the existing checkpoint, native Graph, replacement identity and actual
own-process cross-copy crash groups as well as the new retirement race. These
counts are runner evidence, not103 fully signed-off manual acceptance cases.
The first retry while the foreign child remains performs zero writes; the retry
after withdrawal restores the old exact destination and retains the exact new
tree under its saved nonce, followed by mutation-free replay.

The incremental r201 Catalyst build-for-testing exits0. The same never-launched
QA output path was reused, its generated extension detached, and the updated
application ad-hoc deep/strict signed and verified. `catalyst-test-clone-r201.json`
binds the executable and source hashes. The installed production app is unchanged.

## Online source retention authority

The shared `PendingOnlineMove` helper had an additional authority gap for a typed
native tree destination. Its pre-retention and post-retention checks verified the
previous replacement proof and downloaded destination bytes, but omitted the new
tree's saved descendant identity/version capability. A controlled provider can
move one published child aside and substitute a new ID with identical name and
bytes. Content equality alone then authorized renaming the online source to its
recovery name. No deletion was involved, but this must not be accepted as a
verified move.

The r202 attempt is only a test compile error, not a runtime result. After fixing
the asynchronous test assertion, r203 exits1 with the explicit same-byte foreign
destination assertion: source retention was incorrectly authorized. The shared
helper now also calls `verifyUploadedFolder` both before source retention and
before accepting completion. Flat and legacy destinations keep their existing
semantics because that verifier is a no-op without the typed native capability.

The new test creates a separate generated native source directory, substitutes a
target child's ID while retaining its exact bytes, and requires refusal with zero
writes and the source's original name intact. It then restores only the test
provider's original child, reopens the saved source-move intent, completes source
retention, and exercises source plus two-sided replacement Undo. This is helper
coverage; native cross-cloud recursive queue admission/publication and exported
Google documents remain separate unfinished work.

The r204 focused runner exits0 for all eleven typed replacement groups. The r205
default cloud checkpoint runner exits0 with157 PASS lines, including summary
lines and52 download scenarios. It reuses the exact r204 executable; no second
compiler build or changed source was inserted between these runtime checks.
This does not mean157 of the158 manual acceptance cases are complete. The ledger
remains53 native_verified,97 partial and8 environment_required. The UI gate is
still locked according to a second CUA native inventory.

The final r206 incremental Catalyst build-for-testing exits0. The never-launched
QA clone is re-signed ad hoc/deep/strict and verified after detaching its generated
extension. `catalyst-test-clone-r206.json` supersedes the r201 executable receipt.
Production Build29, NTFS activation, personal files and existing accounts remain
unchanged. No install, commit, push or release is claimed in this continuation.

## Native online source identity continuation

Two further controlled-provider baselines demonstrate source-side adoption gaps:
r208 exits1 because a foreign recovery-name root with byte-identical descendants
is accepted as the saved source; r209 reuses the same executable and exits1
because a source child can be replaced with a different ID and identical bytes
without invalidating the move. No provider deletion is involved in either red
baseline. The existing root eTag/content check does not protect all children.

New `PendingOnlineMove` intents capture an optional native source proof containing
the actual drive and full ID/version map. Pre-retention verification requires the
exact original map; verification of the same root under its deterministic recovery
name permits only the root's rename version transition and requires the original
descendant digest. Native recovery roots must always have the saved source ID,
not merely the saved recovery name and content. Safe root facets, account, bytes
and stable repeated version reads remain checked. Generic transport profiles do
not acquire a native proof by inference.

The r210 focused runner exits0 for thirteen groups. The r211 follow-up also
requires refusal before writes when a native source directory's proof is absent;
all thirteen groups pass. A native legacy folder intent without this proof is
left recoverable rather than upgraded from matching bytes. Existing generic
transport and native flat-file intents retain their preceding compatibility.
The r212 default cloud checkpoint/download runner reuses the exact r211 binary
and exits0 with159 PASS lines including summaries. These are simulated-provider
and owned-file runtime checks, not159 manual/native acceptance cases.

Both source substitution cases restore only the generated provider state after
the refusal, reopen the original saved move intent, complete source retention
and exercise two-sided Undo. The exact source, old destination and new tree
bytes survive; the new tree remains under its saved Undo nonce; repeated target
Undo performs no additional writes. The prior target substitution case remains
green. No live account, physical device or desktop restart is involved.

The r213 incremental Catalyst build-for-testing exits0. The prepared, never-
launched QA clone is extension-detached and ad-hoc deep/strict verified;
`catalyst-test-clone-r213.json` supersedes r206. A fresh Linux fetch exits0 and
retains the same reference commit. CUA still explicitly reports a locked Mac.
No installation, commit, push, public release, personal-file deletion or reboot
was performed. The job source proof is not yet an added SourceRestore History
child-version capability; that further Undo matrix and non-native path-based
source authority remain explicit open software work.

## Persisted native source Undo proof

The source-side job capability is now propagated into an optional native source
identity on the retained object saved in History (and into a download-move's
current object). It binds the actual root ID, confirmed retained root version,
drive and descendant version digest. Validation restricts its placement to source
roles, binds its ID to the surrounding object and rejects malformed or mixed
source/retirement capabilities. Existing records decode without the new field.

The r215 test build fails on History constructor arguments; r216 is explicitly
stopped before runtime to correct the second constructor label. Neither is a
runtime result. The corrected r217 runtime fails because a same-byte source child
with a different ID is accepted during Undo. The r218 and r219 runs reuse the
same executable and separately fail for a foreign original-name source root and
an unexpected retained root version. All are controlled-provider negative
baselines, not live-account observations.

The correction verifies the source before its restore rename and rechecks the
restored source before undoing the destination. A restored original name can
have the version transition caused by our own restore, but must still be the
same saved ID/parent/drive and exact descendant identities, versions and bytes.
An unchanged recovery-name source requires its saved retained root version.
Legacy native directory records without a source proof refuse automated Undo
rather than adopting a new baseline. Legacy native flat sources retain exact-ID
checks; transport-backed sources keep their existing path semantics.

The r220 focused runner exits0 for sixteen groups; r221 default checkpoint and
download regression exits0 with162 PASS lines including summaries. The r222
broader cloud-client/restart runner exits0 with91 PASS lines, including actual
owned subprocess deaths and fresh-process recovery. The final r223 focused run
also requires a persisted/reopened source identity, refusal for missing/bad
format/changed object pointer/changed digest, and mutation-free repeated complete
source-plus-target Undo. All sixteen groups pass. r225 reuses that exact final
executable for the default runner and exits0 with162 PASS lines. No aggregate
runner count is promoted to a whole manual ledger case.

The final source read resolves the exact original name under its validated parent
for path-backed transports, whose logical IDs are recreated after restart. The
native verifier still enforces the saved immutable provider ID. This preserves
the existing path-based behavior without confusing a session UUID with native
source authority. Non-native stable source identity remains separate work.

The r226 attempt uses a nonexistent runner filename and exits127 before running
any test. The correct `run-swift-safety.sh` runner in r227 exits0. Closed own test
compiler binaries from seven explicit prior outputs were gzip archived with full
SHA256 round-trip verification before removing only those generated raw binaries
(r224 manifest); personal files and active compiler output were not touched.

The correct r227 safety runner has44 PASS-prefix lines and exit0. The final r228
incremental Catalyst build-for-testing exits0; its prepared clone is extension-
detached, ad-hoc deep/strict signed and verified. `catalyst-test-clone-r228.json`
supersedes r213. The earlier note that source History lacks a descendant
capability is resolved by this continuation for new native source jobs; stable
identity for path-backed sources and full cross-cloud directory queue integration
remain open. CUA still reports locked; the installed app is unchanged.

Further non-replacing cross-cloud directory publication is implemented and tested
in [native cross-directory publication](mac-native-cross-directory-publication-2026-10-31.md); replacing/copy/queue-admission gates there remain explicit.
