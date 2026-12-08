# Native tree chunk recovery, 31 October 2026

This continuation excludes WebDAV. Production Build29 and its NTFS extension
have not been replaced. Tests use only generated files, fake tokens and a
controlled HTTPS provider; they are not live Microsoft-account acceptance.

The new runner sends an actual 11 MiB file through OneDriveClient, the application
client factory, CloudTransferCheckpoints, CloudTransferQueue and durable History.
It verifies exact source/destination content, folder ownership and recoverable
Undo after pause, placeholder visibility, a missing cached hardlink, a lost final
reply and session expiration. Each fixture also contains a completed small file
and an empty directory, so tree counters must include previously completed work.

## Confirmed defects and corrections

The r154 baseline passes the data comparisons but fails its final assertions:
the saved tree display retained only 5 bytes instead of the acknowledged
3,276,805 bytes, and a completed upload with a lost final reply left one upload
session metadata file behind. That run is a failure, not acceptance evidence.

Large-file tree node checkpoints now persist bounded partial byte hints. These
are display-only: source fingerprints, server ranges, account/ancestor checks and
complete final ownership/content proof still govern every mutation and success.
The resumed display includes completed siblings and acknowledged fragment hints.
Session expiration may legitimately reset the large-file counter when the server
requires a fresh session; it does not reset completed siblings.

After verified completion the publisher validates the exact local session source
fingerprint and removes only matching private metadata. Removal claims the file
with an exclusive rename, revalidates its bytes and held store root, then unlinks
and fsyncs. Replacement/symlink races preserve foreign data. HistoryStoreTests
r157 passes 21 groups, including four new exact-removal/race groups.

The r156 run passes all five data/recovery/Undo cases and leaves no session JSON
after completion. It predates the actual process-death test.

The r158 actual child-process test then exposed a separate stale queue display:
the backend hint was durable but the queue index could still show an older
counter because queue progress writes are throttled. Its session/range recovery
was correct; its combined assertion failed on display recovery.

On loading an interrupted queued/running row, the queue can now request a local
backend display snapshot before emitting the paused row. The application adapter
reads exactly that job, checks its immutable intent digest and private store, and
performs no provider lookup. Invalid recovery fails only its own row. No worker
starts automatically, and no per-fragment queue-index fsync was added.

The r159 log passes all five scenarios and an actual own child SIGKILL after the
second server-accepted fragment, before the reply. A fresh process reopens the
same paused job, restores a deliberately removed cache hardlink to the same inode,
queries the existing session at 6,553,600 bytes and sends only remaining ranges.
It records one session, ranges [0, 3276800, 6553600, 9830400], initial/minimum
display 3,276,805 bytes, exact 11 MiB content, no remaining session JSON, one
History row after duplicate acknowledgement and exact recoverable folder Undo.

The upload worker also runs fresh account/path/private-payload checks before
session creation and before each fragment. A failed progress checkpoint prevents
the next fragment. This extends authority checks inside a large file rather than
only checking between files.

The final r161 run exits0 with all six scenarios plus the actual child SIGKILL.
Its added parent-substitution case renames the admitted target parent and creates
a different folder at the original path after the first accepted fragment. The
queue fails before sending a second fragment, creates no completion receipt and
preserves exact source bytes. After the test restores the original parent, the
same job resumes the same session at 3,276,800 bytes and completes with exact
content, durable History and recoverable Undo. No data is published into the
substitute folder.

The r162 queue regression exits0 (27 groups). The added recovery group reloads
an interrupted running row alongside a queued row with valid, throwing and
invalid counters. It checks zero binding/provider validation calls, zero new
workers, exactly one recovery read per row, unchanged immutable requests and
isolation of the failing row. The current native Graph regression also exits0
with 37 PASS lines. The r163 application-queue scaling regression exits0 with
unchanged counts: 9,304 requests/800 listing entries for 100 files and
18,404/1,600 for 200; this is simulated request scope, not live throughput.

## Limits

Logs are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`.
The native browser folder feature guard, live-account tests, external mouse tests,
remaining Linux acceptance cases and full locale inventory remain separate gates.
These tests do not establish complete Linux parity or approve production install.
Closed generated chunk fixtures were compressed and every archived file hash
verified before raw-fixture removal; the r160 manifest records the archives.

Subsequent r169 integrates new local-directory uploads into the ordinary native
OneDrive queue path. Directory replacement and other provider trees retain their
guards. Bounded actual mouse acceptance resumed after the Mac was unlocked; see
[native authentication and Finder continuation](mac-native-auth-and-finder-2026-10-31.md).
The historical guard statement above describes r159–r164, not this later UI change.
