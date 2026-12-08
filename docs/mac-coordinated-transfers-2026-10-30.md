# Common local/cloud transfer scheduling, 30 October 2026

Continuation of `mac-software-continuation-2026-10-30.md`. Production remains signed/stapled Build29. No installation, commit/push, release, account changes, personal deletion or host restart.

## Implementation and actual ownership boundaries

`CommanderTransferCoordinator` in FileOperationSafety provides one lock-protected pool of active worker slots and local/remote path claims. It is injected into both real queues through an optional constructor argument, preserving the legacy single-queue interface. It is not yet instantiated by ViewController; this is shared scheduler integration, not completed production UI admission.

- Both queue stores must load and publish paused/failed claims before either scheduler can start. A damaged local store does not open that startup barrier. A failed cloud store throws before registering.
- Acquire checks the combined active count and every other worker/suspended claim atomically. Read/read is allowed; writes conflict on local case/Unicode/KeepBoth-equivalent paths and remote case/Unicode-equivalent ancestors/descendants within a supplied canonical namespace.
- Pause/Cancel requests never free the real worker lease. Only the callback after that worker returns releases it. Paused/failed jobs retain paths without consuming a slot; explicit cancellation releases suspended ownership.
- Directory deletion proof generation is real work too: it acquires its slot and subtree claim before walking. Cancelling the queued deletion does not release a still-running proof's lease.
- Releasing to Pause atomically retains the worker's original immutable paths, merged with the suspended claim. Resume preserves that ownership until reacquisition. Retargeting a symlink parent cannot free the previously protected physical destination within the process.
- Reducing the global limit leaves live workers intact; further starts wait until they drain below the limit. Peer wake callbacks run after the lock is released. They schedule on each queue's proper execution context.
- Local and cloud queue constructors, actual scheduling, worker completion/error paths, Pause/Cancel/resume, pending ownership snapshots and waiting-for-paths presentation now use this coordinator when supplied. UI-selected limit mirroring and foreground-action admission still need final Root integration.

It does not replace source/target inode/content verification or authorize a write. Physical identities across app restart/remount still require the relevant journal/volume checks. Provider canonical namespaces are supplied by the host: this coordinator cannot turn a profile UUID into proof that two aliases refer to different stores.

## Fresh tests / builds

Persistent logs: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

`coordinated-queue-r3.log`, exit0, **7 groups**. This compiles and instantiates the actual DurableTransferQueue and CloudTransferQueue together, with local filesystem operations and a controlled synthetic cloud executor. It uses no real account/network or personal files.

1. Local work cannot start before cloud ownership restoration. A blocked actual local copy plus cloud task obey the combined limit. Pause retains the cloud slot until the executor returns; a path-conflicting cloud writer waits while independent work bypasses it. A lower limit drains safely. The local copy's exact bytes are verified. Cancel also retains its slot until actual acknowledgement.
2. A paused real local copy retains its destination without a slot. Explicit Cancel wakes the blocked cloud peer. The original source remains intact.
3. A real directory deletion proof retains its subtree and slot after the queued deletion is cancelled, until the blocked proof actually returns. The child file remains intact.
4. A corrupt local queue file prevents cloud mutation admission; no synthetic cloud worker starts.
5. A new queue instance loads a previously failed cloud checkpoint before local copy admission. The overlapping local job remains queued, no target appears and no provider is replayed. Explicit cloud Cancel releases it and the local copy completes exactly.
6. A real symlink-parent retarget during Pause/Resume does not release the previous physical path. The resumed owner still reserves it; completion finally releases it.
7.64 simultaneous acquisitions against a case-equivalent remote ancestor/descendant allow exactly one writer, with no remaining lease after release.

Earlier `coordinated-queue-r1/r2.log` are development runs, not additional coverage totals. The test command is `sh tests/run-coordinated-queue-tests.sh` and is included in the Apple CI job.

Existing regressions after initial queue integration: `cloud-coordinator-r1.log` exit0, **24 cloud groups**; `local-coordinator-r1.log` exit0, **38 PASS lines** in the existing local queue suite, including pause-all, conflicting paths, deletion and card pagination. These runs precede the additional immutable-alias retention refinement; the final seven-group combined run covers that refinement.

`catalyst-coordinator-r7.log`: **TEST BUILD SUCCEEDED** with frozen packages, isolated test bundle ID and Build30. No native XCTest test case was run by build-for-testing. The clone is unsigned after this build and its embedded NTFS extension must again be detached and the clone signed before visible test launch. Production extension remains unchanged.

## Required next integration

Finish the host's account-bound independent client factory and canonical storage namespace/alias resolver; instantiate both queues and this pool together; mirror the selected common limit; implement one foreground mutation ownership boundary; route cloud admission and recovery journals to the queue, avoid duplicate legacy recovery prompts, and project cloud jobs/actions into the transfer panel. Then execute native combined admission/Pause/restart/History tests. The existing optional scheduler integration alone is not Linux feature parity and does not justify installation.

NAS publication/remount, the external DnD matrix, remaining localization gate, missing account/device cases and the rest of the 158-case ledger are still tracked. WebDAV remains excluded. Ledger complete=false and case statuses are not promoted from these scheduler tests.
