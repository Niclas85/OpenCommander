# OneDrive queue authority and restartable transfers, 30 October 2026

This is bounded software evidence, not a declaration of complete Linux parity or a live-account acceptance pass. WebDAV remains excluded. The production application has not been replaced by these test builds.

## Implemented behavior

Native Microsoft Graph and configured OneDrive connections resolve terminal entries and their actual parent directory IDs. A missing child is accepted only for the explicit Graph `itemNotFound` response to a child-path lookup. Permission failures, unknown errors, switched drives/accounts, remote-item aliases, malformed identities and replaced parent directories fail closed. Configured backend identities must contain the matching drive and item IDs. Native journal paths are reconstructed from Graph ancestry rather than a listing name or session-local identifier.

Flat local uploads, replacing uploads and supported cloud moves can enter the durable queue with native OneDrive endpoints. Native worker clients have separate progress callbacks and retain the existing secure token store. Upload progress reports actual acknowledged data, not elapsed time; unknown tree totals remain indeterminate. Directory authority reads have bounded deadlines. Cancellation before source retention interrupts those reads and keeps the source. Cancellation after verified publication must preserve the durable completion receipt.

The follow-up change also admits supported flat online-to-local downloads to the durable publication queue. Conflict choices are recorded before downloading. Moves reserve both the source parent and terminal entry, and revalidate authority immediately before source retention. Existing recursive and unsupported-provider operations retain their guarded legacy path; they are not certified as equivalent by this report.

## Completed software evidence

Artifacts below are in `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `onedrive-terminal-authority-r4.log`: 44 identity/authority groups, including real URLSession handling of Graph missing-entry responses using controlled transport.
- `onedrive-native-entry-r2.log`: 36 native Graph entry/client groups with canonical paths, directory/account changes and refusal cases.
- `onedrive-queue-progress-cancel-r3.log`: 39 checkpoint groups and four native Graph queue groups, including cancellation during held authority reads.
- `onedrive-hybrid-queue-r4.log`: six actual native-client/factory groups. Controlled Graph-to-Google and Google-to-Graph moves verify exact bytes, both provider claims, staged-byte totals and two-sided Undo. These are synthetic transports and owned files, not live Google/Microsoft accounts.
- `onedrive-queue-client-regression-r1.log`: client/restart/replacement regression suite; its intentionally killed child is part of the crash test.
- `onedrive-queue-runtime-r1.log`: runtime, bounded output, cancellation, private configuration and sanitized provider-error groups; exit 0.
- `onedrive-queue-cards-r1.log`: four transfer-card groups, including 240 interleaved cards, removal/page clamping and durable History acknowledgement; exit 0.
- `catalyst-onedrive-queue-r52.log`: Mac Catalyst build succeeded. This build predates the online-to-local admission follow-up.

The initial `onedrive-download-admission-r5.log` is **not** a pass: the compiler detected a test source changing during compilation. Its replacement must complete against frozen sources before acceptance. The replacement `onedrive-native-download-r6.log` passed eight native-client groups. Running the same frozen executable as `onedrive-download-full-r6.log` completed with exit 0: 39 checkpoint groups, eight native Graph groups and 52 download/publication groups, including actual controlled child-process kills and safe recovery refusals. Native download copy and move both replaced an existing local file, reopened their completed queue record, then restored the previous destination and original cloud source through Undo. The final Catalyst build is tracked separately below when complete.

## Native UI and release limits

After the user reported unlocking the Mac, the computer-control service still returned “The Mac is locked and automatic unlock could not unlock it” on both exact-app selection and app inventory. No native click, drag, OneDrive sign-in or live transfer is claimed for this interval. No password, security approval or personal file was manipulated.

Remaining acceptance includes visible native OneDrive behavior, unsupported recursive/export/provider cases, external drag modifier/application combinations and the full locale gate. Elements and NAS were absent at the most recent device probe; earlier evidence has not been re-certified. The installed Build 29 remains unchanged pending the relevant acceptance checks.

## Final build for this interval

`catalyst-onedrive-download-r53.log` finished with `TEST BUILD SUCCEEDED` and exit 0. The separate r53 test clone was restored to the owned test root and its generated filesystem extension was detached without registration; ad-hoc deep strict signature verification passed. It was not launched because the final computer-control attempt still reported a locked Mac. The production app and its registered NTFS extension remain unchanged. `git diff --check` passed. Source hashes are in `onedrive-download-source-hashes-r53.json`.

Only the regenerable index of this project's test build and two never-launched superseded test builds (r51/r52) were removed to recover space. Cleanup manifests are retained; personal files were not deleted.
