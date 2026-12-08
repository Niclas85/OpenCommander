# Native OneDrive folder Undo, 31 October 2026

Bounded continuation toward Linux parity; WebDAV excluded. This is not a claim
that the complete manual acceptance, normal browser tree admission or production
installation has finished.

The later [request-scope/final-proof continuation](mac-native-tree-performance-2026-10-31.md)
corrects a confirmed late same-byte descendant replacement, strengthens forward
local-source retention and limits native retirement proof creation to the typed
publisher's saved object/version map. It supersedes generic name-based native
folder proof creation in the initial implementation below.

## Implemented behavior

Verified new native folder upload receipts now save an optional, versioned
retirement proof on their existing cloud object: a recovery UUID, original root
version, actual drive and a SHA256 digest of descendant object IDs/versions.
The actual root ID, parent and complete relative-path/content manifest remain
in the ordinary ownership record. The proof survives local/cross-move payload
conversion and durable History round trips. Legacy records omit it and retain
their existing interpretation; no name/content-only recovery gains ownership.

Undo does not recursively delete a native folder. It verifies the account,
actual root/parent/drive, safe facets, root version, descendant identity/version
digest and exact complete content, then conditionally renames that same folder
to its saved `.OpenCommander-Undo-<UUID>` recovery name. The request retains
eTag matching and conflict=fail. Contents and identities are verified again
after rename. Already-retired same-ID trees reconcile through reads only after
a lost response. A same-byte foreign root or child is not accepted as ours.

If descendants change during retirement, Undo attempts a conditional,
non-overwriting rollback to the original name. A conflicting original name is
preserved; the retained folder and concurrent child survive. A new read must
confirm the recovery name before it is attached to the error. History saves
only this fixed-format generated nonce, never an arbitrary provider path, URL,
filename, message or credential. Its existing localized recovery message is
rendered again after language changes/reopen. Arbitrary recovery values are
filtered on input and display.

Native local-move Undo preflights the cloud proof before restoring the original
source. It restores and verifies source bytes before retiring the cloud copy;
the local recovery object is also retained. A pure copy Undo avoids redundant
preflight content downloads before the retirement helper's own proof.

## Executed evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- `native-folder-undo-r133.log`: initial fourteen flat/download and fourteen
  typed-tree groups, exit0; persisted same-ID folder retirement and read-only
  replay, Unicode/empty/zero-byte/hidden trees, changed child ID/version,
  unexpected child, moved parent, recovery collision, concurrent child edit
  rollback and committed-rename response cancellation.
- `native-folder-undo-r134.log`: exit0, additionally checks changed root
  versions, replaced same-byte roots and a concurrent foreign original-name
  collision preventing rollback. Neither the foreign object nor the new child
  is removed. Cancellation here is not a process-kill claim.
- `native-folder-move-undo-r135.log` and
  `native-folder-undo-recovery-r136.log`: exit0; three additional actual local
  directory-retention groups. New private job -> frozen tree publication ->
  local recovery -> fsynced History -> reopened receipt -> restored exact source
  and retained exact cloud/local recovery. Changed remote content refuses
  before restoring the source; a lost retirement reply permits verified retry
  without another provider mutation. r136 also verifies the persisted recovery
  name for a blocked rollback.
- `folder-recovery-localization-r137.log`: exit0, all20 runtime languages,
  including newly added generated-recovery-name round trips/presentation and
  rejection of arbitrary private paths. Existing56 coded failure identities,
  malformed-template checks and305 explicit resources per language also pass.
  The broader incomplete translation-inventory gate is not represented as green.
- `folder-proof-history-r138.log`: exit0, seventeen existing private-store and
  durable-History groups, including three own History SIGKILL boundaries.
  These three kills are not native tree publication tests.
- `native-tree-process-crash-r139.log`: exit0, **32 groups plus a final runner
  summary**: fourteen preceding flat/download, fourteen typed-tree, three local
  tree-move groups and one new actual process-crash scenario described below.
- `native-folder-proof-validation-r142.log`: final focused runner exit0, the
  same32 groups plus final summary. Additional negative assertions refuse legacy
  no-proof records, unknown proof format, missing parent, empty/changed root
  version, wrong drive and wrong child digest with zero provider mutations.
  Both actual native tree process-kill boundaries pass again with final code.
- `folder-undo-legacy-client-r140.log`: exit0, all91 existing cloud-client
  groups, including their independent own-process recovery/Undo variants.
- `catalyst-native-folder-undo-r141.log`: Catalyst build-for-testing exit0.
  `catalyst-test-clone-r141.json` records source/executable hashes and ad-hoc
  deep/strict signature verification. The never-launched test clone supersedes
  r128 at the same prepared-app path; its generated extension was detached
  without registration. Production Build29 and its NTFS extension are unchanged.

## Actual process-loss scenario r139

The separate native Graph test adapter persists its simulated provider nodes,
actual mock IDs, versions, bytes and mutation log in a descriptor-bound private
store with file/directory fsync. Real child processes use the same native
client, upload protocol, private staging anchors and saved job/History. Only
explicit own UUID fixture/child modes can trigger the test SIGKILL.

1. A new own child is killed after its final folder rename commits to the
   persisted simulated provider, before the response callback. The committed
   phase marker exists. The local original remains exact.
2. The parent reopens the same job and simulated provider after child death.
   It verifies the published tree by actual IDs and creates its durable receipt
   without repeating a provider mutation, then completes local source retention
   and records one fsynced History entry.
3. A second fresh child reopens that History and starts Undo. It restores the
   exact original source, then is killed after the recovery rename commits but
   before its response callback. A distinct committed marker exists.
4. Another independent client and provider/History reopen verifies the retained
   same-ID tree, original bytes and single History entry, and reconciles Undo
   with zero repeated provider mutations. No folder DELETE occurs.

Both children terminated with SIGKILL/uncaught-signal status, checked by their
parent Process handles. The fixture is
`/private/tmp/OpenCommander-NativeTreeCrash-43C04306-BFBA-4F41-AB42-6FCEC39BD865`.
This is a real OS process-death test with a persisted simulated HTTPS provider,
not live Microsoft service, native GUI restart or external mouse acceptance.

## Still required

The existing browser guard remains. Outstanding native tree gates include
large-folder request complexity, chunked large-file/session integration, live
Microsoft-account behavior, normal browser producer admission and visible
progress/restart/Undo/drag-and-drop acceptance. Cross-provider folder and
replacement matrices are not inferred from local folder Undo. The full158-case
ledger remains incomplete, and production Build29 has not been replaced.

A fresh CUA inventory still explicitly reported a locked Mac, apps empty. No
visible mouse action, automatic unlock, test-app launch, production replacement,
account grant or host restart occurred in this continuation.
