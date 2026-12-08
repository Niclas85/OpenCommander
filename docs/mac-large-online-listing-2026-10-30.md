# Large online directory references — 30 October 2026

`RemoteFileClient` underlies the FTP/SFTP and bridged cloud browsers. Its previous shared `[profileID: [logicalID: path]]` computed property performed a linear reverse lookup for every item and copied the stored dictionary through its getter/setter on mutations. Generating a directory's references therefore became disproportionately expensive as the shared registry grew.

The registry now has reference storage shared by peer clients and a reverse path-to-ID index. Fresh/repeated directory entries use indexed lookup, preserving provider-exact Unicode spelling in the forward map. Folder relocation updates all existing forward aliases, including descendants and stale aliases at an externally vacated destination, then rebuilds the reverse index once. No History/clipboard aliases are pruned or capped. This change is a lookup optimization, not proof that long-lived memory retention is bounded.

## Measured production-client listing work

`tests/run-cloud-client-tests.sh --listing-scale-only` compiles the real production client. Its injected transport returns encoded listings without real accounts, network traffic, credentials or test files. Two clients share the profile. The test checks all returned names/IDs, unique references, peer path resolution, and provider-exact Unicode spelling after canonical-equivalent spelling changes.

| Entries | Previous cold / repeated seconds | Indexed cold / repeated seconds |
| --- | --- | --- |
| 5,000 | 0.927 / 1.212 | 0.022 / 0.016 |
| 10,000 | 4.172 / 6.522 | 0.037 / 0.032 |
| 20,000 | 18.482 / 28.512 | 0.077 / 0.066 |

Both runs terminated with exit 0. These are observed timings on this Mac, without a portable timing threshold or a promised speedup on all devices. Logs: `cloud-listing-scale-baseline-r76.log`, `cloud-listing-scale-index-r77.log` in `ntfs/NTFS3G/.build-native/acceptance-20261030`.

The default client regression run now includes this test once, outside its subprocess-recovery phases. An additional controlled alias scenario checks a folder and its child after moving into an externally vacated destination, preserving both old destination aliases and relocated source aliases across peers. The full post-change runner returned exit 0 with 91 PASS lines, including four expected SIGKILL test-child boundaries (`cloud-client-index-regression-r78.log`). Its second 20,000-entry sample was 0.071/0.063 seconds. The Mac Catalyst build-for-testing also exited 0 (`catalyst-listing-index-r78.log`, TEST BUILD SUCCEEDED). Native launch/interaction has not been performed with this clone: CUA's fresh inventory still reports a locked desktop.

This does **not** measure provider download latency, UI layout/scrolling of 20,000 rows, native pointer behavior, or all of SAFE-04. That acceptance case remains partial. The ongoing two-hour test is the earlier frozen r70 binary; it does not exercise this new registry implementation.

## Actual loopback protocol regression

After the change, `tests/run-remote-tests.sh --live` exited 0 (`remote-index-live-r79.log`). Eight PASS groups cover actual disposable localhost FTP, FTPS, key-authenticated SFTP and password-authenticated SFTP transfers, recursive tools, rename/recovery/rollback/cancellation, two real loopback TCP-loss/retry paths, and encrypted-key private-agent lock/expiry/reconnect. Generated fixture keys and test credentials belong only to the temporary server; no personal profile was used. Server UI configuration and real NAS are outside this transport regression.

The r78 test clone was prepared with the existing isolated UI fixture, its embedded filesystem extension detached, ad-hoc signed and verified with `codesign --verify --deep --strict` (exit 0). It has not been launched, registered as a filesystem extension, installed over production or released.
