# Installed regular Build30 with NTFS

## Actual installation and current recheck

The full regular Release Build30 was built, Developer-ID signed and Apple-notarized on7November2026, then installed at `/Applications/OpenCommander.app`. This report completes the documentation interrupted after the actual post-install UI tests. A fresh10November read confirms Build30's executable still matches the recorded installation hash, and the full distribution gate passes again.

The app retains the regular host identity and stable NTFSModuleV2 identity, writable engine condition and permanent-authorization helper. Both existing distribution profiles authorize the exact IDs/certificate. Hardened signatures, stapled ticket and Gatekeeper validation passed. Apple Accepted submission89270a67-6f83-42e6-82d4-66492008d7ae. No private notarization key, account rclone configuration or QA-root marker was found in the app bundle.

Before replacement, confirmed no queue work and cancelled only the observed waiting read-only OneDrive file-opening attempt, then quit the old app normally. Privately backed up Build29,88MiB app data and preferences; both ZIP archives tested readable. Backup path is recorded in install-b30-r1238.json; archives/preferences are0600 and enclosing directory0700. Installed by staging/validating the new app and retaining the old app for rollback. Preferences were byte-identical before first launch. No computer reboot.

## Relevant actual checks

- Current OneDrive component runner: exit0,90PASSgroups,noFAIL. These are component groups, not90original manual cases.
- Current NTFS image engine runner: exit0, including write errors, pagination, persistence, readonly/no-write and hibernation write refusal.
- Existing production Google Drive and Dropbox profiles: fresh read-only listings, no new login. Direct iCloud remains unconfigured.
- Installed regular app: OneDrive authorization survived update. An own63-byte Unicode test file was uploaded through F5 and completed100%. Space rendered its exact UTF-8 content. F5 copied it back; independent full SHA-256 matched source85fec05cf3c85714f51edce3ac620c7e3b7f8e6361d1bbbad6328716f0555e68.
- Guarded the latest History records as the two own test operations before using Undo. Native Undo removed the own local readback, then the own online upload. Exact online filter had no matches, original own source stayed exact. No personal-document content was read or changed for these tests. Restored Desktop and the user's OneDrive Dokumente view and cleared the filter.
- Regular quit and a fresh installed-app process restored OneDrive Dokumente and its four original rows after loading, without another login. Saved public cloud connection-record bytes remained identical to the pre-update backup.
- Installed FSKit driver: test runner exited0 on a new64MiB own image. Actual APFS→NTFS file/tree copies, detach/offline retry, same-image remount, exact resumed file/tree data, deferred cancellation and Undo passed. The image was ejected. No physical Elements/NAS evidence is implied.

## Scope

The user reported OneDrive working again before installation. No root cause or permanent cure for that transient old-version report is claimed. The installed update now includes the tested current corrections, but does not mean the complete158-case parity objective is achieved. WebDAV remains excluded;59partial and7environment-required cases remain alongside92native-verified cases. Physical devices, personal-login cases and remaining software/manual matrices remain open.

Evidence under `ntfs/NTFS3G/.build-native/acceptance-20261030`: production-b30-r1238.log, production-sign-b30-r1238.log, production-onedrive-r1238.log, production-ntfs-engine-r1238.log, production-live-cloud-r1238.log, notary-b30-r1238.json, distribution-b30-r1238.log, installed-ntfs-b30-r1238.log, install-b30-r1238.json, install-fixture-b30-r1238.json and installed-distribution-recheck-r1239.log.

A fresh fetch of codex/linux-desktop on10November still resolves4f8a05db4085697646bb1a543f1fc9591d18f62e, zero newer commits relative to the pinned baseline; reference scope was not silently changed.
