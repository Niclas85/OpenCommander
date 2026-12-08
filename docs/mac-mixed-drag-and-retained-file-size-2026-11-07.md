# Mixed native drag and retained source size

## Actual mouse acceptance

On 7 November 2026, used the authorized guarded local mouse driver with the isolated signed Mac Catalyst QA app. Created an owned file (39 bytes) and a nonempty folder containing a 41-byte file in `Left/DragMixed-r1219`, with an empty separate `Right/DropMixed-r1219` target. Selected both rows before each gesture. The driver held the modifier before mouse-down.

- Build 159, global Copy plus Option: both entries copied, sources retained, both independent SHA-256 checks exact.
- Build 159, global Copy plus Command: both entries moved, original public source names absent, both independent SHA-256 checks exact. Repeated once to diagnose the size counter.
- Build 160, global Copy plus Command: repeated after the correction, both jobs at 100%, exact contents, source counter 0/0 and 0 bytes, target counter 0/2 and 80 bytes.
- Build 160, global Move plus Option: both entries copied, both original sources retained, both jobs at 100% and exact bytes.

Each gesture admitted two jobs without an additional execution click. Native Undo was applied separately to each of the two owned operations after verification. Both original files were restored exactly and both public destination names were absent at the end. The original pane paths, Copy toggle and Safari window were restored. The first attempt was refused because Safari covered the endpoints; the driver sent no mouse events.

This is mixed **local pane** acceptance. It does not claim Finder/cloud mixed modifier or moving drag-ghost capture acceptance.

## Found and fixed

Build 159 displayed `0/0 | 39 bytes` in the apparently empty source after the mixed move. Independent directory inspection found an owned `.OpenCommanderMoved-UUID` directory and an owned `.OpenCommanderMoved-UUID` regular file. Both are retained sources required by Undo. The size enumerator already excluded the directory, but counted the regular file.

`BoundedFolderSize` now recognizes this exact UUID namespace for retained regular files as well as directories. Pane scans and explicit properties scans share that rule. The online properties scanner also applies it before adding file bytes. Ordinary hidden files, malformed suffixes and ordinary files with other recovery-like names still contribute. The default all-content byte scan is unchanged unless recovery exclusion is explicitly requested. No retained data is deleted by the correction.

## Validation

- Current Catalyst build 160 succeeded; isolated profile/signature verification succeeded.
- `tests/run-swift-safety.sh` passed 50 output groups. New coverage checks retained moved files, malformed names, ordinary hidden files, default inclusive size and agreement between pane and explicit property totals. An older assertion on the same expanded fixture initially expected its old 11-byte total; updated it to the new fixture total of 15 bytes and reran successfully.
- `tests/run-cloud-client-tests.sh` rerun against the correction exited 0 with 99 PASS output groups and no FAIL lines. Its metadata fixture now contains a retained moved regular file as well as a retained directory, and excludes both from the displayed size. Unknown/denied/limit/cancellation checks and all restart/crash/replacement phases also passed. These controlled results do not substitute for live NAS or real account-expiry acceptance. Log `cloud-client-moved-size-r1220.log`.
- Native repeat in build 160 verifies the corrected counter and exact two-job Undo with the actual retained objects present.
- Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/drag-mixed-fixed-r1220.json`, `safety-moved-size-r1220b.log`, `build-moved-size-r1220.log` and the scoped driver logs in that directory.

Production `/Applications/OpenCommander.app` was not replaced. No personal files were changed and the computer was not restarted. The full acceptance ledger remains incomplete.
