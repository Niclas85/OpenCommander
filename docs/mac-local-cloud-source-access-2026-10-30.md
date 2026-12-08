# Local source access across cloud moves and restart — 30 October 2026

This continuation persists the selected local parent-directory reference with a cloud-move intent and its Undo record. It does not complete the Linux parity goal, migrate the remaining browser producers to the new scheduler, or certify every cloud/device/drag combination.

## Implemented behavior

- Capture the selected parent before staging or awaiting a conflict dialog. Persist its bookmark, physical path and directory device/inode in the private journal. Restore and hold its access until asynchronous verification, retention or Undo really ends. Catalyst uses the native bridge for security-scoped bookmark creation/resolution; resolution does not display a new permission dialog or mount a volume.
- Check the selected source fingerprint again after staging. Equal file contents do not authorize adopting a different source object. Parent replacement, symlink retarget, malformed grants and changed source identities refuse the operation.
- Retain the source through one held directory descriptor using exclusive rename. Verify it after rename and flush the directory. A detected change rolls back exclusively, preserving a newly created original rather than overwriting it. Reopening an already-retained source also flushes its checked parent before issuing Undo/completion.
- Persist the same access reference in cloud-move Undo. A denied grant refuses before remote Undo mutations. Grant data remains in private intent/History storage; admission uses the plan digest and path claims. Claims include the captured physical parent when it differs from the logical parent.
- An older initial move intent without a verified parent reference refuses before provider mutation and requests a new move. Existing retained recovery jobs keep their previous identity checks. The specific replanning reason survives persisted failure/reopen and is translated in all 20 supported languages. This is not completion of the older, broader localization backlog.

The directory descriptor protects the actual rename target against parent alias retargeting. This is not a claim of an atomic transaction across a remote provider and a local filesystem, nor a general filesystem compare-and-swap primitive. Interrupted jobs preserve their recovery evidence.

## Software evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `local-move-access-r6.log`: 11 groups, exit 0. Real Unicode bookmarks and a fresh executable process reopen the same own source; observed mode is `security-scoped-bookmark`. Injected revoked/substituted bookmark resolution, parent replacement with an identical hardlinked source, capture-time replacement, symlink retarget and streaming cancellation refuse safely. Additional actual rename tests cover an existing recovery collision, a source edit at the rename boundary, and parent-alias retarget with rollback preserving both sources.
- `local-move-access-checkpoint-r3.log`: 28 checkpoint groups plus 52 download groups, exit 0, against the final parent-flush implementation. Real Pending upload/replacement/local-move/Undo state machines run with an injected provider transport and own files. Includes private manifest mode 0600, invalid-grant Undo refusal before remote mutations, missing legacy source context, German persisted replanning failure, and equal-byte/different-inode selected-source substitution for both new upload and replacement. Actual owned-child SIGKILL recovery tests remain included. These are not live cloud transport tests.
- `local-access-history-r1.log`: 16 private History/store groups, exit 0, including owned-child SIGKILL at three persistence boundaries. This predates the final directory-flush addition, which does not modify the History store.
- `local-access-client-r1.log`: complete existing client/restart/kill harness, exit 0. It predates the final parent-flush addition; the final checkpoint suite covers that addition.
- `catalyst-local-move-access-r39.log`: TEST BUILD SUCCEEDED, exit 0. The separate clone was strictly ad-hoc signed after its generated filesystem extension was detached. `catalyst-local-move-access-r40.log` also finishes TEST BUILD SUCCEEDED, exit 0, with the final retained-parent flush. The regenerated extension is detached again and strict ad-hoc verification passes.
- `local-move-access-source-hashes-r1.json` pins the final source files and relevant test driver.

The fresh-process bookmark test runs with the existing permissions of this test executable. It does not certify a new sandbox/TCC grant or actual revocation through System Settings; revocation cases use injected resolution failures.

## Actual native mouse evidence

After computer control confirmed the Mac was unlocked, the stale test process was closed through its app menu and the r39 clone was launched by exact bundle path. Only the existing own fixture was used:
`/private/tmp/OpenCommander-MacUITest-A802354D-F678-49A8-8402-EC84C315C027`.

- `guarded-command-drag-r6.json`: actual Command drag of the 40-byte text file between panes. The original visible path disappears, the destination and retained source match an independently retained prior copy byte for byte, the completed card appears, and native Undo restores the exact original and removes the destination.
- `guarded-option-drag-r3.json`: actual Option drag after lifting the item copies exact bytes and preserves the original; native Undo removes the copy.
- `guarded-option-drag-r4.json`: the same Option gesture with the global Move switch explicitly enabled still copies, preserving both exact source/destination. Native Undo restores the empty target. The Move switch was returned to Copy afterwards.
- Earlier Option attempts r1/r2 did not produce an accepted transfer and one showed the own text preview. They are not passes. The guarded driver was adjusted to lift with plain movement before applying modifiers; the accepted Option evidence therefore covers modifier changes after lift, not holding Option before mouse-down.

The final r40 clone was launched successfully after strict signature verification. `remove-completed-native-r2.json` records an actual click on Remove all completed with three finished cards: all cards disappear, the button disables, the empty-state message appears without stale pagination, the saved local job list is empty, and the private History file is byte-for-byte unchanged. This is a three-card native case; the prior larger synthetic pagination coverage is not replaced by it.

The guards against covered/unrelated windows remain enabled. No personal files or cloud accounts were touched by these gestures. External Finder/application combinations, pre-held modifiers, cloud drags and hover/scroll are not inferred from these internal-pane passes.

## Remaining / installation

Browser-to-scheduler admission, complete provider shortcut/share authority, native backend concurrency and the remaining live cloud/device/external drag matrix are still open. Ledger aggregate counts remain 53 native_verified / 97 partial / 8 environment_required, complete=false. No production installation, new permissions, computer restart, commit, push or release occurred in this continuation.

Subsequent real Google regular-file browser admission and actual native pause/app-restart/resume/readback evidence: [mac-cloud-browser-admission-2026-10-30.md](mac-cloud-browser-admission-2026-10-30.md). This supersedes the earlier no-producer-admission limitation for that bounded path only.

Subsequent bounded real replacing-move/Undo after restart, offline completion cleanup and known single-file native metrics: [mac-cloud-replacement-undo-2026-10-30.md](mac-cloud-replacement-undo-2026-10-30.md). Native concurrency and remaining producer/provider coverage are still incomplete.
