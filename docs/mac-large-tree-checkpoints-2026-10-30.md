# Large directory checkpoints, 30 October 2026

The unchanged r98 native memory test completed successfully (session 90796,
exit 0): 12,000 Unicode-path files of 16,384 bytes were copied, followed by
independent complete recursive source/destination content proofs. Peak measured
physical footprint was 194 MiB, below the 512 MiB ceiling. The separate sparse
512 MiB test read the full file twice, with 8,192+ progress checkpoints and
matching proofs; peak was 2 MiB, below 192 MiB.

The tree run took 1129.152 seconds in the default unoptimized Swift test build.
A one-second sample identified repeated whole-journal JSON encoding in the
per-entry checkpoint path. This timing is not an installed Release-app benchmark.
The baseline binary/source hashes and log are retained under
`ntfs/NTFS3G/.build-native/acceptance-20261030` as `tree-memory-source-hashes-r98.json`,
`tree-memory-current-r98.log` and `tree-memory-stack-r98.txt`.

## Correction and compatibility

New version-2 directory transactions save each changed entry in its own private,
atomic, fsynced checkpoint. The root source proof and full entry manifest are
saved initially and at phase transitions, rather than several times per file.
No per-file durability boundary was removed. Readers hydrate entry checkpoints
and verify their transaction UUID, numeric index and immutable path/kind/size.
Malformed, publicly readable, foreign, symbolic-link and hardlinked checkpoints
are refused. Uncommitted atomic-write temporaries never supersede saved state.

Version-1 transactions retain their existing format and full-journal saves;
there is no automatic migration. An older app cannot resume new version-2 work.
Retained staging data must not be discarded on a failed resume.

The native directory regression passed ten groups, including pause/resume,
changed output/source rejection, hidden files/Unicode/symlinks, replacement
rollback, moves and Undo. Added checks execute a separate child process,
terminate it with SIGKILL after a committed entry, and verify fresh-process
checkpoint inspection, exact-byte completion and verified Undo. Corrupt,
foreign, path-substituted, public, symlink and hardlink checkpoints are rejected.
Legacy version-1 resume also passed. Log: `tree-checkpoint-crash-regression-r99.log`.
The transfer queue regression also returned exit 0.

The comparable default-unoptimized 12,000-file test returned exit 0: 171.987
seconds, peak 214 MiB, all files and the complete recursive content proof match.
This measured run was about 6.6 times faster than r98; it used an APFS clone of
the original test source and ran alongside regression compilations, so it is
not an isolated Release-throughput benchmark. Inputs/hashes and results are in
`tree-checkpoint-performance-inputs-r99.json` and
`tree-checkpoint-performance-result-r99.json`. The unchanged manifest assertion
in the controlled-kill regression independently checks that per-entry updates
no longer rewrite the full manifest.

The queue regression returned exit 0 (38 PASS log lines), as did the broader
cloud checkpoint runner (117 PASS log lines, including summary lines and
controlled child-process interruptions; these are not 117 manual acceptance
cases). The final directory regression after the NTFS adjustment returned exit
0 with all ten groups still passing.

An actual isolated FSKit NTFS run first reproduced `invalidJournal`: the
installed driver synthesizes 0644 files and 0755 directories and does not
persist chmod. The corrected policy matches the existing NAS recovery policy:
require the current owner and no group/other write bits; permit the synthesized
read/execute mask only for actual `ntfs`, `openntfs` or `openntfs2` filesystems.
APFS checkpoints with public modes remain rejected. The driver has not gained
POSIX confidentiality, and the app must not describe these NTFS staging folders
as inaccessible to other readers.

The fresh-image NTFS test then passed Foundation and durable file/tree copies,
mid-file pause, full detach/reattach with changed mount-session UUID/device,
version-2 tree resume with exact recursive contents, and verified tree Undo.
The source stays intact and the destination remains unpublished while paused.
The normal-user runner returned exit 0 and detached both image mount sessions.
Log: `tree-ntfs-remount-r102.log`. Physical Elements, automatic remount and damaged
or hibernated real media were not exercised. An intermediate r101 attempt failed
to compile its newly added test assertion; r102 corrected the missing `try` and
executed the complete test. The r99 permission failure and r101 compiler log
are retained rather than counted as passes.

Completed large-tree fixtures were archived only after checking no open files.
Every archived regular file hash, full path set, owner and permission mode was
verified against the original before removing those exact owned UUID fixtures.
The archive manifests and logs remain available. The already completed two-hour r70 cloud endurance
test predates this change and does not cover it.

## Visible acceptance remains separate

After the user reported the Mac unlocked, CUA still explicitly reported a locked
Mac. The separately authorized mouse driver's read-only inspection independently
returned `FRONT_APP com.apple.loginwindow`. No input was sent to that screen.
The native drag/hover/modifier acceptance was not completed, and neither the
production installation nor the active test app was replaced in this step.

## Final archive ordering and Mac build

Review also added explicit fsync of both directories after archiving a completed
child journal and before clearing its saved path. This preserves the directory
rename ordering instead of relying on a later unrelated checkpoint flush. The
current native directory suite and actual NTFS detach/reattach suite both
returned exit0 (`tree-archive-sync-regression-r104.log`,
`tree-ntfs-archive-sync-r104.log`). This is not a simulated power-loss claim.

The local-completion runner passed14 groups, and the coordinated-queue runner
passed9 groups, using current production classes with owned fixtures and injected
cloud transport (`tree-local-completion-r104.log`,
`tree-coordinated-queue-r104.log`). These cover receipt/History-before-card-removal,
exactly-once completion and path reservation/capacity races, not visible mouse
acceptance.

Mac Catalyst build-for-testing returned exit0. The separate Build30 test clone
in `ui-20261030-r103/Products/OpenCommander.app` contains the final archive-ordering
change. Its bundled filesystem extension was detached before ad-hoc signing;
deep/strict signature verification passed. The isolated UI-root resource was
restored from the previous never-launched clone. No extension was registered,
no filesystem consent changed, and the new clone was not launched or installed.
Receipt: `catalyst-test-clone-r104.json`; build log:
`catalyst-tree-archive-sync-r104.log`. Production remains Build29.

A fresh CUA inventory after the build again explicitly reported a locked Mac.
The existing Google-connection rebind and visible external drag tests therefore
remain outstanding. Full Linux acceptance is still incomplete.

## Final current-source performance repeat

The final source, including both archive-directory fsyncs and the NTFS mode
policy, completed the same12,000-file proof in152.336 seconds with a200MiB peak;
exit0. This is about7.4 times faster than the1129.152-second unchanged baseline,
under the stated unoptimized native-test conditions, not a Release-app speed
guarantee. The source was restored from the verified original owned archive;
all12,000 payloads were checked before the run. Complete input/source hashes,
log and terminal result are `tree-archive-sync-performance-inputs-r104.json`,
`tree-archive-sync-performance-r104.log` and
`tree-archive-sync-performance-result-r104.json`. That source hash matches the
prepared Build30 test clone.
