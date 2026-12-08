# Restartable native cross-cloud directory copies, 31 October 2026

Continuation toward Linux parity, WebDAV excluded. New directory copies into
native OneDrive now use `PendingCrossCloudMove` with an explicitly read-only
source version format and typed target publication/replacement. The normal
browser folder copy path (paste/F5/drop receive path) selects this protocol in
the foreground. Recursive queue admission/progress remains separate work.

## Read-only source capability

`CommanderReadOnlySnapshot` records relative names, kinds, advertised revisions,
sizes and available provider IDs in a domain-separated metadata digest map.
Native OneDrive IDs are actual provider IDs; path-backed clients use provider
IDs when their listing reports them. This is a copy-coherence proof, never a
capability to delete/retain an original native Google object.

The version format is optional for legacy compatibility and explicitly bound
to new read-only directory-copy jobs and their nested downloads. Unknown mode,
missing mode and changed move role refuse. `PendingCloudDownload.completeMove`
rejects any copy-version-format job, including an attempted changed `move` flag,
before source retirement. Existing destructive `remoteSnapshot` semantics and
Google native-document original protections remain unchanged.

Strict fresh tree listings supply child revision metadata. Re-listing a parent
for every child is avoided; a missing row revision may fetch metadata, and the
root is checked before/after each complete capture. Entire maps are compared
around the actual export-aware download. Source/target account identities are
pinned before snapshot capture and checked again before the outer job is saved.
Limits bound depth, count and metadata/path lengths; folded duplicate child
names refuse before native publication.

A completed private payload records exact exported/copied bytes. Once frozen,
outer copy recovery verifies its saved role/version/account/path/content and
local bytes; later source edits/removal do not erase that historical copy. The
source is never retained or changed. New and replacing typed publication paths
keep their target capabilities in History. After History is saved, journal
cleanup does not remove the persisted Undo capability. Undo retains the native
copy under its nonce and restores an old target where applicable.

A nil native parent explicitly means the signed-in drive root. Executors resolve
that root to its actual ID, including replay of an older nil-parent job, so the
outer capability compares the real parent rather than nil versus a provider ID.
This applies to the existing native directory move path too.

## Actual evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`. Tests use own
files, actual client/SDK code and a controlled provider; no live Google/OneDrive
account, personal data or new login is used.

- r248 runtime baseline exits1: folder-copy prepare is unsupported.
- r249 exits0 for six copy scenarios: new copy, replacing copy, complete private
  download followed by source removal, replacing copy after source revision,
  Google native-style unknown-size export, and changed export refusal/retry.
- r250 exits0 for all six, additionally refusing changed copy/move role, missing
  or unknown version format and promotion of a Google export download into a
  move capability. Source mutations remain zero. The normal browser path is
  integrated at this point.
- r251 exits0 for the preceding native cross-directory groups and seven copies,
  adding a copy directly to drive root and requiring its actual parent ID.
- r252 exits0 for all preceding groups plus100/200-file snapshot read checks:
  complete revision maps need3 listing requests in both widths. This measures
  snapshot metadata work, not complete transfer throughput or20k live uploads.

Copy interruption is at the explicit completed-download checkpoint in a cancelled
child Task, followed by independent client/job reopen. That is not a process-kill
copy boundary. A separate replacing-move SIGKILL group remains green in the same
runner. The Google export transport uses generated representative export bytes;
this is protocol/source-protection coverage, not live native document creation.

Each successful copy verifies exact original copy bytes, a read-only source,
independent History reopen, complete target-journal cleanup and typed Undo.
Source absence or later revision remains unchanged after Undo. A replacing copy
restores the exact old native destination and retains the entire new tree.

## Remaining acceptance

Full recursive queue admission/progress/recovery, actual copy process-loss
boundaries, stable path-backed source identity and original-preserving Google
native moves remain open. Download metadata coherence uses advertised provider
revisions; it is not a filesystem-wide atomic source snapshot. Existing generic
source download traversal performance is separate from the measured metadata
capture. Remaining manual Linux/locale/provider cases, visible mouse tests and
live account/device-dependent checks also remain open. Backend counts do not
promote whole manual158-case statuses. Production installation/release remains
gated on relevant acceptance.

The final r253 default checkpoint/download runner reuses the r252 executable
and exits0 with180 PASS lines including summary lines; r254 broader cloud-
client/restart runner exits0 with91 PASS lines. Those aggregate backend counts
are not180 completed manual acceptance cases. Read-only snapshot width checks
remain3 listing requests for100 and200 entries; actual source download and
complete transfer throughput are not claimed by that measurement.

The r255 Catalyst build-for-testing exits0. The same never-launched QA output
is reused, its generated extension detached, and the updated application ad-hoc
deep/strict signed and verified (`catalyst-test-clone-r255.json`, superseding
r246). CUA still explicitly reports locked. Production was only inspected;
no installation, public release, new sign-in, physical-device write or Mac
restart was performed. Manual ledger totals remain53/97/8 with no promotion.

Native directory copy queue admission, immutable frozen-source read scopes and
nested aggregate/recovered progress are now implemented in
[directory copy queue](mac-native-directory-copy-queue-2026-10-31.md). Recursive
move admission and the remaining explicit acceptance gates remain separate.
