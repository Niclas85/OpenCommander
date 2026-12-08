# Mac software continuation, 30 October 2026

Installed production remains Developer-ID signed/stapled 1.3 Build29. The Build30 development candidate is not installed or released. No computer restart, personal deletion, account rebind, commit or push was performed in this continuation. Elements and mounted SMB volumes were absent at the read-only check. WebDAV remains excluded.

## Fresh persistent evidence

Logs are retained in `ntfs/NTFS3G/.build-native/acceptance-20261030/`. Earlier temporary logs disappeared between turns; their former completion was not assumed.

- `cloud-download-r1.log`: exit0, 12 checkpoint adapter groups plus 22 download/publication groups. Synthetic filesystem transport, not a live cloud account. Actual owned child SIGKILL9 at download verification, engine creation, outer stage persistence, copy progress, pre-publication, publication before engine receipt, local publication, saved local receipt, and remote source retention. Further actual-kill cases refuse tampered stage, changed published target and changed remote source. Queue Pause/resume and late Copy/Move cancellation are covered. Download publication is not yet connected to general native UI admission. SMB publication is explicitly refused pending integration of NASExclusiveCopy; volume-aware remount recovery remains open.
- `onedrive-pool-r3.log`: exit0, 30 synthetic URLProtocol/MemoryTokens groups. Independent transfer clients share one authentication owner and coalesced refresh/token rotation, while job recovery state stays separate. Cancelled waiters, peer listing invalidation, disconnect generation checks, and reopening a weakly held browser while transfers survive are tested. This is not a live login or native parallel-transfer acceptance.
- `history-migration-r2.log` and final `history-migration-r3.log`: exit0, 15 History groups, including three actual child SIGKILL publication boundaries. Malformed v2 cannot fall back to stale v1; invalid initial import publishes no empty envelope. An existing valid durable envelope does not evaluate stale migration input. Valid legacy v1 remains importable. The final run waits for SIGKILL delivery rather than racing it with a normal child exit; the parent still strictly checks signal9.
- `catalyst-pool-build-r4.log`, `catalyst-history-migration-r5.log`, `catalyst-history-guard-r6.log`: successful Catalyst test builds with frozen packages, isolated test bundle ID, version30. Build success is not execution of UI cases.

## Production-source changes

CommanderHistoryStore now lazily validates legacy preferences only if there is no durable envelope. ViewController does not mirror an empty or unavailable history over unresolved legacy input. This prevents silent loss during first migration. Existing durable history is authoritative.

A missing temporary fixture in the separate test host now falls back to its own MacUITests data directory for History, Transfers, RenameBatches and the app profile lease. Production ignores test fixture paths. The production durable History file remained absent during these checks.

The old foreground OneDriveBrowser paths now guard all 23 Pending checkpoint cleanup calls with an acknowledged durable History save. A failed or unavailable History cannot silently authorize deleting those recovery checkpoints. This safeguard compiles in r6; a native injected storage-failure cloud operation has not been executed. It is not a replacement for stable per-checkpoint receipt deduplication, general queue ownership, or the final shared scheduling integration.

## Actual visible app acceptance

Native XCTest attempts r1/r2 failed initialization with “Timed out while enabling automation mode”; **zero cases executed**. CUA could read and operate the separate app. Later inspection found a remaining macOS XCTest “Enable UI Automation” password dialog owned by LocalAuthentication. Attempts to cancel through CUA failed resolving coreautha.bundle (-10814). No password entered or new automation permission granted. The desktop was not assumed locked.

A supported CUA app-specific fallback executed a bounded **r5** local sequence in the separate test host:

1. Fresh `/private/tmp/OpenCommander-MacUITest-6985A8C9-505A-4FD9-8484-17524726F8A9`, own Left/Alpha.txt and empty Right. Existing three test History rows preserved; test preferences/logins not reset.
2. Select Alpha and F5. Completed100% card, exact45-byte source/destination equality, durable History count3→4 and exact source/destination proved.
3. Cmd-Q and fresh app launch. Target present. History visible with timestamp30.10.2026 06:08:30, exact fixture route and enabled Undo on the new row.
4. Click only that row's Undo. Source intact, target removed, durable history exactly equals prior3-row baseline. Production durable History still absent.

`manual-ui-fixture.json`, `manual-ui-history-before.json`, `manual-ui-history-after-copy.json`, `manual-ui-history-after-undo.json`, `manual-ui-result.json` preserve bounded evidence. This sequence does not test a host reboot, cloud completion, all History pagination, or the subsequent r6 cleanup guard.

The clone's embedded NTFS extension was detached before ad-hoc signing; production extension unchanged. Unregister returned -10814 (not registered), then clone signature verification succeeded. Later r6 was built after the sequence; it must be detached/re-signed afresh before UI launch.

CUA drag attempts produced no transfer and are **not passed**. A first attempt used incorrect screenshot scaling; subsequent coordinates and selected source were corrected, still no transfer. The existing human-authorized guarded local driver was compiled and inspected only; it reported LocalAuthentication as foreground. No driver gesture was run against that dialog. Resolve the system dialog before genuine pointer acceptance; no unsupported drag is inferred from successful F5.

## Still required before final installation/parity claim

General cloud queue admission/cards; stable provider/alias storage namespace resolution; one common local/cloud parallelism limit and atomic path guards; recovery-prompt ownership; NAS download publication integration and remount cases; native failure-boundary cloud History cleanup; complete external DnD matrix; outstanding localization gate; live account/device-specific and remaining Linux-ledger cases. The 158-case ledger remains complete=false, with unchanged status counts. No unexecuted case is promoted on backend group totals.
