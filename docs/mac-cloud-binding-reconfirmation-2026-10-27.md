# Explicit cloud-binding reconfirmation, Build27 development

Installed Build26 remains unchanged. The Google incident and live transfer
evidence are recorded in `mac-live-cloud-backend-2026-10-27.md`. No existing real
account binding was reset or reconfirmed during this implementation.

## Actual functional gap

An existing configuration could be rejected as `cloud_config_changed`, while
the old message suggested reloading it. Reload/import of the same config and
remote cannot repair its account pin, and silently resetting that pin would
allow old jobs/Undo to adopt an unproven account. A deliberate, scoped UI path
was missing. This is separate from ordinary token refresh, which retains its
stable binding through the normal configuration lease.

## Implementation

- CloudConfigurationLease.previewRebind reads the private config and prior pin
  under the same per-config lock as normal operations. Its opaque preview
  contains only binding/config/pin digests. It does not create a pin, archive,
  config snapshot or registry directory.
- confirmRebind is called only following explicit confirmation. It compares
  both the entire current configuration and prior pin against that preview;
  source changes, another confirmation, malformed data and pending token
  publication refuse. An unchanged already-valid binding is idempotent.
- An actually changed binding gets a new UUID anchor. The previous
  credential-free metadata is archived privately, not discarded. Source
  credentials and unrelated remotes/pins remain unchanged. Old account-bound
  jobs/Undo do not match the new identity and are not reassigned or executed.
- The AppKit bridge exposes separate preview/confirm methods. A cloud pane
  shows a localized `Confirm connection again…` button only for the exact
  cloud_config_changed error. The application-owned scrollable confirmation
  has an explicit action and Cancel/Escape; preview does not change trust.
- Configuration metadata is rechecked before application. After confirmation,
  caches/clipboards/views for all saved locations using that same config,
  remote and provider are reset to their configured roots. Locations for other
  remotes are left alone, and History/pending jobs are not rewritten.
- English/German explanation and failure messages describe account/config
  changes, not only a missing remote or changed provider type. Other languages
  use the existing fallback mechanism; no complete translation audit claimed.

## Actual tests

`/tmp/opencommander-b27-cloud-binding-tests-r4.log`:12 PASS groups, exit0.
Includes original snapshot/rotation/crash/symlink tests, separate-registry
refusal, readonly preview/Cancel, explicit new persistent identity, exact old
metadata retention, unrelated-remote identity and byte-for-byte pin preservation,
stale snapshots, idempotent confirmation, source mutation, cross-remote preview,
malformed/oversized data, public/symlink config, symlink registry, pending
rotation, unsafe pin, fresh empty registry and credential-free previews/pins.
Only generated configs/credentials in temporary test roots were used.

Post-change runtime regression exited0 (15 groups):
`/tmp/opencommander-b27-rebind-runtime-regression.log`. Real loopback FTP/FTPS/
SFTP/key/agent/loss/retry regression also exited0 (8 groups):
`/tmp/opencommander-b27-rebind-remote-regression.log`. These are not native GUI
or real NAS acceptance.

Release build succeeded, exit0:
`/tmp/opencommander-b27-release-build-r4.log`. Latest UI test build succeeded,
exit0: `/tmp/opencommander-b27-ui-build-r9.log`, now38 native cases. The clone's
FSKit module was detached and only the disposable clone/runner locally signed;
no production driver registration was changed.

The new native case is **compiled, not executed** while the protected OS
interruption remains. It uses a synthetic saved connection, a generated
private config and a UUID-scoped BindingPins root, never real accounts. DEBUG
bridge routing requires the exact test bundle, explicit flag, UUID fixture
path, exact config/remote/provider and marker. It checks readable failure,
Cancel without writes, explicit action, retained exact config, credential-free
new pin and usable listing afterward. These DEBUG hooks are absent in Release.

Native end-to-end consent/presentation acceptance, the real Google
reconfirmation and the overall Linux matrix remain open. No new installation,
notarization, commit, push or publication is claimed from compilation alone.
