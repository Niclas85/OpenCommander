# Two-hour client endurance, frozen r70 source — 30 October 2026

The authorized `tests/run-cloud-endurance-tests.sh 7200` **completed successfully** against its frozen r70 source. Exec session **37531 returned terminal exit 0**, with the explicit 7200-second PASS line and a final `passed` status at 7201.248 elapsed seconds. It was not restarted. Fixture `/private/tmp/OpenCommander-Endurance-hFvxEq`, build `/private/tmp/OpenCommander-Endurance-Build-TdEJzW`, log `ntfs/NTFS3G/.build-native/acceptance-20261030/cloud-endurance-current-r70.log` remain available. Do not poll the now-finished handle or start a duplicate.

The script compiled successfully, emitted source SHA-256 hashes and printed its START line. The live process was polled without restarting it. Four long-lived client lanes perform 128 KiB moves through the actual production client/journal helpers, inject local-adapter outages and cancellation, verify exact published bytes and persisted two-sided Undo, then remove only their own verified recovery data. They do not disconnect host interfaces or use real accounts. The runtime tracks elapsed time, cycle/outage/pause counters, memory high-water, descriptors and free space in `status.json`. Its first captured live snapshot showed all four lanes progressing.

This duration test does **not** run the queue coordinator/card GUI, native app restart, real network providers, Elements or NAS. It tests the underlying production client and journal paths with controlled transport. It must not be described as a full UI/device endurance acceptance pass. `caffeinate -i` keeps this test process active without disabling screen lock or restarting the Mac.

Final evidence is `endurance-final-r70-r98.json` in the acceptance artifact directory, including the terminal exit, exact final status and source hashes emitted by the compiled run. The earlier text referenced a pending-pointer file that is not present; no pending-file state is used as completion evidence. The authoritative terminal result, explicit PASS line, final status and historical JSONL observations establish this bounded duration pass.

## Live observation during header-only changes

Exec session 37531 was polled again and remains live. At the latest captured observation, elapsed active time was about 558 seconds and each of the four lanes had completed 105 verified cycles, with status still `running`. This is progress, not a two-hour pass. Observations are appended to `endurance-observations-r70.jsonl`. Only localization text/resource checks changed during this interval; the already compiled duration-test binary and the tested transfer/journal implementation were not replaced or restarted.

## Live observation during copy-admission optimization

Session 37531 remains live and was re-polled without restart. At the latest captured status, active elapsed time was about 1078 seconds and each lane had completed 204 verified cycles. Status is still `running`, not a two-hour pass. The separate current change narrows newly prepared copy queue admission; the duration binary was compiled earlier and exercises direct client/journal move paths, not that new queue optimization. Its frozen source hashes remain the scope of any eventual duration result.

## Live observation during network-error presentation work

Exec session 37531 was polled and remains live. The latest captured sample was about 1585 seconds, with 299 verified cycles per lane and status `running`. Recent memory high-water samples (558/1078/1443/1585 seconds) were approximately 22.0/22.6/25.3/26.1 MiB and three descriptors below 256; these are observations, not a leak-free or final endurance pass. The new error formatter changes presentation only. The already running duration binary and its frozen source coverage were not replaced; observations remain in `endurance-observations-r70.jsonl`.

## Follow-up after reported desktop unlock (r75)

The same session remained active at 1949 seconds, with 369 verified cycles in each lane and no reported failure. It was not restarted. The complete separate `run-cloud-client-tests.sh` returned exit 0, with 87 PASS lines and four expected controlled SIGKILL child boundaries; this uses injected filesystem transport and does not certify live providers. Current transfer/localization structural checks also passed (21 transfer labels in 20 languages, 27 duplicate-free Swift dictionaries, 17 mobile storage labels in 20 languages).

Despite the user's unlock report, a fresh CUA inventory still returned the explicit locked-Mac error. The already authorized local driver's read-only `--inspect` independently reported `FRONT_APP com.apple.loginwindow`. No pointer/key input was sent to that screen. The latest prepared r74 clone was not launched and the production installation was not replaced. Evidence: `continuation-r75.json`, `desktop-readiness-r75.log`, `cloud-client-complete-r75.log` in the acceptance artifact directory. Native mouse acceptance and the final duration result remain outstanding.

Review of `RemoteFileClient` found that its shared path registry preserves logical aliases used by independent clients and history. No speculative pruning was applied: deleting aliases merely because a listing no longer contains a recovery file could break existing references. The memory observations alone do not establish a leak.

## Final measured result

Each of four lanes completed 1,289 cycles and injected outages, with 430 pause/resume exercises per lane; all ended with zero active requests. Across the lanes that is 5,156 verified cycles. The measured memory high-water was 43,794,432 bytes (41.8 MiB); three descriptors below 256 remained open. Final elapsed time was 7201.248 seconds. These counters cover the isolated adapter and frozen source hashes, not actual host-network disconnections, provider throughput or the later registry/formatter changes. The native queue/card acceptance and complete SAFE-06 remain separate.
