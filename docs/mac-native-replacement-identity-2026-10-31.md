# Native replacement recovery identity, 31 October 2026

Continuation of the Linux-parity goal, excluding WebDAV. This is a necessary
replacement-recovery correction, not complete native directory replacement or
installation acceptance. Production Build29 and its NTFS module remain unchanged.

## Confirmed baseline defect

The r176 isolated test prepares a real PendingCloudReplacement job through
OneDriveClient and its private journal, then reconstructs a lost-reply/restart
boundary after renaming the original destination to its recorded recovery name.
The fixture retains the original ID elsewhere and places a different ID with the
same name and bytes at the recovery name. The old recovery code picks that entry
by name/content, uploads the incoming file and returns the foreign ID as its
previous destination. Baseline exit1 records `foreignBackupAdopted=true` and one
provider write. The normal exact-backup control passes. No live account is used.

## Correction

Native replacement jobs now optionally record the original complete provider
ID/version map around the independent content read. The map is required to stay
stable during preparation. Old jobs decode without the optional field.

When recovering a native backup, the executor resolves its fresh metadata and
requires the original saved object ID, actual parent ID/drive, expected recovery
name/kind and safe facets. It compares the descendant ID/version digest with the
original job, independently verifies content and rereads the full version map.
The root version may change through the authorized backup rename; descendant
identity cannot be replaced by equal names/bytes.

A private, fsynced `native-backup-v1.json` pins the full backup version before the
incoming upload. Reopening must match that proof; completion rereads and compares
the same proof. The private root is held and revalidated. Source, original backup,
foreign content and retryable journal remain on refusal. These proofs have not
yet been promoted into a new directory-replacement History/Undo format.

The actual application's authority callback now reaches replacement resume,
before backup displacement and before the incoming upload, and continues into
the upload backend. Local replacing moves pass their destination callback into
the same replacement phase. This does not claim complete per-request authority
coverage for every legacy recursive transport.

## Actual tests

`native-replacement-identity-final-r177.log` exits0 with seven fixture groups:

1. Same saved native backup ID: replace exact incoming bytes and Undo the old file.
2. Old-format job without the optional map: same valid recovery and Undo.
3. Equal-name/equal-byte different backup ID: refuse before provider mutation.
4. Original destination is a directory: preserve it, replace by the incoming file
   and restore the original complete directory through existing Undo.
5. Replace a descendant by a different same-byte ID: refuse before mutation while
   both original and foreign bytes survive.
6. Authority callback refuses before upload: zero provider writes and source kept.
7. Backup version changes after its durable proof: refuse before mutation despite
   unchanged bytes.

The final runner also executes these groups in its ordinary/default and
`--checkpoint-only` paths, so CI does not rely on the new selector being invoked.
`native-replacement-queue-regression-r178.log` exits0: existing checkpoint41,
native Graph37 PASS lines (including summary), new replacement7 and cross-copy6
actual own-process-kill groups. These counts overlap earlier suites and do not
sign off additional manual cases by themselves.

The broader legacy cloud-client/restart script r179 exits0 with 91 PASS lines,
including its independent restart phases and controlled child SIGKILL boundaries.
The Catalyst r180 build-for-testing exits0. It uses a new isolated output path;
the running r169 QA clone and its personal login flow were not overwritten.
The new clone's extension is detached and its ad-hoc deep/strict signature is
verified; it has not been launched or installed. The large native chunk/crash
selector is now also in the macOS CI workflow; no remote CI run is claimed.

## Still required after r182

Incoming native directory replacement remains guarded in the browser. It needs
the new typed upload ownership receipt carried into replacement History, a
persistent two-sided directory Undo/restore protocol, queue progress/crash
integration and its interruption/race/rollback tests. Other providers' recursive
queue admission, remaining mouse/provider/locale cases and live personal-account
acceptance remain open. The saved backup identity correction is groundwork for
that full operation, not a replacement for it.

Subsequent r183–r196 implements the typed incoming-directory replacement,
persistent two-sided Undo, rollback journal, queue progress and actual child-kill
recovery. The normal receive path now selects it; live native acceptance remains
open. See [typed native directory replacement](mac-native-tree-replacement-2026-10-31.md).

During this work the existing Microsoft browser login advanced to Authenticator
approval, which timed out without approval. No additional push or new login was
started; the same page remains for the user's personal action. No password or
confirmation code was extracted or supplied by the test drivers.

A fresh complete disk inventory has no volume named Elements. The earlier
external-only command returned a usage failure and was not treated as device
absence. No SMB mount for the known NAS is present and its known SMB port445
times out. These are environment observations, not passed device tests. No
filesystem was mounted, repaired, unmounted or written during these probes.
Closed own chunk fixtures were archived and every archived file hash verified
before removing the raw copies (r181 manifest); personal files were untouched.
