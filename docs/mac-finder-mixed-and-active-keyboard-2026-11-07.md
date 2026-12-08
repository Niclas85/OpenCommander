# Finder mixed modifiers and active-operation keyboard acceptance

## Finder to OpenCommander

Signed Mac Catalyst QA build 160, 7 November 2026. Selected a 38-byte own file and a nonempty own folder containing a 40-byte file together in Finder. The guarded authorized mouse driver held the modifier before mouse-down, then dragged the selection into the separate empty local destination pane.

Command with the global Copy toggle moved both sources. Option with the global Move toggle copied both sources. Each single gesture admitted two jobs, all completed at 100%. Independent reads verified the complete expected bytes and SHA-256 for both target files, with original source names absent for Move and retained for Copy. Native per-job Undo restored the originals and removed both public destination names after each verification. Restored the prior Finder test folder and its original window frame, QA pane paths, Copy mode and Safari window. No personal files were used.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/finder-mixed-r1221.json` and scoped driver logs in that directory. This extends FILE-03 for the mixed pre-held Finder case; other external/cloud combinations and independently captured moving drag ghost remain separate.

## Navigation under an active operation

Relaunched the same QA build with its existing DEBUG synthetic preview transport and an owned HoldPreviewDownload marker. This transport does not access an actual cloud account. Started Proof.txt preview in the left pane and observed CloudTransferProgress while its response remained held.

Tab activated the other local pane. Option-Up navigated Child to its parent, Option-Left returned to Child, and Option-Right returned to the parent. Each resulting accessibility observation still contained the active progress indicator.

The first held request later hit the preview stall deadline before the subsequent text-edit and help checks. Those observations were not counted as evidence under an active operation. Started a new held request and verified the following with active progress present before and after each sequence:

- While editing the right path field, all three Option navigation aliases preserved its value and text focus.
- F1 opened the handbook, Escape closed it, and the original operation remained active.
- Command-comma opened Settings / Locations, Escape closed it, and the original operation remained active.

Used the native Cancel button. The status reported cancellation and independent filesystem inspection confirmed the private staged file and parent directory were removed. Removed the exact own hold marker, quit normally and relaunched without synthetic transport flags. The original local pane paths and Copy mode were visibly restored. Production remained unchanged.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/keyboard-active-r1222.json`. This adds active-operation evidence to PROP-05, PROP-07 and JOB-06. It is not a live provider outage or a measured latency/large-data run. The complete original display/provider matrix remains incomplete; WebDAV remains excluded.
