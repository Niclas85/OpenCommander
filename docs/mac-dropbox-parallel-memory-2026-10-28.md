# Live Dropbox parallel deletion and large-tree memory — 28 October 2026

WebDAV remains excluded; the158-case overall goal remains incomplete. **Build29 is now installed and launched.** The same original owned checkpoint
resumed to completion, both12000-file source/target manifests matched, Dropbox
parallel deletion/Undo passed again, and both post-install NTFS image runners
passed. The Build28 failure chronology is retained below.

## Actual existing-account Dropbox and local-copy overlap

Only newly owned fixtures were used, without new login, public sharing or
personal-file mutations. Live host explicit mode
`--prepare-owned-dropbox-delete` created/read exactly one fresh Dropbox file.
Standalone verification modes only read the validated UUID-scoped context;
they do not delete, rename or rebind an account.

Local root `/private/tmp/OpenCommander-LiveCloudQA-jK4rUh` has12000 newly owned
16KiB files in12 Unicode directories, with a SHA-256 manifest outside the source.
Remote root `OpenCommander-LiveQA-Delete-20261028-A1B6585C-4378-4992-AEDA-7E277EA55463`
contains the143-byte owned `DeleteDuringCopy.txt`. Fresh upload/read-back passed:
`/tmp/opencommander-b28-independent-dropbox-prepare-20261028.log`, exit0.

In the real installed app, left owned source/right empty owned target were
opened. F5 created real durable tree job `DB48DE97-EFA4-4FD7-AEAA-0AF5E8C91BA7`.
Right pane then navigated to the Dropbox fixture without retargeting that job.
Native deletion confirmation named only `DeleteDuringCopy.txt`; the app moved
it to its own Cloud-Recovery directory. Online list refreshed to0/0 and the
actual recovery location appeared in the German history/status. Independent
fresh backend listing proved original absence, exit0:
`/tmp/opencommander-b28-independent-dropbox-deleted-20261028.log`.

Authoritative source/target queue snapshots and timestamps are retained in
`UIEvents.jsonl` in the local fixture, plus the continuous readonly watcher
`/tmp/opencommander-b28-local-dropbox-overlap-20261028.jsonl`:

| Observed event | Complete local files | Copied local bytes |
|---|---:|---:|
| Before deletion request |2403|39370752|
| After native deletion confirmation |3280|53739520|
| Native online list refreshed empty |4056|66453504|
| Native Undo independently verified |6113|100155392|

Thus776 further local files/12713984 bytes were transferred between confirmation
and observed online completion, with the same running queue ID. At each point
the final tree remained private/unpublished, not a completed zero-byte fixture.
Native History showed the exact owned delete entry and a separate non-undoable
recovery-information entry. Only that delete entry's Undo was selected. Native
list showed the file restored and German success; independent full download
matched exact original bytes, exit0:
`/tmp/opencommander-b28-independent-dropbox-restored-20261028.log`.
The local worker remained running through Undo.

These bounded overlapping operations passed. Completion of all12000 local files
in this first Build28 run did **not** pass: the subsequent failure below is not
silently omitted or relabelled as full JOB-12 acceptance.

## Real large-tree failure and preservation

At8946 files/146571264 bytes, the installed app held approximately19GiB of
compressed/swapped memory. `top` showed19G MEM/19G CMPRS for only PID15240;
`vmmap -summary` reported19.0G swapped,17.5G allocated in the app's default malloc
zone. System swap filled11GiB; disk free repeatedly fell to hundreds of MiB.
This was the own app worker, not evidence against another project. The same
worker stopped advancing; the first Build29 UI run could not initialize and
reported `No space left on device` while copying test-result metadata. That
run is failed infrastructure, zero native acceptance, retained in
`/tmp/opencommander-b29-tree-meter-native-20261028.log`.

An ordinary UI Pause attempt timed out. Ordinary Command-Q was then sent; the
process subsequently exited. A guarded fallback SIGTERM script refused because
the process had already exited; **no SIGTERM was actually sent**. No machine
restart, no other application termination, no source or recovery deletion.
After the app exited, system swap dropped to about3GiB used and disk free
returned to7GiB. Queue/journals retained the same owned job and partial tree:
`LocalTarget/.OpenCommanderJob-97322D0A-64FA-4E02-8BF0-0D0AD8838E23`.
A readonly watcher timed out after600s, was revalidated against the still-running
job, and was extended; no copy was restarted because a watch timed out.

## Software correction

The entire many-file GCD transaction was one autorelease lifetime. Foundation
JSON/path/listing/hash temporaries accumulated instead of being drained between
files. Add explicit short-lived pools around each tree entry and journal save,
each recursive snapshot child, and each64KiB snapshot read. Returned Swift
proofs/journals stay retained; all validation, fsync ordering, pause/cancel,
source/target identity checks and rollback paths remain intact. Persisted schema
and fingerprint bytes are unchanged.

Tree cards also formerly displayed a current verification's100% as the main
folder meter. Build29 keeps overall bytes/total on the tree meter (max99% until
actual publication) and labels it Overall progress/Gesamtfortschritt. Verification
has its own explicit byte/percentage detail. Generic data-verification labels
cover both whole-tree and current-leaf checks, rather than falsely labelling an
initial whole-source proof as a single file. Regular-file verification retains
its existing separately labelled meter.

## Evidence so far; not a completed release

- Existing durable-tree regression passed7 groups, exit0:
  `/tmp/opencommander-b29-tree-pool-regression-20261028.log`.
- Cloud-client restart/actual child-SIGKILL suite passed87 groups; Swift safety
  passed41; deletion-crash passed all six actual process-death cases; final queue passed38
  groups including separate overall/leaf meters. All exited0.
  Logs `/tmp/opencommander-b29-pool-cloud-client-20261028.log` and
  `...-pool-swift-safety-20261028.log`, each exit0.
- Old source preserved under `/private/tmp/OpenCommander-TreeMemoryBuild-4u0Ewb`.
  New bounded reproduction uses the same12000-file source and explicitly models
  one outer GCD autorelease pool, measuring MACH physical footprint including
  compressed memory. Fixture creation is outside the measured worker pool.
  Old source exceeded512MiB at514MiB in3.346s, before completing copy setup;
  it stopped safely, no partial publication. This is reproduction of failure,
  **not** acceptance of the old code. Log
  `/tmp/opencommander-b29-tree-memory-baseline-r2-20261028.log`, exit0 as expected.
- Fixed-source full12000-file run passed in the same owned root:
  `/private/tmp/OpenCommander-TreeMemory-F5DBBA0A-4BB7-4BCA-9BDD-000B158CB4B6`.
  `/tmp/opencommander-b29-tree-memory-fixed-20261028.log`. Exit0:12000/12000 files,196608000 bytes,1090.248s, measured worker peak211MiB
  (ceiling512MiB). Full independent recursive source/target content proof matched.
  An early80MiB resident sample was not used as the footprint bound; MACH
  task footprint including compressed memory is the actual acceptance metric.
- First healthy relevant native run passed three existing cases; the new tree
  case failed because its test hold intercepted the initial whole-source proof
  before any copy, so33% was correctly absent. The DEBUG-only hook now requires
  the actual16KiB leaf check. No assertions or512MiB memory ceiling relaxed.
  Failed run retained `tree-meter-native-r2-20261028.log`. Corrected case passed19.692s, exit0,
  in `/tmp/opencommander-b29-tree-meter-native-r3-20261028.log`: actual first leaf
  verified100% while overall33%, full publication100%, exact three source/target
  files. Result `ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_13-27-48-+0100.xcresult`.

All specified bounded release gates above have now completed as recorded below.
Physical Elements/NAS and personal-account matrices, original full timing
prerequisites and generalized foreground cloud scheduling remain in scope and
are not inferred complete from this incremental release.

## Reversible storage work

Nine own unattached64MiB NTFS test images were compressed to `.ntfs.gz`, with
full decompressed SHA-256 checked before removing the uncompressed duplicates.
Manifest `.build-native/test-image-compression-20261028-b29.json` retains exact
paths/digests. Own test content/evidence is preserved. Known inactive Playwright
browser-download binaries and own OpenCommander index caches were removed as
regenerable caches (not profiles, cookies, credentials, source or other projects).
Manifest `/tmp/opencommander-b29-regenerable-cache-cleanup-20261028.json`.
Those caches briefly reclaimed space but did not solve the app's memory leak;
ordinary app exit and the software fix address its actual cause.


## Prepared Build29 distribution and streaming evidence

Release build succeeded; full writable NTFS app signed and notarization Accepted
`b4237c34-943c-42c4-b54a-a6621e6805d3`, ticket stapled. Complete distribution gate
exited0: `/tmp/opencommander-b29-distribution-20261028.log`. Accepted candidate:
`.build-native/developer-id-signed-20261028-b29/OpenCommander.app`. It was installed
only after memory acceptance completed, preserving the existing owned checkpoint.

The separate `ios/tests/TreeMemoryTests/Streaming.swift` fixture creates only a
new sparse512MiB file beside (outside) the large-tree source/target. Actual
snapshot reads traversed the full512MiB twice, with8192+ block checkpoints,
matching repeated content proof. MACH peak3MiB, below192MiB limit, exit0:
`/tmp/opencommander-b29-streaming-memory-20261028.log`. Sparse file retained;
no512MiB test buffer or personal data was used. This covers the per-block
snapshot lifetime, distinct from the many-file tree's per-entry/journal lifetime.

`tests/run-tree-memory-tests.sh` is an explicit retained-fixture large acceptance
runner for both new tests, requiring2GiB free before fixture creation. It is
not silently added to ordinary quick unit runs. Localization duplicate-key
check passed all27 dictionaries; no whitespace errors in current diff.


## Actual Build29 installation, existing checkpoint and repeat live proof

Production process was stopped and no personal queue jobs were pending. Exactly
one retained owned job ID/source/target/staging and its valid root journal were
guarded before replacing the app. Raw queue backup:
`/private/tmp/OpenCommander-LiveCloudQA-jK4rUh/QueueBeforeBuild29Install.json`.
Queue bytes were unchanged by installation. Recoverable old app:
`.build-native/App-before-b29-20261028.UT4LaR/OpenCommander.previous`.
Installed version1.3 Build29; full distribution gate passed; installed host and
FSKit executable bytes exactly matched the accepted candidate. Main app launched
as PID18460. Existing Dropbox session automatically restored the exact owned
folder without a new login, and the original queue job restored **paused** at
approximately74%. Nothing was silently started or discarded.

Native Resume started the same `DB48DE97-EFA4-4FD7-AEAA-0AF5E8C91BA7` checkpoint;
no substitute copy/new job was seeded. New card showed correctly labelled
Gesamtfortschritt through actual remaining work. During this new run the same
owned Dropbox file was natively deleted into a new recovery directory, online
list refreshed empty and independent fresh listing passed. Between confirmation
and observed online completion,691 further local files/11321344 bytes were
copied (10034→10725 files). Actual main app interim `top` showed66MiB MEM/0B CMPRS.
The general toolbar Undo restored the file; native list and independent exact
read-back passed. Logs `/tmp/opencommander-b29-independent-dropbox-deleted-20261028.log`
and `...-restored-20261028.log`, each exit0. All event timestamps and full queue
snapshots are appended to the original `UIEvents.jsonl`.

The same original job then completed12000/12000 files,196608000 bytes, with100%
shown only at completed publication. Readonly watcher exited0:
`/tmp/opencommander-b29-original-checkpoint-resume-20261028.jsonl`. Independent
Python SHA-256 compared **every** source and destination file to the original
pre-copy manifest, including canonical Unicode filenames and exact file sets;
no extra/private journals were published. Both trees passed12000 hashes each.
Result `/tmp/opencommander-b29-original-manifest-verification-20261028.json`.
This verifies recovery of the real interrupted Build28 job under corrected29,
not merely a new successful fixture substituted after failure.

Only that sole completed own card was removed with the actual Remove all
completed button. UI immediately showed no saved jobs; saved queue count0.
Both12000-file trees and the restored Dropbox file remain intact. Transfer panel
closed, online test pane closed, original left `/` and right local iCloud Drive
paths restored. German language and Copy mode0 preserved. App left running.

## Post-install NTFS

Both runners exited0 using new64MiB images only:
`/tmp/opencommander-installed29-fskit-20261028.log` and
`/tmp/opencommander-installed29-ntfs-transfer-20261028.log`. First runner verifies
Unicode create/read/write/rename/replace/delete/truncate/fsync, exact timestamps,
and independent Apple readonly persisted-data reopen. Second covers actual
Foundation/durable files/trees and full image detach/reattach exact-byte resume.
All owned disk6 attachments ejected; no own image remains attached. Last transfer
fixture `/private/tmp/OpenCommander-NTFS-Queue-3vQEi1` is retained. No physical
Elements/NAS write result is inferred. Free space observed6.1GiB after completion.

No commit/push/new GitHub release in this continuation. Overall158-case goal
remains active; no broad functional-parity completion claim.


Final device recheck: `diskutil list -plist external physical` found no volume
named Elements. Mounted SMB share count0. NAS192.168.0.22 TCP445 reachable,
exit0 (`/tmp/opencommander-b29-nas-reachability-20261028.log`), which is not an
authenticated share or a file-transfer pass. These hardware/auth prerequisites
remain open; no personal credentials or OS permissions were changed.

Post-install readonly account check also exited0:
`/tmp/opencommander-installed29-cloud-check-20261028.log`. Fresh existing Google
Drive and Dropbox listings passed without new login. No direct iCloud profile
is configured; local iCloud folder access is separate and not a direct-online
2FA acceptance. No automatic rebind/consent action ran from this check.
