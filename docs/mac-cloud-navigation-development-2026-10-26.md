# Cloud navigation development after installed Build25

Historical26-October development record below. Follow-up27-October complete
31/31 native acceptance, signed/notarized Build26 installation, installed NTFS
tests and retained limitations are documented in
`mac-final-native-install-2026-10-27.md`. Earlier incomplete results below are
not erased or presented as the current installed version.

This is an explicitly incomplete development continuation, not an accepted
Build26 release. Installed Build25 remains unchanged and its29 native passes
and post-install22-group NTFS evidence are recorded separately in
`mac-transfer-metrics-parity-2026-10-26.md`.

## Implementation under acceptance

- A provider's foreground operation retains its mounted browser as navigation
  owner. The other pane may navigate local paths and open read-only provider
  lists. The owner cannot be replaced via Places or setRoot while active.
- Main mutation toolbar and History interactions remain unavailable; explicit
  mutation entry points also refuse while the foreground operation is active.
  Existing independent local workers may finish, but newly resumed/queued work
  stays behind the existing foreground scheduling gate.
- Other provider browsers may run listing-only reads, not another foreground
  mutation/preview. Their action menu is read-only and they do not offer recovery
  for potentially active journals during the operation. Global Cancel still
  refers to the original operation, not a later list request.
- A bounded DEBUG-only held download enables actual native navigation tests.
  It is inside the existing exact test-bundle/owned-root injected backend.

## Actual results, not full acceptance

Latest debug build succeeded:
`/tmp/opencommander-b26-ui-build-r4.log`.
An intermediate test compile failed because XCTest's query has no `lastMatch`;
corrected to an explicit matched index before the successful build.

Focused native run exited65: **three executed, two passed, one failed**:
`/tmp/opencommander-b26-navigation-native.log`, result
`ui-20261025/Logs/Test/Test-OpenCommander-2026.10.26_08-52-27-+0100.xcresult`.

- PASS actual synthetic cloud download/copy while the other pane navigates:
  destination stayed at original Right/DropHere/Proof.txt, not the newly opened
  Right/Proof.txt; bytes exact, source retained, History Undo removed the correct
  output.41.234s. Own fixtures only, not a live provider/network-loss test.
- FAIL held preview/navigation sequence at AppReviewVideoTests.swift:973:
  Command-L did not produce the expected read-only navigation dialog.269.401s.
  Steps after that assertion (second provider list, release, final restoration)
  are NOT passes. Cause remains to be diagnosed, not assumed to be a product or
  automation-only defect. No assertion weakened to manufacture a pass.
- PASS original cloud-preview cancellation/retry/no-mutation-history regression,
 22.264s.

Current cloud core suite independently exited0:
`/tmp/opencommander-b26-cloud-core.log`. Its actual SIGKILL children test durable
recovery; they are not crashes of the installed app. These core passes do not
replace the failed native keyboard case.

Remaining scope includes the failed shortcut, owner-pane navigation beyond the
currently pinned design, unrelated concurrent mutations and full provider/
external-app/device matrix. No full Linux parity, complete JOB-06 acceptance,
Build26 installation, signing/notarization or publication is claimed.

## Follow-up diagnosis and rerun, 26 October, evening

The original failure's exported native hierarchy shows a **Sheet** titled
`Go to Folder…`, with the current path in a keyboard-focused text field and a
Cancel button. Command-L did open the dialog; the test incorrectly queried
`app.alerts`. The path field now has the stable identifier `GoToFolderPath`.
The test checks that field and its exact current path, then cancels the actual
sheet. The negative concurrent-mutation check now checks sheets as well as
alerts, rather than accidentally overlooking Catalyst dialogs.

Debug build r5 succeeded (`/tmp/opencommander-b26-ui-build-r5.log`). The first
rerun did not execute any tests: XCTest timed out enabling automation mode,
exit65 (`/tmp/opencommander-b26-navigation-native-r2.log`, result
`Test-OpenCommander-2026.10.26_22-27-19-+0100.xcresult`). This infrastructure
failure is not a pass or evidence of a new application failure. The installed
app remained readable and interactive through the normal computer interface;
no security setting, permission or reboot was used to retry.

The next focused rerun **passed all three tests**, zero failures,93.252s,
exit0: `/tmp/opencommander-b26-navigation-native-r3.log`. Both independent-pane
navigation cases and the preview cancellation/retry case executed completely.
This includes the exact current-path shortcut dialog, second provider listing,
owner protection, unchanged Cancel ownership, preview bytes, restored mutation
availability, original copy destination and correct History Undo. The backend
remains a synthetic fixture, not a live-provider acceptance claim.

Independent current-source regressions all exited0:

- File-drop core15 groups: `/tmp/opencommander-b26-file-drop-final.log`.
- Swift safety41 groups: `/tmp/opencommander-b26-safety-final.log`.
- Queue35 groups: `/tmp/opencommander-b26-queue-final.log`.
- Durable tree7 groups: `/tmp/opencommander-b26-tree-final.log`.
- Cloud client87 groups including fresh-process recovery and four intentional
  test-child SIGKILL boundaries: `/tmp/opencommander-b26-cloud-core-final.log`.
- Public OAuth8 groups: `/tmp/opencommander-b26-oauth-final.log`.
- Image preview14 groups: `/tmp/opencommander-b26-image-final.log`.
- Remote parser/security test: `/tmp/opencommander-b26-remote-final.log`.
  No live FTP/SFTP server was supplied for this last run.

The complete31-case native suite is running separately; focused success alone
does not constitute its acceptance or complete158-case Linux parity.

Further current-source suites exited0: Commander tools19 groups (including
five intentional isolated rename-process kills), cloud runtime15, storage9,
profile lease5 and cloud-configuration lease5. Logs are respectively
`/tmp/opencommander-b26-tools-final.log`, `...b26-runtime-final.log`,
`...b26-storage-final.log`, `...b26-profile-final.log`, `...b26-lease-final.log`.

Installed Build25 driver with current Swift engines passed all22 NTFS transfer
groups on the newly created64MiB image
`/private/tmp/OpenCommander-NTFS-Queue-m6RhKB/test.ntfs`:
`/tmp/opencommander-b26-ntfs-transfer-final.log`, exit0. Foundation file/folder
copies and durable resume after full detach/reattach were byte exact; both
attachments were ejected. No physical external disk was listed by diskutil.
This is not a new physical Elements or NAS acceptance claim.

During this run disk space fell below1GiB. Eight explicitly identified own,
unmounted fskit-fixture images (1gdUfR,9UQCaU,Aa7PQR,RlO04t,v0f0XM,7LViT6,
Q4A5u0,rjnu38) were gzip-compressed with originals retained until gzip integrity
checks passed. Only then were their uncompressed originals removed; all remain
recoverable from test.ntfs.gz. The same lossless procedure was subsequently
used for four own, unmounted /private/tmp/OpenCommander-NTFS-Queue images
(HY09bO,j6dDKW,m6RhKB,tDwb2z). Two inactive regenerable ModuleCache.noindex
directories (developer-id-release and ui-20261025, about194MiB) were removed
after compiler processes had finished. No personal files, source, account data,
logs, app backups or installed application were removed. No reboot performed.

## Full native attempt: storage-exhausted, not accepted

`/tmp/opencommander-b26-full-native-final.log` records31 executed tests,
28 passed and3 failed in781.733s, exit65. Failures were local drag-move
destination timeout, unsafe-archive duplicate handling timeout, and the next
vector-preview test's initial toolbar not appearing. The text log reports
`No space left on device` both while collecting system logs and writing the
result summary. Its result bundle
`Test-OpenCommander-2026.10.26_22-31-16-+0100.xcresult` consequently returns
an unknown/zero-test summary, **not** a usable full-suite pass. The text log
preserves the actual counts and failures. The three failures cannot all be
attributed to storage without a successful controlled retry.

After all compiler/test processes stopped, three exact own regenerable
Build/Intermediates.noindex directories (experimental-app, developer-id-release,
ui-20261025, about243MiB total) were removed. Compiled products, xctestrun files,
source, logs, accounts and installed Build25 were preserved. The three failed
tests are being retried against the **same compiled Build26**, without a rebuild
or changed application behavior. No new installation is accepted yet.

## Final targeted retry: all three passed

The unchanged compiled Build26 passed the three targeted repeats with zero
failures,111.438s, exit0: `/tmp/opencommander-b26-three-retry-final.log`, result
`Test-OpenCommander-2026.10.26_22-45-22-+0100.xcresult`.

- Drag copy/move/read-only refusal:33.441s, actual destination/source bytes and
  source disappearance checked. No assertion, timeout or application behavior
  was changed to produce this pass.
- Unsafe archive listing/extraction refusal, including duplicate paths:66.328s.
- Vector preview limit and ordinary-preview recovery:11.669s.

Thus all31 distinct native cases have a successful execution against the same
compiled Build26 across the full attempt plus targeted retries. **There is no
single clean31/31 full-run result**: the original full run remains28/31 with
explicit ENOSPC and unusable result summary. The targeted retry's complete
result is retained. Its passes show the earlier failures were not consistently
reproducible; they do not prove storage was the sole cause of every timeout.

The final text logs are also copied to the workspace-retained directory
`ntfs/NTFS3G/.build-native/acceptance-20261026-b26-final/` so they do not depend
only on /tmp retention. JSON/whitespace validation is separate from native
acceptance. Installed Build25 remains unchanged. No Build26 release build,
signing, notarization, installation, commit/push or publication was performed
in this test-completion turn. Full158-case Linux parity and the previously
documented owner-pane/concurrent-mutation gaps remain open; missing physical
Elements/NAS and personal account prerequisites are not converted into passes.
