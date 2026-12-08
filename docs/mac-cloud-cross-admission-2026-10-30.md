# Native durable cross-profile cloud moves — 30 October 2026

Scope: connect the existing restartable cross-cloud executor to the ordinary browser producer, retain its queue ownership across app restart and enforce canonical directory authority before source retention. This report does not certify all providers, folders or the complete Linux ledger.

## Implementation

`OneDriveBrowser.receiveOnline` now admits flat, known-size Google-file moves between distinct saved Google profiles through `CommanderCloudTransferSession`, including confirmed file replacements. The browser prepares the immutable `PendingCrossCloudMove` before admission, then reports Queued rather than prematurely recording success. The application-lifetime worker owns publication, retention, History and checkpoint cleanup. Same-profile atomic relocations, native Google-document exports, recursive folders and the remaining provider combinations still use their existing guarded paths until equivalent authority/admission is implemented. A folder replacement reached through the admission-capable path must pass the foreground ownership guard; it cannot bypass a pending queue claim.

The cross request resolves both parent directories and both exact terminal paths. Actual source/target account bindings and Google provider-directory IDs remain part of the immutable request. `PendingOnlineMove.resume` accepts the worker's authority check before its source-retention rename and before the final Undo payload; this also applies when reopening an existing nested retention journal. `PendingCrossCloudMove` forwards that check through ordinary, replacement and reopened-retention paths. Completion rechecks the request before publishing success. Legacy callers retain defaults and their existing content/account checks. These are boundary validations; backend object-ID-targeted atomic writes remain open.

## Portable regression evidence

`cloud-cross-admission-r1.log` exits0: **38 checkpoint groups**. Its three new groups use the actual client factory and storage reservation code with only synthetic local transport:

- A committed upload is paused; reopening the queue preserves the same paused job ID. Resume publishes exact target bytes, safely retains the source, acknowledges History and supports two-sided Undo.
- The same sequence with confirmed replacement preserves the previous target and restores it through Undo.
- The target directory is replaced during upload with a new directory containing identical bytes. The request refuses success before source retention; the original source remains exact.

`cloud-cross-admission-client-r1.log` exits0 including the existing real child-SIGKILL publication/retention recovery and two-sided replacement Undo regressions. `--checkpoint-only` selects checkpoint regressions without redundantly rerunning the unchanged52-group download fixture suite; the default runner still includes that suite. The prior r47 run passed those52 groups.

`catalyst-cloud-cross-admission-r48.log` succeeds. The isolated test extension is detached; only the clone is ad-hoc signed and verified. The production app and NTFS extension registration remain unchanged.

## Native/live acceptance in progress

The existing public Google connection reference is retained. A DEBUG-only own-fixture peer reference uses the same config and remote with a distinct display/profile ID and the existing own `OpenCommander-Google-QA-20261017-9hIyW4/Backend` root. This creates no new login, token copy or permission grant. Peer fixture references are bounded, validated and restricted to the same account/config and explicitly named test directories. The installed application's preferences are untouched.

The native clipboard action selects the existing own52-byte `OpenCommander-DirectoryAnchor-466e9f50-9b90-4207-9147-4e5e37d1a16a.txt` in the left Google pane and moves it to the right alias through Cut/Tab/Paste. Actual admitted job: `C5B3BA25-424D-4F59-B199-F55ED7DEE733`. The worker is being observed at the explicit test-only retention barrier before acceptance of completion; no result is claimed yet.

The independent `GoogleCrossQueueReadback` verifier accepts only this own UUID fixture and its explicit manifest. It permits only metadata/list/download operations, verifies the paused/completed queue state, both account bindings, parent IDs, original provider item ID and exact bytes, and opens same-config leases sequentially. It cannot create a login, acquire a runtime, write provider files or select arbitrary user paths. Its retention and post-Undo live results are pending.

WebDAV remains excluded. Linux parity and installation/release are not yet complete.

## Final bounded results

The actual r48 clipboard-produced job reached the own retention barrier. The UI Pause button persisted Paused; the app was actually quit. `google-cross-retained-readback-r2.log` exits0: the source's original path is absent, its recovery object has the original Google provider ID and exact52bytes, and the target has exact52bytes, with both actual parent identities matching the admitted claims. The first verifier invocation refused the0644 DEBUG readiness marker before provider I/O; only that own marker was narrowed to0600, and future markers now use0600. The rejected r1 is not a pass.

After r49 launch, the same job `C5B3BA25-424D-4F59-B199-F55ED7DEE733` was visibly Paused, with no automatic replay or new login. The barrier flag was disabled and native Resume completed the same job. Durable History contains exactly one completion acknowledgment and one matching operation; nested checkpoint cleanup occurred only after History. The UI showed Completed100%. Its7min23s active time includes the controlled test barrier and extensive provider checks; this is not a throughput acceptance or a performance claim. Latency remains open.

Native Undo completed, removed the available Undo from that same durable record and set status Undone. `google-cross-undo-readback-r1.log` exits0: the original source path again contains exact52bytes and the original Google provider ID, and the target's active filename is absent. The target copy is retained at the normal recovery location, reflected by a separate Source recovery copy History row. This verifies two-sided Undo, not permanent cloud deletion.

Artifacts: `google-cross-native-paused-r1.json`, `google-cross-native-final-r1.json`, `google-cross-native-monitor-r1.log`, `google-cross-resume-monitor-r1.log`, `google-cross-undo-monitor-r1.log`. Both independent readbacks use only existing account metadata/list/download calls and perform zero provider writes. Native acceptance is specifically between two saved root aliases of the same existing Google account; distinct accounts, other providers, recursive folders and native export aliases are still open.

## Final r50 safety/performance adjustment

The queue's final authority read remains after all verified helper work. Redundant helper completion traversals were removed; helpers still validate before source-retention mutation. This avoids repeating the full storage traversal immediately before the queue performs the same final check. `cloud-cross-admission-r2.log` exits0: **39 checkpoint groups**, including a new target-directory swap after source retention. That test requires failure without a success receipt, preserves exact recovery bytes, restores the actual original target directory, resumes the same job, commits History and exercises two-sided Undo. This protects the final boundary while removing duplication; no live speed benchmark is claimed.

`catalyst-cloud-cross-admission-r50.log` succeeds and its isolated clone is strictly signature-verified after detaching the test extension. Native r50 launch reopens both existing cloud views without login; its Transfers panel shows the stored cross move Completed100%, Pause/Resume all disabled and no replay. History displays its timestamp30.10.2026,17:52:06, Move/Undo state and disabled per-row Undo after the already completed Undo. The restored source file is visible in the source pane; the target's active filename remains absent.

Only22 stopped own checkpoint compiler artifacts named by passed logs were gzip-archived, SHA-verified and removed; personal files and active fixtures were untouched. Net reclaim132087356bytes. Manifest: `completed-compiler-artifacts-33e92d2e-8060-4489-b28e-ed0a1f261728/manifest.json`.

The158-case ledger remains incomplete (53native_verified/97partial/8environment_required). WebDAV remains excluded. No production app installation, NTFS remount, new account grant, commit/push, release or computer restart occurred. The active test app is now `.build-native/ui-20261030-r50/Products/OpenCommander.app`; the previous r49 clone is closed.
