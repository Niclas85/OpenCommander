# Native OneDrive local-source cancellation and parent identity, 31 October 2026

Previous goal turn: concrete local-to-cloud Cancel correction, eight focused
cases, current237-line regression, independent92-line restart suite and QA
build. The full158-case manual ledger still has53 native_verified /97 partial /
8 environment_required; WebDAV is excluded. This continuation executes the
remaining native target/typed folder matrix instead of inferring it from a
path-provider transport.

## Actual failure and correction

The new NativeLocalCancelQA runner uses the actual OneDriveClient, application
client factory and queue with the controlled Graph URLProtocol server. It has
16 groups: local file/tree × new/replacing target × early/committed/foreign
retained/foreign target cancellation. Trees include hidden/Unicode files and an
empty directory. The server holds a metadata GET only after an actual local
recovery rename, preserving the real cancellation boundary.

r361 passes the early, committed and foreign-retained file/new-target cases,
then actually fails the foreign-target case: the owned OneDrive ID is moved to
another parent, leaving a different same-byte object at the admitted destination.
The previous verifier accepts the original ID at its new location and reports
completion. Terminal12106 exits1. This is a misplaced-destination proof defect,
not merely a different provider ID at the old path.

PersistentOnlineUndo's native object verifier now checks the stored parent ID
when present, in addition to immutable ID and existing provider/native proof
separation. Native IDs survive relocation; that cannot prove the requested
folder still holds the result. This protects completion/source-retention and
Undo callers that already use the shared verifier. Older optional-parent records
retain their previous ID-only semantics; no parent proof is silently inferred.
Native folder retirement keeps its stronger independent drive/descendant/revision
capability. This is a boundary observation, not an atomic transaction against an
arbitrary simultaneous writer.

## Observed evidence

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r361 terminal12106: actual native file/new target relocation baseline fails,
  observed exit1 after three earlier groups pass.
- r362 terminal10520: all16 focused groups, observed exit0. Four early groups
  preserve the visible original and require no success/Undo record; they do not
  execute Undo despite the generic log-line suffix. The12 committed groups verify
  read-only reconciliation, exact identity/content, durable failed/reopen/retry
  for substitutes, zero extra provider mutations, then exact two-sided Undo after
  History acknowledgement/journal cleanup. No live account is contacted.
- r363 terminal50842: full current-source253 PASS lines including summaries,
  zero FAIL lines, observed exit0. Includes existing controlled real subprocess
  loss tests and52 downloads. The16 new native-local groups themselves simulate
  held/lost replies; they are not new SIGKILL or physical-provider claims.
- r365 terminal84649: Catalyst build-for-testing exit0. The new candidate's
  regenerated filesystem extension is detached for QA and ad-hoc deep/strict
  signature verifies. ui-20261031-r350 remains never-launched/unregistered.
  Running r194 and production signed/notarized Build29 remain unchanged.
- r366 terminal20452:44 exact logged closed download roots archived,177421834
  logical bytes to306361 compressed bytes. All regular/hardlink SHA256 and
  symlink targets checked from archive and raw tree before raw removal. No
  personal file or other project changed; current CLI runner remains available.

## Actual pointer attempt, not acceptance

CUA lists apps again and the approved driver's read-only --inspect now sees the
running r194 test window at0,64 /1366×768. A fresh CUA snapshot confirms Source /
CopyTarget, Copy toggle0, the exact Kopieren Grüße.txt selection and empty target.
Coordinates are derived from that screenshot and window bounds. r364 guarded
plain --hover drag runs to terminal exit0, but during the observation CUA reports
locked desktop with automatic unlock paused after physical input. No drag/ghost
screenshot is obtained. Independent file checks show the exact source remains
and no target exists. Exit0 of an input driver is not a transfer pass.

No further gesture is sent after that locked report. A request to unlock through
remote access and keep the QA app visible is pending. FILE-03 is not promoted.
Current r194 predates the cloud cancellation corrections; no final-source GUI
acceptance or installation is inferred from its setup or attempted gesture.
The next work includes auditing actual Linux parity gaps, other reachable
relocation/recovery shapes and remaining provider publication/original-document
cases. Missing accounts/hardware and locked desktop remain distinct gates.
The computer was not restarted and production was not replaced.
