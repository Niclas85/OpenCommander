# Real Google browser-to-queue admission — 30 October 2026

This continuation connects the first real browser producers to the application-lifetime cloud queue. It supersedes the earlier statement that no browser producer admits new real work. It does not complete all producer/provider coverage or Linux concurrency/performance parity.

## Source changes

- `OneDriveBrowser.receiveLocal` admits regular non-symlink local files to a connected Google profile as durable Pending upload/replacement checkpoints. Copy and move preparation share the existing immutable source/account checks; moves include the persisted parent grant. Admission ends with a Queued notice rather than a premature successful History row. Completion, History, cleanup and path ownership belong to the application session rather than the browser.
- The queue preparation path may prepare another request while old queued work exists; legacy mutations retain their conservative global guard. Unsupported providers and recursive trees still use their existing foreground path until equivalent traversal authority is implemented. This is an incremental integration, not the final uniform provider behavior.
- Replacement admission now resolves its exact target leaf as well as reserving its parent. A valid parent alone cannot authorize an unresolved shortcut/export alias.
- The legacy mutation guard now also blocks a completed-but-unacknowledged queue receipt. History/cleanup failure must not permit a new unclaimed foreground mutation to bypass retained remote ownership. Acknowledgement releases that guard.
- The separate DEBUG native test bundle uses cloud recovery journals below its own physical UUID test root, with no fallback to production journals when its fixture is invalid. An explicit own fixture can import the public reference of the existing Google connection; no credentials are copied or new login/permissions created. Production locations are unchanged.

## Software and build evidence

Artifacts below `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `cloud-browser-admission-checkpoint-r1.log`: 28 checkpoint/session groups plus 52 download-publication groups, exit 0. Includes the new exact replacement-leaf refusal and foreground guard assertions for paused, completed/unacknowledged, reopened and acknowledged session ownership. Real state machines and owned-child SIGKILL boundaries use injected provider transport; this is not live-provider evidence.
- `catalyst-cloud-browser-admission-r41.log` and `catalyst-cloud-browser-admission-r42.log`: TEST BUILD SUCCEEDED, exit 0. r42 includes the isolated native-journal routing and explicit Google fixture. The generated extension was detached and the separate clone strictly ad-hoc signed. The installed signed/notarized Build 29 was not replaced.

## Actual native/live acceptance

Own native fixture:
`/private/tmp/OpenCommander-MacUITest-A802354D-F678-49A8-8402-EC84C315C027`.

The previous synthetic-card marker was renamed to `CloudCardsFixture.disabled-r42`; the actual session was used, not the injected card fixture. The existing authorized Google account opened without a login. Navigation to the existing own `OpenCommander-Google-QA-20261017-9hIyW4` folder was saved and restored after restarting only the test app.

`google-queue-native-live-r1.json` records the actual UI sequence:

1. Two new UUID-named local text files were selected, copied with Command-C, and pasted with Command-V into the Google pane.
2. Two distinct actual cloud cards appeared. Pause all persisted both as paused. Local source bytes were unchanged.
3. The app was quit and relaunched through computer control. The same card/checkpoint IDs reopened paused, without automatic transfer or repeated login.
4. Resume all ran both original jobs to completion. Both were acknowledged in durable History exactly once; both private upload journals were removed.

`google-queue-readback-live-r2.log`, exit 0, independently downloaded both exact files using the native configuration lease/runtime in a new executable process. It checked exact local/remote bytes, original SHA-256 values and agreement of actual Google API/backend object identities before and after the read. `GoogleQueueReadbackResults.json` stays in the own fixture. Zero provider writes were performed by this verifier; the two uploaded files remain for the subsequent replacement/move/Undo acceptance.

The first readback attempt r1 refused at the private-fixture boundary because the older UI root had mode 0755. Only this own root was made private (0700), the completed test app was closed to release the queue store lock, and r2 passed. The initial readback-helper compile r1 failed for a non-Equatable local test type; the guard was corrected and compile r2 passed. Neither failure is counted as acceptance.

The real jobs took approximately 70 and 131 active seconds for 16 KiB each. That is correctness/restart evidence, not performance acceptance. Repeated metadata proofs and serialized native configuration leases remain a performance/concurrency issue. Completed cloud cards also still show unknown byte/file totals; those display fields require further work.

## Cleanup and remaining gates

Only completed own portable fixtures were compressed, verified by archive SHA/content inventory and then removed. Manifests: `completed-access-fixtures-1339a9c0-40b8-44e6-a984-ec6f0ec521a3/manifest.json` (3 checkpoint roots) and `completed-download-access-fixtures-ddc0f2c1-e0cb-4114-b2de-8655cbbc2074/manifest.json` (132 download roots). The second archive check initially refused a hardlinked fixture; hardlink member verification was corrected before removing that root, and the complete manifest was recovered/verified. Personal files, installed app and active native fixture were preserved.

Actual queued replacement/move/Undo, the other provider/path/shortcut/recursive producer flows, cloud-to-cloud admission, external/native drag combinations and native throughput remain open. WebDAV remains excluded. Ledger counts are unchanged at 53 native_verified / 97 partial / 8 environment_required, complete=false. No production installation, commit, push, release, new account permissions or computer restart occurred.

Subsequent bounded real replacing-move/Undo after restart, offline completion cleanup and known single-file native metrics: [mac-cloud-replacement-undo-2026-10-30.md](mac-cloud-replacement-undo-2026-10-30.md). Native concurrency and remaining producer/provider coverage are still incomplete.

Subsequent persisted directory authority and equal-name parent-replacement regression/native API proof: [mac-cloud-directory-authority-2026-10-30.md](mac-cloud-directory-authority-2026-10-30.md). Backend phase/object-ID targeting and the full goal remain incomplete.
