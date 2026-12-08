# Build26 clean full-native rerun and installation, 27 October 2026

## Scope and safe cleanup

The user explicitly requested safe cache cleanup, a complete repeat of the
native test run, then installation after acceptance. Personal files, account
data, credentials, source, archives, installed applications and test evidence
are not cleanup targets. No reboot is authorized or performed.

Initial free space:511MiB. After read-only size, ownership, symlink and running
process checks, only these regenerable caches were removed:

- `/Users/niklaus/.npm/_cacache`: downloadable package content, about1.1GiB.
- `/Users/niklaus/.gradle/caches`: downloadable/rebuildable Gradle caches,
  about373MiB. No Gradle/npm build was running; settings and source preserved.
- `/Users/niklaus/Library/Caches/com.openai.codex/org.sparkle-project.Sparkle/Installation/l1XbR5qXN`:
  about1.8GiB of an old delta/update staging copy. No Sparkle installer was
  running; current application processes run from /Applications/ChatGPT.app,
  not that cache. Installed app, browser profile and account data preserved.

All three targets were explicit existing user-owned real directories, not
broad roots or unresolved deletion globs. They can be regenerated or downloaded
again, but the old cache contents themselves were removed, not moved to Trash.
Free space afterward:4.8GiB; after the Release build:4.5GiB. Free-space changes
also depend on host activity, so the difference is not an exact cache byte sum.

## Current build and test attempt

The unchanged compiled isolated Build26 (own test bundle, detached FSKit module)
is undergoing the complete31-case MacDesktopParityTests run, not just retries.
`/tmp/opencommander-b26-full-native-20261027.log`. Production app untouched.

Release Build26 with writable NTFSModuleV2 built successfully, exit0:
`/tmp/opencommander-b26-release-20261027.log`. Frozen ZIPFoundation0.9.20,
existing Developer ID distribution profiles and existing identity are used.
Signing candidate, not installed yet:
`ntfs/NTFS3G/.build-native/developer-id-signed-20261027-b26/OpenCommander.app`.

Acceptance, notarization, installation and post-install results must be added
from their actual outcomes. No full158-case Linux parity is implied by this
bounded regression run; WebDAV remains excluded.

## First clean-space run found a real acceptance failure

With3.5GiB still free, the held cloud-preview navigation test failed at the
expected text-view assertion. Exported actual hierarchy and screen recording
show a **Save As Proof** sheet instead of text preview, with operation status
complete. This must not be dismissed as ENOSPC. The still-incomplete run was
interrupted normally (SIGINT to the exact test xcodebuild process40165,
exit75) to investigate; it is not a complete pass. Result:
`Test-OpenCommander-2026.10.27_06-36-35-+0100.xcresult`.
Attachments exported to `/private/tmp/OpenCommander-B26-CloudFailure-20261027`.

A DEBUG-only, exact-test-bundle/owned-root trace records open-versus-preview
intent and the preview handoff. The native assertion remains unchanged in
meaning and timeout, with failure evidence attached before fixture cleanup.
Diagnostic build log: `/tmp/opencommander-b26-ui-diagnostic-20261027.log`.
No Release behavior has been changed or installation performed at this point.

The initial Release candidate independently signed successfully and Apple
Accepted submission `d499fd49-b55a-43f8-9e0a-a1984f85cd80`; it was stapled.
These signing/notarization outcomes do not overrule the failed native gate.

## Diagnostic repeats and interrupted continuation

The exact held-preview test passed with diagnostic tracing, exit0:
`/tmp/opencommander-b26-preview-diagnostic-20261027.log`. While running, its
owned trace showed external=false, download complete external=false, and
preview handoff presented=none. The four-test original prefix then passed
4/4,101.305s, exit0: `/tmp/opencommander-b26-preview-prefix-20261027.log`.
No production behavior or assertion timeout was changed. The earlier Save As
failure is retained as unresolved/transient evidence, not claimed repaired.

The next full attempt (`...b26-full-native-final-20261027.log`) was terminated
by the conversation interruption, with only two recorded passes and no final
summary. Its tail also recorded a Codex window interrupting a native gesture.
On continuation the session handle was missing and process inventory confirmed
no live xcodebuild or UITest runner; only then was it restarted. No interrupted
attempt is counted as a full pass. Current complete run:
`/tmp/opencommander-b26-full-native-resumed-20261027.log`.

The candidate's complete distribution gate exited0:
`/tmp/opencommander-b26-candidate-distribution-20261027.log`. Production queue
JSON currently has zero jobs, checked without disclosing file paths/content.
Installation has not yet begun. Free space at continuation:12GiB. Read-only
GitHub branch verification still reports Linux reference
`e3b2981ad5a88551be81b86b6c6453e26e2e2ff5`.

## Fresh backend regression and environment checks

The current-source sequential backend batch exited0 on27 October:
file-drop15, Swift safety41, queue35, durable tree7, cloud client87 (including
intentional test-child SIGKILL/restart boundaries), public OAuth8, image preview14,
and Commander tools19 groups. Logs:
`/tmp/opencommander-b26-{file-drop,safety,queue,tree,cloud-core,oauth,image,tools}-20261027.log`.
No live cloud account or personal file was used by these fixtures.

Read-only external checks now find no physical external disk and no SMB/NFS
mount. NAS192.168.0.22 responds onTCP445. A single no-prompt attempt using the
previously documented account (`smbutil view -N //nikki@192.168.0.22`) failed
with server authentication rejection, exit77. No password was read, guessed,
changed or printed and no NAS file was modified. A fresh NAS login is needed
before new live NAS acceptance; earlier NAS evidence is not a new pass.

## Final complete native acceptance: PASS

The resumed full run completed normally, exit0: **31 executed,31 passed,
0 failed,0 skipped**,653.964s. This is a single complete run, not the sum of
retries. The actual xcresult summary independently reports Passed/31/31/0/0:

- `/tmp/opencommander-b26-full-native-resumed-20261027.log`
- `ui-20261025/Logs/Test/Test-OpenCommander-2026.10.27_06-53-17-+0100.xcresult`

The full run includes the formerly transient cloud-preview case, both new
independent-pane cloud tests, drag-toggle copy/move/read-only refusal, history,
queue persistence and keyboard controls, completed-card page refresh, settings,
search paths, archive safety, image/vector limits and20,000 local entries.
The earlier Save As failure is **not** relabelled as repaired: its cause was not
established and no production change was made for it; targeted diagnostic,
original-prefix and this complete run did not reproduce it. DEBUG-only trace
and failure attachments remain available for recurrence. No assertion weakened.

Fresh additional suites also exited0: NTFS registration3, NTFS access policy3,
cloud runtime15, configuration lease5 and profile lease5 groups. NTFS access
tests include refusal of direct unprivileged helper execution; they never mount
or authorize a personal volume. Logs use corresponding registration/access/
runtime/lease/profile names under the same /tmp prefix.

## Installed Build26 and post-install proof: PASS

Before replacement, the actual normal app's Transfers panel displayed no saved
jobs, its JSON independently contained zero jobs, and no foreground operation
was present. The app quit normally with Command-Q; its exact production process
was absent. No owned NTFS image was mounted. Installed Build25 was moved intact
to the recoverable backup:
`ntfs/NTFS3G/.build-native/App-before-b26.p2NIkp/OpenCommander.previous`.

The accepted candidate was copied to `/Applications/OpenCommander.app`.
Version1.3, Build26 verified. Both main and FSKit executables independently
`cmp` equal the accepted candidate. The **installed** full NTFS distribution
gate exited0 (`/tmp/opencommander-b26-installed-distribution-20261027.log`).
The normal app launched successfully, current process66699 at verification.
The candidate contains no `PreviewIntents.log` marker; new diagnostic code is
DEBUG-only, not a production account/file trace.

Installed-driver tests ran as the ordinary login user, without sudo, new
permission changes, force unmounts or reboot. Both runners exited0:

- `test-fskit.sh`:22 PASS groups, new64MiB image
  `.build-native/fskit-fixture.OZJ7p8/test.ntfs`. Actual FSKit create/read/write,
  Unicode/case behavior, timestamps, copy, rename, replace, delete, truncate and
  fsync; independently reopened with Apple's read-only NTFS implementation to
  verify persisted bytes and timestamps. Both attachments normally ejected.
- `run-ntfs-transfer-tests.sh`:22 PASS groups, new64MiB image
  `/private/tmp/OpenCommander-NTFS-Queue-xSbqWR/test.ntfs`. Foundation and durable
  transfers passed, including full detach/reattach and byte-exact resume. Both
  attachments normally ejected. The two22-group counts overlap engine tests;
  they are not44 distinct independent features.

Logs: `/tmp/opencommander-b26-installed-fskit-20261027.log` and
`/tmp/opencommander-b26-installed-ntfs-transfer-20261027.log`.
Final hdiutil inventory has no owned NTFS attachment, only the existing iOS
runtime image. No physical Elements test was possible.

Post-install account continuity was checked read-only in the actual installed
app, with no fresh login, permission grant or production file mutation:
OneDrive29 file rows, Dropbox3 rows; Google Drive visibly populated with711
entries. Google's accessibility snapshot omitted file rows, so the actual
screenshot was inspected rather than calling the empty AX result a failure or
pass. Its existing duplicate/equivalent-name safety warning remains; ambiguous
entries and whole-folder transfers remain blocked until the user resolves
duplicates. No user files were renamed or removed to hide that condition.
Local iCloud listing remained populated. Original left `/` and right local
iCloud paths were restored, German settings retained, app left running.

All final text logs and notary metadata, plus the actual native summary JSON,
are copied to `.build-native/acceptance-20261027-b26/` for workspace retention.
Final free space about11GiB. No personal files deleted. No commit, push, release
publication or OS restart performed in this continuation.

This completes the requested clean-space regression and incremental installation,
**not** the full158-case Linux-parity objective. Owner-pane detach/background
cloud-job architecture and unrelated concurrent mutations remain incomplete;
other partial manual/provider cases, fresh consent/2FA and physical devices
retain their existing explicit status. NAS is reachable but requires a valid
login. WebDAV remains excluded. The overall parity goal is not marked complete.
