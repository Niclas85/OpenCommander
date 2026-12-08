# Native folder request scope and final ownership proof, 31 October 2026

Bounded Linux-parity continuation; WebDAV excluded. The normal browser's native
directory guard remains. Production Build29 and its NTFS driver are unchanged.

## Measured baseline and final scope

The new isolated runner prepares 100/200 exact small files, executes the native
typed tree protocol, verifies every destination/source byte and the saved
ownership proof, and counts Graph requests and returned directory entries.
The HTTPS provider is simulated; these are request-amplification measurements,
not live Microsoft throughput, UI latency or a 20,000-file write acceptance.

| Direct core run | Files | Graph requests | Returned listing entries |
| --- | ---: | ---: | ---: |
| Baseline r145 | 100 | 8,501 | 16,151 |
| Baseline r145 | 200 | 26,951 | 62,301 |
| Final r149 | 100 | 2,944 | 800 |
| Final r149 | 200 | 5,844 | 1,600 |

The old implementation fails the deliberately added linear-scope assertion
(`native-tree-scaling-baseline-r145.log`, exit1). The final direct run exits0
(`native-tree-final-scaling-r149.log`). The intermediate r146 run also exits0
but predates the final ownership correction and is not the final source proof.
For 200 files, the final direct path uses about 78% fewer requests and 97% fewer
returned listing entries. Fixture elapsed time was about 1.9s versus 7.9s; no real
network-speed improvement is inferred from those timings.

A separate final run uses the actual application client factory, claims,
shared CloudTransferQueue, typed executor and fsynced History/acknowledgement:

| Application queue r149 | Files | Graph requests | Returned listing entries |
| --- | ---: | ---: | ---: |
| Own fixture | 100 | 9,304 | 800 |
| Own fixture | 200 | 18,404 | 1,600 |

`native-tree-queued-scaling-r149.log` exits0. Both queued operations complete
exactly, acknowledge one History row and preserve the source. There is no old
queued baseline measurement. The queue's repeated full admission/authority
resolution still adds substantial constant request overhead; these results do
not certify comfortable live-account large-folder throughput. That optimization,
larger scopes and live/UI acceptance remain open.

## Implementation

OneDriveClient can resolve a named child below a pinned parent/drive ID using
proper component encoding. Only a typed 404 `itemNotFound` plus a freshly valid
actual parent is accepted as absence. Permission-like 404s, missing/file parents,
wrong drives, shared/deleted/root facets, name aliases and unsafe names refuse.
A literal percent/hash/Unicode test verifies that the mock also decodes the URI
only once. This addressing pattern is supported by Microsoft's
[drive-item addressing documentation](https://learn.microsoft.com/en-us/graph/onedrive-addressing-driveitems).

The publisher groups known child paths once and indexes saved IDs/nonces rather
than rescanning all nodes for every listing item. It proves saved siblings and
completed versions once before resumed mutations, uses exact-child lookups for
individual nonce uploads, and retains complete structural/version/content proof
before publication. Rich children projections supply parent/drive/safety facets
without an additional metadata request for every listed sibling. Actual parent
lineage and the admitted authority are still checked at each publisher-controlled
entry/create/rename boundary. Chunk/session integration is a separate open gate.

A foreign child added during upload may be detected at the final complete proof
rather than before the next own nonce upload. It is never silently included or
deleted: publication/completion refuses, original and foreign bytes remain, and
the private job stays retryable after the discrepancy is resolved. Tests cover
that exact frequency change, not only the faster happy path.

## Confirmed late same-byte substitution and correction

The r147 test replaces a known file with another ID but identical bytes during
the final root rename. The earlier implementation then rediscovered a fresh
folder baseline by name/content and incorrectly minted verified ownership.
`native-tree-late-race-baseline-r147.log` exits1 with that explicit assertion.
This is a confirmed baseline defect, not a passing case.

The final publisher compares the complete final ID set with its own saved nodes
and every file's saved version, verifies exact bytes and stable versions, and
returns that immutable proof with the actual root item. The typed receipt is
constructed directly from this proved object/map; there is no second name-based
ownership lookup or new descendant baseline after publication. A same-byte
foreign child cannot acquire ownership through that window.

Native local-source retention also verifies its folder proof immediately before
retaining the source and again before reporting success. A same-byte foreign
child introduced after upload receipt creation refuses while the original is
still visible and no local recovery retention has occurred. Restoring the exact
owned baseline permits same-job recovery and two-sided Undo. Generic name/content
discovery no longer grants native folder-retirement authority; legacy no-proof
folders keep the existing no-recursive-delete refusal.

## Executed regression and build evidence

Artifacts are under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `native-tree-owned-final-proof-r148.log`: exit0, **36 groups plus runner
  summary**. Fourteen preceding flat/download, sixteen typed-tree, four local
  tree-move, one actual own-process crash and one exact-child authority group.
  New cases cover a foreign child during upload, the confirmed late same-byte
  replacement, proof verification before local-source retention, and refusal of
  generic name-only native folder retirement. Existing malformed/private-anchor,
  pause/reopen, zero-byte/Unicode, root-lost-response and two actual own child
  SIGKILL publication/Undo cases remain green. No live account was touched.
- `native-tree-final-scaling-r149.log` and
  `native-tree-queued-scaling-r149.log`: final direct/actual-queue measurements
  above, each exit0, same compiled helper. The source/binary manifest is
  `native-tree-performance-sources-r149.json`.
- `native-tree-linear-legacy-client-r150.log`: exit0, all 91 existing cloud-client
  groups, including their expected controlled own-process SIGKILL cases.
- `native-tree-linear-onedrive-r150.log`: exit0, 73 OneDrive regression groups.
- `catalyst-native-tree-linear-proof-r151.log`: Catalyst build-for-testing
  exit0. `catalyst-test-clone-r151.json` records source/executable hashes and
  strict ad-hoc signature validation of the never-launched separate test clone.
  It supersedes r141 at the same prepared-app path; the generated extension was
  detached without registration. Production was not replaced.

The scope runner binary is retained at
`/private/tmp/OpenCommander-CloudCheckpointBuild-RGcZMO/cloud-checkpoint-tests`;
it can run `--native-tree-scaling-only` or
`--native-tree-queued-scaling-only`. Do not mistake a retained fixture or prior
log for a currently live process. All recorded sessions are terminal.

A fresh CUA inventory still explicitly reports the Mac locked and no native
apps. No native launch, mouse action, unlock attempt, account grant or host
restart was performed. Full 158-case acceptance, large-file chunk/session
integration, remaining provider/cross-folder/replacement and visible/browser
acceptance are still incomplete. No commit, push, release or installation is
claimed by this report.
