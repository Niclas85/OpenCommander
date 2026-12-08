# Cloud recovery and OneDrive listing continuation, 31 October 2026

Bounded evidence toward the existing Linux-parity goal; WebDAV remains excluded.
This does not certify all 158 manual cases. Production Build29 is unchanged.

## Existing accounts and actual Google operations

The explicitly authorized existing Google binding was reconfirmed with the
operator-only `--confirm-existing-drive-binding` mode, not by changing a token
or logging in again. It requires exactly one saved Google profile, compares the
previewed binding before commit and verifies the credential-file bytes are
unchanged. Old jobs/Undo are not adopted under the new identity.

- `google-authorized-binding-r123.log`: exit0, authorized scoped rebind.
- `existing-cloud-readonly-r123.log`: exit0, fresh existing-account Google Drive
  and Dropbox listings, without a new login. No direct iCloud profile was found.
- `google-owned-entry-live-r124.log`: exit0, four groups covering a uniquely
  named own file, actual provider identity/canonical claim, exact download,
  rename preserving identity and bytes, verified Google Trash, and saved-profile
  reopen in an independent process without login. Trash was explicitly enabled;
  no permanent deletion, personal file or sharing change was performed.

## Actual Google Drive to Dropbox process-loss recovery

`cross-cloud-live-r125.json` records the reused compiled helper's SHA256 and the
new 0700 own fixture. Prepare, deliberate crash, resume and Undo each ran in a
separate process using the production native configuration lease, argument
helper and backend runner. No provider responses were simulated.

- `cross-cloud-prepare-r125.log`: exit0, two fresh absent UUID fixture names;
  exact original test bytes; destination empty; durable cross-cloud intent.
- `cross-cloud-kill-r125.log`: subprocess exit-9, expected SIGKILL of only the
  own helper after the actual target publication committed but before its
  callback. The publication marker exists. The native credential lease was
  committed and closed before this deliberate kill.
- `cross-cloud-resume-r125.log`: exit0, another process reopened the journal,
  verified exact destination bytes and recoverably retained the original.
- `cross-cloud-undo-r125.log`: exit0, another process reopened the Undo receipt,
  restored exact original bytes, verified the destination absent and the
  completed pending journal removed.

This is a real flat-file cross-provider backend test, not a GUI/application
restart, replacement, recursive tree, network-interface outage or all-cloud
acceptance. The own fixture and evidence remain recoverable for diagnosis.

## Actual Dropbox to Google Drive recovery and Undo

`cross-cloud-live-r129.json` records a second, distinct own fixture and the same
compiled helper. `cross-cloud-prepare-r129.log`,
`cross-cloud-resume-r129.log` and `cross-cloud-undo-r129.log` each exit0 in
separate processes. The intent was persisted with exact original bytes and an
empty destination; resume published exact bytes and retained the original
recoverably; independent Undo restored exact original bytes, verified the
published destination absent and no pending journal. This reverse run uses
normal process exit between phases, not a second committed-publication SIGKILL.

## OneDrive listing correction and prepared app

OneDrive's `$select` omitted `parentReference` and safety/version facets. Native
listings now request the actual parent/drive, cTag, root, deleted and remote-item
facets so durable ownership/Undo records do not lose them. The synthetic Graph
adapter now enforces the requested field projection rather than returning
unrequested fields, and asserts the actual selected parent/drive.

`native-graph-projection-r126.log` exits0: fourteen existing flat/download and
fourteen typed-tree groups (29 PASS lines including the final runner summary).
`onedrive-projection-regression-r130.log` additionally exits0 with 73 OneDrive
regression groups, including conditional folder creation, account/storage
identity and unsafe/deleted/remote directory refusals.

The native tree progress continuation is documented separately in
[the tree report](mac-native-tree-publication-2026-10-30.md).

The supported `$select` behavior is documented in Microsoft's
[list-children API](https://learn.microsoft.com/en-us/graph/api/driveitem-list-children?view=graph-rest-1.0).

`catalyst-tree-progress-projection-r128.log` is build-for-testing exit0.
`catalyst-test-clone-r128.json` records current source/executable hashes and
strict ad-hoc signature verification of the never-launched separate test clone.
The generated extension was detached without registration. This supersedes r118
at the same prepared-app path; it is not a production installation or release.

## Environment and outstanding scope

After the user reported an unlocked Mac, CUA still explicitly reported a locked
Mac. Independent read-only inspection by the authorized guarded mouse driver
reported `com.apple.loginwindow`. No mouse input or unlock attempt was sent.
Visible acceptance remains unproven.

Only 44 closed own download fixtures from the completed r99 test log were
compressed. Complete archive member sets, ownership/modes, every file hash,
symlink targets and unchanged originals were verified before removing raw
fixtures. `completed-download-fixtures-r127/manifest.json` is the record; personal
files were untouched. Space remained constrained (about 631 MiB after the build).
After the build, another98,632,300 bytes of the project's closed regenerable
module cache were removed (`compiler-cache-cleanup-r131.json`); about736MiB
remained. Products, source, accounts and evidence were preserved.
No swap/security change or computer restart occurred.

Native folder Undo, large-tree/chunk integration, normal browser tree admission,
remaining external gestures, locale coverage and other still-partial ledger
cases remain open. Real native Microsoft/iCloud account tests and absent-device
tests are not inferred from Google/Dropbox results. No commit, push, production
replacement or release occurred in this continuation.
