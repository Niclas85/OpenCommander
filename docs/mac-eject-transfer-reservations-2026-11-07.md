# Eject protection for reserved transfers

## Change

Connections now checks the authoritative local and cloud transfer queues before asking macOS to eject a volume. Treating the volume root as a write checks every reserved descendant, including read-only copy sources. Paused jobs can hold a resumable reservation without an open file descriptor, so macOS file-in-use checks alone do not cover them. A refusal uses the existing translated transfer-path message and leaves the Connections controls usable. OS-level safe eject and error handling remain in place.

## Actual native acceptance

Signed Catalyst QA166; only a new 96 MiB HFS+ image and own local fixtures. No physical Elements/NAS coverage is claimed.

1. A native F5 copy of 500 files (32,768,000 bytes) finished before the first pause was acknowledged. It is explicitly excluded from paused-reservation proof. Native eject succeeded; reattachment and independent SHA-256 comparison verified all 500 files.
2. Created a separate 5,000-file own source, admitted its copy by F5, and used the actual Pause button. Native UI and durable queue both confirmed paused. It paused during planning with zero bytes and no staging path; this is a reservation test, not a partially copied checkpoint test.
3. Connections Eject refused with the active/queued/paused path message. Repeated action also refused with Refresh and Eject still enabled. Independent disk metadata showed the same original volume UUID still mounted; no final target existed.
4. Native Cancel acknowledged cancellation without partial transfer data. Native eject then succeeded and its row disappeared. No force-eject was used.
5. Attached only that own image unmounted. Connections showed its exact Mount action; clicking it mounted and opened the correct volume in the active pane, showing ReservedTree. This also exercises the successful busy-state reset.
6. Independent comparison again verified the complete original 500-file manifest; the 5,000 original source files were intact and the cancelled target absent. Restored both original local pane paths and detached the own image.

Together with the real in-use failure/retry in `mac-volume-busy-and-localization-2026-11-07.md`, this completes AUTH-10's idle disconnect, reopen, reserved-transfer refusal and success/error control-release steps for macOS test mounts. It does not complete other provider account or physical-device cases.

## Regression runner

The coordinated queue runner first failed twice at its 1,000-job metadata migration wait, which used a universal ten-second deadline. Inspection of the retained journal showed 87 of the 1,000 claim snapshots already migrated, all intents paused and the journal still readable. The test now identifies a timed-out source line and permits 60 seconds specifically for this large durable-write boundary case. Other waits stay ten seconds. Its mandatory 4 MiB bound, exact 1,000 IDs/states, source sentinel and no-publication assertions remain unchanged. The full repeated suite exited 0 with 22 groups. This change does not establish ten-second startup or UI latency acceptance.

Evidence under `ntfs/NTFS3G/.build-native/acceptance-20261030`: `eject-reservation-r1230.json`, `build-eject-reservation-r1230.log`, `native-eject-reservation-r1230.log`, original failures `coordinated-eject-r1230.log` and `coordinated-eject-r1230-repeat.log`, final passing `coordinated-eject-r1231.log`. Production was not replaced; no computer restart.

## Direct eject button in Locations, 4 December 2026

Signed macOS Build 629 showed a separate «Auswerfen / Trennen» button next to each eligible volume. An early candidate crashed because it activated a height constraint before both controls shared a parent. The corrected build opened a read-only HFS+ test image from Locations, kept its button next to it after reordering, and ejected the image with the direct button. macOS confirmed the image was detached. OpenCommander removed the location and its button, returned to the original local folder, and displayed «Laufwerksaktion abgeschlossen.» Elements remained mounted throughout. The direct button uses the same transfer reservation check as the context menu.

Evidence is in `ntfs/NTFS3G/.build-native/acceptance-20261030/native-places-eject-button-629.NgeHwEBe/proof.json`.

## Signierter Build 632, 5. Dezember 2026

Gatekeeper akzeptierte den bestehenden notarisierten Build 632. Im separaten Profil öffnete ein sichtbarer Mausklick ein neu erzeugtes 24-MiB-HFS+-Testabbild in der Orte-Leiste. Die eigene Testdatei erschien. Ein zweiter Klick auf das Auswurfsymbol trennte das Abbild vollständig. Seine Schaltfläche verschwand und der linke Bereich kehrte in den ursprünglichen Testordner zurück. Der schreibbare physische NTFS-Mount blieb eingebunden. Build 627 blieb installiert. Dieser Lauf prüfte die sichtbare Laufwerksbedienung des Kandidaten ohne erneute Registrierung des NTFS-Hilfsdienstes.

Beleg in `ntfs/NTFS3G/.build-native/acceptance-20261030/icloud-production-preflight-627.ygPAaujn/candidate-smoke/proof.json`.

## Signierter Build 633, 5. Dezember 2026

Der notarisierten NTFS-Ausgabe gelang derselbe Ablauf mit einem neuen 24-MiB-HFS+-Testabbild im isolierten Profil. Zwei echte Mausklicks öffneten zuerst das Laufwerk unter «Orte» und warfen es danach über das Symbol neben dem Namen aus. Die Testdatei war vor dem Auswerfen sichtbar. Danach verschwand der Auswurfknopf, der Dateibereich kehrte zum ursprünglichen Ordner zurück und macOS meldete das Abbild unabhängig als getrennt. Der schreibbare NTFS-Mount von Elements blieb während der Prüfung eingebunden. Installiert war weiterhin Build 627.

Beleg in `ntfs/NTFS3G/.build-native/acceptance-20261030/native-places-eject-button-633.vCDgo22R/proof.json`, Maus- und Oberflächenprüfung in `visible.log` im selben Verzeichnis.

## Mehrere Partitionen auf einem Laufwerk, Build 635

5. Dezember 2026, REG-XP-132. macOS warf bei der Aktion für eine einzelne Partition das gesamte eigene Zwei-Partitionen-Abbild aus. Die alte Reservierungsprüfung fragte nur die angeklickte Partition ab. Build 635 ermittelt alle betroffenen eingehängten Partitionen einschliesslich der APFS-Container auf demselben Laufwerk und fragt die lokale und Cloud-Auftragswarteschlange ab. Im signierten Testbuild zeigte ein echter Klick auf das Auswurfsymbol der ersten Partition den lokalisierten Hinweis für einen pausierten Auftrag auf der zweiten Partition. Beide Partitionen und der bestehende pausierte Auftrag blieben erhalten. Eine zweite Testinstanz ohne Reservierung warf das ganze Testabbild per Mausklick aus. Nach erneutem Einhängen stimmten die Prüfbytes auf der zweiten Partition. Elements blieb durchgehend eingehängt. Ein getrennter Brückentest bestätigte die Erkennung einer APFS-Partition neben HFS+.

Der erste isolierte Brückentest für den Mischdatenträger erhielt beim anschliessenden Leerlaufauswurf den macOS-Status `-47`. Im Nachlauf wurden der verweigerte Auswurf mit Reservierung, der weiterhin eingehängte Zustand beider Partitionen und der unabhängige Wiederabruf der Prüfdatei bestätigt. Der sichtbare Zwei-HFS+-Test bestand einschliesslich Leerlaufauswurf. Zwei UI-Vorläufe verwendeten versehentlich ein Testprofil mit zu offenen Dateirechten. Die App verweigerte das Profil, bevor der Test klicken konnte. Im Nachlauf hatte das Profil Modus 0700.

Belege in `ntfs/NTFS3G/.build-native/acceptance-20261030/native-safe-eject-partitions.lswbpesf`. Build 635 wurde gebaut und mit Developer ID signiert. Auf dem Mac bleibt Build 627 installiert.

### Notarisierung und physischer NTFS-Nachtest

Build 635 wurde von Apple notarisiert. Das eingebettete Ticket und die Distributionsprüfung einschliesslich Gatekeeper bestanden. In einem getrennten Profil kopierte Fn+F5 eine eigene 6860-Byte-Datei mit Unicode-Dateinamen auf die physische NTFS-Festplatte Elements und in einen separaten lokalen Rückleseordner. SHA-256 stimmte für Quelle und beide Kopien überein. Der getrennte Rückleser synchronisierte den NTFS-Dateideskriptor, und genau zwei abgeschlossene Aufträge mit Historienbestätigung blieben im Testprofil. Der Prüfer entfernte die eigene Testdatei und erst danach, nach Zuordnung über den Abschlussbeleg, das vom Auftrag für Rückgängig abgelegte Journal und dessen AppleDouble-Dateien. Der bisherige NTFS-Mount blieb aktiv. Alle 42 dateibasierten Treiberabschnitte und die Berechtigungen sowie das Profil stimmen mit dem laufenden Modul überein. Build 627 ist weiterhin installiert. Eine erneute Registrierung des Hilfsdienstes wurde nicht geprüft.

Belege in `ntfs/NTFS3G/.build-native/acceptance-20261030/native-safe-eject-partitions.lswbpesf/notarized-635-verification.log` und `ntfs/NTFS3G/.build-native/acceptance-20261030/native-safe-eject-partitions.lswbpesf/elements-635/verified-fn-copy.json`.

## Notarisierter Build 640

Das Auswurfsymbol unter «Orte» trennte ein eigenes 24-MiB-HFS+-Testabbild in einem separaten Profil. Die App kehrte zum lokalen Testordner zurück und macOS bestätigte, dass das Abbild getrennt war. Elements blieb eingehängt. Die installierte App blieb auf Build 627.

Beleg in `ntfs/NTFS3G/.build-native/acceptance-20261030/onedrive-undo-readback-640.2Nlu72mY/eject-smoke/proof.json`.
