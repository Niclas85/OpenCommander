# Queue-to-checkpoint integration, 28 October 2026 — development

**Later28-October continuation:** `mac-durable-history-2026-10-28.md` records
actual Catalyst source registration, durable native History and new failure-
boundary UI evidence. Earlier development-state statements below are historical;
general cloud admission and cards remain open.


This follows `mac-cloud-queue-core-2026-10-28.md`. Installed production app stays
**1.3 Build29**; no account rebind, production queue import, app replacement,
notarization, commit, push or publication occurs in this continuation.

## Actual implementation

`ios/OpenCommander/CloudTransferCheckpoints.swift` connects CloudTransferQueue
execution to the existing PendingCloudUpload, PendingCloudReplacement,
PendingCrossCloudMove, PendingOnlineMove and PendingLocalCloudMove state
machines. Each execution reloads the original checkpoint from its declared
root. Every immutable request now also binds a sorted-JSON SHA256 of the entire
checkpoint, including source/content/version and move/replacement intent.
Keeping the same UUID/account/display path cannot authorize a changed plan.

The adapter requires an explicit client factory and storage-reservation resolver.
It validates accounts again before execution, refuses an already-active client
instance rather than replacing its progress callback, uses per-execution
CloudFileClient/RemoteFileClient progress and cancellation, and preserves all
provider journals until the host explicitly acknowledges History acceptance.
There is no global/default browser-client factory in this adapter.

Uploads with known path-backed parent references reserve the actual target
subtree; independent files can execute together. Retention/replacement plans
reserve their containing folder conservatively to protect generated recovery
siblings. Missing stable paths reserve the storage root. A production resolver
must additionally identify account/storage aliases and root prefixes; a profile
UUID alone is insufficient. Native OneDrive's shared authentication lifecycle
must not be broken by naïvely cloning a cached client.

Per-file transport callbacks do not claim whole-tree byte totals: their total
is indeterminate in this adapter. Completion requires the Pending state machine's
verified result and a durable queue receipt. A cancellation arriving after that
verified publication does not turn completion into a claimed rollback.

The stable cloud History record uses the original checkpoint UUID and action
key. `commitCompleted` first hands the verified queue receipt and queue UUID to
the host's **required History commit callback**, then rechecks the immutable
checkpoint and removes only that journal under its configured root. Failed
History acceptance leaves journal and receipt intact. Repeated acknowledgement
uses the same UUID; a missing already-cleaned journal is idempotent. This callback
contract is tested, but the native app's atomic durable History implementation
is **not yet wired** and is not claimed complete.

Downloads are deliberately refused by the adapter: a completed private download
is not a completed user-visible transfer. They still require a durable local
publication/conflict plan and receipt before queue admission can replace their
existing foreground path. This is an open software requirement, not a passing
or skipped case.

The core receipt validator's local write-scope comparison now canonicalizes
only fixed macOS /private/tmp, /private/var and /private/etc aliases, plus
case/Unicode and trailing separators. It does not follow arbitrary new user
symlinks. The integration test exposed and fixed an actual prior mismatch:
Pending local-source restore strings retained /private/tmp while Foundation's
stored reservation path was /tmp. A verified local move could otherwise be
incorrectly rejected while preserving its recovery checkpoint.

## Executed evidence

- `sh tests/run-cloud-checkpoint-tests.sh`, final exit0:
  `/tmp/opencommander-cloud-checkpoints-tests-r7-20261028.log` — **12 PASS groups**.
  Fixture `/private/tmp/OpenCommander-CloudCheckpoints-AAC40C37-3096-4146-8B60-DEE0598B5140`.
  It executes actual production Pending state machines and CloudFileClient /
  RemoteFileClient against an isolated synthetic filesystem-backed transport.
  It is not a real Google/Dropbox or native mouse test.
- `sh tests/run-cloud-queue-tests.sh`, exit0:
  `/tmp/opencommander-cloud-queue-intent-regression-20261028.log` — **24 PASS groups**,
  including actual owned process SIGKILL, reopen and explicit resume.
- Existing cloud-client/restart/actual-child-kill regression, exit0:
  `/tmp/opencommander-cloud-checkpoints-client-regression-20261028.log`.
  These are the prior production clients/state machines, not a native UI pass.
- `git diff --check` passed. No test process remains active; free disk was6.1GiB
  at the final check. Only fresh owned fixtures were modified; no restart.

The12 integration groups prove:

1. Two independent Pending uploads actually overlap while transport acknowledgements
   are held; exact final bytes, journal retention until acknowledgement, stable-ID
   deduplication callback and real Undo.
2. Pause after backend final-name publication but before its acknowledgement;
   resumed existing final content is verified without another publication or
   inferred destructive Undo ownership.
3. Simulated ENOSPC in History acceptance retains journal and queue receipt, then
   succeeds on retry.
4. Changed current account rejects before any mutation; restoring the original
   account permits explicit retry of the same job.
5. A different full content proof with unchanged source/destination/account/UUID
   changes the intent digest and refuses execution before any mutation.
6. Queued local-to-cloud move and exact source restoration through Undo.
7. Confirmed replacement, verified previous version and Undo of that replacement.
8. Cross-cloud move with both bindings, destination verification, source retention
   and two-sided Undo.
9. Replacing local move restores the local original and previous cloud version.
10. Standalone local-retention checkpoint admission, acknowledgement and exact Undo.
11. Standalone online-retention checkpoint with both account bindings and Undo.
12. Replacing cross-cloud move restores source and the previous destination.

Early failures remain recorded: r1 used the wrong Undo method name; r2's test
incorrectly expected a final-name publication while it had actually held a
private temporary upload. The final publication-boundary test now explicitly
holds rename after the final name is published. This does **not** claim resumable
byte offsets for interrupted private uploads; their private staging/recovery
policy remains a separate open case. r3 exposed the fixed system-path-alias
validation bug. r4 lacked the synthetic backend's required copy operation;
that test transport was completed, and r5 passed8 groups. r6 added the remaining
checkpoint kinds and exposed a missing injected root at online-journal cleanup;
it attempted removal of its synthetic UUID's nonexistent default-root path,
failed ENOENT and changed no default-root file. That call now always uses the
configured onlineMoves root. Final r7 passes all12 groups.

## Still required for functional parity / installation

Neither new source is yet in the app's Xcode target. Production clients and
canonical storage namespace resolution, stable shared OneDrive authentication,
atomic native History + completion-ID persistence, download publication plans,
legacy recovery-prompt ownership exclusion, common local/cloud slot limits,
aggregate native cards/controls/page refresh and real-provider/native acceptance
remain open. The existing ledger remains53 native_verified /97 partial /
8 environment_required and complete=false. Do not use these function tests to
promote the full158-case native matrix.
