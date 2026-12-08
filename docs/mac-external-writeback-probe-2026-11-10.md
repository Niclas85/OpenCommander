# Externe Full-Cache-Einbindung: verzögertes Backend

## iCloud Drive auf macOS mit lokalem rclone-NFS-Export

Im kontrollierten Vergleich lieferte derselbe eigene iCloud-Export mit `locks` einen Besitzmarkierungsfehler `EPERM`. Mit `locallocks` liess sich das Attribut schreiben und zurücklesen. Die übrigen verwendeten NFS-Optionen waren gleich. Das automatische `rclone nfsmount` verwendete auf diesem Mac `locks`.

Für einen eigenen, ausschliesslich an `127.0.0.1` gebundenen rclone-NFSv3-Export wurde der Mount mit diesen Optionen geprüft. `PORT` ist der feste TCP-Port dieses lokalen rclone-Servers. `MOUNT` bezeichnet das dafür vorbereitete lokale Verzeichnis.

```sh
mount_nfs -o "vers=3,tcp,port=${PORT},mountport=${PORT},locallocks,soft,timeo=10,retrans=2" \
  127.0.0.1:/ "${MOUNT}"
```

Im signierten Build 675 kopierte F5 mit dieser Einbindung alle 32’768 Bytes. Die Karte meldete 100 Prozent und «Synchronisierung unbestätigt». Die getrennte Anbieterabfrage fand zu diesem Zeitpunkt keine Datei. Der Hinweis blieb nach dem Neustart der Prüf-App sichtbar. Rückgängig vor dem Anbieter-Nachweis schützte die Kopie und zeigte die fehlende Serverprüfung an. Nach der Veröffentlichung bestätigten ein unabhängiger Download und zwei Anbieterabfragen dieselbe Objekt-ID und die exakte SHA-256-Prüfsumme. Die separat erforderliche externe OneDrive-Einbindung bleibt offen.

Die aktuelle Mac-Erkennung ordnet auch einen manuell eingehängten `rclone serve nfs`-Export dem Anbieter zu, wenn der vom Kernel gemeldete Loopback-Port eindeutig zum lokalen rclone-Prozess und zur privaten Konfiguration gehört. Im signierten Build 676 war die echte schreibgeschützte Einbindung als iCloud Drive gekennzeichnet. Der Ort öffnete den richtigen Bereich und die Testdatei bot im Kontextmenü die Online-Pfad- und Anbieter-Aktionen an. Die Dateibytes stimmten mit dem separaten Anbieterabruf überein.

r1288 verwendet das vorhandene rclone mit eigenem lokalem Backend, privater leerer Konfiguration und eigenem Cache/Mount-Verzeichnis. Keine Cloud-Konten oder persönlichen Dateien beteiligt. Tatsächlicher macOS-NFS-Mount, Server laut eigenem Protokoll ausschließlich127.0.0.1, VFS-Cache full, Writeback10s, Bandbreitenlimit8KiB/s, synthetische64KiB-Datei. Kein simuliertes Mount-Flag und keine neue Berechtigung.

Der Dateisystem-Schreibaufruf dauerte57,093s. Nach lokalem Abschluss waren die unabhängig gelesenen Backendbytes noch nicht vollständig. Nach67,194s ab Beginn waren sämtliche65536Bytes und SHA256 im Backend exakt. Der Test endete regulär mit Exit0, hängte den eigenen Mount aus und der rclone-Prozess endete mit0. Eine weitere unabhängige Prüfung bestätigt Backend-SHA und Mount-Abwesenheit.

Die erste Zwischeninterpretation der langen blockierenden NFS-Schreibphase war voreilig. Während der anschließenden Diagnose beendete sich der Test selbst regulär. Ein danach gestartetes ausschließlich auf den eigenen Mount gerichtetes umount-f fand bereits keinen Mount mehr und endete1 mit „not currently mounted“; es brach den Test nicht ab. Dieses Diagnoseergebnis bleibt getrennt erhalten und ist kein Fehler des regulär erfolgreichen Testlaufs. Es wurde weder ein Prozess neu gestartet noch eine Zeitgrenze abgeschwächt.

Nachgewiesen ist die reale lokale Writeback-Grenze: lokaler Abschluss allein beweist keine Synchronisation. Nicht nachgewiesen sind Online-Inhalte echter Anbieter, die vollständige C1/D1-Matrix oder native UI-Aussagen während dieses Mounts. CLOUD-12 bleibt environment_required für die tatsächliche Provider-Abnahme. Dies ist kein neuer vollständiger manueller Pass.

Evidenz unter ntfs/NTFS3G/.build-native/acceptance-20261030: writeback-fixture-r1288.json, writeback-result-r1288.json, writeback-detach-r1288.json. Eigene Fixture /private/tmp/OpenCommander-Writeback-g7q2a1qq mit Backend, Cache und bereinigtem rclone.log zur Nachprüfung erhalten.

## Hinweis in der Warteschlange

Der aktuelle Quellstand speichert bei abgeschlossenen Dateisystem-Aufträgen zu erkannten CloudStorage-, iCloud-, Netzwerk- und FUSE-Zielen den Hinweis „Externe Synchronisierung unbestätigt“. Die Auftragskarte zeigt ihn auch in der kompakten Ansicht. Ein normaler lokaler Auftrag behält seinen bisherigen Status. Die Projektion des gespeicherten Auftrags wurde nach erneutem Laden auf Deutsch und Englisch geprüft.

Lauf r1520 klassifizierte einen echten rclone-NFS-Testmount mit vollständigem VFS-Cache als externes Ziel und das benachbarte APFS-Verzeichnis als lokal. Eine eigene 32-KiB-Datei war nach dem lokalen Schließen bereits bytegleich lesbar. Das separat gelesene Backend enthielt die identischen Bytes nach rund fünf Sekunden. Der Mount wurde ausgehängt. Der Lauf prüfte den Schreibvorgang über das Dateisystem und die Zielklassifikation direkt. Er verwendete keinen echten Provider-Account und keine App-Oberfläche.

Die Nachweise stehen in `transfer-sync-notice-r1519.log` und `writeback-classification-r1520.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`. CLOUD-12 bleibt für die ursprüngliche Provider-Matrix offen.

## Signierter Build 47

Build 47 enthält den Hinweis und den aktuellen exFAT-Kopierweg. Der vollständige Mac-Catalyst-Build mit der schreibfähigen NTFS-Erweiterung wurde signiert und von Apple notarisiert. Die Paketprüfung bestätigte das eingebettete Ticket, die Verteilungsprofile, die NTFS-Helfer und Gatekeeper. Die deutsche und englische Meldung wurde im signierten Programm nachgewiesen. Die Testinstanz startete mit einem frisch angelegten getrennten Profil und wurde anschließend beendet.

Die native Oberfläche war bei gesperrtem Mac unerreichbar. Die Prüfung der Anzeige und die Installation stehen weiter aus. Die Nachweise liegen in `production-b47-r1523.log`, `signed-b47-startup-r1526.json`, `distribution-b47-r1527.log` und `release-b47-inputs-r1527.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`.

## Warteschlangenlauf mit verzögertem Writeback in Build 57

Lauf r1672 verwendete den Kopiermotor und die Warteschlange des installierten Quellstands Build 57. Ein eigener lokaler rclone-NFS-Export lief mit vollständigem VFS-Cache und acht Sekunden Writeback-Verzögerung. Bei lokal abgeschlossenem Auftrag war die 32-KiB-Datei über den Mount bytegleich lesbar. Die unabhängig gelesene Datei im Backend war noch nicht vollständig. Der gespeicherte Auftrag lieferte zu diesem Zeitpunkt den Hinweis „Externe Synchronisierung unbestätigt“.

Die unabhängige Prüfung verglich anschließend alle Bytes und den SHA-256 im Backend. Ein neuer Prozess las dieselbe Auftragskarte mit weiterhin unbestätigtem Synchronisierungsstatus. Damit bleibt der gespeicherte lokale Abschluss von der unabhängigen Backend-Prüfung getrennt. Das virtuelle Testlaufwerk wurde ausgeworfen. Der Lauf prüfte die Daten der Auftragskarte. Die sichtbare Darstellung und die vollständige Matrix mit echten Cloud-Anbietern bleiben offen. Protokoll ist `nfs-queue-writeback-r1672.log`.

Lauf r1673 bestätigte die drei Writeback-Prüfschritte erneut. Protokoll ist `nfs-offline-writeback-final-r1673.log`.

## Anbieterzuordnung bei parallelen rclone-Mounts

Lauf r1675 verwendete zwei gleichzeitig eingebundene, schreibgeschützte rclone-NFS-Exporte mit eigenen lokalen Testdateien. Der erste Mount wurde über den Systemalias `/tmp` gestartet. Der zweite verwendete vollständigen Cache und `--vfs-write-back`. OpenCommander konnte beide Pfade lesen, ordnete dem zweiten aber keinen Anbieter zu.

Der Erkenner akzeptiert jetzt die geprüften rclone-Optionen für Writeback, Cachegröße, Mindestfreiraum, Cachealter und Prüfintervall als reine Cache-Parameter. Unbekannte Optionen, Anbieter-Overrides und unsichere Konfigurationspfade bleiben durch die bestehenden Prüfungen abgewiesen.

Lauf r1677 bestätigte die getrennte Zuordnung von Google Drive und Dropbox und las aus beiden Mounts jeweils die richtige Testdatei. Die Anbieterangaben stammten aus eigenen synthetischen Konfigurationen, die erst nach dem Start der lokalen Exporte eingetragen wurden. Die Testläufe verwendeten keine Cloud-Konten. Beide Mounts wurden ausgehängt. Die Protokolle sind `rclone-pair-baseline-r1675.log`, `rclone-pair-regression-r1677.log` und `cloud-storage-r1676.log`.

Build 58 wurde signiert, notarisiert, mit getrenntem Profil gestartet und unter `/Applications/OpenCommander.app` installiert. Der Start bestätigte die gespeicherte Historie, die Warteschlangen und die Online-Ordnerauswahl. Die macOS-Startsitzung blieb gleich. Die Speicherort-Suite bestand 18 Prüfungen ohne und 19 Prüfungen mit den beiden rclone-Mounts. Der installierte NTFS-Treiber bestand 26 Prüfungen mit einem eigenen Testabbild. Nachweise sind `distribution-b58-r1678.log`, `postinstall-b58-r1679.json` und `installed-ntfs-b58-r1679.log`. Der vollständige Test der Anbieter, Symbole und Kontextmenüs bleibt offen.

### Vier Anbieter in der App geprüft

Im nativen Lauf r1834 öffnete der signierte Build 85 ein getrenntes Testprofil mit vier gleichzeitig eingebundenen, schreibgeschützten rclone-NFS-Laufwerken. Die App zeigte die vier Ortsnamen und die jeweiligen Symbole für Google Drive, Dropbox, OneDrive und iCloud Drive. Die Bedienungshilfe lieferte die dazu passenden Anbieternamen. Ein Rechtsklick öffnete auf jedem Ort das Kontextmenü. „Ort bearbeiten“ wählte jeweils die passende Zeile in den Einstellungen aus.

Jeder Ortsknopf öffnete den richtigen Einhängepfad. Die native Vorschau von `proof.txt` zeigte in jedem Laufwerk den eigenen, eindeutigen Testinhalt. Ein unabhängiger Vergleich bestätigte unveränderte SHA-256-Werte der Testdateien und privaten Testkonfigurationen. Alle vier Einbindungen wurden ausgehängt, und die macOS-Boot-Sitzung blieb gleich.

Die Anbieterangaben stammten aus eigenen synthetischen Konfigurationen. Die Daten lagen in lokalen Testverzeichnissen. Der Lauf belegt Erkennung, Darstellung, Kontextmenü und Dateizugriff für diese vier rclone-Einbindungen. Die vollständige C1-Matrix mit echten Anbieterkonten steht separat aus. Build 85 bleibt installiert.

Der wiederholbare Test `sh tests/run-cloud-storage-tests.sh --rclone-mount-providers` prüft die getrennte Erkennung und die Inhalte aller vier Einbindungen. Nachweise sind `native-rclone-four-r1834.json`, `native-rclone-four-r1834.log` und `rclone-four-providers-r1834.log` im Abnahmeverzeichnis `ntfs/NTFS3G/.build-native/acceptance-20261030`.

### 29. November 2026 – Pfadprüfung und Cache-Zustand

Die Prüfung vergleicht den privaten Konfigurationspfad mit `realpath`.
Foundation kann den Darwin-Temporärpfad als Alias ausgeben, obwohl beide
Schreibweisen dieselbe Datei bezeichnen. Die Suite lief mit 32 bestandenen
Prüfschritten und vier gleichzeitig eingebundenen rclone-Testmounts
durch. Sie wies für den Google-Prüfsummenpfad vorhandene Cache-Dateien,
zwischenzeitliche Cache-Schreibzugriffe, symbolische Links im Zielpfad
und mehrdeutige Einstellungen ab. Das Protokoll liegt unter
`cache-realpath-rerun.8aDRs7/provider.log`. Die Einbindungen nutzten
eigene lokale Testdaten mit synthetischen Anbieterangaben.
