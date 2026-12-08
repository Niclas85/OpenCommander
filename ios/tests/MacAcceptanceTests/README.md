# Isolated native acceptance fixtures

`fixture.swift` accepts only a pre-created empty physical directory immediately
under `/private/tmp` named `OpenCommander-MacUITest-<UUID>`. Create it with
`fixture_root="/private/tmp/OpenCommander-MacUITest-$(uuidgen)"` and
`mkdir -m 700 "$fixture_root"`. Compile the fixture with `Localization.swift`
and `FileOperationSafety.swift`, then pass `"$fixture_root"` as the only
argument. Use that same path as `OPENCOMMANDER_MAC_UI_ROOT` when launching the
test app. The cloud journal checks the UUID suffix at startup.

The seed includes 80 navigation folders, two PNGs, a destination sentinel,
1000 audit entries (one real oldest-page copy Undo, all others non-undoable
synthetic cloud records), and 20 explicitly paused 64KiB local jobs. Queue paths
must retain physical `/private/tmp` spelling: the transfer engine deliberately
refuses symlink ancestors such as `/tmp`.

Only the DEBUG clone with bundle ID
`com.github.niklaus85.OpenCommander.MacUITests` reads `MacUITestRoot.txt` or the
`OPENCOMMANDER_MAC_UI_ROOT` launch variable. History seeding is once per root,
size/count bounded, with named synthetic paths and verified snapshots for the
single actual Undo. No provider login or production preference import is needed.

For a native preference-restart test, place `PreserveAppState.txt` in this
isolated root. The first launch initializes the fixture as usual; subsequent
launches preserve language and pane bookmarks/paths. The production bundle
never reads this marker. Without it, existing deterministic XCTest launches
continue to reset language and pane paths on every start.

`interactive.swift` adds bounded image/text/binary/archive-source fixtures and
four trees of 1,000 small files. Build it and `media.swift` separately with
`swiftc -D DEBUG`, including `ios/OpenCommander/CommanderProfile.swift` in
each build. Both use the app's UUID fixture validation. The root and the
`Left` and `Right` directories must belong to the current user.
`interactive.swift` writes only missing synthetic files. Do not
rerun it while testing a move or missing-source condition: that would recreate
the intentionally missing input and invalidate that test.

Copy `BrowserDrag.html` beside the fixture's `Media` directory. Open it in a new
Safari or Chrome window; do not reuse account tabs. The authorized local mouse
driver supports only fixed app modes, checks visible fixture window titles and
refuses covered endpoints. Locate the actual source row or icon and the target
row or drop area immediately before each gesture. When several instances share
the bundle ID, pass the isolated fixture's PID via `OPENCOMMANDER_DRAG_TEST_PID`.
The driver refuses ambiguous process selection before posting input.

`INPUT_POSTED` confirms mouse input only. For a copy, verify the expected name
and bytes at the destination and that the source is intact. For a move, verify
the destination bytes and that the source is gone. Record a refusal as blocked
and an unobserved drop as inconclusive if the gesture itself could not be
confirmed. Record manual results with the tested source, destination and
modifier keys where known.

Do not register the clone's FSKit module: unregister its generated host after
building, move only its generated `.appex` out of the disposable bundle, then
sign that clone. The installed production NTFS driver must remain selected.

This is fixture infrastructure, not a passing test result. Dated executions,
hashes, failure/retry distinctions and remaining coverage are recorded in
`docs/mac-acceptance-2026-10-18.md` and the corresponding 158-case ledger.

`prepare-d2-fixture.py` defaults to exactly 500 MB of data in 20,004 files.
The source, complete target copy, filesystem overhead and reserve require
1,805,306,368 free bytes on the data volume. Use `--check-only` to check
capacity before creating files and `--full` for the original D2 size.
Each run records its profile in the manifest. The 500 MB profile covers
file count and tree structure. Tests with an explicit 2 GiB or 5 GiB size
require the full profile.

The script writes to a new directory on the selected volume. It synchronizes
and reopens each file to verify its size and
SHA-256 against the generated data before producing a manifest. If a read-back
fails, the partial fixture remains available for diagnosis. Check the complete
source against the manifest before a transfer and verify the source and target
independently after completion.

For the copy laid out as `Large200MB.bin` and `Mixed` under one target
directory, run `python3 verify-d2-copy.py D2Manifest.json TARGET` after the
queue and History have confirmed completion. Pass any private staging
directories from those exact queue records with repeatable `--journal PATH`
arguments. The verifier compares the public file and directory inventories,
including the three empty directories, and hashes both source and destination.
It checks each tree again after hashing and rejects entries added, removed or
replaced during verification.

If just one queue job completes, use `--job Mixed` or `--job Large200MB.bin`
(`--job Large2GiB.bin` for the original profile) with the same manifest and
target root to verify that job independently. A
job-scoped result covers only the selected inventory and hashes.

`install-smoke-fixture.swift` is a separate lightweight post-install fixture.
Compile standalone with Foundation; `prepare` accepts only an existing empty
physical `/private/tmp/OpenCommander-InstallSmoke-<UUID>` directory and writes
two synthetic Unicode text files in separate Local/FinderIncoming folders.
After actual UI copies in both directions, `verify` checks both original and
destination bytes. It never drives the UI, overwrites a file, removes a file or
imports any preferences/history. Preparing it alone is not a transfer pass.

`media.swift` creates bounded six-second synthetic WAV/H.264 and a validated
two-frame GIF in `MediaExtra`, only under the same isolated root guard. Existing
media are duration/frame validated, never overwritten. The native GIF check
asserts readable first-frame preview, not animation parity. A lossless WebP was
generated separately from the fixture's own PNG with the locally installed
encoder; the app does not depend on that encoder. Playback, actual pointer
seeking versus AX-only value changes, replay, temporary-file lifetime and
single-item Trash/Undo results are recorded separately in the endurance report.

`tests/run-cloud-queue-tests.sh` runs the independent Foundation cloud queue
core, with fresh private temporary stores, synthetic executors and an actual
owned child SIGKILL/reopen. It requires no provider login. This is development
layer coverage, not a native or live-provider pass: the queue still needs actual
PendingCloud admission, client lifetime, History and panel integration before
it can replace foreground transfers. See `docs/mac-cloud-queue-core-2026-10-28.md`.

`tests/run-cloud-checkpoint-tests.sh` connects that queue core to the actual
PendingCloud upload/replacement/cross-move and standalone retention state
machines through a filesystem-backed synthetic cloud transport. Clients,
account identities, reservation namespaces and journal roots are injected;
production account files are not imported. It covers overlap, interruption,
changed intent/account refusal, History-acceptance failure and two-sided Undo.
It does not replace real-provider/native acceptance, nor prove durable native
History implementation or completed download publication. See
`docs/mac-cloud-checkpoint-queue-2026-10-28.md`.

`tests/run-history-store-tests.sh` validates the shared private store and atomic
History/completion envelope, with three actual owned child SIGKILL publication
boundaries. All generated histories, UUIDs and files are synthetic. The native
`testDurableHistoryReconcilesFailedOrdinarySaveAndUncertainCloudCommit` additionally
uses only the exact DEBUG clone, UUID fixture, explicit flag and bounded Alpha
receipt; its injected ENOSPC exceptions are distinguished from the Foundation
runner's actual process deaths. No equivalent hook exists in Release. See
`docs/mac-durable-history-2026-10-28.md` for current native scopes and the still-
failing full localization gate.
