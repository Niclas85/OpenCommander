# Cloud download destination identity across remount, 30 October 2026

Continuation of `mac-cloud-nas-publication-2026-10-30.md`. Installed production remains signed/stapled **1.3 Build29**. No new installation/release/commit/push, account change, personal deletion or computer restart. The last read-only device check has0 external physical devices and0 SMB mounts. No real network remount is claimed.

## Implementation

New PendingCloudDownload jobs on SMB persist a per-job destination anchor: a random nonce in a hidden, exclusively created regular file under the selected destination directory, plus the stable SMB mount source. The marker filename derives only from the job UUID. The file and its directory are fsynced; the private job manifest/container/root are also flushed before prepare returns. Non-network jobs retain the old behavior unless a synthetic test explicitly requests the anchor.

Validation opens the directory once and accesses the marker relative to that descriptor. For SMB the volume check comes from fstatfs on that same descriptor. It requires the correct volume, expected job/nonce bytes, regular file type, owner, private mode, one link, bounded exact length and agreement between opened and named marker. Missing/changed markers, links, a replacement directory or another volume are refused. Merely changing the legacy st_dev/st_ino fields no longer invalidates a new job with a valid anchor. Old jobs without an anchor retain their strict device/inode check; they are not silently upgraded.

CloudDownloadPublication uses anchored destination validation before engine creation, before actual worker resume, after local completion and before source retention via the existing Pending completeMove validation. Its real-SMB exclusive-engine selection cannot be turned off by the test override. The per-download marker is retired only as part of acknowledged cleanup; target-side engine/backup proofs remain for Undo. Cleanup is retryable if the marker/private inner job were already removed, and cannot remove a different marker. Cancelled/paused jobs retain their recovery marker with the pending checkpoint.

A preparation failure removes only this call's newly created marker/container. Container creation is exclusive; a pre-existing private-root blocker is preserved. The optional afterTargetAnchor checkpoint is nil in production and exists only for controlled filesystem-failure tests. Failure while creating a partial marker also attempts descriptor-identity-checked cleanup of that new file. A process death before the private intent is admitted may still leave an orphan ownership marker; automatic orphan/cancelled-checkpoint cleanup UI remains a separate outstanding lifecycle case, not a successful transfer.

NAS FileUndoRecord ownership now relies on the persisted exclusive engine plan/markers/content/portable metadata and backup proof, rather than additionally requiring the stale inode-dependent legacy destination digest. This does not weaken old records without the exclusive proof. A valid completed NAS copy therefore remains verifiable after ephemeral kernel identifiers change; wrong bytes/metadata/markers/plans still refuse Undo. The proof remains usable after downloaded private payload/anchor cleanup.

## Fresh evidence

`ntfs/NTFS3G/.build-native/acceptance-20261030/` retains:

- **`cloud-target-anchor-r5.log`, exit0:12 checkpoint groups plus52 download groups.** Synthetic cloud and own local fixtures. No real SMB remount.
- Eight destination-identity cases: stale Pending device/inode and NAS journal device numbers with valid proof; legacy stale identity; missing marker; changed marker; marker symlink; marker hardlink; wrong volume; replaced target directory. Only the proved stale-identity case completes. Others publish no target/receipt and preserve source; replacement directory stays empty.
- The successful stale-identity case mutates only the fixture's saved old kernel values, not request intent during execution. NAS resume refreshes the journal's mutable device field using its same-volume check. Exact output, one durable History entry, marker retirement, idempotent cleanup and persisted Undo with an intentionally stale inode-dependent snapshot are verified. Engine ownership/metadata proofs remain mandatory.
- A real prepare-failure fixture observes the newly created marker, then creates an owned regular-file blocker at the not-yet-created private journal root. Actual directory creation fails. Only the marker is cleaned; blocker/source bytes and all pre-existing data remain unchanged.
- All prior43 download cases remain: native/exclusive file/tree/conflict/Move cases, actual queue Pause, late task cancellation,16 actual child SIGKILL publication boundaries, three post-kill refusal cases, and four persisted NAS History Undo tamper/refusal cases.
- **`cloud-anchor-legacy-r1.log`, exit0:** full existing run-cloud-client-tests.sh,87 PASS lines including repeated fresh-process recovery/replacement/Undo cases and expected SIGKILL children. This is not87 distinct Linux ledger cases. That run precedes the final narrow device-bit-pattern/root-fsync refinement; the final52-group run covers anchored preparation/publication after those changes. No rerun of the unchanged legacy suite was substituted for actual network testing.
- **`catalyst-target-anchor-r12.log`: TEST BUILD SUCCEEDED.** Frozen packages, isolated test bundle ID, Build30; includes final device-bit-pattern comparison and private-root fsync. No native UI case runs during build-for-testing. The clone must be detached/re-signed before further visible launch. Production NTFS extension unchanged.

r1–r4 are intermediate runs and not additive coverage totals. In particular an early prepare-failure fixture was strengthened to observe actual marker creation before injecting the private-root obstruction; the final run verifies that phase rather than merely failing an earlier precondition.

## Remaining boundary

A real NAS disconnect/remount/server metadata/cache/restore sequence is untested without the NAS. Older unanchored jobs cannot prove a remount automatically. General cloud UI admission/cards, canonical cross-profile storage aliases, foreground mutation ownership, cancellation/orphan cleanup UX, full external drag-and-drop, localization and remaining Linux ledger cases remain open. The52-group model result does not make the full158-case acceptance complete. WebDAV remains excluded.
