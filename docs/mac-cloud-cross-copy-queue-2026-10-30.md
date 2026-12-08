# Durable flat cloud-to-cloud copies — 30 October 2026

This is a software implementation and bounded controlled-transport test report, not full native or live-account acceptance. WebDAV is excluded. Production has not been replaced.

## Behavior

Flat copies between supported Google Drive, OneDrive and Dropbox connections now enter the same application-lifetime transfer queue as uploads/downloads/moves. They have a distinct persisted `crossCopy` request kind. Their source parent/entry claims are read-only, target claims writable, and History records `copy`. The existing cross-provider journal has an optional copy flag; absent flags retain historical move behavior. Same-connection copies are allowed without implying source retention. A confirmed file replacement retains the previous target for Undo.

Copy execution never prepares source-retention work; an unexpected nested move journal refuses instead. Once a nested source download and upload are frozen, resumption verifies the private payload against the upload content and outer source version/account/path before reconciling target publication. This preserves the copy's ownership if the source later changes, rather than converting a completed historical copy into a source mutation. Copy Undo owns the destination/previous version only; it does not restore or delete the source.

An interruption before a completed, verified source download exists still requires the original source version. Completed frozen downloads can now resume before a nested upload has been created, as verified by the process-kill cases below. Native document exports and recursive trees remain on their guarded legacy path. Source/target namespace authority is still freshly checked at queue boundaries; unavailable accounts/directories can block completion without declaring success.

## Tests

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `cloud-cross-copy-r1.log`: original 39 checkpoint/ten native-client groups passed after introducing the new model/executor path; these baseline groups alone do not prove copies.
- `cloud-cross-copy-r2.log`: fourteen native-client/factory groups passed. Added copies in all four Graph↔Google/Dropbox directions assert distinct copy request kind, read-only source claims, exact target bytes, actual progress totals, unchanged source and destination-only Undo.
- In the Google→Graph copy case, the controlled server accepts the upload but withholds its response. The queue is paused and reopened with the same ID, the source file is edited, and explicit Resume publishes the previously frozen bytes. Undo preserves that later source version. This is queue-object reopening with synthetic transport, not a live app/process restart.

The replacing-copy/same-account regression and final Catalyst build results are appended after completion. The visible UI and live account checks remain gated by the computer-control service reporting a locked Mac.

## Final results

`cloud-cross-copy-r3.log` passed 41 checkpoint and fourteen native-client/provider groups (exit 0), including the added replacing-copy and same-account copy cases. A replacing copy has previous-target Undo with no source-restore ownership; same-account copy uses one deduplicated binding, records `copy` and removes only the target on Undo. `cloud-cross-copy-full-r4.log` then passed the same groups plus all 52 download/publication groups (exit 0), including existing controlled child-kill cases. No live provider/account is claimed by these synthetic tests.

`catalyst-cross-copy-r59.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The test clone's generated filesystem extension was detached without registration; the owned UI root was restored. The computer-control inventory still reports locked Mac, so the new browser copy admission is compiled but not live UI accepted. Production is unchanged. Source hashes are in `cloud-cross-copy-source-hashes-r59.json`. No claim of complete Linux parity or completed external drag acceptance is made.

## Frozen-proof refusal and current device readiness

A further copy-recovery check now requires the saved completed download's own content manifest to match the nested upload content, in addition to recomputing the payload hash and checking the outer source version/account/path. The controlled interrupted Google→Graph copy test changes just that saved content proof while retaining the later edited source. Resume must fail with no receipt and no additional target mutations. Restoring the original proof then permits the same queue ID to finish and target-only Undo still preserves the later source.

`cloud-copy-frozen-proof-r1.log` passed 41 checkpoint and fourteen native-client/provider groups (exit 0), including those new refusal/retry assertions. `catalyst-copy-frozen-proof-r62.log` completed with `TEST BUILD SUCCEEDED`, exit 0. Source hashes are in `cloud-copy-frozen-source-hashes-r62.json`. The separate r62 clone has its generated filesystem extension detached without registration and uses the owned test root; production remains unchanged.

Current read-only device checks found no external physical disk and zero SMB mounts. A two-second TCP probe to the previously supplied NAS address 192.168.0.22:445 did not connect; it attempted no login or share access (`nas-readiness-r62.json`). The installed NTFS signature/registration preflight exited 0 and found NTFSModuleV2, but FSClient omitted the registered module. Its explicit result is “activation/write support NOT yet verified” (`ntfs-installed-preflight-r62.log`). No image was created, no device was mounted and no fresh NTFS/NAS write pass is claimed. The computer-control inventory still reports locked Mac, so visible drag/live-account acceptance and installation remain open.

## Actual process kill before upload preparation

Copy recovery now also resumes a completed verified download when no nested upload/replacement plan exists yet. It revalidates the saved download's account, source path/name, version and content hash, then prepares the target upload from those frozen bytes. Replacement recovery separately verifies and retains the previous target; no source retention is introduced. Private staging directories are opened through `CommanderPrivateStore`, refusing symlinked ancestors before writing staged data.

New `CrossCopyCrashQA` runs the actual queue/executor in a separate owned subprocess with injected local filesystem providers. The child is killed with SIGKILL immediately after the verified download is persisted and before upload preparation. Parent observations require signal termination and the exact reached marker; there is no simulated completion or killed unrelated process. The source is then edited, the queue is reopened as the same paused request and explicitly resumed. Both new-copy and replacing-copy cases publish the original frozen bytes, preserve the later source, commit exactly one History record, remove the private journal only after acknowledgement and undo only the target/previous target.

Before successful retry, each case also replaces only its own private stage with a symlink to another empty owned directory. Resume must fail with no receipt, no provider mutation, no files written through that link and no source change. Restoring the original stage permits the same request to complete. `cloud-copy-preupload-crash-r3.log` passed 41 checkpoint, fourteen native client/provider and two actual child-kill groups (exit 0). The earlier `cloud-copy-preupload-crash-r2.log` passed the two initial child-kill cases before the added alias refusal. Providers are synthetic filesystem transports; no real Google/Dropbox login or live native UI restart is claimed.

`catalyst-copy-preupload-r64.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The final test clone has its generated NTFS extension detached without registration and uses the owned UI root. The computer-control service still returns locked Mac; production remains unchanged pending visible acceptance. Source hashes are in `cloud-copy-preupload-source-hashes-r64.json`.

## Actual process kill after copy publication

The owned child-kill suite now covers two boundaries for both new and replacing copies: completed source download before upload preparation, and verified target publication before the queue completion receipt. The latter child is killed synchronously after the verified copy result is available. The parent then removes only the owned source fixture file. Reopening must recover the same paused `crossCopy` request, accept the previously verified frozen data/publication, perform **zero additional target mutations**, commit one History record and preserve the source's absence through target-only Undo. A replacing copy also restores the exact previous target.

`cloud-copy-published-crash-r1.log` passed all four actual child SIGKILL cases (exit 0). The earlier download-frozen cases retain their source-edit and stage-alias refusal assertions. `catalyst-copy-published-r65.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The optional synchronous test checkpoint has no configured callback in production. Source hashes are in `cloud-copy-published-source-hashes-r65.json`.

These are real process terminations of the test runner with controlled filesystem provider transports, not power failures, a native GUI application restart or live Google/Dropbox account tests. The final computer-control inventory still reports locked Mac. The r65 test clone has its generated filesystem extension detached without registration and its owned UI root restored; the installed production version is unchanged.

## Source-retained move crash cases

The owned child suite now additionally kills the process after verified source retention and before the move completion receipt, for both new and replacing cross-cloud moves. Reopening must retain the same paused `crossMove` request, verify the retained source and destination, perform zero additional source or target mutations, commit one History record and provide two-sided Undo. Undo restores the original source bytes and, when replacing, the previous target bytes.

`cloud-move-retained-crash-r2.log` passed 41 checkpoint, fourteen native-client/provider and six actual child-kill groups (exit 0). The six groups include the previous four copy cases and the two new source-retained move cases. The first r1 test/build attempt failed on a local variable-name collision in the added checkpoint wrapper; it was corrected and is not counted as a pass. `catalyst-move-retained-r70.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The optional checkpoint callback remains unset in production; the payload/retention behavior was not replaced by a simulation. Provider transport is still an owned local filesystem fixture, not a live cloud-account acceptance pass.

The r70 clone has its generated filesystem extension detached without registration and uses the owned UI root. CUA still reports locked Mac, so production remains unchanged and visible acceptance is open. Source hashes are in `cloud-move-retained-source-hashes-r70.json`.

## Narrow source reservation for newly prepared flat copies

New flat copy plans now explicitly opt into a source-file-only read reservation. A copy never writes a sibling of its source, so reserving its entire source parent unnecessarily blocked separately claimed sibling work. The exact file claim still conflicts with writes to that file or any ancestor; target-parent/publication claims are unchanged. Moves retain their source-parent write claims. An optional persisted flag selects the new behavior; old plans with no flag keep the exact previous four-pass admission and broader claims rather than changing a saved request on resume.

`cloud-copy-source-scope-r73.log` passed 41 checkpoint, fourteen native-client/provider and six actual child-kill groups (exit 0). The actual-factory hybrid cases assert three storage-resolution calls for new copies instead of four; old copy and move cases still use four. This counts admission resolution passes, not total provider HTTP requests or a measured throughput percentage. A genuinely saved legacy copy plan with the new flag omitted runs and undoes successfully. Prefix-conflict checks retain ancestor-write protection while allowing a distinct sibling file.

The controlled paused Google→Graph copy also admits and completes an independent upload into the same source directory. The original copy remains paused; its later proof-failure/retry and Undo preserve the independent sibling bytes. This is queue-admitted sibling work, not a claim that all legacy foreground mutations are now concurrent. The r72 test attempt stopped on the fixture rewriting an old-style manifest with the stricter private-store writer; the fixture was corrected to use the original atomic manifest format. That initial run is not counted as passed.

`catalyst-copy-source-scope-r72.log` completed with `TEST BUILD SUCCEEDED`, exit 0. Only the CLI fixture writer changed after that app build; production source was unchanged. The test clone's filesystem extension was detached without registration and its owned UI root restored. CUA still reports locked Mac; no live latency/native UI pass or production installation is claimed. Hashes are in `cloud-copy-source-scope-hashes-r73.json`.
