# Real OneDrive video preview

7 November 2026, isolated QA166 then QA167. Copied only an existing synthetic 40-second test video (colour bars and timecode) into a new own local fixture; 413,381 bytes, SHA-256 `a75f1a15bf06bf540def03c2746eca32ea4cf8ba9829ad4d1ff6e746641bf84e`. No personal media was opened.

## Native live sequence

- Used the two panes and F5 to upload `OpenCommander-VideoQA-r1232-55F01A949437.mp4` to the real native OneDrive root. The queue completed at100%; the actual remote listing contained the new unique file.
- Filtered to that exact file, selected it and pressed Space. Observed the live preview loading spinner, then the AVPlayer colour-bar/timecode image and working player controls.
- Pause stopped at26.45583seconds. The native fifteen-second backward control changed the paused position to11.45411seconds. This is a real provider download and native player interaction, not the earlier controlled transport fixture.
- Read only the own movie opened by the QA process: its full SHA-256 matched the recorded original. Closed the viewer; its own downloaded temporary file disappeared, source hash unchanged.

## Loading-label fix and acceptance

The accessible spinner was misleadingly named Loading image for an online video. Online previews now use the existing localized Downloading file label. Local videos use the generic Preview label rather than an image-specific label. Image loading retains its image label. No new resource or translation fallback was introduced.

Catalyst QA167 build and isolated signature passed. The unchanged full localization gate passed20languages/131Android/604iOSkeys. After normal QA quit and relaunch, the real OneDrive file was still accessible without another login. Opened its preview again: the actual AX spinner now read Downloading file, followed by native playing controls and14.67171seconds on the timeline. Closed normally.

Used the app's Undo for this latest owned upload after that restart. It completed with1action undone and the exact remote filter showed no matches. Cleared the filter, returned to local panes and restored original paths. The original local hash is unchanged and no named own preview downloads remain.

## Scope

This adds real OneDrive loading, playback, pause, seek, close/temporary cleanup and durable upload Undo evidence. The small live video did not leave a quantitative percentage visible long enough to record; only the loading spinner was observed. Google Drive, Dropbox, direct iCloud and the complete D3/provider limit/stall matrix remain separate open acceptance. No full MEDIA-04 or TRASH-05 promotion, no production replacement and no computer restart.

Evidence in `ntfs/NTFS3G/.build-native/acceptance-20261030`: `live-video-r1232.json`, `build-video-label-r1233.log`, `localization-video-r1233.log`, `native-video-label-r1233.log`; upload job7262CD5B-F92D-4BDD-8E47-A0A8CAF4B6E8 remains recorded in the isolated QA queue.
