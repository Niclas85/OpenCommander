# Full NTFS public distribution preparation — 2026-10-23

User explicitly requested the public NTFS-writing feature, approved creating the
Developer ID certificate/profiles, and supplied the CSR contact address privately.
No existing certificate revoked. Existing installed app and public GUI-only
preview remain unchanged in this preparation.

## Completed

- Apple portal was already signed into team WB497999XX. Developer ID Application
  G2 creation available; no existing Developer ID certificate found initially.
- Native Certificate Assistant reached the CSR form, but the Mac subsequently
  locked. Automatic native access failed; no screen unlock or bypass attempted.
- Read-only Security API check found the existing login keychain unlocked.
  `create-developer-id-csr.swift` disables interactive authentication in its own
  process, creates a new dedicated permanent RSA2048 key, and
  signs a public PKCS#10 request using Apple's Security framework. It never
  exports the private key, handles a login password or unlocks a keychain.
  The request included isExtractable=false, but a later read-only key-reference
  query reported extractable=true (item metadata omitted the field). Therefore
  nonextractability is NOT claimed; the platform's export policy was not changed
  and the private key was never exported. Earlier helper wording was corrected.
- CSR saved0600 in ignored `.build-native/developer-id-20261023.chUfNT/`.
  Independent `openssl req -verify -noout` returned verify OK. Contact email
  not copied into tracked source/docs or public release artifacts.
- Public CSR submitted through the normal Apple portal file chooser. Apple
  created Developer ID Application certificate A95GLWW9PX, downloaded and imported
  normally. Valid local signing identity SHA1:
  F1E94882CE21B463C2243767E8BEC333A51FEFCB, expires2027-11-22.
- Created and downloaded Developer ID profiles for exact existing app/module IDs:
  OpenCommander Mac Developer ID 20261023 and
  OpenCommander NTFS 2 Developer ID 20261023. Host uses Mac Catalyst, module Mac.
  CMS-decoded profiles passed strict model checks: exact team/application identity,
  ProvisionsAllDevices=true, no ProvisionedDevices field, no debug entitlement,
  and module FSKit entitlement=true. Actual profile expiry2044-10-18; portal
  availability/certificate dates are different. No device identifiers published.
- `test-macos-ntfs-distribution.py`:6 synthetic policy tests pass. The read-only
  full distribution gate refuses the installed Debug build as intended. This
  does not establish a positive signed/notarized public package test.
- Unsigned Release Catalyst arm64 build with hardened runtime and no Debug dylib
  succeeded: `parity-20261023-developer-id-release-build.log`. Product at
  `.build-native/developer-id-release/Build/Products/Release-maccatalyst/OpenCommander.app`.
  Exact NTFSModuleV2 identity, OPENCOMMANDER_NTFS3G_EXPERIMENTAL write marker,
  NTFS access helper, cloud argument helper and SSH helper all present. Nothing
  stripped. No app installation, FSKit registration or disk mount performed.

## Signing and notarization boundary / remaining work

After explicit approval, `authorize-developer-id-codesign.swift` added one
sign-only ACL for `/usr/bin/codesign` to the exact new key, matched to the new
certificate by public key. Existing ACLs and prompt policies were preserved;
no partition list, other key, password or keychain lock state was changed.
Independent readback confirmed the narrowly scoped ACL. A timestamped signing
probe then passed.

`sign-macos-ntfs-release.sh` signed a separate full Release app copy, including
the writable FSKit module, three helpers and Mac bridge, with Developer ID,
hardened runtime and secure timestamps. Both distribution profiles were embedded.
Strict deep signature verification and the Security-framework FSKit preflight
passed. Candidate: `.build-native/developer-id-signed-20261023/OpenCommander.app`.
The initial full distribution gate refused it at `xcrun stapler`, as expected
before notarization. A later relative-path issue in stapler validation was fixed
by passing a canonical absolute app path (without accepting input symlinks).

User explicitly approved Apple's internal-use API agreement at action time.
The access request was submitted and approved. The separately authorized
`OpenCommander Notarization` team key was created with Developer role only.
The initial one-time download could not be located. After separate explicit
approval, only that unused key was revoked and an equivalent Developer-role
replacement created. The replacement download was captured directly with the
documented download event, moved outside the repository to a private directory
(0700, key file0600), validated with Apple, and stored in a local Keychain profile.
No key contents were printed, committed, bundled or published. Publisher
credentials must remain private and must never be required by end users.

Apple accepted submission 45f4a718-6c78-4f5e-9e94-e1b3966bc1a2 on 2026-10-23,
with statusSummary "Ready for distribution". Submitted ZIP SHA256:
40ca0b60b1e28c687f6d8b2cbe21d35b4de088005eb610ed4ef1c07133eddcf8.
The ticket was stapled successfully. Direct absolute-path stapler validation and
Gatekeeper assessment passed (source=Notarized Developer ID).

Remaining: complete full packaging gate and publish verified GitHub assets.
Ship matching GPL engine source/vendor archive/notices with the full binary.
The GUI-only public preview is not silently described as NTFS-capable.

## Post-publication installation regression / r2

Installation of the exact GitHub download preserved the previous app in ignored
`.build-native/notarized-install.PVgR43/OpenCommander.previous` and retained user
settings. App startup and Gatekeeper passed. Mounted NTFS image testing found a
real runtime failure: taskgated reported `Unsatisfied entitlements:
application-identifier` for the native FSKit module, despite notarization success.
The native profile authorizes `com.apple.application-identifier`, not the
Catalyst-only unprefixed identity. The release was immediately marked with this
failure rather than continuing to claim runtime readiness.

The signer now emits the unprefixed identity only for the Catalyst host, never
the native module. The distribution gate checks restricted identity entitlement
authorization for both bundles, including regression tests that refuse the
original notarized package. Revision r2 is separately signed and submitted.
No personal volume was mounted or written, and the failed test image detached.

Apple accepted corrected submission 730f8b7a-4174-4ad7-bba8-a75036243b82.
The corrected app was stapled, passed the strengthened distribution gate and
installed at `/Applications/OpenCommander.app`. The normal app started with
existing settings/locations. With its existing extension approval unchanged,
`test-fskit.sh` completed successfully (exit0), log:
`.build-native/parity-20261023-installed-r2-ntfs-test.log`.
Mounted tests passed Unicode/case-preserving listing, case-only rename, exact
access/modify/create timestamps, copy metadata preservation, create/read/write,
copy/rename/replace/delete/truncate/fsync. After detach, Apple's independent
read-only NTFS implementation verified persisted bytes, Unicode, rename/delete
state and exact timestamps; the test image was detached again. Engine safety
regressions also passed. No physical user disk was touched and no reboot used.

## Building the iCloud runtime for a new arm64 release

Use Go 1.27.4 and the upstream `v1.75.2` source archive from
[rclone](https://github.com/rclone/rclone/archive/refs/tags/v1.75.2.tar.gz).
The builder checks the archive SHA-256, applies the repository patch, builds
the iCloud and local backends with the required CLI commands, and collects
the runtime notices. Use a new output directory on a volume with build space.

```sh
sh scripts/build-macos-icloud-runtime.sh /absolute/rclone-v1.75.2.tar.gz /absolute/new-icloud-runtime /absolute/go
sh scripts/sign-macos-ntfs-release.sh /absolute/OpenCommander.app /absolute/new-signed-output "$OPENCOMMANDER_SIGNING_ID" /absolute/host.provisionprofile /absolute/ntfs.provisionprofile /absolute/new-icloud-runtime
```

The full NTFS release gate checks the helper's Developer ID, hardened runtime,
signing team, identifier and bundled notices. The signed helper supplies
iCloud browsing and the iCloud path proof. An older package without the helper
can still use stock rclone for ordinary iCloud browsing. The path proof
requires the signed helper. Other providers continue using stock rclone.


## Mac build 568 recheck on 2 December 2026

All eight distribution policy tests passed. The signed Build 568 package
passed the checks preceding stapling validation, including the current
bundled iCloud runtime notices, Developer ID signatures, writable FSKit
entitlement, helper and distribution profiles. The package had no stapled
notarization ticket, so the release check stopped at that step. The
currently installed Build 530 predates the notice layout required by this
check. Its installed extension passed the exact signature and entitlement
check. FSKit discovery then reached its timeout before any image attachment.

The standalone NTFS engine passed 18 groups on a new NAS-backed image,
including metadata, Unicode renaming, replacement rollback, full-volume
handling, directory paging and persistent readback. This run exercised the
engine directly. The mounted FSKit recheck is still open. No physical disk
was used.

The mounted recheck on the installed Build 530 then passed. The registry
initially listed an unused Build 563 test copy under the same module
identifier. Removing that registration left the installed module as the
sole registered match. The test mounted a new 64 MiB image, confirmed
the exact installed signed worker, exercised writes and metadata, then
verified the persisted data through Apple's separate read-only NTFS
implementation. The image was ejected. The Build 568 stapling status
remains as reported above.

## Mac build 569 mounted recheck on 2 December 2026

The exact signed Build 569 extension passed the mounted FSKit write suite
on a new 64 MiB test image. The test verified the executable path and file
identity of each worker before writing. After detach, Apple's separate
read-only NTFS implementation confirmed the contents and timestamps and
refused writes with EROFS.

A second run launched a signed copy through Launch Services before mounting
another isolated NTFS image. The worker identity again matched Build 569.
The open app copied from the real SMB share to NTFS and back using F5.
Separate reads confirmed exact bytes, including through a second read-only
SMB mount. Both copies could be undone after app restarts. The test mapped
the exact persisted destination to the corresponding History action.
With the test image remounted read-only the app refused F5, produced no
new job or History item, and left the image hash unchanged.

The first mount attempt chose an old project-directory registration and
failed. The private test registrations were withdrawn after the successful
runs. The production installation remained at Build 530. Physical USB media
were absent. The evidence is in the acceptance ledger under DEVICE-04.

In a separate refresh follow-up, Build 569 used the installed Build 530
worker. The destination count changed from 11 to 12 automatically after
F5, and an independent filesystem read matched the copied bytes. The
accessibility probe initially saw only a subset of rows. Typing the new
filename into the destination pane's existing name filter brought up the
file from the current list without a new listing request or app restart.

## Lokaler NTFS-Kurztest unter macOS 27.2.1

2. Dezember 2026. Zwei kurze native Funktionsprüfungen unter macOS 27.2.1 verwendeten den signierten Mac-Build 569 und den separat am aktiven Prozess verifizierten FSKit-Treiber des gleichen Builds. F5 kopierte eigene Dateien von APFS auf ein 64-MiB-NTFS-Testabbild und zurück. Die Zielbytes stimmten jeweils exakt. Die Historie machte beide Kopien nach getrennten App-Neustarts rückgängig. Der Nur-Lese-Mount verweigerte die Kopie mit einer konkreten Meldung und erhielt die Abbildprüfsumme. Im eigenen Aktualisierungstest erhöhte sich der Dateizähler im NTFS-Bereich von 11 auf 12. Der Namensfilter fand die neue Datei in derselben Sitzung ohne Neustart oder manuelles Aktualisieren. Der Nachtest war nötig, weil der vorherige Prüfer beim unfiltrierten Bereich nur einen sichtbaren Zeilenausschnitt abfragte. Die eigenen Abbilder wurden getrennt und entfernt. Das echte Elements-Laufwerk war nicht verbunden. Die vollständige Dateisystemmatrix bleibt offen.

## Signierter Mac-Kandidat 570

Der vollständige Mac-Catalyst-Kandidat mit NTFS-Erweiterung, Hilfsdienst und iCloud-Laufzeit wurde kompiliert und mit Developer ID signiert. Tiefe Codesign-Prüfung und die Prüfung von Identität, Sandbox und FSKit-Berechtigung der Erweiterung bestanden. Die signierte App bestand die sichtbaren Nachtests für F5/F6/Cmd-Z, Scrollleisten und die lokalisierte AppKit-Ablehnung der Ordnerzuordnung. Das eigene NTFS-Abbild liess sich schreibbar einbinden, aber die beobachteten Worker stammten aus älteren Bundles. Der Prüfer beendete den Versuch vor einem Schreibtest. Die vorübergehende Build-570-Registrierung wurde entfernt. Der installierte Build 530 und seine registrierte Erweiterung blieben erhalten. Der exakte FSKit-Schreibtest für 570 steht aus.

2. Dezember 2026. Die signierte vollständige Mac-App Build 570 kopierte eine eigene Datei per F5 auf das 64-MiB-NTFS-Abbild. Der tatsächlich aktive FSKit-Prozess stammte aus dem installierten Build 530. Der Dateizähler aktualisierte sich in derselben Sitzung von 11 auf 12. Der Filter fand die neue Datei ohne Neuladen. Die Quell- und Zielbytes stimmten exakt und das eigene Abbild wurde entfernt. Der Test der exakten Erweiterung 570 bestand Signatur und 18 Prüfgruppen des NTFS-Engines. macOS lud beim Einhängen aber weiterhin den installierten Worker. Der Lauf brach deshalb vor dem Schreibtest für die Erweiterung 570 ab. Er hielt keinen Mount offen und entfernte die eigene Kandidatenregistrierung. Der zweite Vorlauf liess die Installationsregistrierung bestehen, weil der vom Test gestartete ältere Worker nach dem Aushängen weiterlief. Die vollständige Dateisystemmatrix und der Schreibtest der exakten Erweiterung 570 bleiben offen.

2. Dezember 2026. Der Vergleich der signierten arm64-FSKit-Bundles 569 und 570 ergab identische Bytes in allen 42 dateibasierten Mach-O-Sections einschliesslich der ausführbaren Instruktionen, geladenen Daten und Swift-Metadaten. Das Erweiterungs-Info.plist stimmt nach Ausklammern der Buildnummer überein. Die signierten Entitlements sind ebenfalls gleich. Die Mach-O-UUID und die vollständige signierte Binärdatei unterscheiden sich. Damit ist die Übereinstimmung des Nutzcodes mit dem physisch getesteten Build 569 belegt. Die macOS-Auswahl des Workers aus dem neu signierten Build 570 bleibt ein separater offener Laufzeitnachweis.

Der Signaturvergleich zwischen installiertem Build 530 und Kandidat 570 ergab dieselbe Bundle-ID, dasselbe Entwicklerteam, dieselbe App-Kennung und dieselben deklarierten Schlüsselbund-Zugriffsgruppen. Das ist ein Identitätsnachweis. Die tatsächliche Übernahme vorhandener Anmeldungen wurde mit diesem Vergleich nicht geprüft.

2. Dezember 2026. Nach Beenden des vom vorherigen Test gestarteten inaktiven FSKit-Prozesses wurde Build 570 in einer temporären Registrierung ohne konkurrierende OpenCommander-Erweiterungen geprüft. Vor dem Eingriff wurden fehlende NTFS-Mounts, offene Datenträger und angeschlossene physische externe Laufwerke kontrolliert. Die native App behielt ein separates Testprofil. Signaturprüfung und 18 NTFS-Engine-Prüfgruppen bestanden. Beim Einhängen des eigenen 64-MiB-Abbilds meldete FSKit ausdrücklich, dass die isolierte Erweiterung deaktiviert sei, und beendete den Mount mit Exit 69. Der Lauf führte keine Schreibprüfung mit der Erweiterung 570 aus. Das Abbild wurde ausgeworfen. Danach war ausschliesslich die Original-Erweiterung der installierten App registriert und deren App-Prüfsumme stimmte mit der Ausgangsfassung überein. Der Mac blieb in derselben Boot-Sitzung. Die Aktivierung und der Schreibtest dieser getrennten Registrierung bleiben offen.
