# OpenCommander für Mac – Papierkorb ab Build 731

## Löschen

Bei lokalen Dateien öffnet **Löschen** die Auswahl. Der Dialog zeigt den Ort und berechnet die Grösse im Hintergrund. Auf Laufwerken mit stabiler Kennung kann man die bevorzugte Option vormerken. Das Häkchen markiert die Wahl beim nächsten Mal. Die Sicherheitsabfrage bleibt erhalten.

* **macOS-Papierkorb** verwendet den Papierkorb des Systems. Auf externen Laufwerken können dessen versteckte Ordner unter Windows sichtbar sein. Der Speicherplatz wird erst durch endgültiges Löschen frei.
* **OpenCommander-Papierkorb** wird bei SMB und unterstützten WebDAV-Freigaben angeboten. Er benötigt Schreibrechte am Ablageort. Ein servereigener Papierkorb kann zusätzlich aktiv sein.
* **Endgültig löschen** oder **Umschalt + Löschen** überspringt den Papierkorb nach Bestätigung. OpenCommander legt keine Wiederherstellungskopie an. Der Vorgang lässt sich auch mit ⌘Z nicht rückgängig machen. Bei einer Fehlermeldung können einzelne Elemente bereits entfernt sein.
* Bei Cloud-Verbindungen gelten die Lösch- und Wiederherstellungsregeln des Anbieters. Die lokale endgültige Löschung wird dafür nicht angeboten.

## Wiederherstellen und Aufräumen

**Orte › Papierkorb** zeigt erreichbare Löschungen aus der OpenCommander-Historie mit ursprünglichem Pfad, Datum und Grösse. Zum Wiederherstellen oder Löschen einen Eintrag wählen. **Angezeigte Einträge leeren** betrifft nur die aufgeführten Einträge. Andere Löschungen sind gegebenenfalls über den macOS-Papierkorb oder die verlinkten Online-Papierkörbe erreichbar.

Neue lokale Löschaufträge bündeln ihre Hilfsdaten pro Benutzer und Dateisystem in einem versteckten Ordner mit dem Präfix `.OpenCommanderTrash-`. Auf der Systemplatte liegt er im Benutzerordner. **Datenträger bereinigen** entfernt nach Bestätigung nur geprüfte, leere Hilfsordner bekannter abgeschlossener Löschaufträge. Nicht mehr zuordenbare Altordner, unbekannte Inhalte und Wiederherstellungsdaten bleiben erhalten. Beim Installieren findet keine Bereinigung statt.

## Automatisierte Prüfung

Auf dem Mac im Repository ausführen. Der exFAT-Lauf verwendet ein neu erzeugtes, geprüftes virtuelles Laufwerk.

```sh
sh tests/run-desktop-trash-tests.sh
sh tests/run-exfat-transfer-tests.sh --trash
sh tests/run-transfer-queue-tests.sh
sh tests/run-handbook-tests.sh
python3 ios/localization_parity_test.py
```

Für den sichtbaren Test nur eigene Testdateien auswählen. Den Papierkorb mit fremden oder bereits vorhandenen Einträgen nicht leeren. Die Wiederherstellung anhand des ursprünglichen Inhalts prüfen. Eine zweite Datei endgültig löschen und prüfen, dass sie weder im Papierkorb noch als rückgängig machbare Aktion erscheint.

## Nachprüfung vom 30. Dezember 2026

| Bereich | Nachweis | Grenze |
| --- | --- | --- |
| Installierter Build 731, APFS | Im eigenen Tab über die Maus die erste Testdatei in den macOS-Papierkorb gelegt, über Orte wiederhergestellt und bytegleich mit der Sicherung verglichen. Eine zweite gesicherte Datei über beide Bestätigungen endgültig gelöscht und Abwesenheit geprüft. | Der Klicktest nutzte einen Testordner im normalen Fenster. |
| NTFS | Vier Fälle zur Wiederherstellung und zum endgültigen Löschen über macOS- und privaten Papierkorb auf einem frischen 64-MiB-NTFS-Abbild bestanden. Schutz unbekannter Hilfsordnerinhalte und logische Dateigrösse geprüft. Vier weitere Schutztests lokal. | Kein physisches Laufwerk angeschlossen. Nur den Lauf mit geprüftem Treiberpfad und Speicherabbild aus Programme werten. |
| NAS | 86 PASS-Ausgaben der lokalen Journal- und Absturztests. | Kein SMB-Zugriff auf Public. Dies ist kein Live-Nachweis für den Papierkorb. |
| Online-Clients | 5 Anbieter mit simulierten Löschantworten für Dateien und Ordner sowie 5 Kontingenttests bestanden. | Keine Aussage über aktive Konten. |
| Google Drive, iCloud, OneDrive | Eindeutige kleine Textdateien mit Backup, Uploadstatus und Anbieterzugehörigkeit überprüft. Den nativen Löschweg separat mit dem Code aus dem Mac-Projekt ausgeführt. Alle drei Namen anschliessend im jeweiligen Web-Papierkorb gefunden. | Kein Klicktest der direkten Online-Verbindungen. Der OneDrive-Platzhalter liess sich nach dem Upload nicht erneut herunterladen. Stattdessen den zuvor verglichenen Testinhalt anhand eindeutiger Kennung, Zeitstempel, Typ und Grösse zugeordnet. |
| Dropbox | Upload und koordinierte Entfernung im synchronisierten Ordner bestätigt. | Web-Anmeldung für die Bestätigung unter «Gelöschte Dateien» erforderlich. |
| pCloud | Automatisierter Anbietertest erfolgreich. | Keine angemeldete Web-Sitzung für den Live-Test. |

### Fehler und Nachtest

- Bei der ersten NTFS-Prüfung wurden weitere Kopien des Treibers aus einer Test-App und aus Video-Paketen gefunden. Die zusätzlichen Registrierungen entfernt und die installierte Erweiterung neu registriert. Erst nach Abgleich der laufenden Binärdatei mit der installierten Datei war der Lauf gültig. Treiber SHA-256 `57289d4e4147394c63d9a46269f8a40d4f09b2c95fcfeeff30618ff04d2d1a03`.
- Build 731 zeigte bei 14 Byte Nutzdaten 4 KB belegte Blöcke an. Für die Anzeige dieselbe logische Grösse wie im Löschdialog verwenden. Bei der Wiederholungsprüfung auf den Betrag neben dem Eintrag und die Gesamtsumme achten.
- Der alte OneDrive-Link mit dem Parameter id=recyclebin öffnete eine unpassende Ansicht. Die bestätigten Ziele sind [OneDrive](https://onedrive.live.com/recycle) und [iCloud Drive](https://www.icloud.com/iclouddrive/#/recently_deleted). Nach der Korrektur beide Menüeinträge im neu gebauten Programm nochmals anklicken.
- Keine vorhandenen Wiederherstellungsdaten oder fremden Papierkorbeinträge entfernen. Für Windows und Linux dieselben Prüfungen mit den jeweiligen nativen Papierkörben wiederholen.

Zusätzliche Befehle für die Nachprüfung

```sh
sh tests/run-ntfs-transfer-tests.sh --trash
sh tests/run-nas-journal-tests.sh
sh tests/run-cloud-client-tests.sh --provider-trash-only
```

Build 732 wurde als lokale Release-Konfiguration erfolgreich kompiliert. Die installierte Version bei diesem Test war Build 731.

## Abschluss mit Build 732 am 30. Dezember 2026

- Dropbox zeigte die zuvor synchronisierte Datei `OC731-Dropbox-bd7ee692.txt` unter «Gelöschte Dateien» mit Wiederherstellungsoption.
- pCloud EU über das in OpenCommander hinterlegte Profil und dessen Laufzeit getestet. `OC732-pCloud-e6f472952186.txt` hochgeladen, bytegleich zurückgelesen und unmittelbar vor dem Löschen die eindeutige unveränderte Dateikennung geprüft. Nach der Anbieter-Löschung war die Datei aus der aktiven Liste verschwunden. Den exakten Namen im angemeldeten Safari-Papierkorb bestätigt. Die direkte API-Abfrage des Papierkorbs hatte keine Bestätigung geliefert. Kein Web-Papierkorb wurde geleert.
- Damit wurden bei allen fünf Anbietern die Testobjekte im jeweiligen Online-Papierkorb nachgewiesen. Die vorangegangenen Prüfungen erfolgten über verschiedene Zugriffswege. Das ist kein vollständiger erneuter Klicktest aller Anbieter mit 732.
- Die NTFS-Erweiterung protokolliert bei verweigertem Schreibzugriff eine feste Fehlerkategorie ohne Dateipfade. Die Meldung der App unterscheidet einen verweigerten Schreibzugriff von einer deaktivierten Erweiterung. Zugriffstests und Registrierungstests bestanden.
- Build 732 signiert, durch Apple notarisiert und in Programme installiert. Signaturen, Schreibmodul, Hilfsdienst, Notarisierung und Gatekeeper nach dem Austausch geprüft. Build 731 als Rückfallkopie behalten.
- Der installierte NTFS-Treiber 732 wurde über Pfad und geladene Binärdatei geprüft. Alle vier lokalen Schutztests und vier Papierkorbfälle auf einem neu erstellten 64-MiB-Abbild bestanden. Das Abbild wurde ausgeworfen.
- Am physischen 5-TB-USB-Laufwerk Elements verweigerte der Treiber bei gesetzter NTFS-Markierung «dirty» zunächst korrekt den Schreibzugriff. Nach gesondert freigegebener, begrenzter Reparatur mit ntfsfix am ausgehängten Laufwerk und erfolgreicher Nachprüfung meldete OpenCommander unter Verbindungen «NTFS-Schreibzugriff aktiv». Dies war keine vollständige Prüfung der gesamten Platte. OpenCommander repariert Datenträger nicht automatisch.
- Der Test auf Elements akzeptierte nach Abgleich beider Laufwerkskennungen und des Einhängepunkts auch den von macOS gemeldeten Treibernamen openntfs. 64 KiB geschrieben, synchronisiert, erneut geöffnet und bytegleich gelesen. Die vier Papierkorbfälle auf dem Laufwerk bestanden. Die vier zusätzlichen Schutzprüfungen liefen lokal. Nach Korrektur der Testbereinigung für die wiederhergestellten Dateien und ihre AppleDouble-Begleitdateien bestand der gesamte Wiederholungslauf einschliesslich Aufräumen. Bestehende Papierkorbeinträge blieben erhalten.
- Die SMB-Freigabe war weiterhin nicht erreichbar. Die früheren lokalen NAS-Journaltests ersetzen diesen Test nicht.
