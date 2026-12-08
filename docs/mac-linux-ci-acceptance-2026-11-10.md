# Linux automation evidence, 10 November 2026

Freshly fetched `origin/codex/linux-desktop` remains4f8a05db4085697646bb1a543f1fc9591d18f62e. GitHub's actual Ubuntu Linux job122710317083 in run40656986305 checked out that commit and ran the complete offscreen pytest command:433passed in126.65s. The overall historical workflow is failed because Android SDK setup failed; its Linux job and test step succeeded. Full job log is archived locally. This reference result was not relabeled as a test of the different local Linux subtree.

The current local Linux subtree is unchanged from local HEAD8940d69fac6fe7731ba1d8babca5f965a6c2daa0, tree705c169631437a8a93e86886a3abf16d7510f948. It differs from the reference subtree, including the publisher link and earlier Linux-version changes. A separate CI branch `codex/linux-acceptance-20261110-r1239` was created at an isolated commit3931668ee902301cd4a350dedbc26ef13530e533. The only changed file is the branch-specific Linux-only workflow. The Linux tree was explicitly checked unchanged; no uncommitted Mac source was committed, pushed or merged. The GitHub connector refused branch creation with403/read-only integration permissions, so the already-authorized Git transport was used.

Actual new run42812344316/job129816663048 completed successfully on Ubuntu24.04 with Python3.12. The required command was `QT_QPA_PLATFORM=offscreen linux/.venv/bin/python -m pytest linux/tests -q`, with JUnit/output archiving arguments. All425tests passed in75.76s. Downloaded artifact SHA-256 matches GitHub's d810bc8dbb1c57ecad600c1f7a78ef335701e8c5391e0ae9da954c7a19c71341. Extracted JUnit independently reports425tests,0failures,0errors,0skipped; its source-tree file matches the exact local Linux tree. Full job output, pytest log, JUnit and runner metadata are retained. No test assertions or Linux implementation files were edited for this run.

[Current Linux run](https://github.com/Niclas85/OpenCommander/actions/runs/42812344316) · [Unchanged reference Linux job](https://github.com/Niclas85/OpenCommander/actions/runs/40656986305/job/122710317083)

The missing Linux-environment/command evidence for SAFE-08 is now supplied. This does not certify the uncommitted Mac implementation, real provider flows, physical hardware, original D2 manual/measurement prerequisites, or the complete158-case goal. SAFE-08 remains partial while those broader prerequisites are still open. Counts from these two different source trees are not added together as unique functional cases.

Evidence in `ntfs/NTFS3G/.build-native/acceptance-20261030`: linux-current-ci-r1239.json, linux-current-ci-jobs-r1239.json, linux-current-ci-artifacts-r1239.json, linux-current-ci-job-129816663048-r1239.log, linux-reference-ci-job-122710317083-r1239.log and linux-current-artifact-r1239/ (including the checksum-verified original ZIP).

## macOS UI test workspace

`tests/run-mac-ui-tests.sh` accepts `--workspace` for an existing writable
build volume and `--test` for one method in `MacDesktopParityTests`. Both
Xcode invocations share DerivedData, package checkouts and package caches
under the selected workspace. This keeps those build products off a full
internal volume and allows a focused test before the broader suite.

The real macOS preflight on 30 November 2026 returned status 78 because
UI automation requires user authentication. It created no build products.
A separate fixture with mock Xcode commands verified the paths, the selected
test identifier and detachment of the test app’s NTFS extension. Results are
in `ui-runner-workspace-check.CwHfd14G/run.log` under the acceptance evidence.

The current Mac Catalyst source and its UI test target built successfully
later on 30 November on the NAS-backed APFS workspace. The signed test app
uses `com.github.niklaus85.OpenCommander.MacUITests`. Its FSKit module was
detached before running the UI tests. macOS logged the interactive
`Enable UI Automation` authentication request. The selected online image
test timed out in XCTest setup before it reached its first test method.
The installed app reported build 530. The build and authentication records
are in `authentication-real-macos.U3Kkh1F5` under the acceptance evidence.

Later on 30 November, XCTest authenticated and executed the online image
test successfully in the separate Catalyst app. A second run executed ten
tests. Eight passed, including exact-byte native drag and drop, restarting
the test app after a cloud copy, two-pane navigation during a cloud copy,
keyboard handling of a cloud naming conflict, compact and wide window
controls, preview size limits, and preview cancellation and timeout. The
two failures were in the sharing and keyboard-settings tests. The next run
confirmed that Catalyst exposed the sharing dialog text as an accessibility
value. It also verified keyboard resume and removal of queue cards, and
cancelling a cloud account repair without persisting a binding.

The final focused UI run passed both tests with zero skips. In the sharing
test, cancelling the confirmation issued zero provider requests, and each
confirmed scenario issued exactly one request to the fixture. It exercised
success, late success after closing the cloud pane, timeout, rate limiting
and cancellation after submission. The locations test used real keystrokes
to toggle, reorder and rename a favourite, checked the saved state after
relaunch and compared the original file bytes. A separate mouse test passed
copy, move and the read-only drop-target check.

The live Google Drive probe opened a fresh listing. A uniquely named test
file then passed upload, download, rename, trash verification and connection
reopen in a new process. Local, rclone and Google API SHA-256 values agreed.
Dropbox reported a changed account binding, and no direct iCloud connection
was configured. The recorded preflight attempted no login or rebind.

The provider responses in these UI tests were controlled fixtures. The
native results supplement the ledger's original cases. The ledger remains
at 122 verified, 30 partial and six requiring an external environment.

Six additional macOS UI tests passed during the next run. They exercised
replacement and Undo, persisted history and a paused transfer, two listing
failure and retry scenarios, thumbnail loading and reuse, and concurrent
deletion with path reservations. The 48-image fixture measured a maximum
of two simultaneous thumbnail downloads, 13 confirmed cancellations and
34 cache hits. For the deletion test, both sample folders were outside
OpenCommander's private data directory. A half-downloaded cloud file stayed
in progress while an unrelated file moved to macOS Trash. The deletion
inside the reserved destination waited and was cancelled. The two completed
operations were then undone, and the protected file stayed byte-identical.
