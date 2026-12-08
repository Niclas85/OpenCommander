# iCloud Drive file-provider video hydration

7 November 2026, signed isolated Catalyst QA167. Uses the macOS iCloud Drive folder, not a direct iCloud online profile or a new Apple login. Only a new own UUID test folder and the synthetic video were changed.

## Actual native sequence

- Opened the own source and a new empty iCloud Drive test directory in the two panes. Selected the 413,381-byte synthetic colour-bar MP4 and F5 copied it. Native status reported1item copied. Full destination SHA-256 matched the original a75f1a15bf06bf540def03c2746eca32ea4cf8ba9829ad4d1ff6e746641bf84e.
- A Foundation resource query reported ubiquitous=true, uploaded=true, Current, no upload/download errors. Rechecked that state, then used FileManager.evictUbiquitousItem only for the exact own test file. It reported uploaded=true and NotDownloaded. No cloud deletion occurred.
- Without reading the evicted file through a helper, selected it in the right app pane and pressed Space. Native preview showed its Preview loading indicator, then AVPlayer playing controls and advancing position.
- Pause stopped at25.89206s. Native Skip Forward advanced to40s, correctly clamped at the duration. A later additional backward-control attempt found auto-hidden controls and performed no action; it adds no acceptance. No iCloud movie screenshot was captured, so visual pixel/motif acceptance is not claimed from this run.
- Only after native preview had hydrated/played the file, queried its provider status again: Current, uploaded=true, no errors. Exact full hash matched. The QA process had the own iCloud movie open; that open movie also matched the original hash.
- Closed the viewer; native Undo completed1action undone, the right pane became empty, and an independent check found the public target absent. All captured movie descriptors were released and the local original source hash stayed exact. The new empty test folder is retained; no unrelated files were deleted.
- Restored both original local pane paths. No production replacement and no computer restart.

This extends MEDIA-04/06 and copy Undo evidence for macOS iCloud file-provider hydration. It does not configure or certify direct iCloud login, a quantitative download percentage, the full D3 media/error/limit matrix, or every provider/account mode. Full case statuses remain partial. The earlier r1177 text-file rounding regression remains a separate recorded case; this successful video Undo does not prove that old retained record has been replayed.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/icloud-video-r1235.json`; bounded metadata-only helper `icloud-video-state-r1235.swift` and its compiled executable in the same evidence directory; native UI observations in this run.
