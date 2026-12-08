# Local completion ownership and durable History, 30 October 2026

Development build only; installed signed Build29 remains unchanged. The overall
158-case Linux acceptance remains incomplete and WebDAV excluded.

Follow-up: [NAS and deletion receipts](mac-nas-deletion-receipts-2026-10-30.md) supersedes the NAS/deletion gap described below and records later native acceptance.

## Actual gap and corrected paths

Root used to create a fresh FileUndoRecord asynchronously after a queue worker
reported completion. An external edit/replacement between publication and that
capture could become the newly adopted Undo baseline. A completed card could
also be removed before its row/completion ID had a durable History commit.

Normal native file copies now pass a proof callback into DurableFileCopy. It
captures the full destination-compatible snapshot on the private payload before
exclusive publication and persists the proof in the engine journal. The worker
checks the published target against that saved proof and serializes the exact
FileUndoRecord before releasing its slot/path claim. File bytes, inode identity,
mtime and portable owner/mode snapshot fields are bound by the existing snapshot
format. Root decodes this receipt; it does not scan a later target version.

Native tree Copy, Move and Replace now obtain their immutable completion record
from DurableTreeTransfer.verifiedUndo. The persisted engine publication digest,
previous-destination digest and moved-source quarantine digest are checked before
and after capture. The existing copy-only helper still refuses move journals;
its callers are not silently changed into move Undo operations.

Modern receipt-bearing cards cannot be forgotten until the host acknowledges
History. Root atomically saves row, completion ID and immutable receipt hash
through CommanderHistoryStore.acceptLocal before asking the queue to persist
its acknowledgement. Bulk completion removal honors the same guard. The optional
local-receipt array is backward-compatible with older durable envelopes; receipt
hashes survive visible row removal/Undo. Same-UUID cloud/local receipts remain
separate. Existing legacy transfer IDs are never resurrected as duplicate rows.

Legacy completed native-file journals without a saved publication proof cannot
supply a newly trusted Undo baseline; resume refuses that capture and retains
files/recovery data. Existing accepted History remains readable.

**Still open:** the older asynchronous capture path remains for NAS-exclusive
and deletion jobs and legacy completion records. Their receipt conversion and
matching native/real-device acceptance are not claimed here. General real-cloud
queue admission, canonical storage namespaces, foreground reservations and
recovery prompt integration also remain open; the DEBUG synthetic common panel
is not production cloud integration.

## Executed software checks

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `local-completion-tree-r3.log`: exit0,5 groups. Actual queue/private filesystem
  tests verify immutable completion after later edits, durable History/card
  removal/reopen, Undo refusal preserving edits, injected actual mutation in the
  post-publication/pre-capture gap, and recovery from a simulated queue-index
  publication gap. Tree Move+Replace receipt/Undo restores source and the old
  destination; a post-publication tree edit refuses receipt capture.
- `local-receipt-history-r1.log`: exit0,16 groups. Local row+ID commit,
  duplicate/changed-receipt refusal, reopen/Undo dedup and same-UUID cloud isolation,
  plus existing store/corruption/IO-failure/real child SIGKILL regressions.
- `local-publication-receipt-tree-r3.log`: exit0,38 PASS lines. Existing queue
  regression with explicit receipt-aware host acknowledgement before card removal.
- `local-proof-engine-regression-r1.log`: exit0,12 PASS lines. Includes actual
  owned child SIGKILL during copy and fresh-process exact resume; the script's
  Killed:9 line is the expected termination, not an unreported test failure.
- `local-proof-coordinator-r1.log`: exit0,9 groups. Common slot/path ownership,
  retry selection, symlink-parent reservation and concurrent remote conflicts.
- `local-proof-tree-regression-r1.log`: exit0,7 groups. Existing native tree
  copy/replace/pause/move/source-change/reversion regression.
- `catalyst-local-completion-r23.log`, `...-r24.log`, and
  `catalyst-local-completion-tree-r25.log`: TEST BUILD SUCCEEDED, terminal exit0.

Initial retained failures: `local-publication-receipt-r1.log` timed out at the old
unacknowledged-card-removal assertion after the new policy correctly kept it.
The revised test explicitly acknowledges its host commit before removal.
`local-completion-r1.log` failed compilation due to incomplete callback parameter
lists in the new test; r2 passed the initial3 groups, r3 the full5 current groups.
No failed run is counted as a pass.

The local-completion suite is added to macOS CI. A new native XCTest sequence is
compiled, not executed by XCTest; its equivalent CUA sequence is recorded below.

## Actual native CUA sequence

The exact separate r23 clone operated only under owned fixture
`/private/tmp/OpenCommander-MacUITest-A802354D-F678-49A8-8402-EC84C315C027`.
F5 copied the42-byte Receipt proof.txt. Independent checks found the exact same
serialized record in queue and durable History, an acknowledged queue flag, a
saved local-receipt hash and completion ID, exact destination bytes, and every
prior History entry unchanged. The actual Remove all completed button emptied
the card list while History remained identical.

After Cmd-Q, only that owned copied target was deliberately edited. Relaunch
retained the original receipt. Clicking the exact newest HistoryUndo-7 displayed
`Undo stopped: files have changed or cannot be verified`. The later edit and
original source remained intact; the immutable snapshot/hash and other History
entries were unchanged, and the refused row retained its failure diagnostics.
Evidence: `local-completion-cua-r1.json`. The app was closed through Cmd-Q.

This is bounded real native file/History acceptance. It does not prove all tree,
NAS, external DnD, live provider or158-case Linux behavior. Latest read-only device
check found0 external physical devices and0 mounted SMB shares, so no Elements/
NAS test was attempted. No host restart, installation, commit or push occurred.

Final r25 test clone was prepared with the exact owned fixture marker, its FSKit
extension detached and its ad-hoc signature strict-verified. After confirming
all compiler/test processes terminal, removed only inactive own Xcode caches;
paths/sizes are in `own-cache-cleanup-local-receipt-r25.json`. Test products,
SourcePackages, evidence, fixtures and personal files remain intact.
