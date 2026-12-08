# Foreground cloud operation lifetime versus pane lifetime, Build27 development

Installed Build26 is retained while this follow-up is developed and accepted.
Its clean31-case run, NTFS tests and actual installation are recorded separately
in `mac-final-native-install-2026-10-27.md`. This file does not replace that proof.

## Requirement and actual remaining gap

Linux JOB-06 requires responsive Settings/Places/menu/local-folder navigation
during a slow online copy. Build26 permits other-pane navigation but pins the
original provider pane. A normal pane close calls cancelPendingWork, invalidates
the generation and can cancel the download; removing that guard alone would
not provide independent operation lifetime. JOB-12 (unrelated concurrent
deletion) is a separate incomplete requirement, not silently redefined away.

## Implementation under native acceptance

- The commander explicitly retains the original operation browser/client until
  finishProgress rather than requiring it to stay mounted. Both panes may
  navigate while a provider foreground operation is active. Non-provider
  foreground locks and all existing mutation guards remain in place.
- Closing/replacing the operation's browser detaches its visible navigation,
  without cancelling the task or changing its generation/client/folder context.
  Ordinary non-owner closes still cancel their own pending work.
- A detached browser loses its pane/session/activation callbacks and native drag
  source registration. A late load/completion cannot persist an obsolete online
  session over the replacement pane or switch the active pane back.
- The global Cancel retains the original operation target; original download/
  destination values and durable journals remain unchanged. Completed-copy Undo
  continues to refer to the published original path, never the pane's new path.
- A detached operation's non-cancellation failure is surfaced by the commander
  after progress cleanup when no other modal is presented. It is not left only
  in an invisible browser's read-error box. Cancellation remains a cancellation,
  not a spurious failure dialog. Completion refreshes current toolbar state.
- Stable close/info accessibility identifiers and bounded DEBUG-only owned
  failure fixtures enable real native cancellation/error/retry checks. No real
  account, personal file, approval or production backend is injected or changed.

## Verification in progress

Initial Build27 native test build and the follow-up toolbar-restoration build
both succeeded (exit0): `/tmp/opencommander-b27-ui-build.log` and
`/tmp/opencommander-b27-ui-build-r2.log`. The isolated clone's FSKit module was
detached before ad-hoc signing, keeping the production installed driver intact.

Five targeted native sequences are running:
`/tmp/opencommander-b27-cloud-navigation-native.log`:
both-pane navigation/preview, original other-pane copy guard, closing source and
navigating both panes then relaunch/Undo, detached cancellation plus visible
failure/retry, and original preview cancellation/no-history regression.
Compilation alone is not acceptance; outcomes must be recorded below.

No Build27 Release signing, notarization, installation or full parity is claimed
yet. Independent concurrent mutations, generalized durable background cloud-job
scheduling and the full provider/device/manual matrix remain distinct work.

## First targeted native acceptance and dialog-lifetime audit

The first five native sequences all passed,157.313s, exit0:
`/tmp/opencommander-b27-cloud-navigation-native.log`. This includes actual
source-view closure, both new local paths surviving relaunch, correct original
publication/Undo, detached Cancel, visible failure and successful preview retry.

An initial Release build also succeeded (`/tmp/opencommander-b27-release-build.log`).
Before accepting/installing it, further source audit found additional paths
that still presented from the original browser: late conflict prompts and
external-open/download export pickers. A closed owner has no window, and a
picker's weak delegate cannot itself keep that owner alive. The in-progress
33-case full run was normally interrupted (exact own xcodebuild68785 SIGINT,
exit75) for this work; its earlier passes are not a complete acceptance result.

The revised implementation presents foreground-operation dialogs from the
commander, waits cooperatively for any existing dialog to close (monotonic
30-second bound with cancellation), and reports an explicit localized busy
dialog failure on expiry. Conflict cancellation still resumes its continuation
once. An owned export picker retains its delegate through completion/cancel and
then releases it; cancelled/failed exports clean only their own temporary download.
Preview waits for a free presenter and its deletion callback retains the source
context for the preview's lifetime. Download-from-menu now has the same visible
foreground progress/cancellation ownership. English/German busy-dialog messages
are localized; other languages use the established fallback.

Two added native sequences cover cancelled detached export/owned-temp cleanup
and a post-download replacement that waits behind a real Go-to-Folder sheet,
preserves old destination bytes until Replace, publishes to the immutable old
target, then restores the original bytes through Undo. These are real native
dialogs with a synthetic transport, not live-provider proof.

Revised35-case target built successfully, exit0:
`/tmp/opencommander-b27-ui-build-r3.log`. Seven focused sequences are running
in `/tmp/opencommander-b27-cloud-navigation-native-r2.log`. Installed Build26
has not been changed by this development.

## Subsequent dialog acceptance and interrupted final verification

The revised navigation/export run passed its first five sequences, including
the real detached export picker and cancellation cleanup. Its original native
alert replacement sequence hung in XCTest accessibility snapshots. A scoped
alert retry also timed out; neither run is a full acceptance pass.

The conflict choices are now an app-owned accessible form sheet, preserving
Replace, Keep Both, Skip and Cancel. Keep Both is the safe keyboard default;
arrows/Tab change selection and Return/Space/Escape operate the choices.
The latest UI build (`opencommander-b27-ui-build-r5.log`) and Release build
(`opencommander-b27-release-build-r3.log`) succeeded. The native replacement
sequence passed in42.931s, including waiting behind navigation, immutable target
publication and restoration of original bytes by Undo. The enclosing two-case
run nevertheless failed because its keyboard sequence exceeded120s.

Both that run and an isolated keyboard retry observed an interfering macOS
`Hinweis` dialog belonging to `com.apple.UserNotificationCenter`. The retry was
stopped using SIGINT on its exact xcodebuild process78443. No protected system
dialog was dismissed or bypassed. This is not a keyboard acceptance pass and
does not establish that every failure is an application defect. The user must
close/read the system dialog before reliable final native verification.

At the latest storage check9.4GiB is free; further cleanup is unnecessary.
Personal files remain untouched. Installed Build26 is unchanged. The earlier
signed Build27 candidate predates the new conflict controller and must not be
installed; final acceptance requires a fresh signed/notarized candidate.

Independent follow-up tests on the current source exited0: file-drop,
Swift safety, transfer queue, durable tree, cloud client (including intentional
child-process SIGKILL/reconciliation), OAuth, image preview, commander tools,
NTFS registration/access policy, remote parsing and deletion crash recovery.
Logs use `/tmp/opencommander-b27-final-*.log`. The remote run is parser/policy
coverage, not live FTP/SFTP/NAS acceptance. An initial orchestration typo used
nonexistent script names (exit127); corrected existing `*-tests.sh` runners
were then executed. Those invocation errors are not feature failures or passes.

Two independent runners against the still-installed Build26 also exited0:
`opencommander-b27-final-installed26-fskit.log` and
`opencommander-b27-final-installed26-ntfs-transfer.log`. They used only newly
created64MiB NTFS images, verified persistent Unicode/data/timestamps with
Apple's read-only driver, and exercised durable transfer after detach/reattach.
All test disk6 attachments were ejected; only the pre-existing iOS simulator
runtime remained attached. Physical Elements is absent and no SMB share is
mounted. These results do not substitute for unavailable real-device tests.

The remaining independent suites also exited0: cloud/profile leases, cloud
storage and handbook packaging. Runtime initially exited133: its test child
created a port-publication file before writing the port, while the parent
force-unwrapped an immediate read. The test now polls for a valid nonzero UInt16
within the unchanged10-second readiness deadline and explicitly shuts down on
failure. Three complete runtime reruns then exited0 (15 PASS groups each).
This is a test-readiness race correction, not a change to production runtime.
The initial failure remains in `opencommander-b27-final-cloud-runtime.log`;
reruns are `opencommander-b27-final-cloud-runtime-retry-{1,2,3}.log`.

Installed26 distribution verification again exited0: Developer ID, profiles,
helper, writable FSKit, stapled notarization and Gatekeeper. Latest free space
is9.6GiB. No extra cache/personal-file cleanup, reboot, Build27 installation,
commit, push or publication was performed in this follow-up. The full36-case
native pass remains outstanding because of the protected OS interruption.

## Deferred failure notice correction

Further source audit found a real remaining gap independent of the system
interruption: a detached operation's failure was displayed only when the root
had no modal at completion. A user's navigation/settings dialog could therefore
cause that failure notice to be silently discarded. The root now queues the
immutable title/message, waits without replacing an existing modal or an active
foreground operation, and presents notices in order when possible. The retry
closure captures the commander weakly; no source browser, account or download
is retained by this notice queue. Cancellation remains a non-failure.

A new native case closes the source during a held failing preview, opens a real
Go-to-Folder dialog, verifies that failure does not replace it, then requires the
error notice after closing navigation. This brings the native target to37
cases. Build-for-testing succeeded (`opencommander-b27-ui-build-r6.log`); its
clone FSKit module was detached before local signing. The new native sequence
has not been run while the known protected OS interruption remains unresolved.
Compilation is not acceptance and no new installation is claimed.

## Original reference tests made executable locally

Remote `refs/heads/codex/linux-desktop` was rechecked and remains
`e3b2981ad5a88551be81b86b6c6453e26e2e2ff5`. No remote or source branch was
changed. A disposable QA environment was created at
`/private/tmp/OpenCommander-LinuxCoreQA312-edhQld` using the bundled Python3.12
and repository-pinned pytest9.1.1/PySide6 Essentials and Addons6.11.2. The host
Python3.9 could not install the pinned pytest; its failed setup was not treated
as a product failure. No personal Python environment was modified.

The original formatting, location preferences, recovery preflight and public
OAuth export tests passed32/32 (`opencommander-b27-linux-core-reference-r2.log`).
The initial29/32 result lacked Qt imports; those dependencies were subsequently
installed in the disposable environment and the complete selection rerun.
Original cloud listing/configuration tests passed31/31,0 skips
(`opencommander-b27-linux-cloud-reference-r2.log`). The first run lacked rclone
(28 passed,2 skipped,1 environment failure). The rerun used the existing Mac
runtime directory in the subprocess-only PATH, not the production account
configuration. iCloud setup tests used generated credentials and a private
temporary configuration, stopping before Apple's authentication.

These are actual executions of original Python reference tests on the Mac host,
not native macOS application acceptance or a Linux desktop/system integration
pass. They establish directly inspectable behavior oracles for corresponding
Swift safety, OAuth/runtime and listing tests; no158-case status was promoted
from these aggregate results. Latest space after QA dependency installation is
8.0GiB, still sufficient; no personal cleanup was necessary.

Follow-up adds explicit scoped cloud-binding reconfirmation (read-only preview,
new identity only after consent, old-job refusal). See
`mac-cloud-binding-reconfirmation-2026-10-27.md`:12 isolated lease groups and
fresh runtime/loopback regressions passed; Release and the38-case UI target
built. The new native consent case is compiled only, not run. Existing real
Google binding still awaits user reconfirmation; no installation occurred.
