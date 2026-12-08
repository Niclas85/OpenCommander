# Dropbox terminal authority and durable transfers — 30 October 2026

This follow-up extends the same durable transfer mechanism to supported flat Dropbox files. It does not certify all Dropbox behavior, live-account behavior, recursive transfers or full Linux parity. WebDAV remains excluded.

## Change

Dropbox storage roots now include the actual folder ID, or the explicitly selected namespace ID for a namespace root (which has no metadata folder ID). Terminal resolution proves the complete parent and existing shared-mount aliases first. It then resolves the final file/folder or confirms a specifically missing final name, rechecks an existing object by ID and path, and revalidates parent, shared catalog and account. Symlink metadata, export-only objects, missing/nonfolder parents, changed identities and unknown failures refuse admission.

The backend's parent/listing must agree with the API proof on actual parent ID, canonical terminal name, object ID, existence and kind. A switched item or case collision is not an empty target. The existing private configuration lease keeps refreshed credentials inside the bridge; the queue receives no token. Browser admission now supports eligible flat Dropbox uploads, downloads and cloud moves through the same durable queue used by Google Drive and OneDrive.

Dropbox API `get_metadata` returns file or folder metadata, supports ID lookups and reports a missing path separately from other errors; namespace context comes from `Dropbox-API-Path-Root`. See [Dropbox metadata documentation](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/get-metadata). The backend exposes Dropbox's object IDs directly; see [rclone Dropbox implementation](https://github.com/rclone/rclone/blob/master/backend/dropbox/dropbox.go).

## Evidence and limits

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `dropbox-terminal-authority-r5.log`: full storage-identity suite passed (exit 0), including new terminal file/folder/absence, root-namespace parent, mounted/direct shared alias, changed parent/file, changed path, symlink/export/deleted metadata, permission failure and target-appearance tests. Actual private lease terminal resolution preserves the refreshed account binding.
- `dropbox-queue-authority-r4.log`: 39 checkpoint groups and ten native Graph/factory groups passed (exit 0). The new Graph→Dropbox and Dropbox→Graph cases check both storage namespaces, four parent/leaf claims, exact staged bytes, progress totals, source retention and two-sided Undo. These use synthetic URLSession and local backend transport with owned test files; no live account was mutated.
- `dropbox-terminal-authority-r2.log` failed to compile because throwing expressions were placed in a nonthrowing test assertion; the fixture was corrected and r3/r5 passed. It is not counted as a pass.
- `dropbox-download-full-r6.log` and `catalyst-dropbox-queue-r54.log` were interrupted by ENOSPC. Their completed individual groups remain evidence, but neither full run is counted as passed. Follow-up repeat results are recorded separately.

The UI could not be live tested in this interval because the computer-control service reported a locked Mac despite the user's unlock report. The installed app was not replaced. Device-dependent NAS/Elements tests and the existing full-locale gate remain open.

## Repeat after reclaiming own test space

`dropbox-download-full-r7.log` completed with exit 0: 39 checkpoint groups, ten native Graph/provider groups and 52 download/publication groups. `catalyst-dropbox-queue-r55.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The r55 clone uses only the owned UI root; its generated NTFS extension was detached without registration. Production remains unchanged pending visible acceptance.

Cleanup archived and content-verified 383 completed owned download fixtures (1,613,523,976 source bytes) before removing their working copies. The archive manifest is `completed-download-fixtures-79c253de-d238-4d5a-bdde-6aa8ca5de8cd/manifest.json`. Each file hash and link was checked against the archive and rechecked in the unchanged source before removal. Earlier archive creation stopped at a hard-link verification limitation before any source removal; the verifier was corrected to verify hard-linked content. The project's regenerable Xcode diagnostic logs were also removed; acceptance reports and personal files were preserved.
