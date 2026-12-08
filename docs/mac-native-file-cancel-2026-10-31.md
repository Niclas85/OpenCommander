# Native OneDrive file-source cancellation, 31 October 2026

The previous goal turn made concrete progress: flat path-provider late-Cancel
was reproduced/fixed, eight focused cases and the full223-line checkpoint run
passed, and an isolated QA candidate built. Overall158-case acceptance remains
incomplete, WebDAV excluded. This turn extends the actual native OneDrive file
source path rather than inferring it from that path-provider coverage.

## Actual defect and correction

r339 uses the real OneDriveClient, transfer client factory and queue with the
controlled Graph URLProtocol server and a separate synthetic Dropbox target.
The source server commits its source-retention rename then withholds its reply.
Explicit Cancel previously treated the committed move as cancelled, discarding
its completion/Undo result. Early Cancel passes; the retained case fails with
observed exit1 and `Native late file Cancel discarded completed move or repeated
mutation`. No real account/device is contacted.

The adapter now admits native-ID flat source cancellation to the existing
read-only reconciler. The native branch binds the original saved Graph revision
map and source ID to the nested move's original native proof. That map is not
the downloaded SHA256 manifest: the latter separately binds the exact uploaded
file bytes. Path-provider ID/source proofs retain their own existing branch.
Native folder-source queue shapes are not silently admitted by this flat-file
branch. Destination parent matching still uses actual native IDs or saved
provider paths as appropriate.

The reconciler cannot start upload or source retention. If source retention
has not committed, it checks the original native ID/version/drive and bytes
before returning a cancelled result. If the recovery name exists, the existing
PendingOnlineMove verifier checks source native ID/drive/revisions, exact bytes
and destination ownership/content with retirement disabled. Only verified
completion receives a result/Undo. Foreign same-byte retained objects preserve
a failed durable recovery marker/reservations. A fresh queue reopen performs
no provider reads automatically; restoring the generated original and explicitly
retrying permits completion without repeating a provider mutation.

## Observed tests and QA build

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r339 terminal98005: early Cancel passes, retained baseline fails, exit1.
- r340 terminal9941: six focused groups exit0: early/committed/foreign-retained,
  each with new/replacing target. Exact two-sided Undo is executed after History
  acknowledgement and nested journal cleanup. Zero additional provider mutations
  occur in cancellation reconciliation/recovery. The new cases simulate a lost
  response; they are not themselves new SIGKILL or live provider claims.
- r341 terminal86009: full current-source checkpoint run exit0,229 PASS lines
  including summaries, no FAIL lines. Existing actual controlled subprocess-loss
  tests and the52 download cases also complete.
- r342 terminal65020: Catalyst build-for-testing exit0. The regenerated QA
  filesystem extension is detached; ad-hoc deep/strict signature verifies. The
  candidate is launched explicitly through CUA at ui-20261031-r194. Production
  signed/notarized Build29 remains unchanged.

## Visible acceptance attempt

CUA now lists native apps. The old QA app had an expired Microsoft sign-in-code
alert; it was dismissed. Its Transfers panel explicitly shows no saved jobs.
It was closed through Command-Q; after an observation inadvertently relaunched
that old binding, it was closed again and independent process inspection proved
it stopped. Only then was the newly rebuilt candidate opened through CUA.
No production app was stopped or replaced. No new login or consent was started.

For original FILE-03, the Linux reference was re-read: D1 requires at least30
synthetic files, 0/1/1MiB, Unicode/spaces/long/hidden names, empty/nested folders,
symlinks and separate collisions. An owned fixture ToggleAcceptance-20261031
inside the existing MacUITest root contains33 regular files plus those shapes,
empty A/B targets and readonly R, with a pre-action type/size/SHA256 manifest.
The current candidate's panes are visibly configured to Source and CopyTarget;
Copy toggle is off/Copy and Kopieren Grüße.txt is selected. Selection/path setup
is not a transfer pass.

r343 guarded driver exits133 on its endpoint-window guard before any input.
Its read-only inspection sees the app as frontmost after activation but no
on-screen test window. CUA can read AX and capture the window; Bring All to Front
also works through AX, but CUA's direct drag returns noWindowsAvailable before
input. Therefore no source/target/ghost acceptance or FILE-03 promotion is
claimed. A user request to make the test app visible on the current desktop
is pending. Screenshots read during setup are not proof of an actual drag.

Remaining examples include local-to-cloud retention Cancel, other relocation
queue shapes, generic directory descendant publication ownership and Google
native-original retirement parity. Personal logins/hardware remain distinct.
No personal files were changed; the computer was not restarted.
