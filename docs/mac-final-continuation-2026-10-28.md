# Mac acceptance continuation — 28 October 2026

> Latest continuation: **Build29 is installed**, with the large-tree memory fix,
> actual repeated Dropbox parallel deletion/Undo, exact12000-file checkpoint
> recovery and post-install NTFS checks. See
> [Build29 live acceptance](mac-dropbox-parallel-memory-2026-10-28.md).
> The earlier build chronology below is retained as historical evidence.

> Subsequent continuation: Build28 is now installed and post-install tested; see
> [Independent cloud deletion and Build28 acceptance](mac-independent-cloud-deletion-2026-10-28.md).
> The Build27 chronology below is retained as historical evidence.

WebDAV remains excluded. **Build27 is now installed and launched.** Final native
acceptance passed38/38,0 failures,877.641s, exit0:
`/tmp/opencommander-b27-full-native-r3-20261028.log`, result
`ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_09-41-48-+0100.xcresult`.
Build26 is retained as a recoverable app backup; personal files are preserved.
This bounded release acceptance is **not** a complete158-case Linux-parity claim.

## Scoped Google repair

The user explicitly approved reconfirming only the existing Google Drive
connection on 28 October. The explicit operator-only live-host mode
`--confirm-existing-drive-binding` requires exactly one existing Drive profile;
it uses the production preview/confirm implementation and verifies unchanged
configuration bytes and a reopenable resulting identity. It never runs from
readonly/transfer modes and does not migrate old jobs or Undo identities.

`/tmp/opencommander-drive-confirmation-20261028.log`, exit0: explicit
confirmation succeeded, credentials unchanged. Subsequent fresh actual Drive
and Dropbox listings passed without new login in
`/tmp/opencommander-b27-live-kill-20261028.log`. The direct iCloud profile is
absent; that is still open, not a pass. Live transfers use fresh UUID-owned
test folders only. Their completed outcomes are recorded below.

## Native acceptance and failure retained

The initial complete38-case attempt is retained in
`/tmp/opencommander-b27-full-native-20261028.log` and
`ntfs/NTFS3G/.build-native/ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_09-09-52-+0100.xcresult`.
It passed archive preflight, bounded readonly preview and original-destination
cloud copy. The new binding case failed at line495 (confirmation action absent).
The following test was interrupted for diagnosis; this run exited75 and is
not complete or green. The captured app-owned hierarchy showed an explicit
`cloud_invalid` error sheet, not a missing action silently accepted as success.

The DEBUG bridge fixture now mirrors AppDelegate's POSIX `realpath` canonical
root instead of URL symlink canonicalization. Exact bundle, flag, UUID-root,
profile, marker and provider restrictions remain; Release has no such routing.
Further native retries reached actual confirmation but exposed the same
Foundation/POSIX spelling discrepancy in the production lease's private
directory and atomic publication checks. Those failed retries remain recorded
as `binding-native[-r2/-r3]-20261028.log`; none is promoted to a pass.

The lease now compares POSIX physical paths and accepts only the fixed macOS
`/var`/`/private/var` and `/tmp`/`/private/tmp` system spellings. Arbitrary
user-created symlink ancestors are still refused, including for missing registry
descendants. Existing UID/mode/link-count/read-stability/CAS checks remain.
The independent lease runner now passes13 groups including physical-path
confirmation, public temporary spelling reopen/idempotency and user symlink
parent refusal: `/tmp/opencommander-b27-binding-posix-r5-20261028.log`, exit0.
Intermediate failed probes are retained; the first extended physical-path test
caught a third old URL comparison in atomic publication, which was also fixed.

Current test build succeeded (`/tmp/opencommander-b27-ui-build-r5-20261028.log`).
Its fresh test FSKit module was detached before local signing, so it cannot
shadow the installed production driver. The restarted full native run is
`/tmp/opencommander-b27-full-native-r2-20261028.log`. Its previously failing
binding case now **passed18.266s**, including readonly preview/Cancel, explicit
confirmation, exact unchanged config, private credential-free pin and usable
listing. That intermediate full run later finished37/38, as recorded below;
the final corrected retry passed38/38, as recorded at the top.

## Real cross-provider interruption

`/tmp/opencommander-b27-live-kill-20261028.log`, exit0, local owned fixture
`/private/tmp/OpenCommander-LiveCloudQA-N6a4wI`, fresh remote owned root
`OpenCommander-LiveQA-20261027-1A29B0A5-3CC3-4617-AB30-0E3E05EBF861` on both
providers: persisted Drive→Dropbox move intent; actual own test process SIGKILL
after real target publication and before acknowledgement (exit137); fresh
process journal reconciliation and exact target data; another fresh process
Undo restores exact source, removes target and leaves no pending move.
No host network was disabled, and no installed app was killed.

The QA host printed an unnecessary fatal-error diagnostic immediately after
its successful kill syscall, although the observed exit was SIGKILL137. That
trap raced signal delivery. Future QA runs now wait for delivery after the
successful syscall and report an ordinary failure if the kill syscall itself
fails. The original log is retained, not rewritten.

Reverse Dropbox→Drive move/relaunch/Undo also **passed, exit0**:
`/tmp/opencommander-b27-live-reverse-20261028.log`, local owned fixture
`/private/tmp/OpenCommander-LiveCloudQA-VYWilX`, fresh remote root
`OpenCommander-LiveQA-20261027-DCD4199A-8812-4F5E-BBB5-18F4CA1E477C`.
The corrected SIGKILL host was then rerun cleanly, **exit0**:
`/tmp/opencommander-b27-live-kill-r2-20261028.log`, root
`OpenCommander-LiveQA-20261027-97F065D5-639C-471B-AF5B-6F1ADFA5193E`.
It recorded the expected137 exit without the competing fatal diagnostic, then
completed fresh-process reconciliation and Undo with exact original data and
absent target. Live runs were sequential, never concurrently rotating config.

## Candidate and current native issue

Fresh current Release build, Developer-ID signing and Apple notarization
succeeded. Submission `5fc52334-6a69-4a0b-acb1-4ce960e5f726` is Accepted.
Candidate `.build-native/developer-id-signed-20261028-b27/OpenCommander.app`
is stapled and passes the complete writable-NTFS distribution/Gatekeeper gate
(`/tmp/opencommander-b27-distribution-20261028.log`). This is not installation
or full functional acceptance.

The full native run completed38 tests with37 passed and1 failed,876.219s,
exit65; result bundle
`ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_09-20-21-+0100.xcresult`.
It exposed a further failure at the second paste after
Keep Both and Undo, with the original cloud source detached. First Keep Both,
exact output, original preservation and Undo pass, but the second conflict
does not appear within20s. The existing assertion was not weakened. Diagnosis
now adds DEBUG-only owned export-stage traces and retains them in XCTest
failure attachments; these traces never run for real accounts/Release.
Build26 is still installed until this relevant native regression is resolved.

The focused diagnostic reproduced the failure. Its owned trace then showed
both exports proceeding through checkpoint, download, content verification,
conflict request, available root presenter and actual conflict presentation.
The second dialog appeared after the test's20s deadline. Source audit explains
the boundary: the fixture deliberately sleeps5s for **each** backend download;
the durable copy takes four content reads (prepare source snapshot, resume
source snapshot, payload download, final source snapshot). The20s expectation
therefore races a deliberately configured minimum20s plus metadata/UI work.
The test now explicitly checks the second operation starts and budgets30s for
those20s plus10s overhead, retaining every KeepBoth/Undo/Escape/exact-original
assertion. No source-verification guard was removed or actual transfer declared
complete from progress100%.
The failed diagnostic's XCTest failure snapshot itself exceeded120s; its exact
own xcodebuild8474 was interrupted, not a protected OS UI or installed app.

The corrected isolated test **passed, exit0,61.632s**:
`/tmp/opencommander-b27-repeat-conflict-r2-20261028.log`, result
`Test-OpenCommander-2026.10.28_09-40-08-+0100.xcresult`.
Its timestamped synthetic trace measures second export start165804.018 to
conflict presentation165824.591 (20.573s), four real five-second fixture waits.
All original/duplicate byte checks, default KeepBoth via Return, Undo, second
paste, Escape and no extra output executed. Thus this was an incorrect test
deadline, not a proven production deadlock; the earlier failure is retained.
Latest changes after the accepted Release are DEBUG-only diagnostic traces and
test assertions/budget, not a change to Release transfer behavior. A final
full38-case retry is running in `full-native-r3-20261028.log`.

That final full retry subsequently **passed38/38**,0 skipped/failures,
877.641s, exit0. The repeated conflict case passed62.347s within this full run,
as well as in the earlier isolated retry. No original-byte/Undo/cancellation
assertion was removed to obtain the pass.

## Prepared post-install external smoke

Standalone `ios/tests/MacAcceptanceTests/install-smoke-fixture.swift` prepared
only a fresh empty UUID root:
`/private/tmp/OpenCommander-InstallSmoke-E3431FAD-B875-4F06-94F0-FA7D7CA23801`.
It contains two synthetic Unicode text sources, a local destination and named
Finder incoming/outgoing folders. Its verifier requires both original and
destination bytes; preparation alone is not an external drag pass.

The previously human-authorized local mouse test driver has a narrowly scoped
additional installed-app opt-in for this fixture: exact physical temporary
prefix, UUID and all three expected source/target paths. Existing permission,
named external-window, foreground-app, endpoint coverage and protected/unrelated
window refusal guards are unchanged. This does not grant an OS permission or
allow control of Codex/system dialogs. Its binary is
`/private/tmp/OpenCommander-GuardedDrag-20261028`; it has not posted events in
this continuation at the time of preparation. Actual gestures below were only
performed after the full native run ended.

## Actual installation and post-install acceptance

Production queue0 was independently verified in its saved JSON and real UI;
there was no foreground transfer. The old application quit normally via Cmd-Q.
Build26 was moved recoverably to
`ntfs/NTFS3G/.build-native/App-before-b27-20261028.1Dgsej/OpenCommander.previous`.
The accepted/stapled signed candidate was copied to
`/Applications/OpenCommander.app`. Installed Info reports27; main and FSKit
executables compare exactly with the signed candidate. Installed complete
NTFS/Gatekeeper distribution gate exited0:
`/tmp/opencommander-b27-installed-distribution-20261028.log`.

Actual new-app launch retained German, copy mode, left `/`, right local iCloud
Drive and saved places. Actual native OneDrive online, Google Drive online and
Dropbox online lists loaded without login. Google displayed718 visible entries
and a safe existing-duplicate-name warning (ambiguous equivalents are excluded,
whole-root copy/compare refused until the user resolves them). Those personal
duplicates were not renamed/deleted. Dropbox displayed10 entries. The local
iCloud sync-folder listing is not a direct-iCloud-online authentication pass.

Both installed27 NTFS runners exited0:
`/tmp/opencommander-installed27-fskit-20261028.log` and
`/tmp/opencommander-installed27-ntfs-transfer-20261028.log`. Fresh64MiB images
only: actual FSKit create/write/read/rename/delete, independent Apple readonly
reopen with exact Unicode/data/timestamps, durable transfer and exact resume
after full detach/reattach. Every test disk6 attachment was ejected afterward;
only the pre-existing iOS simulator image remains attached. No sudo/reboot or
physical Elements write was attempted.

Actual external pointer drags passed against installed27 in the new owned
fixture: Finder→app default Copy, then app→Finder. Both original sources remain,
both destinations compare byte-for-byte including Unicode. The standalone
verifier exited0: `PASS post-install Finder↔OpenCommander copies: both sources
preserved and both destinations byte-exact`. Gesture logs:
`/tmp/opencommander-installed27-finder-incoming-20261028.log` and
`/tmp/opencommander-installed27-finder-outgoing-20261028.log`.
The initial background CUA attempts did not constitute successful tests:
readonly driver inspection identified Codex foreground; the authorized guarded
driver activated/moved only OpenCommander and the named Finder test window.
An initial Finder toolbar drag did not move the window; the next blank-titlebar
gesture did. Only independently verified file transfers are counted as passes.
No Codex or protected system window was controlled.

Only the own completed smoke card was removed, after JSON verification that
the queue contained exactly that one owned source. Files remained unchanged;
saved queue returned to0. The separate Finder test window was closed, leaving
the original Downloads window intact. The app window was restored to its
original position. Left `/`, right original iCloud folder, copy mode and closed
transfer panel were visibly verified again. Own test files/logs are retained,
not personal documents. No commit/push/new GitHub release was performed here.

## Remaining overall-goal limits

The158-case ledger remains deliberately incomplete53 native_verified /
97 partial /8 environment_required. Full independent foreground cloud-mutation
parallelism/generalized cloud-job scheduling, precise original latency/provider
matrices and exhaustive external application/modifier combinations are not
made complete by38 targeted native passes. Direct iCloud has no configured
online profile. Elements is absent; NAS192.168.0.22 has reachableSMB port445 but
no mounted authenticated share. These remaining software, personal-login and
device prerequisites are not silently counted as passes or excluded (only
WebDAV is excluded).

## Fresh independent regressions

All exited0 on current sources: cloud binding12 groups, file-drop,
transfer-queue, durable-tree, cloud-client (including intentional isolated child
SIGKILL and fresh-process reconciliation), cloud OAuth, image-preview,
commander-tools, cloud-runtime, cloud-storage, profile-lease, handbook,
NTFS registration/access policy and OneDrive client. Logs are
`/tmp/opencommander-b27-<suite>-20261028.log`;
binding is `/tmp/opencommander-b27-binding-20261028.log`. Post-path-fix runtime
and real loopback FTP/FTPS/SFTP suites also exited0. Durable-copy actual
child-kill/resume, deletion-crash recovery and Swift safety exited0. Public
OAuth packaging and8 synthetic distribution-policy cases passed, as did the
27-dictionary duplicate-key check. Current60-second four-lane injected
outage/pause/resume/Undo smoke passed (`endurance-smoke-20261028.log`); it is
not a repeat of the historical7204-second endurance or a live-provider outage.
These aggregate suites are not substituted for individual native/manual ledger
steps and do not establish complete Linux parity.

About7GiB free at turn start; no further deletion was necessary. Physical
Elements is absent (`diskutil list external physical` returned no devices).
No reboot, personal-data deletion, credential disclosure or production
installation was performed.
