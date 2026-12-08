# Common transfer cards and latest Linux delta, 30 October 2026

Development only. Installed signed Build29 is unchanged. The 158-case ledger
remains incomplete; no cases are promoted by the tests below.

## Reference

Fetched `origin/codex/linux-desktop` at
`4f8a05db4085697646bb1a543f1fc9591d18f62e`. Compared with the previous
`e3b2981ad5a88551be81b86b6c6453e26e2e2ff5`, 17 Linux files changed.
The testplan inventory is byte-for-byte unchanged. The ledger now names the
new reference; this is not a claim that its additional behavior is all ported.

Repeated copy/move admission now optionally resumes/selects an unfinished
matching intent before checking the 1000-card limit. Root enables this for
user copy/move commands. It preserves the existing job/stage, does not override
Cancel, distinguishes Copy from Move, and avoids accidental Keep Both copies.
The general queue API retains explicit separate-destination behavior by default.
Native repeated-F5 acceptance is still pending.

Waiting diagnostics now expose exact domain-qualified blocking identities from
the immutable shared reservations and each queue's current worker/checkpoint
claims. Common card details resolve the current owner name plus its identifier;
an unidentified foreground reservation still uses the generic waiting message.
Diagnostics do not authorize execution or release any reservation. Independent
capacity waits have no fabricated path owner; released owners disappear.

New File/menu/shortcut and archive recognition/type presentation were subsequently
implemented and software-tested; see `mac-new-file-archive-parity-2026-10-30.md`.
Their new native acceptance remains unexecuted. Additional latest-reference audit
remains open for iCloud saved-location/setup presentation and full publication/
retry/finalization equivalence. No blind branch merge was done.

## Common presentation and completion ownership

`TransferCard.swift` merges local/cloud display cards with separate identities,
literal online names, monotonic cloud timing, unknown-total activity indication,
and clamped 50-card pages. Controls route to the original queue, never to a
projected local operation. Bulk cloud Pause/Resume acts on one snapshot.

Completed cloud cards cannot be forgotten until actual durable History accepts
the verified receipt and the queue persists its acknowledgement. Checkpoint
cleanup follows that acknowledgement. Receipts and History survive removal;
paused/failed/running jobs remain. Compact preference persists across reopen.

The panel accepts an optional cloud queue. Production general-cloud admission,
canonical endpoint/path identity, foreground ownership and recovery prompt
integration remain open. Only the strictly gated DEBUG native fixture currently
injects a synthetic cloud executor into Root's shared queue. This does not prove
live cloud panel integration or replace existing production foreground flows.

## Executed evidence

Logs are in `ntfs/NTFS3G/.build-native/acceptance-20261030/` (ignored artifacts):

- `cloud-cards-history-r1.log`: 24 cloud queue groups, exit0.
- `transfer-cards-r1.log` and `transfer-blocker-cards-r1.log`: 4 groups each,
  exit0: colliding UUIDs, unknown totals/time, 240 mixed cards/pagination,
  actual fsynced History-before-removal and reopen.
- `linux-retry-coordinator-r1.log` and `transfer-blocker-coordinator-r1.log`:
  9 groups each, exit0. Includes actual paused local retry/stage reuse, capacity
  limit retry, shared slot ownership, and exact local blocker identity for a
  cloud writer held behind a local reader.
- `local-linux-retry-r1.log` and `transfer-blocker-local-r1.log`: local queue
  regression, exit0; blocker details and stale-owner clearing checked too.
- `cloud-cards-checkpoint-r1.log`: FAILED with ENOSPC. After scoped cleanup,
  `cloud-cards-checkpoint-r2.log` exited0: 12 checkpoint and 52 download groups.
- `catalyst-common-cards-r16.log`: TEST BUILD SUCCEEDED.
- `catalyst-transfer-blockers-r17.log`: FAILED (undefined presentation variable
  in the new details view). Corrected to the panel's actual current card snapshot.
  `catalyst-transfer-blockers-r18.log`: TEST BUILD SUCCEEDED, terminal exit0.
  The separate test clone was then prepared again with the exact fixture marker,
  detached FSKit extension and strict-verified ad-hoc signature. Production
  signing/registration remains unchanged.

Native common-card fixture is prepared under
`/private/tmp/OpenCommander-MacUITest-A802354D-F678-49A8-8402-EC84C315C027`.
CUA again refused launch because the Mac is locked and automatic unlock failed.
At that initial attempt zero new common-card or drag cases were executed. No password/permission bypass,
computer restart, installation, signing release, commit or push occurred here.
The earlier real local F5/relaunch/Undo sequence is separate evidence, not a
cloud-card/DnD pass.

## Own fixture/cache cleanup

No personal files were removed. Inactive own compiler caches were removed;
245 completed own CloudDownload fixture roots were individually archived and
verified before removal (about876 MiB), and 22 inactive own standalone compiler
build directories were removed. Their mappings/reports are retained in the same
acceptance directory: `own-compiler-cache-cleanup.json`,
`completed-cloud-download-fixture-archive.json`,
`own-test-build-cache-cleanup.json`. Prior fixture paths in logs may therefore
resolve through these verified archives. The failed current test fixture was
preserved. Free space was about1.3 GiB before the final incremental build.

Remaining release blockers also include production shared-cloud wiring, local
completion-to-History ownership proof, genuine external drag acceptance,
account/device-specific cases, and full localization audit. Elements and NAS
were absent at the last read-only device check. WebDAV remains excluded.

## Later native continuation — Mac became available

CUA subsequently launched the exact separate r21 clone and exercised the shared
panel with three strictly synthetic cloud jobs and one real49-byte local file.
Two cloud jobs displayed activity/unknown totals while the local job queued.
Repeated F5 retained exactly local ID `8DEF007A-22B8-42B1-856D-97CA88C5A446`;
the saved queue contained one intent and the right directory remained empty.
Pause all produced four paused cards, and Cmd-Q/relaunch retained those same
paused identities and frozen elapsed time. Resume all completed the local copy
with independent exact-byte verification. Cloud Details displayed the timestamp
and literal synthetic route. Releasing only the owned transport gate allowed
three synthetic completions; all three persisted `historyCommitted=true`, with
receipt files present and durable History growing by exactly four operations.
The actual Remove all completed button emptied both queues and the native panel
immediately. History and both copies of Alpha remained unchanged by removal.

`common-cards-cua-r1.json` retains queue states, baseline History and subsequent
assertions. The fixture started with three older entries from this same test
profile; checks compare the captured baseline and no old entry was undone.
This is genuine native common-card/control/relaunch acceptance with a synthetic
cloud executor. It is not production cloud admission or live cloud-copy acceptance.
No drag case was executed in this sequence. The lock is no longer the immediate
blocker for the native test app.
