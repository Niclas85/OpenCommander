# Application-lifetime cloud queue ownership, 30 October 2026

Continuation after the Dropbox storage proof work. Full Linux acceptance remains incomplete; WebDAV excluded. Production Build29 and its driver remain installed and unchanged.

## Corrected completion boundary

CloudTransferCheckpoints.commitCompleted now commits durable History, reconciles/removes its Pending journal, and only then acknowledges completion to the queue. A cleanup failure leaves the completed card nonremovable; the stable receipt and journal remain discoverable. Retrying deduplicates History and does not execute the provider operation again. Already-removed journals after an interrupted successful cleanup are idempotent.

The cloud queue now retains immutable local and remote claims for completed but unacknowledged receipts, without consuming worker slots. A free worker slot alone cannot admit a conflicting job while History or cleanup remains pending. The claim survives reopen; acknowledgement persists first, then reschedules both queues. Local foreground conflict checks use the same retained physical paths. Existing scheduler tests now explicitly acknowledge the completed fixture before expecting a dependent job to start; they also assert that completion alone does not release its paths.

## Application owner and host connection

CommanderCloudTransferSession owns the queue and checkpoint executor independently of pane lifetime. Admission deduplicates the same checkpoint/request, explicit UI retry resumes the existing paused/failed card, and reopen never automatically resumes a paused transfer. Verified unacknowledged receipts are finalized through one application-lifetime task. A failure attempts each receipt once per refresh, reports the error and retains ownership rather than spinning or replaying the backend.

The normal Mac main controller now creates this session with a shared local/cloud coordinator and fresh independent-client factory. Its authoritative jobs feed the common queue panel, durable History and local-path guard. Ending a foreground action reconsiders queued work. Old browser recovery lists exclude journals owned by the queue. A failed queue-store load prevents legacy recovery/mutation from silently bypassing unknown ownership. DEBUG synthetic common-card fixtures retain their separate, explicitly marked path.

This is only the ownership/recovery host connection. Existing browser producers still use their legacy foreground execution paths and do not yet admit new real transfers into this queue. Their mutations conservatively refuse while a queued recovery operation holds an unfinished intent. This temporary guard is not the final fine-grained Linux concurrency behavior. New production admission must first validate each traversed provider path/shortcut and then migrate all producers/recovery flows; an unused capacity or a profile-only namespace does not authorize an unsafe shortcut target.

## Evidence

Artifacts under ntfs/NTFS3G/.build-native/acceptance-20261030/:

- cloud-cleanup-ownership-r1.log:20 actual checkpoint groups and52 download-publication groups, exit0. The new malformed-journal fault proves that durable History alone does not permit card removal; restoring only the owned journal permits retry with one History row and zero additional provider mutations. This run predates the later session/claim-retention changes; current regression results are recorded below after completion.
- cloud-session-owner-r5.log:three application-session groups plus five focused storage-client groups, exit0. Actual Pending upload/move state machines and a real DurableTransferQueue run against own files and an injected local provider transport. Stable admission/card ID, pause/reopen/manual retry, exact bytes, fsynced deduplicated History, cleanup and saved verified-completion replay are covered. A real local copy waits through cloud History ENOSPC despite a free slot; cleanup acknowledgement wakes it and its bytes are checked independently.
- cloud-completion-reservations-r3.log:26 scheduler groups, exit0. Completed ownership is retained until acknowledgement, including shared namespace aliases and account retry; previous cancellation, limits, directory lease, damaged receipt and actual SIGKILL cases remain covered.
- cloud-completion-coordinator-r1.log:nine existing cross-queue arbitration groups, exit0.
- cloud-session-owner-r4.log initially failed to compile because the new real-local-queue test needed DurableTransferQueue.swift in the CLI harness. The harness source list was fixed and r5 passed. No production guard was weakened. Scheduler r1/r2 timed out at old fixture expectations that released dependent jobs immediately at completion; those now verify retained ownership and explicitly perform the host acknowledgement before continuing. Their failures are not acceptance passes.

No account permissions, new sign-in, personal file changes, computer restart, commit/push/release or production installation occurred. Computer control again reported the Mac locked, so no native UI/mouse acceptance is inferred from a successful compiler run or portable tests. The older generated test process remains stale; it must close before a fresh test-clone launch.

## Remaining

New browser upload/download/replace/move/ZIP admission, producer/recovery arbitration end to end, per-path shortcut/share authority, iCloud/remote canonical storage and native backend concurrency remain open. The remaining live cloud/Linux/DnD/device matrix and relevant installation gate are unchanged. Existing aggregate ledger counts remain53 native_verified/97 partial/8 environment_required, complete=false.

## Final bounded regression for this continuation

- cloud-session-full-regression-r1.log:23 checkpoint/session groups plus52 download-publication groups, exit0 against final source. Includes actual process-kill recovery and destination/source/attribute tampering refusals.
- catalyst-cloud-session-r32.log and catalyst-cloud-session-r33.log: TEST BUILD SUCCEEDED, exit0. r33 includes retained completed claims and queue-store failure guards. Separate generated app only; its regenerated extension was detached and strict ad-hoc signature verified. No native launch claimed.
- cloud-session-source-hashes-r1.json pins the source and CLI harness.
- Read-only current device check: no external physical disk reported by diskutil and no SMB/NTFS volume mounted. No real Elements/NAS transfer was attempted.

Next integration prerequisite: resolve/validate the actual traversed parent path for every new producer (including shortcut/share targets), not just the configured root. Existing native checkpoints with opaque IDs need explicit canonical resolution or appropriately broad proven authority. Then migrate producer admission and real end-to-end recovery; do not treat an empty connected queue as completed browser migration.

Subsequent bounded Google entry/API/backend authority work: [mac-google-entry-authority-2026-10-30.md](mac-google-entry-authority-2026-10-30.md). Browser producer admission and the full goal remain incomplete.

Subsequent bounded local cloud-source access and actual internal-pane modifier-drag evidence: [mac-local-cloud-source-access-2026-10-30.md](mac-local-cloud-source-access-2026-10-30.md). Aggregate completion is unchanged.

Subsequent real Google regular-file browser admission and actual native pause/app-restart/resume/readback evidence: [mac-cloud-browser-admission-2026-10-30.md](mac-cloud-browser-admission-2026-10-30.md). This supersedes the earlier no-producer-admission limitation for that bounded path only.

Subsequent bounded real replacing-move/Undo after restart, offline completion cleanup and known single-file native metrics: [mac-cloud-replacement-undo-2026-10-30.md](mac-cloud-replacement-undo-2026-10-30.md). Native concurrency and remaining producer/provider coverage are still incomplete.
