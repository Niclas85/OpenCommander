# Independent cloud transfer clients, 30 October 2026

Continuation of `mac-coordinated-transfers-2026-10-30.md`. Installed production remains Developer-ID signed/stapled Build29. No new installation, account rebind, credential grant, live cloud mutation, commit/push or release. No host restart or personal deletion.

## Implementation

CloudFileClient now supplies independentTransferClient, preserving the existing transport, cancellation transport, configuration identity pin, clock and wait dependencies. Each clone owns its core RemoteFileClient, progress callback, recovery location, cancellation request IDs, listing cache and cooldowns. It shares only a browser-family read epoch.

A mutation invalidates that shared epoch before and after acknowledgement. On its next display read, a peer clears its own cached listing/cooldown and invalidates coalesced reads; an old in-flight response is rejected when its epoch no longer matches. The post-configuration-await error path also rechecks the epoch before considering fallback.

Weak browser/read-state registries allow a browser to close while a transfer survives. A reopened browser rejoins that surviving epoch. A display-name-only settings change preserves the epoch; changes to provider/config/remote/root create a new family. This registry is per saved endpoint, not proof that two separate endpoint profiles refer to different storage. Direct dependency-injected constructors remain isolated.

CommanderTransferClientFactory resolves every request from current saved settings. Cloud and remote profiles must resolve exactly once and validate; removed, duplicated and unknown endpoints are refused. The native OneDrive endpoint must match the currently configured public client ID. It returns fresh per-job CloudFileClient/RemoteFileClient or native OneDrive independent clients with the previously tested shared authentication owner. The factory does not present login UI, store credentials or reuse a visible browser's mutable transfer state. Actual account identity checks remain mandatory in CloudTransferCheckpoints before work.

The factory and shared scheduler are still not instantiated by ViewController. Canonical provider/storage alias resolution, foreground mutation ownership, queue admission, prompt ownership and common cloud cards remain required before this is a native feature/parity claim.

## Fresh evidence

Persistent directory `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- `cloud-peer-r6.log`, exit0, **6 groups**. Synthetic transports and MemoryTokens only; no real config, Keychain or online account.
- Actual peer mkdir invalidates an established rate-limit cached-listing fallback. After the synthetic cooldown expires, browser reload contains the new entry.
- Two actual CloudFileClient download tasks reach distinct transport requests. Cancel one; only that request is cancelled. The second completes with exact verified byte content, and browser/job progress callbacks remain separate. Only that task's own OpenCommander-Remote staging directory is removed.
- An actual outstanding pre-mutation listing response is delivered after a peer mkdir and refused; a subsequent read shows the new entry.
- Closed browser actually deallocates; after a location rename, reopened browser still joins the live transfer epoch and refuses stale cached fallback.
- Direct injected clients do not accidentally share global state.
- Fresh factory resolution returns independent cloud/remote/native clients, reflects changed roots, refuses removed/duplicate/unknown endpoints and an old native endpoint after settings change. Native login check uses MemoryTokens, not real Keychain.

Earlier r1/r2 compilation/fixture failures and r3 interrupted fixture are not passes. In r3 the synthetic delayed-list flag also delayed the mutation's prerequisite read; the exact owned process was confirmed live and terminated143, then fixture setup corrected. Final fixture has a30-second failure watchdog. r4/r5 were interim successful runs. The real production cooldown was not removed to make tests pass: the injected clock advances61seconds only in synthetic fallback checks.

`catalyst-cloud-peer-r8.log` and final `catalyst-cloud-peer-r9.log`: TEST BUILD SUCCEEDED, frozen packages, isolated test bundle ID, Build30. r9 includes the display-name-only epoch fix. No native UI case executes during build-for-testing. The clone needs its extension detached and an ad-hoc signature refreshed before further visible tests. Production extension unchanged.

The Apple CI job includes `sh tests/run-cloud-peer-tests.sh`. No complete 158-case claim or ledger status promotion is made.

## Storage-identity research and next action

Do not use rclone config userinfo as a generic storage/account identity implementation. Its official [command source](https://github.com/rclone/rclone/blob/master/cmd/config/config.go) explicitly requires the backend UserInfo feature. The30-Oct retrieved non-test backend sources for [Drive](https://github.com/rclone/rclone/tree/master/backend/drive), [Dropbox](https://github.com/rclone/rclone/tree/master/backend/dropbox), [OneDrive](https://github.com/rclone/rclone/tree/master/backend/onedrive) and [iCloud Drive](https://github.com/rclone/rclone/tree/master/backend/iclouddrive) contain no UserInfo implementation/mention. This research does not claim a live capability test of the bundled runtime. Source URLs/hashes/counts are recorded in `rclone-capability-research.json`.

Configured roots also change the meaning of a relative path: Google's official [root_folder_id and team_drive documentation](https://rclone.org/drive/) confirms these can change the filesystem starting point. A profile UUID or config-path hash is therefore insufficient to prove non-overlapping storage. Implement provider-specific stable root/account identity and root-prefix/alias resolution through the existing pinned configuration lease, without exposing tokens, before wiring real cloud admission to the shared coordinator. Unknown alias roots must not be falsely declared distinct or counted as full parallelism support.

## Wiederholungsprüfung am 11. November

Die aktuelle Cloud-Client-Suite r1512 lief mit 100 PASS-Zeilen durch. Vier getrennte Tests beendeten ausschließlich den jeweiligen Testprozess nach einer bereits gespeicherten simulierten Provider-Änderung. Die Unterbrechungen deckten Zielveröffentlichung und Quellablage jeweils mit und ohne Ersetzen ab. Ein neuer Prozess erkannte den gespeicherten Zustand ohne doppelte Mutation. Eine inzwischen veränderte Quelle stoppte die Bereinigung. Rückgängig stellte beide Seiten wieder her.

Lauf r1513 prüfte zehn Gruppen mit unabhängigen Cloud-Clients. Ein Schreibvorgang eines Clients machte eine ältere Ordnerantwort eines anderen Clients ungültig. Beim Abbruch eines von zwei Downloads lief der andere mit bytegenauem Ergebnis weiter. Die Wiederholungsprüfungen verwendeten isolierte Testtransporte und testweise gespeicherte Anmeldedaten im Arbeitsspeicher. Die echten Anbieter und die native Oberfläche waren daran nicht beteiligt. Die Protokolle liegen in `cloud-client-restart-r1512.log` und `cloud-peer-restart-r1513.log` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`.
