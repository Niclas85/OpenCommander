# Real queued replacement/move Undo and offline completion — 30 October 2026

This follows [browser admission](mac-cloud-browser-admission-2026-10-30.md). It adds bounded real Google replacement/move/Undo acceptance and fixes completion/metrics issues. The full Linux/provider/device/drag goal remains incomplete.

## Actual replacing move and Undo

The existing own native fixture and authorized Google connection were used. Only the UUID-named B file previously created by the native queue test was modified. The local B source received new bytes; its existing cloud version remained the independently verified old baseline.

Through the actual UI, Command-X/Tab/Command-V requested a move and displayed the existing-name dialog. Replace was selected for that exact own file. A real replacement queue card completed and committed one durable Move record. The source disappeared from its visible path, its exact new bytes remained in the private recovery file, the previous cloud version was retained, and the native parent bookmark persisted in Undo.

The app was closed. A separate read-only executable downloaded the replacement and checked exact new bytes, local recovery bytes and agreement of actual Google API/backend identity. After an actual app restart into the newly built r43 clone, the native Undo button restored the local new source and the old cloud version. A second independent read-only verification confirmed the cloud bytes match the original baseline **and the provider object ID is the original baseline object's ID**, while local new source bytes remain correct. No new login, grant or computer restart occurred.

Artifacts under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `google-queue-replacing-move-native-r1.json`: exact own file, job/checkpoint identity, source/old cloud hashes and bounded native evidence.
- `google-queue-replacing-move-readback-r2.log`: exit 0; one independent exact new-file readback after replacing move.
- `google-queue-replacing-move-undo-readback-r1.log`: exit 0; one independent old-version/provider-ID readback after actual native Undo/restart.
- `google-queue-readback-build-r4.log`: successful verifier compilation. The earlier move-readback r1 downloaded correct new bytes but refused its recovery-name guard: the cloud implementation uses `.OpenCommander-Moved-UUID`, whereas the initial verifier expected the different local-drag recovery spelling. The guard was corrected to the exact cloud naming convention and r2 passed. The refusal is not counted as acceptance.

Actual replacing move elapsed about 160 active seconds on r42. This is correctness/identity/Undo evidence, not a throughput or full parallelism pass.

## Offline completion correction

After a request-bound verified receipt exists, completion writes durable History and cleans up only its immutable private local checkpoint. It no longer resolves provider paths or creates provider clients again for that local cleanup. The canonical encoded checkpoint digest must still match the admitted immutable intent. A changed or malformed journal keeps its completed-card ownership until repaired; missing-after-success cleanup remains idempotent.

This prevents a completed transfer from requiring network/login again merely to acknowledge History and remove its own checkpoint. Execution still revalidates remote authority/accounts before provider work. Undo still checks the bound account and actual content before modifying anything; this change does not permit an old account's Undo against a new account.

`cloud-offline-completion-r2.log`, exit 0: 29 checkpoint/session groups plus 52 download groups. The new case changes the simulated account after actual verified completion and supplies client/resolver closures that always fail/count calls. A valid-but-modified journal refuses local cleanup. Restoring the exact original intent allows one deduplicated History row, private cleanup and claim acknowledgement with **zero client calls, zero resolver calls and zero provider mutations**. Existing actual owned-child SIGKILL, malformed receipt/journal, source/destination tampering and History ENOSPC tests remain included.

## Known single-file metrics and native status

The checkpoint executor derives an actual regular staged file's known size for upload/replacement. Its card can show byte totals and a one-file count, including an empty file. Reading the old replacement or verifying the uploaded file does not count as additional uploaded bytes. File completion is reported only after verified executor success. Tree/per-file callbacks continue to show unknown overall totals rather than fabricate a tree percentage.

The final source also changes the global Queued status to Completed when cloud History/cleanup is acknowledged and no foreground preparation is active.

- `cloud-known-totals-cards-r1.log`: four card-projection/control groups, exit 0, including all 240 interleaved local/cloud cards across pagination, unknown-total behavior, active time and retained receipt ownership.
- `catalyst-cloud-offline-completion-r43.log`: TEST BUILD SUCCEEDED, exit 0; generated extension detached, strict ad-hoc clone signature verified. Installed production Build 29 remains unchanged.
- `google-queue-metrics-native-r1.json` and `google-queue-metrics-monitor-r1.log`: a new own 4096-byte Google copy went through the actual browser producer. Its native card visibly finishes at **4 KB / 4 KB**, **1 / 1 files**, 100%, and global **Completed**. The same job has an acknowledged receipt/History and unchanged local source. Active executor time was about 63.7 seconds; native provider/configuration serialization and metadata overhead remain open.
- `cloud-offline-completion-source-hashes-r1.json` pins source/tests/verifier. The native metrics file remains in the own test cloud folder for later cleanup/inspection; it is not a personal file.

## Remaining

Other provider/recursive/cloud-to-cloud browser admission, shortcut/share authority, actual native concurrency/performance, external/pre-held-modifier/hover/scroll drags and the remaining device/account matrix remain incomplete. The current read-only device probe found no external physical disk and no mounted SMB/NTFS volume, so no new real Elements/NAS acceptance is claimed. The earlier aggregate ledger counts remain 53 native_verified / 97 partial / 8 environment_required, complete=false. WebDAV is excluded.

No production installation, commit, push, release, personal-file deletion, new account permissions or computer restart occurred in this continuation.

Subsequent persisted directory authority and equal-name parent-replacement regression/native API proof: [mac-cloud-directory-authority-2026-10-30.md](mac-cloud-directory-authority-2026-10-30.md). Backend phase/object-ID targeting and the full goal remain incomplete.
