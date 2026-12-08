# New File and archive presentation parity, 30 October 2026

Development toward Linux reference `4f8a05db4085697646bb1a543f1fc9591d18f62e`.
Installed Developer-ID Build29 remains unchanged; the 158-case ledger is still
incomplete. No native case is promoted from these software checks.

## New File

The Mac toolbar now has a localized New menu containing New folder and New file.
Both local and online directory context menus expose New file. Command-Option-N
opens the file-name prompt in the active pane; Command-Shift-N still creates a
folder. The shortcut is included in Help. Names are validated as single path
components, and archive/read-only destinations retain their existing restrictions.

Local creation uses exclusive no-follow creation; a pre-existing file, directory,
or dangling symlink is never overwritten or renamed to Keep Both. The empty
file is synchronized, and its Undo proof is captured while the original inode
is still open. Replacement, mutation and extra hard links during capture refuse
ownership. Failure does not delete the current occupant. The persisted optional
`createdFile` field gives History its own localized label while old records stay
readable. Undo removes only an unchanged created file; later edits are preserved.
History availability is checked before mutation and its durable save before the
success notice.

Online creation stages an empty file privately and uses the existing account-bound
PendingCloudUpload checkpoint, progress, verified receipt and persisted Undo.
The new `new_file` intent survives reopen and labels both successful and failed
History entries. Cleanup requires durable History. An existing remote empty file
is a conflict even when its content matches; it cannot be adopted as a successful
New File operation. Only an already saved verified receipt can authorize replay.
A publication interrupted before such a receipt remains an explicit conflict/
recovery case, not invented success or destructive Undo ownership.

## Archive presentation

The local icon decision and online Extract-button eligibility previously still
recognized ZIP alone, although extraction already accepted native archive formats.
They now use the same format recognition as the archive engine. Online rows show
an archive symbol/color; local archive icons cover supported names. Compound type
labels retain TAR.GZ/TAR.ZST rather than truncating to GZ/ZST. Directories remain
DIR. Recognition does not assert that arbitrary/encrypted/corrupt contents can
be extracted; the existing archive safety preflight remains authoritative.

29. November 2026. Der erneut abgerufene Linux-Stand `4f8a05d` zeigt
Archivtyp und Format zusammen an. Auf dem Mac verwenden lokale und direkt
verbundene Online-Ordner jetzt dieselbe lokalisierte Typanzeige, beispielsweise
«Archiv» mit «TAR.GZ» darunter. Die Bedienhilfe erhält beide Angaben. Beim
Anzeigen eines Archivmitglieds stammt die Dateiendung für das Symbol aus
seinem eigenen Namen. Der Mac-Catalyst-Build war erfolgreich. Die
Dateioperations-Suite meldete 64 PASS-Zeilen. Die Sprachprüfung bestätigte
die Archivbezeichnung in allen 20 Sprachen. Die sichtbare Abnahme steht aus.
Belege unter
`ntfs/NTFS3G/.build-native/acceptance-20261030/ntfs-image-roundtrip-20261129.zx1hVZ/`.

## Executed checks

Artifacts under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `new-file-safety-r1.log`, exit0: existing safety suite plus exclusive Unicode
  empty-file creation, durable typed Undo reopen, occupied/dangling-link refusal,
  edited-file Undo refusal, raced replacement/mutation/hard-link refusal.
- `new-file-archive-safety-r2.log`, exit0: same plus shared archive recognition and
  compound type-label checks. Existing extraction/cancellation/limit tests run too.
- `new-file-graph-r1.log`, exit0, 31 PASS groups: isolated HTTPS URLProtocol tests,
  including exact zero-byte Unicode PUT with `conflictBehavior=fail`, typed409
  name conflict and source retention. No Microsoft account/network used.
- `new-file-cloud-r1.log`: compile failure (missing test `try`), retained.
- `new-file-cloud-r2.log`: test failure: assertion assumed the backend uploaded
  directly to the final name, while CloudFileClient uses staged publication.
  Replaced with the stronger exact mutation-list comparison before/after replay.
- `new-file-cloud-r3.log`, exit0: 13 checkpoint +52 download groups. New case runs
  actual PendingCloudUpload/queue/receipt/Undo against a synthetic filesystem
  transport, reopens the new intent and verifies zero mutations for an identical
  existing empty file. These are not live cloud/provider UI acceptance.
- `catalyst-new-file-r19.log` and `catalyst-new-file-r20.log`: TEST BUILD SUCCEEDED.
  `catalyst-new-file-archives-r21.log`: final current TEST BUILD SUCCEEDED, exit0.
  The separate clone was prepared again with its exact fixture, detached FSKit
  extension and strict-verified ad-hoc signature; production app unchanged.

`testNewMenuFileShortcutCollisionHistoryAndUndo` adds the native UI sequence:
New menu → Unicode empty file, shortcut → occupied name, unchanged Alpha bytes,
relaunch → exact History Undo. The XCTest method is compiled but has not itself run. A later CUA sequence below
exercised the same local flow after the Mac became available. No drag, physical
NAS/NTFS or live provider acceptance is claimed, and no app was installed.

Remaining overall work includes production shared-cloud queue integration,
local transfer completion-to-History ownership proof, iCloud setup/account cases,
external DnD acceptance and the remaining full Linux ledger. WebDAV is excluded.

## Later native New File sequence

The exact r21 clone was operated through CUA: New menu → New file displayed the
name field; `Neue Grüße 日本語.txt` was created as an empty local file and its
typed History was independently inspected. Command-Option-N opened the same
prompt. Entering `Alpha.txt` refused with the visible existing-destination message;
Alpha's digest, the unchanged History and absence of Alpha(2) were checked.
Cmd-Q/relaunch retained the created file and timestamp. Only the exact newest
`HistoryUndo-7` was clicked (the fixture had a captured earlier History baseline).
It removed the created file, retained every other History entry and both exact
Alpha copies. Evidence: `new-file-cua-r1.json`.

The native view exposed one presentation defect: its History card used the
generic copied-count title even though the persisted record had `createdFile`.
The card now uses File created plus the name and shows a single destination path.
`catalyst-new-file-label-r22.log` then TEST BUILD SUCCEEDED, exit0. The prepared
r22 clone created another owned empty file through Command-Option-N. CUA observed
`File created: History label proof.txt`, a timestamp and single destination path,
and exact HistoryUndo-7 removed that file. Independent checks confirmed the prior
History baseline and Alpha copies unchanged. The separate app was closed through
Cmd-Q; production app remains unchanged.

A subsequent native drag attempt selected only the owned40-byte Drag copy proof.
Both CUA drag calls returned server error-10005 `noWindowsAvailable`; another AX
read showed the source still selected. The authorized guarded mouse driver's
readonly inspection returned Safari foreground and no TEST_WINDOW, so no guarded
gesture was invoked. This is an unresolved mouse-session/tool failure, not a
passed DnD case or evidence that an actual completed drag failed in the app.
Evidence: `native-drag-attempt-r1.json`. Ordinary CUA keyboard/click interactions
had worked; this does not establish availability of the physical desktop mouse
session. No app change is inferred from that transport error.

Final scoped cleanup: after confirming no compiler/test process was active, removed
413 MiB of regenerable caches only from the own ui-20261025 build (ModuleCache,
Intermediates, Index). Products, SourcePackages, logs, fixtures and personal files
were preserved. `own-cache-cleanup-new-file-r22.json` records the paths/sizes.

## Later native drag evidence

The subsequent guarded local plain-copy mouse drag succeeded with exact bytes and committed History (`guarded-native-drag-r2.json`). Command-drag and external/hover/cloud combinations remain open; covered-window attempts sent no input. See [receipt/native follow-up](mac-nas-deletion-receipts-2026-10-30.md).
