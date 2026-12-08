# Native OneDrive folder creation receipts, 30 October 2026

This is a bounded software correction and prerequisite for durable recursive
cloud queue admission. It does not finish that queue migration, the158-case
Linux acceptance, live-account/drag acceptance or installation. WebDAV remains
excluded; production signed Build29 remains installed.

## Problem and change

The native recursive uploader decoded the folder creation body, then immediately
used its ID for descendant writes. It did not verify the creation status, kind,
exact requested name, parent or drive. A generic HTTP200 response or a different
folder identity could therefore direct child uploads through an unproved object.

`OneDriveClient.createOwnedFolder` now obtains and checks the actual account root
and selected parent, issues one conflict-failing creation, requires HTTP201, and
validates the returned folder ID/name/parent/drive. A deleted object, shortcut,
root object, parent-as-child, malformed/missing identity or changed account is
refused. The native recursive upload calls this primitive before each newly
created directory's descendants. The returned provider ID is used directly;
a later name-only lookup does not create this receipt. The private request helper
has an optional exact-success-status requirement; other API calls keep their
existing status policy. Mutations are never automatically replayed.

Unicode name comparison is case-sensitive and accepts canonical NFC/NFD
equivalence. That matters for paths obtained from macOS. The returned provider
spelling is retained. A numbered, case-changed or different name is not accepted.

Microsoft's [Graph folder-creation documentation](https://learn.microsoft.com/en-us/graph/api/driveitem-post-children?view=graph-rest-1.0)
specifies HTTP201 and a driveItem response for successful creation. This helper
validates that response; it is not yet a durable tree journal. Callers still need
to persist the receipt before transferring ownership across process lifetimes
and prove canonical storage claims before enabling recursive queue admission.
The legacy nonrecursive New Folder method is not represented as migrated here.
Foreign-drive/shared-shortcut support is not certified by these own-drive checks.

## Actual evidence

All artifacts below are in `ntfs/NTFS3G/.build-native/acceptance-20261030`.

- `native-owned-folder-r107.log`: first complete current-client regression
  returned exit0 before the added descendant-refusal sequence.
- `native-folder-prior-behavior-r108.log` / `.json`: in a temporary source copy,
  only the previous two-line recursive folder creation was restored. The added
  test then reproduced child upload after HTTP200 and deliberately terminated
  with SIGTRAP. The parent verifier required that exact failure and returned0.
  No production worktree was temporarily reverted, and no real Graph call ran.
- `native-owned-folder-final-r108.log`: a newly added Unicode integration assertion
  failed. A macOS local path already had decomposed spelling, so treating an
  equivalent decomposed response as foreign was too strict. The code now uses
  canonical-equivalent, case-sensitive name comparison; the test accepts that
  valid case and separately rejects case changes. This failed run is retained.
- `native-owned-folder-unicode-r109.log`: final complete native OneDrive runner
  returned exit0,73 PASS log groups. These include28 exclusive-creation/invalid-
  input groups and seven real recursive-uploader refusal cases. Wrong status,
  parent, drive, shortcut, changed name/case or empty receipt causes zero child
  PUTs and leaves the exact original local payload intact. Existing upload,
  restart/session, token, preview, sharing, storage identity, retries and cache
  regressions also passed. Providers are injected HTTPS URLProtocol responses
  and memory tokens; this is not live Microsoft-account acceptance.

No new account, permission grant, personal file modification or OS restart was
performed. The common queue still admits only the previously supported flat
cloud producer shapes. Recursive directory admission requires persistent root
and per-entry ownership, canonical descendant authority, interrupted-publication
reconciliation, progress and durable Undo; those are still outstanding rather
than enabled by simply removing the existing flat-file guard.

## Prepared Mac build

`catalyst-native-owned-folder-r110.log` completed build-for-testing, exit0.
The rebuilt, never-launched clone at `ui-20261030-r103/Products/OpenCommander.app`
now includes this native correction and the r105/r106 preview/archive resources.
It supersedes the previously prepared r104 clone at that path. Its generated
FSKit extension was detached without registration, its own UI-root resource was
restored, and ad-hoc deep/strict signature verification passed. Executable and
source hashes are pinned by `catalyst-test-clone-r110.json`. Production Build29
was not replaced. No visible/real-account acceptance follows from this compile.
