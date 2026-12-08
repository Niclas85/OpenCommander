# Path-backed cloud source identity, 31 October 2026

Continuation toward macOS/Linux parity, WebDAV excluded. This closes an actual
source-ownership defect and supplies a prerequisite for recursive move queue
recovery. Recursive directory moves are still foreground; queue admission is
not enabled by these changes.

## Defect and authority

The r271 regression replaces a retained Google-style source child with a new
object containing identical bytes. The previous Undo implementation accepts it;
the runner exits1 with `Byte-identical foreign path-backed source identity
authorized Undo`. Content equality alone cannot identify the original source.

New supported path-backed Google/OneDrive/Dropbox move intents save a separate
original-object proof. Every entry needs a nonempty bounded provider ID and
revision, known original file size and safe facet/name. Duplicate IDs, folded
name collisions, exports with unknown original size, excessive depth/count and
changed storage resolution refuse authority. The proof binds the actual storage
namespace, parent and entry IDs, root provider ID/revision and a sorted digest
of descendant relative paths, IDs, revisions, types and sizes.

Cross-provider intents save this proof before download/publication. Resume and
the nested source-retention intent require that same original proof. Retention
may change the root revision through its own rename, but cannot change root ID,
parent/storage identity or descendant proof. Repeated independent capture checks
surround acceptance. History carries the new recovery-root revision and proof;
Undo verifies it before restoring the source or changing the native target.
The source proof is restricted to crossMove sourceRestore/downloadMove source
roles and cannot be combined with native target retirement authority.

This is distinct from read-only copy coherence. The read-only snapshot helper
still cannot authorize retirement, nor can exported office bytes authorize
retirement of original Google documents. Native Graph sources retain their
separate immutable native-ID proof.

## Compatibility and evidence

Optional fields decode absent in older data. An old supported-provider directory
move/recovery without source identity refuses rather than inventing a new proof
from matching bytes. Legacy regular-file behavior remains separate. Existing
History is not rewritten, re-bound or silently upgraded.

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r271: actual baseline failure above, observed exit1.
- r273: seven focused replacing-cross-directory groups, observed exit0. Includes
  independent History reopen and refusal of same-byte foreign retained root or
  child, followed by restoring only the generated original and successful Undo.
- r274: nine groups, observed exit0. Adds same-byte original root/child swaps
  before resume, refusing with zero source/native mutations. Existing replacing
  publication-loss subprocess SIGKILL, new/old bytes, History and repeated typed
  two-sided Undo cases remain covered.
- r275: default checkpoint/download regressions, observed exit0,192 PASS lines
  including summaries. These counts are not manual acceptance cases.
- r276: broader legacy fixture exits133 because it does not implement the new
  internal storage-entry read; this is not counted as a pass. Its transport is
  extended with stable generated provider/storage IDs rather than weakening the
  production check. r278 is stopped before runtime for a legacy/native nested
  journal compatibility correction; its interruption is not a test result.
- r279: the expanded legacy transport reaches its replay check, then exits133
  because that assertion classifies every non-list/download request as a write.
  The assertion now also classifies storage-entry as a read, retaining every
  actual mutation in the no-replay check. This failure is not hidden as a pass.
- r280: ten final focused groups, observed exit0. Adds a root replaced after
  selection but before intent creation; the saved selection's provider ID must
  still match before any target mutation. Native/unsupported-provider nested
  recovery and legacy flat intents retain their separate compatibility paths.
- r281: final default runner, observed exit0,193 PASS lines including summaries.
- r282: final broader cloud-client/restart runner, observed exit0,91 PASS lines,
  including own-process loss at committed mutation boundaries, independent
  recovery and two-sided Undo. Internal storage-entry reads remain counted as
  reads; actual rename/copy/upload/delete mutations remain checked for replay.
- r272: archives19 exact closed default-run download-kill fixtures from terminal
  r269, verifies all regular-file hashes and symlink targets before removing raw
  fixtures.177305169 logical bytes become240907 archive bytes. No personal files
  or active fixtures are touched.

These are actual client implementations with generated files and controlled
provider transports. They do not imply a live account, desktop gesture, physical
drive or complete manual acceptance. No manual158-case status is promoted.
The r284 Catalyst build-for-testing exits0. Its never-launched QA bundle is
reused, extension-detached and ad-hoc deep/strict signed/verified; source and
executable/debug-library hashes are in `catalyst-test-clone-r284.json`.
`continuation-r285.json` records the sessions, evidence and remaining work.
Production installation remains unchanged. Native CUA still reports a locked
Mac, so no visible gesture or live Microsoft completion is claimed.

These identity checks are point-in-time boundary observations, not an atomic
provider transaction against a concurrent external writer. Recursive move queue
authority must still bind original source/alias reservations through verified
retention and prove pause/process-loss/replay behavior before admission. The
new proof is a prerequisite for that protocol, not its completion.

The later [incoming directory move queue continuation](mac-native-directory-move-queue-2026-10-31.md)
uses this proof for supported path-backed sources to native OneDrive, including
actual process loss and late Cancel. The remaining other-provider/native/manual
gates are explicitly retained there.
