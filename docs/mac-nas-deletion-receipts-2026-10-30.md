# NAS, deletion and durable completion receipts, 30 October 2026

Development Build30/r27 only. Installed signed Build29 is unchanged. WebDAV is excluded; overall Linux acceptance remains incomplete.

## Changes

NAS-exclusive replacement journals save the previous destination metadata before mutation. Publication receipts verify content, portable metadata, target ownership and, for moves, the retained source quarantine before and after capture. Undo binds the original backup and quarantine. Old replacement journals without sufficient original metadata do not acquire newly trusted destructive Undo from the current backup.

Every new queued deletion captures its file, directory or symbolic-link proof before mutation. The immutable completion record is checked against recovery/Trash before completion. Root no longer creates late asynchronous Undo snapshots for NAS or deletion. Legacy completed jobs without receipts produce deterministic audit-only History, with no destructive Undo. Completed cards require durable History acknowledgement before removal.

Idle as well as parallel Mac deletions use the queue. A media deletion batch reports success exactly once, only after every admitted job has completed and History is durable. Failed admission, pause, cancellation and failure do not report success.

## Executed checks

Artifacts are beneath `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `local-completion-batch-r9.log`: 14 groups, exit0; immutable file/tree/NAS/deletion receipts, replacement/move Undo, metadata/content mutation refusal, deterministic legacy audit and admission/batch completion contracts. NAS engine fixtures run on owned APFS directories, not a physical SMB share.
- `receipt-nas-delete-queue-r2.log`: 38 PASS lines, exit0.
- `receipt-deletion-crash-r1.log`: six actual OS Trash child-process SIGKILL cases, file/directory/symlink receipt windows and reused-source protection, exit0.
- `receipt-nas-cloud-regression-r1.log`: 13 checkpoint and 52 download groups, exit0; owned fixtures and synthetic transports, not live providers.
- `nas-delete-coordinator-r2.log`: nine groups; `nas-delete-cards-r2.log`: four groups, both exit0.
- `catalyst-nas-delete-completion-r26.log` and `catalyst-nas-delete-batch-r27.log`: Catalyst test builds succeeded.

## Visible native acceptance

`delete-completion-cua-r1.json`: selected owned 44-byte file, confirmed deletion to private recovery, checked exact queued receipt and History, removed completed cards, quit/relaunched the test app, then targeted Undo restored exact bytes. History dedup and an unrelated deliberately edited test destination remained intact.

`media-delete-cua-r1.json`: explicit Preview opened an owned 8×8 PNG. Gallery Move to Trash completed through the queue and closed the viewer. The exact own Trash entry and History matched the receipt; removing completed cards preserved History. Targeted Undo restored the exact PNG hash and removed only that own Trash entry.

An attempted synthetic Command-Y under the Swiss German keyboard layout invoked Undo of an earlier own test copy. This is recorded as a keyboard transport mismatch, not shortcut acceptance or a proven application defect. Explicit Preview was used afterward; no personal files were affected.

`guarded-native-drag-r2.json`: actual plain mouse drag copied the owned 40-byte text file between panes; source remained, destination bytes and committed History matched. Command-drag is still unaccepted: r3 was refused before input because TextEdit covered the source; r4 and r5 were refused because Codex covered both endpoints. Guarding was retained and no mouse events were sent. Modifier, external-program, hover/scroll and cloud combinations remain open.

## Cleanup and limits

Only 132 roots from successfully completed own cloud-fixture runs were archived, inventory/hash checked, then removed (about 505 MiB logical data). Manifest: `completed-cloud-fixtures-receipt-cleanup-5baf0b06-826f-4445-8ded-f92ce094ec58/manifest.json`. An initial archive implementation failed before deleting originals and was corrected. No personal files or other projects were removed.

No physical NAS or NTFS device was present for this continuation. This is not live SMB/remount/Elements acceptance. Production cloud queue admission, canonical storage identities, additional Linux parity cases and the full endurance run remain open. No production installation, commit, push or release is claimed by this report.

## Later bounded setup/localization follow-up

Build30/r28 separates the iCloud.com website helper from connection controls and labels it explicitly as no app connection (English/German). `catalyst-icloud-setup-r28.log` builds successfully; `icloud-setup-cua-r1.json` records actual Settings → Add location → iCloud wizard presentation and cancellation. No login or website request was started. Existing saved locations already route to the active file pane rather than starting another wizard.

All 20 Android locales now provide translated haenggi.vip link and browser-error strings. The initial focused check detected that five older locales also lacked explicit translations; these were added, then `android-link-locales-r2.log` passed complete effective keys/placeholders and link strings. `full-localization-gate-r2.log` still fails on the existing iOS dictionary omissions; it is not reported as a pass. The Swift duplicate-key gate passed (27 dictionaries).

The Android resource compiler (`android-link-aapt2-r1.log`) accepted all 18 modified locale XML resources; this is not a full Android app build. Existing exact-source Android translations supplied 78 previously missing iOS JSON entries across 13 languages; mapping and placeholder checks passed (`shared-translations-r1.json`, `shared-translations-check-r1.log`). No English filler or weakened full gate was used. Approximately 308 further keys per newer iOS locale remain missing; the full language gate is still incomplete.

Subsequent bounded local cloud-source access and actual internal-pane modifier-drag evidence: [mac-local-cloud-source-access-2026-10-30.md](mac-local-cloud-source-access-2026-10-30.md). Aggregate completion is unchanged.
