# Native credential races and Finder acceptance, 31 October 2026

WebDAV remains excluded. Production Build29 and its filesystem extension are
unchanged. This work uses the isolated MacUITests application and owned fixtures.

## Confirmed authentication defect

The r166 baseline adds independent native clients using one fake token store and
controlled Microsoft responses. It delays a refresh response, then disconnects
or replaces the saved credential through a different client. The old generation
check applies only to its own authentication owner. Baseline exit1 reproduces:

- A successful stale response restores a peer-disconnected credential and reaches
  Graph with the old bearer.
- A successful stale response overwrites a newer saved credential and reaches
  Graph with the old bearer.
- A stale `invalid_grant` removes a newer credential.

The worker now rereads the saved credential after the awaited HTTP response and
requires equality with the credential used for that request. It does so before
rotation, deletion or adoption of the bearer. Comparison and acceptance are
synchronous on the main actor. A changed credential cancels the stale operation
without contacting Graph or changing the saved credential.

The r167 isolated test exits0 with six scenarios, including unchanged successful
refresh and unchanged invalid-grant behavior. The full r168 native OneDrive
regression exits0 with 79 PASS groups. These are in-process independent-client
race tests, not an atomic transaction across different OS processes or proof of
all cached-token/relogin races. No real credentials were read by these drivers.

## Normal UI admission for native directory uploads

Build30/r169 admits a nonsymlink local directory to the durable native OneDrive
tree publisher through `receiveLocal`, the common clipboard/drop path. It sets
the explicit typed-tree job flag already covered by actual factory/queue tests.
New regular files retain their existing path. Directory replacement on either
side remains on the guarded foreground path until two-sided tree replacement
proof is available; other providers' directory admission is unchanged. This is
a concrete integration step, not a claim of complete provider parity.

The later r194 build also integrates incoming native directory replacement after
its two-sided ownership/Undo and actual process-loss tests. See
[typed directory replacement](mac-native-tree-replacement-2026-10-31.md).

The r169 Catalyst build exits0. The isolated clone's generated filesystem
extension was detached and the ad-hoc deep/strict signature verified before
launch. It uses the existing owned A802354D fixture root. The r50 test application
was first checked to have no active transfers and closed normally. The installed
production application was not replaced or stopped.

## Actual mouse and Undo evidence

The local guarded driver checks actual visible window ownership at both endpoints
before sending events. Only owned files under the isolated UI root were used.

- r170: Command drag of the 40-byte `Drag copy proof.txt` between the two local
  panes moves the file. Independent SHA256 equals the saved baseline; the source
  disappears, a completed 40/40-byte card appears and native Undo restores the
  exact source and removes the destination.
- r171: Command drag from a named Finder test window into the local pane moves
  the 56-byte `Command Finder.txt`. The original Finder path disappears, the
  destination matches the independent SHA256 and the completed card appears.
  Native Undo restores the exact Finder source and removes the destination. The
  first gesture selected the file only and is not counted as success; the second
  accepted gesture used the selected source.
- r172: With global Move enabled, Option drag of that Finder file copies exact
  bytes while preserving the source. The first invocation was refused before
  input because the test app covered the source; after raising the Finder test
  window, the guarded retry succeeded. Modifiers were applied after lift.
- The native “Remove all completed” button removes all own terminal cards, shows
  “No saved transfer jobs” immediately and becomes disabled. Native Undo remains
  usable: it removes the Option copy while preserving the exact Finder source.
  The global mode was returned to Copy.

The r170/r171/r172 JSON receipts retain paths, hashes and accepted job UUIDs.
Earlier refused/non-transfer attempts are retained alongside passing results.
These bounded cases do not certify every external program, pre-lift modifier,
hover, scroll, cloud or conflict combination.

## Remaining environment and software scope

The Mac became accessible after the user's latest unlock report. The new clone
shows no saved native OneDrive login. Its normal Connect action was opened to
attempt reuse of an existing Microsoft browser session; live tree acceptance is
not yet claimed. Microsoft offered a passkey challenge; its native modal caused
the two browser observation timeouts. Cancelling that challenge and selecting the
vendor's ordinary password method recovered observation. The existing account's
empty password page is left for the user; no password, biometric or confirmation
code was extracted, entered or bypassed. The user was asked to complete this
personal step while independent tests continued. No new file-permission consent
or successful login is claimed.

The final current-source r173 native 11 MiB runner exits0 with all six scenarios
and the actual child SIGKILL. The current-source r174 native Graph regression
also exits0 with 37 PASS lines. Other software/locale/reference-case gaps remain and the ledger
continues to report incomplete acceptance. No reboot, personal-file deletion,
production install, commit, push or release is claimed here.
