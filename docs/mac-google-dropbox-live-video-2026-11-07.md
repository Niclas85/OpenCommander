# Real Google Drive and Dropbox video preview

7 November 2026, existing isolated signed Catalyst QA167, no synthetic transport flags. Used only the same own 413,381-byte/40-second colour-bar video described in `mac-onedrive-live-video-2026-11-07.md`. Its original SHA-256 remains a75f1a15bf06bf540def03c2746eca32ea4cf8ba9829ad4d1ff6e746641bf84e.

## Upload and live playback

- Direct Dropbox: native F5 upload, actual durable queue job70819D4B-0E58-4903-B74B-D3375481C0B8. It transferred all bytes then visibly stayed at99% while verifying, before completion. Durable state confirms completed,413381bytes,1/1files,no failure; active elapsed102.66092008328997s. Preview began only after completion.
- Direct Google Drive: separate native F5 upload, actual queue job0F341039-539F-4B38-965F-2000308C58C5. Durable state confirms completed,413381bytes,1/1files,no failure; active elapsed99.19324279169086s. These durations include provider publication/verification work, not just data transfer, and are not throughput or UI-latency measurements. The two uploads were not proven to overlap.
- Each provider was opened in its own pane. Filtered to the unique own file, selected it and used Space. Both showed Downloading file spinner, then active AVPlayer playback and position controls. Numeric preview percentages were not captured.
- Dropbox native Pause at37.24991s and Skip Backward to22.2482s; Google Pause at37.31866s and Skip Backward to22.31695s. Both retained paused control state after seeking. Actual Google video screenshot showed the known bars/timecode at22.300s.
- While each player was open, independently hashed the exact own movie opened by the QA process. Both matched the full original SHA-256. Native Close removed each exact temporary file.

## Undo and foreground interaction

Native Undo for the latest Google upload completed, and the exact right-pane filter showed no matches. Native Undo for the preceding Dropbox upload completed, and the exact left-pane filter also showed no matches. No personal files or unrelated history entries were changed. Original source hash remains exact; cleared both filters, returned both panes to original local paths.

During Dropbox Undo, the actual foreground progress was active when the transfer Help button opened the handbook with working Close. On closing Help the operation had completed successfully. The intended Settings check was therefore not executed during an active operation and is explicitly excluded. This is functional help interaction during a real cloud operation, not a measured UI-latency or D2 acceptance.

## Remaining scope

Together with r1232/33, real video download/playback/pause/seek/temporary cleanup now has individual evidence for OneDrive, Google Drive and Dropbox. Direct iCloud is unconfigured, and full D3 image/audio/error/limit/stall sequences remain separate. MEDIA-04 and the wider matrices remain partial; do not turn this small-video evidence into complete per-provider acceptance. Production was not replaced, no computer restart.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/live-peer-video-r1234.json`, the isolated queue's two named job records, and recorded native UI observations in this run.
