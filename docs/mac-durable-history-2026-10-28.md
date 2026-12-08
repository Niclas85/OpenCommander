# Durable native History and queue completion, 28 October 2026

Continuation after `mac-cloud-checkpoint-queue-2026-10-28.md`. Installed app
remains signed/stapled **1.3 Build29**. This is a Build30 development candidate;
there is no new installation, release, commit or push in this continuation.

## Implemented in the actual Mac app

The new CommanderHistoryStore owns one private, atomically published and fsynced
envelope containing the visible History, local queue completion IDs, and stable
cloud-receipt IDs/content proofs. A cloud receipt is recorded once, including
across app restart. Conflicting content under the same ID is refused. Removing
or undoing its visible row retains the completion proof so a late retry cannot
resurrect that row. Ordinary history updates retain the cloud proofs.

Committed state is encoded bytes. Snapshot/Undo objects do not share mutable
FileUndoRecord instances with the committed baseline. A failed publication
reloads the actual envelope: rename may have succeeded even when its later
acknowledgement fails. If that envelope cannot safely be read, further writes
close until explicit reopen; invalid permissions or corrupt data are not silently
repaired or overwritten.

CommanderPrivateStore is extracted from the tested queue store and shared by
both. It retains no-follow descriptor-relative IO, private owner/modes, exclusive
lease, close-on-exec, inode continuity, bounded regular-file reads and atomic
file/directory fsync. It now also refuses path traversal and reserved lease/
pending filenames. Its optional write-phase checkpoint is nil in production.

The actual Catalyst ViewController now:

- Migrates existing v2 History + local queue IDs, or legacy v1 history, into a
  private History directory on first use. An existing durable envelope is the
  authority on later launches; legacy preferences are retained as a compatibility
  mirror. This does not promise a merge of new actions performed by an older
  app after a later rollback.
- Saves ordinary history and completion IDs together. Failed single-record
  Undo states also use this store, rather than writing only the legacy preference.
- Exposes acceptCloudTransferHistory for the checkpoint adapter's completion
  callback. It flushes a previously failed ordinary save first; otherwise a
  cloud commit could discard still-visible ordinary history. After an uncertain
  cloud publication it reflects the actual store before retry, preventing a
  stale in-memory array from deleting an already-committed cloud row.
- Reports persistence failures, retaining recovery data. The new message has
  exact translations checked for all20 supported languages. Personal data and
  authentication are absent from this migration/test path.

All four new sources (private store, history store, cloud queue and checkpoint
adapter) are now registered in the app's Xcode target and compile in Catalyst.
General cloud queue admission/cards are **still not connected**: this does not
claim that the old foreground Pending cleanup paths already use the new
throwing cloud receipt callback. That ownership switch remains necessary before
claiming the complete cloud queue workflow.

## Actual tests and failures

Foundation/execution tests, all exit0:

- `/tmp/opencommander-b30-history-store-tests-r2-20261028.log`: **13 PASS groups**,
  including three actual owned child SIGKILL boundaries (file synced, published,
  directory synced), fresh-process recovery, deduplication after uncertain writes,
  migration/local IDs, conflicting receipts, removed rows, mutable-record
  isolation, unsafe permissions, malformed/duplicate/invalid proofs, and path/
  reserved-filename refusal.
- `/tmp/opencommander-b30-private-store-queue-regression-20261028.log`: **24 PASS
  groups**, including the prior actual running-worker process death/reopen.
- `/tmp/opencommander-b30-durable-history-checkpoint-tests-20261028.log`: **12 PASS
  groups**. Its overlapping Pending uploads now acknowledge into the actual
  fsynced CommanderHistoryStore, replacing the earlier in-memory deduplication
  mock. Other injected failure and two-sided Undo cases remain included.

Native compilation:
`/tmp/opencommander-b30-history-ui-build-20261028.log`, r2 and r3 all exit0.
The test host has exact MacUITests identity; its newly generated FSKit extension
was detached outside the clone on each test build, and only clone/runner were
locally signed. Installed production driver selection is unchanged.

Native first batch exit0:
`/tmp/opencommander-b30-history-native-20261028.log`, **4/4**,121.153s:
copy/history/relaunch/Undo13.380s; detached cloud replacement/dialog/Undo39.830s;
paused queue + History/relaunch13.506s; independent deletion during partial
cloud payload + Undo54.437s.
Result: `ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_14-58-44-+0100.xcresult`.

After the pending-save/uncertain-cloud-state refinement, current native batch
exit0: `/tmp/opencommander-b30-history-native-r2-20261028.log`, **2/2**,28.346s:
copy/history/relaunch/Undo13.369s, and the new failure-boundary UI case14.977s.
Result: `ui-20261025/Logs/Test/Test-OpenCommander-2026.10.28_15-03-20-+0100.xcresult`.
There are **five unique cases across these six executions**, not six different
cases or a full41-case suite pass.

The new UI case is gated to the exact DEBUG clone, explicit history-commit flag,
UUID fixture root and one bounded non-undoable synthetic cloud receipt whose
source/destination are the fixture's named Alpha files. It uses a clone-only key
command, no production button/account/credentials. It verifies an ordinary
pre-publication ENOSPC failure, preservation/flush of that still-visible record,
a cloud commit whose publication succeeded before an injected error, same-ID
retry without duplication, and real app terminate/relaunch with unchanged owned
source and target bytes. The underlying store separately tests actual SIGKILL;
this UI test does not call an injected throw a process death.

The final dictionary-only additions for the other18 languages occurred after
those native builds; their20-language exact-string check passed:
`/tmp/opencommander-b30-history-message-locales-20261028.log`. EN/DE messages and
native history implementation are unchanged. A future final candidate must
package the updated dictionaries.

## Localization gate remains genuinely failing

`python3 ios/localization_parity_test.py` exits1 in both
`/tmp/opencommander-b30-history-localization-20261028.log` and r2. The first
failure is existing Android zh-Hans coverage: more_apps and more_apps_open_failed
are absent from each of the13 newer Android locales. Further readonly inventory
also finds308 existing/current-tree iOS base keys missing from each of13 external
dictionaries after the new history message was translated;300 were already
missing when compared with the HEAD version of the Swift base dictionary.

The test was not weakened and the missing translations were not filled with
English to manufacture a pass. This complete cross-platform language gate is
still an open software requirement. The targeted new20-language message check
is not presented as full localization parity.

## Remaining goal boundaries

Native cloud download publication/conflict plans, canonical provider storage/
alias namespaces, shared OneDrive authentication with independent job progress,
actual queue admission + recovery-prompt ownership, aggregate local/cloud limits
and cards/controls, interrupted private-upload staging policy and live/native
acceptance remain required. The full ledger remains53 native_verified /97partial /
8environment_required and complete=false. Missing direct iCloud login, Elements
or mounted NAS tests remain distinct from these own-fixture software tests.
No computer restart or personal-file deletion occurred. Final free space was
about6.2GiB; no test worker remains live.
