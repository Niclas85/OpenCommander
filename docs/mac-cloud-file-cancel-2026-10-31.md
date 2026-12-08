# Cross-provider file Move cancellation, 31 October 2026

Continuation toward the full Linux/macOS goal, WebDAV excluded. The previous
goal turn made concrete progress: provider target identity and upload
publication ownership were corrected, the current checkpoint regression
passed215 lines, and the isolated QA app built. Manual acceptance remains
53 native_verified /97 partial /8 environment_required out of158 cases.

## Reproduced defect and correction

The new r329 regression cancels a Google-style file move to Dropbox after the
source backend has actually committed its recovery-name rename but before
acknowledging the response. The original queue treats this as cancelled and
loses the completion/Undo result. The test fails with observed exit1:
`Late file Cancel discarded completed move or repeated mutation`.

The existing read-only Cancel reconciler for incoming native directory moves
now also handles flat moves whose source has the supported path-backed provider
identity proof. It verifies the exact original source proof, nested source
retirement intent, endpoint/account/path/name/content, destination name/parent,
and uploaded capability before accepting completion. It never starts another
upload or source rename. The existing PendingOnlineMove verifier rechecks the
retained source identity and destination ownership/content with retirement
disabled. Only a verified result receives completion and Undo.

A pre-publication Cancel preserves the visible source and cannot create a
success receipt. A same-byte foreign retained source refuses and keeps a
failed durable recovery marker and reservations. Reopening does not contact the
provider automatically; restoring the generated original and explicitly retrying
permits read-only completion. Completed records then retain exact two-sided
Undo after journal cleanup. Old flat intents without original source proof
must not silently drop recovery ownership or acquire ownership from current
matching bytes; they remain unresolved/failed when retirement was started.

This work does not generalize the reconciler to native-ID OneDrive file sources
or unsupported providers. Those remain explicit follow-up work. The existing
native directory version remains separately checked. Identity reads are boundary
observations, not atomic transactions against arbitrary concurrent actors.

## Evidence

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r329 focused new-file baseline: early Cancel passes, late Cancel fails;
  terminal6783 observed exit1. Generated files and controlled transports only.
- r330 six corrected groups, terminal91073 observed exit0: early, committed,
  and foreign-retained cancellation, each with/without target replacement.
  Verification includes zero additional provider mutations during reconciliation,
  durable queue reopening/explicit retry and exact source/old-target Undo.
- r331: one detached old generated64MiB NTFS image SHA256-verified into a gzip
  archive before raw removal; no attached or personal device changed.
- r332 adds two legacy-intent recovery guards to the focused runner. Result is
  recorded after terminal completion; not assumed from test launch.

No live account, native mouse test, physical device, production installation or
release is claimed by these synthetic tests. The production Build29 is unchanged;
previous QA r326 predates this correction and must be rebuilt after regression.

r332 did not reach runtime: terminal37880 exited1 because a throwing client
lookup was nested in a short-circuit guard without a try on its operator. The
lookup is now a separate guard; r333 recompiles and executes the eight focused
groups. This syntax failure is not a functional pass. No other source edits
are made while that compiler is active.

r333 focused runner completed with observed exit0 (terminal84362), all eight
groups including both legacy missing-proof cases. r334 then reused that exact
binary for the full regression and exited1: the new target-parent consistency
guard compared a path to a native OneDrive capability, which intentionally
persists parent IDs without parentPath. The original retained source, target
and durable failed queue marker remain available. The guard now resolves the
expected native parent ID (nil means native root) for OneDrive and compares
parentPath only for path-backed providers. No identity check was removed.
r335 recompiles and runs the full regression after this correction.

r335 completed the full current-source checkpoint regression, terminal51846
observed exit0,223 PASS lines including summaries and no FAIL lines. It includes
all eight new flat-file Cancel groups and all original native-directory Cancel
variants, source/target identity races, real controlled process-loss tests and
the52 download cases. No complete manual case is promoted from this total.
r336 archived only the19 closed generated download-kill roots named by that
completed run:177306729 logical bytes to243248 compressed bytes, every regular
file/hardlink SHA256 and symlink target checked against archive and raw tree
before removal. Current test executable remains available.

r337 Catalyst QA build completed with observed exit0, then the regenerated
filesystem extension was detached and the isolated app ad-hoc deep/strict
signature verified. r338 records source, main executable and debug dylib hashes.
The QA app remains never-launched/unregistered; production Build29 is unchanged.
CUA again reports locked desktop. Visible acceptance/installation are open,
and meaningful software follow-ups remain, so the overall goal stays active.
