# Cloud queue core, 28 October 2026 — development only

**Later28-October continuation:** `mac-durable-history-2026-10-28.md` records
actual Catalyst source registration, durable native History and new failure-
boundary UI evidence. Earlier development-state statements below are historical;
general cloud admission and cards remain open.


Follow-up: `mac-cloud-checkpoint-queue-2026-10-28.md` records the new full-intent
digest, actual Pending execution adapter and12 synthetic integration groups.
The production/native integration boundaries below still apply.

Installed production app remains the signed/stapled **1.3 Build29** documented
in `mac-dropbox-parallel-memory-2026-10-28.md`. This continuation does not replace
it, reconnect an account, change a cloud file, mount a drive or claim Linux parity.
The previously human-approved Google reconfirmation was already performed;
no new implicit reconfirmation is authorized by opening or retrying a queued job.

## Reference gap and implemented boundary

Linux `transfer_store.py` and the `run_copy_job` / `transfer` paths in `ui.py`
admit persistent cloud jobs before execution, using independent worker control.
The Mac has restartable PendingCloud* journals and a durable local queue, but
its normal cloud transfer still uses a foreground operation owner. The existing
Build29 live Dropbox deletion during a local copy does not establish a general
parallel cloud queue.

New `ios/OpenCommander/CloudTransferQueue.swift` supplies the Foundation layer:

- Immutable checkpoint UUID/type, endpoint/account binding, logical source and
  destination, local and remote read/write reservations. No credentials or
  download capabilities are stored. Different account bindings are never
  silently adopted on retry.
- Durable admission before execution, one to four worker slots, independent
  candidates bypassing path-blocked jobs, root/ancestor/case/Unicode protection,
  retained physical local parents, and an external local-queue conflict gate.
  Paused **and failed** jobs keep reservations until explicitly settled.
- Required asynchronous binding validation on every actual start/retry, with
  cancellation checked before and after validation. Provider transports must
  additionally enforce their own account binding during every mutation.
- Pause/cancel intent persists before cancelling a worker. An asynchronous
  worker retains its slot until it actually returns. Delayed Pause cannot
  reverse Cancel. A verified completed result wins a late cancellation.
- Main progress never reaches 100% before verified completion. Elapsed time uses
  a monotonic clock and excludes time with the app closed. Invalid counters are
  ignored; failures retain language-independent HistoryFailure information.
- Private single-writer storage: directory traversal with openat/no-follow,
  owner/mode/type/link checks, held directory descriptor, exclusive lease,
  file and directory fsync, atomic publication, bounded metadata, and inode
  continuity checks. All descriptors close on exec so a transport child cannot
  retain the queue lease after the host dies.
- Completion receipts bind the job UUID and SHA256 of its immutable request.
  Account-bound cloud Undo and declared local write scopes are revalidated
  before receipt publication and on every read/reopen. An old running index
  plus valid receipt recovers without replaying the provider. Completed without
  a valid receipt fails closed. Removing a card never deletes its checkpoint
  or receipt. Store failure stops new admissions and pauses active work.

This file is intentionally **not yet added to the app's Xcode target** or
connected to production admission. Its executable acceptance is separate from
native/real-provider acceptance. No Build30, commit, push or new release is
claimed here.

## Actual tests

`sh tests/run-cloud-queue-tests.sh` final log:
`/tmp/opencommander-cloud-queue-core-r4-20261028.log`, exit0, **24 PASS groups**.
Build: `/private/tmp/OpenCommander-CloudQueueBuild-nrmdEa` is printed in the log;
fixture: `/private/tmp/OpenCommander-CloudQueue-C3710EE0-88C9-445A-9C65-00DB44318751`.
The runner retains its own generated fixture/evidence, uses no network/account
credentials, and touches no personal files. The owned child process is actually
terminated with SIGKILL; reopen preserves checkpoint, account and job UUID,
does not auto-start, releases the prior lease, then completes only on Resume.

Other tests cover parallelism/limit changes, FIFO conflict handling, failed and
paused reservations, an external peer reservation, cancellation during an
intentionally noncooperative account validation, unchanged old job binding
when current identity differs, late verified completion, active-only elapsed,
foreign-account Undo rejection, out-of-scope local Undo rejection, duplicate
checkpoint/owner refusal, symlink/hardlink/public/malformed stores, no creation
through a symlink ancestor, store-root replacement, stale-index receipt recovery,
receipt fingerprint mismatch and missing completion receipts.

The stale-running-index/valid-receipt boundary is explicitly reconstructed from
the actual saved running index and completed receipt. It is not described as a
process killed inside that particular publication window. The separate child
SIGKILL case is an actual running-job death.

Initial r1 did not compile because the test assertion autoclosure did not permit
throwing expressions; the helper was corrected. r2 passed20; r3 passed21 after
mandatory pre-execution binding validation; r4 adds peer, cancellation-during-
validation and descriptor inheritance acceptance. Earlier logs are retained.
An existing non-Catalyst unreachable NAS-branch compiler warning in
FileOperationSafety remains separate from test failures.

The isolated core suite is included in the existing Apple verification job.
The 158-case ledger retains its previous statuses and complete=false; JOB-03
records this additional development evidence without claiming native parity.

## Remaining integration (required before installation)

1. Recompute requests from actual PendingCloud* checkpoints before execution;
   do not trust a saved presentation path as provider authorization. Preserve
   checkpoint receipts until History is durably saved exactly once.
2. Supply per-job transport progress/cancellation without stealing a browser's
   cached client callback. Native OneDrive token refresh coordination must remain
   shared even if transfer observation/control becomes independent.
3. Derive reservations from actual provider storage/account namespaces, including
   duplicate saved locations that point at the same account/root. Profile UUIDs
   alone cannot distinguish real storage. Exclude queue-owned checkpoints from
   the legacy recovery prompt to avoid duplicate owners.
4. Connect aggregate native cards, pause/resume/cancel/remove, page refresh,
   global local/cloud slot limits, navigation lifetime and scoped history/Undo.
5. Execute real parallel uploads/downloads/moves/replacements, account rebind,
   interruption and relaunch with actual native UI and own test files. Do not
   replace installed29 until that relevant candidate gate passes.
