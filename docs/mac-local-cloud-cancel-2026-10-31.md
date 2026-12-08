# Local-to-cloud Move cancellation, 31 October 2026

The previous goal turn made concrete progress: native OneDrive file-source
Cancel was reproduced/fixed, six focused groups and the full229-line checkpoint
run passed, and the rebuilt QA app was launched. Manual158-case parity remains
incomplete, WebDAV excluded. The prepared D1 drag fixture was unchanged because
both pointer mechanisms refused unavailable windows; that was not a drag pass.

## Reproduced defect and correction

r346 uses a real application transfer client factory/queue, a synthetic Dropbox
backend and generated local files. The upload is verified and the local source
has actually been renamed into its private recovery location. The backend then
holds the next metadata/list response; explicit Cancel previously marked the
job cancelled without a completion/Undo record. Early Cancel passes, the
retained case fails with observed exit1: `Late local-cloud Cancel discarded
completion or replayed upload`. No real account or personal source is touched.

The cancellation adapter now handles upload/replacement checkpoints with local
move intents. It reads only the upload's durable completion capability and
requires its exact current object to match the nested local retention intent.
It checks outer intent digest, source fingerprint/access binding, endpoint,
account, destination, replacement old content/identity, and current admitted
local/remote scopes. Native original targets use native IDs; supported path
providers require the saved original provider ID. Missing/unsafe proof fails
rather than acquiring ownership from identical bytes.

A new read-only completionOwnership accessor cannot invoke ordinary upload
resume. Newly written ordinary/native-flat upload receipts now use the same
private descriptor-bound fsynced600 store as typed/native-directory/provider
receipts. Legacy public-permission receipts are not silently granted new Cancel
recovery authority. The local retention engine accepts allowRetention=false:
if the retained object disappears, cancellation recovery cannot start a new
source rename. It still verifies parent device/inode, physical scoped access,
retained fingerprint and remote destination ownership/content before returning
Undo. The adapter rechecks final authority and publishes the usual durable
queue/History result. No cancellation reconciler uploads or changes a provider.

## Observed evidence

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r346 terminal97897: early Cancel passes, retained baseline fails, exit1.
- r347 terminal5829: eight focused groups exit0. Early/committed/foreign-retained/
  foreign-target, each with new/replacing remote target. Same-byte substitutes
  keep a failed durable recovery marker/reservations, queue reopen contacts no
  provider automatically, restoring the generated original plus explicit retry
  succeeds without repeating upload. Exact two-sided Undo is then executed after
  History acknowledgement and journal cleanup.
- r348 terminal25189: full current-source237 PASS lines including summaries,
  no FAIL lines, observed exit0. This includes prior native/path-provider Cancel,
  identity/progress/History regressions, actual owned subprocess-loss tests and
  all52 download cases. The eight new local Cancel cases themselves simulate a
  held/lost response, not a new real provider or SIGKILL acceptance claim.
- r349 independent cloud-client/restart runner is started after the final
  replacement-identity guard; its observed terminal result is recorded later.

The new focused transport is Dropbox-style. Live accounts and the full native
OneDrive local-source/typed-folder cancellation matrix remain separate checks;
shared code and broad regressions are not mislabeled as those complete cases.
The running r342 QA predates this correction. A new QA output directory is used
for its successor; the running bundle and production Build29 are not overwritten.

A fresh read-only hardware probe finds no volume named Elements and no SMB
mount. Connection to192.168.0.22:445 times out/refuses (terminal16254 exit1);
no physical NTFS/NAS write pass is inferred. No machine restart or personal
file deletion occurred. The visible-window question from the prior turn remains
pending; meaningful independent software work continues.

r349 terminal54696 completed the independent cloud-client/restart suite with
observed exit0 and92 PASS lines including summaries. The first new QA output
build r350 failed with actual ApplicationServices PCM ENOSPC, terminal28085
exit65; it is not a pass. Verified own-artifact cleanup is captured in r351
and r352-r358 manifests. In particular r358 archives62 completed pause fixtures
after verifying their synthetic account/source path, completed queue and exact
known4MiB repeated-byte source/target hashes, then full archive/raw manifest.
Raw780506744 logical bytes become1036939 compressed bytes; actual free space
is assessed separately because APFS sharing affects physical savings.

r359 repeated build-for-testing completes with observed exit0, terminal10783.
Batching is disabled. The requested -j1 is followed by Xcode's -j10 in observed
driver lines, so strict one-frontend concurrency is not claimed. The new QA
filesystem extension is detached and ad-hoc deep/strict signature verification
succeeds. r360 records current source/executable/debug-dylib hashes. Candidate
ui-20261031-r350 is unlaunched/unregistered; running r194 and production remain
unchanged. The saved fixture resource is now under closed-qa-packages-r356;
old closed r94/r103/savepanel/mac-acceptance packages are archived, not live.
The current full237-line CLI runner bvrNn6 remains executable; older CLI test
program bytes are preserved in SHA256-verified gzip archives.
