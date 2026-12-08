# Queued cloud download publication through the NAS engine, 30 October 2026

Continuation of `mac-independent-cloud-clients-2026-10-30.md`. Production remains signed/stapled **1.3 Build29**. The development candidate is not installed, committed, pushed or released. No personal files/accounts changed and no computer restart. Read-only device check: external physical devices0, mounted SMB volumes0. WebDAV remains excluded.

## Software implementation

CloudDownloadPublication now selects NASExclusiveCopy automatically for a real SMB destination, instead of refusing it or passing it to the native exclusive-rename engine. Its test-only call option can force this same exclusive-publication branch on own local fixtures; it cannot disable NAS selection on a real SMB volume. Native plans remain backward compatible with an absent optional engine flag.

The outer job persists the chosen conflict decision and approved previous portable-content/metadata fingerprint. Its publication state binds the exact NAS immutable plan as well as the already verified private cloud payload. The existing NAS engine still owns its non-atomic, exclusively created/tagged destination, partial-byte checkpoints, private previous-version backup, metadata handling and reconnect checks. An incomplete NAS target can be visible; it is not advertised as verified completion.

Read-only NAS integration helpers now expose an inspected journal, stable immutable plan fingerprint, initial untouched-plan matching, and verified Copy Undo. The immutable plan excludes mutable offsets/ownership-progress/device IDs but includes its ID, source/target, entries/digests/portable metadata, previous content proof, move intent and volume tokens. A create() completed immediately before saving the outer stage pointer can be adopted only if that initial plan still exactly matches the private source and approved destination. Other stages are never adopted or deleted.

Completed publication is rechecked against every expected ownership marker, path/type/device, digest, directory child set, portable metadata and previous-version backup. Undo capture is verified again afterwards; a changed destination cannot be adopted into a fresh success record. This verification does not require the downloaded source still to exist, so private payload cleanup after acknowledged History does not destroy the Undo proof.

FileUndoRecord now optionally persists an exclusive-publication proof containing the stage, immutable plan digest and prior portable metadata fingerprint. Later Undo rechecks that engine plan, markers, target metadata and backup, including after loading History. A runtime built without NAS support fails closed on this proof. Older records without it decode as before. Backups and target-side stages remain available after outer/private download cleanup.

Native publication retains its existing private-stage/rename/receipt behavior. NAS Pause preserves the visible exclusively owned partial prefix and actual worker acknowledgement. A verified copy receipt wins late cancellation; a late Move cancellation leaves the cloud source intact until explicit retry, as before. Source retention uses the existing account/version-checked move journal only after a verified local receipt.

## Fresh evidence

Logs under `ntfs/NTFS3G/.build-native/acceptance-20261030/`:

- **`cloud-nas-publication-r5.log`, exit0: 12 existing checkpoint groups plus43 download groups.** Synthetic transport and own local filesystem fixtures only. This is not a real SMB/network acceptance.
- The six normal publication scenarios execute through both native and exclusive engines: file, tree including empty/Unicode descendants, replacement, KeepBoth, move and replacement-move. Exact bytes, source lifetime, one acknowledged History row, private checkpoint retirement and Undo are checked.
- Both engines refuse an approved destination changed before execution; visible external bytes and recovery checkpoint remain.
- Both execute an actual queue Pause inside byte copying, await the stopped worker, resume the same job and verify exact output. Native target remains private; exclusive target is a nonempty exact owned prefix shorter than the source.
- Both exercise real late Copy/Move task cancellation after durable receipt. Copy completion remains owned; Move source remains until explicit retry and Undo.
- Nine original native and **seven additional exclusive actual child SIGKILL9 boundaries**: exclusive engine-created, stage-saved, wrote-uncheckpointed bytes, retained-previous before acknowledgement, local-published, copy-receipt-saved and source-retained. Same persisted queue ID/plan resumes, verifies bytes, records one History entry and undoes. No host restart.
- Four exclusive tamper cases load the Undo from the actual History store after private checkpoint cleanup: destination attributes, backup attributes, removed destination ownership marker, modified engine plan. Undo refuses each before changing destination/backup. Restoring only that owned fixture's original baseline permits exact Undo; cloud source stays intact.
- Three original post-kill refusal cases remain: changed receipt stage pointer, published target and remote source.
- `history-exclusive-proof-r1.log`, exit0: **15 History groups**, including actual kill boundaries and migration/ownership isolation.
- `local-exclusive-proof-r1.log`, exit0: **38 PASS lines** in the existing local queue regression suite.
- `catalyst-cloud-nas-r10.log`: **TEST BUILD SUCCEEDED**, frozen packages, isolated test bundle ID, Build30. A build does not execute native UI cases; the clone needs its extension detached/signature refreshed before further launch.

r1–r4 logs are earlier development/repeat evidence, not extra coverage counts. Final checkpoint test compilation enables OPENCOMMANDER_NAS so persisted ownership proofs execute the production conditional verification branch. Forcing the exclusive engine on APFS still does not simulate SMB's network metadata/cache/remount behavior or force FileUndoRecord's SMB-only copy-back restoration branch.

`tests/run-nas-exclusive-tests.sh` was invoked without a live fixture and correctly refused immediately with its fixture-argument message; no test executed and this is not counted as a pass. Current absence of mounted NAS/Elements is authoritative. Live cloud→NAS, network disconnect/remount, server-specific metadata tolerance and NAS/Elements restore remain open. PendingCloudDownload's strict destination device/inode check also still needs volume-aware remount integration. The general queued cloud UI/namespace/foreground integration remains unfinished.

## Reversible fixture space cleanup

Only completed own CloudDownload fixture roots from r1–r4 were archived; exact prefixes/UUIDs/owner and absence from live process arguments checked. `cloud-download-r1-r4-fixtures.tar.gz` contains115 roots; gzip integrity and root-name inventory verified before removing the originals. Reclaimed523.2MiB. `fixture-archive-r1-r4.txt` records it. Final r5, other test fixtures, production files and personal data untouched. Original old fixture paths in these logs are now in this archive and need extraction into /private/tmp to inspect; logs were retained.

The158-case ledger remains complete=false; no full native/cloud/NAS status promotion follows from synthetic totals.


## Lesende SMB-Metadatenprüfung und Bilddateien am 11. November

Die lesende Metadatenprüfung verwendet die Synchronisierung auf SMB, um zwischengespeicherte Attribute nach Möglichkeit zu aktualisieren. Meldet der Server für diesen Lesezugriff `ENOTSUP`, `EOPNOTSUPP` oder `ENOSYS`, kann die App den bereits vorhandenen Vergleich von geöffnetem Objekt und erneut gelesenen Pfad-Metadaten fortsetzen. Echte Verbindungs-, Ein-/Ausgabe- und Deskriptorfehler bleiben Fehler. Die Synchronisierung für Daten, Änderungen und Journal-Schreibvorgänge bleibt verpflichtend.

Die NAS-Journalsuite bestand 51 Prüfschritte. Sie prüfte die drei fehlenden Synchronisierungsfunktionen als kontrollierte Fehlerfälle beim Lesen und Schreiben sowie echte Deskriptor- und Schreibfehler. Ein lokal erzeugtes JPEG und WebP mit Unicode-Dateinamen wurden über die produktive exklusive Kopierlogik kopiert. Die SHA-256-Werte stimmten überein, und beide Zieldateien ließen sich als 2×2-Pixel-Bilder dekodieren. Nachweis ist `nas-read-flush-and-media-r1445.log`.

Die Bilderprüfung verwendete lokale Testpfade und die produktive NAS-Kopierlogik. Der autorisierte NAS-Host antwortete beim TCP-445-Test nicht, und es war kein SMB-Laufwerk eingebunden. FILE-12 bleibt für den echten Cloud-zu-SMB-Transfer und für nicht unterstützte Funktionen beim Schreiben von Metadaten teilweise geprüft.

Der erste Release-Build brach wegen Speichermangels ab. Nach Archivierung eigener Testdaten und Bereinigung erzeugter Compilerdateien gelang die Wiederholung. Build 45 wurde von Apple notarisiert und mit NTFS-Schreibunterstützung installiert. OneDrive öffnete den bisherigen Ordner ohne erneute Anmeldung. Die Historie und die gespeicherten Aufträge blieben inhaltlich gleich. Das separate NTFS-Abbild bestand 26 Prüfschritte und wurde nach dem Auswerfen archiviert. Der Mac wurde nicht neu gestartet. Nachweise sind `production-b45-retry-r1447.log`, `install-b45-r1449.json`, `installed-startup-b45-r1450.json` und `installed-ntfs-b45-r1450.json`.

## Bilddateien auf der echten SMB-Freigabe

Die produktive Cloud-Warteschlange kopierte `Grüße.jpg` und `日本語.webp` von einem kontrollierten Cloud-Testadapter auf die echte SMB-Freigabe. Die Kopie wählte den SMB-Übertragungsweg automatisch. Der unabhängige Vergleich bestätigte exakte Bytes und beide Bilder liessen sich dekodieren. Beide Historieneinträge wurden dauerhaft gespeichert. Rückgängig entfernte jeweils die Zielkopie und erhielt den ursprünglichen Inhalt. Die NAS-Journalsuite bestand zusätzlich 55 Prüfungen, darunter die tolerierte fehlende Lese-Synchronisierung und die weiterhin gemeldeten Schreib- und Metadatenfehler. Der Kopiertest nutzte einen Testadapter. FILE-12 bleibt für einen angemeldeten Cloud-Anbieter und fehlende Schreib-Metadatenfunktionen am Server teilweise geprüft. Nachweise sind `cloud-smb-images-b124-r1924.log` und `nas-metadata-b124-r1924.log`.

Der Live-Nachtest in Build 124 verwendete die bestehende OneDrive-Anmeldung der installierten App. Zwei eigens erzeugte Bilder wurden hochgeladen und anschliessend mit F5 auf das echte SMB-Testziel kopiert. Beide Karten meldeten Abschluss. Die unabhängige SHA-256-Prüfung und Dekodierung bestätigten beide Kopien einschliesslich der Unicode-Namen. Beide Downloads wurden über ihre Historieneinträge rückgängig gemacht. Danach wurden die beiden eigenen Uploads separat rückgängig gemacht. Der Namensfilter ergab keine Treffer mehr, die lokalen Originale behielten ihre Prüfsummen und die App zeigte wieder die früheren Ordner. Das separate Profil hätte eine eigene Anmeldung verlangt. Ein Server mit nicht unterstützten Schreib-Metadaten und die vollständige D1-Matrix bleiben offen. Nachweis ist `onedrive-smb-proof-r1925.json`.
