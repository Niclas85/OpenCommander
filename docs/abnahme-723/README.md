# Ubuntu-Abgleich mit macOS Build 723 am 24. Dezember 2026

[Ergänzung zu 16 Linux-Regressionen](linux-regressionen-16.md)

[Linux-Nachtest mit externen Sync-Ordnern und korrigierter pCloud-Erkennung](linux-723.md)

Die fünf direkten Online-Orte haben den Live-Test auf Ubuntu bestanden. Der abschliessende Dialog wurde zusätzlich mit OneDrive geprüft. Windows bleibt offen. Die hier verfügbaren Geräte und Sitzungen erlaubten keine Ausführung auf einem physischen Windows-PC.

## Bezugsstände und Pakete

- macOS `macos-v1.3-build723` bei `b69d3b72631de68053bd55ed62495bfd3c6484e5`. Grundlage waren die Versionshinweise in `docs/releases/macos-ntfs-2026-12-17.md` und `ios/CLOUD-STORAGE-STATUS.md`.
- Windows-Übergabe vom 8. Dezember, Falllisten und Quellstand von `codex/windows-v197-release` und `windows-v197` bei `b4aed738a6b4df612535908319577542640cf7e7`. Der tatsächlich ausgecheckte Branch und die installierte EXE auf dem Windows-PC sind unbekannt.
- Fünf PNGs von `codex/windows-macos-ui-reference` bei `780b6e61579ac58a3834f11709d323872c071303`. Hauptfenster und iCloud stammen aus den Builds 542 und 656. Die Suchbilder haben keine bestätigte Build-723-Zuordnung.
- Linux-Zweig `codex/file13-wayland-move`. Beide lokalen Pakete sind OpenCommander 0.3.25rc13 für x86_64. Die Git-IDs in den Belegen benennen die lokalen Build-Commits. Der gemeinsame GitHub-Commit fasst Produkt, Tests und Bericht auf dem bisherigen Branch-Stand zusammen.

| Paket | Lokaler Quellstand | SHA-256 des Archivs |
| --- | --- | --- |
| A · fünf Anbieter | `4534f1e6d79c24977debc20f7b7fc4c4f96bd832` | `a19c9333ef6105e3a169e5b54e0b3f198304beb0e55804c254114322d6ea6895` |
| B · endgültiger Dialog | `7f1510325945679c0d32a26985c8a535dfb142e9` | `2e2676c25e06fb4a917657146f798e8ffcbc32432fda1460e6f07f0cca175bc0` |

Die Paketprüfung von B bestätigte den Quellstand und den Start aus dem entpackten Archiv einschliesslich GUI-Kopie, Bildanzeige, Download, Lokalisierung und Offline-Handbuch. Der lokale GNOME-Starter verweist auf B. Die vorherige Installation blieb erhalten. Die Pakete mit lokaler Google-Anwendung und die unbearbeiteten Aufnahmen bleiben privat.

## Anbieter-Papierkorb

Die Linux-App lief auf dem Ubuntu-Rechner in einem isolierten X11-Testdesktop mit echten Anbieterzugängen. Jeder direkte Online-Ort war auf einen eigenen Testordner begrenzt. Pro Durchlauf wurden A.txt und B mit inside.txt markiert. Z-control.txt blieb unmarkiert. Nach dem Löschen, nach Aktualisieren und nach einem regulären App-Neustart zeigte die Liste nur die Kontrolle. Die Historie zeigte Uhrzeit, Anbieter, Ergebnis und den Weg zur Anbieterwebsite.

| Anbieter | Direkter Online-Ort und Bedienung | Papierkorb im Browser | Wiederherstellung mit Struktur und SHA-256 einschliesslich Kontrolle | Sync-Ordner |
| --- | --- | --- | --- | --- |
| OneDrive | A · Entf, zusätzliche gemeinsame Auswahl von fünf befüllten Ordnern | 7 Einträge identifiziert und wiederhergestellt | 8/8 Dateien, 6/6 Ordner | Client fehlt |
| Google Drive | A · Entf, bestehende App-Freigabe | 2 Einträge im Papierkorb wiederhergestellt | 3/3 Dateien, 1/1 Ordner | Client fehlt |
| Dropbox | A · Werkzeugleiste | 2 Einträge unter «Gelöschte Dateien» wiederhergestellt | 3/3 Dateien, 1/1 Ordner | Client fehlt |
| iCloud Drive | A · Entf | 2 Einträge unter «Zuletzt gelöscht» wiederhergestellt | 3/3 Dateien, 1/1 Ordner | Client fehlt |
| pCloud EU | A · Kontextmenü, direkte EU-API | 2 Einträge im Papierkorb wiederhergestellt | 3/3 Dateien, 1/1 Ordner | Client fehlt |
| OneDrive | B · Entf, zuerst Esc, danach explizit bestätigt | 2 weitere Einträge wiederhergestellt | 3/3 Dateien, 1/1 Ordner | Client fehlt |

In Summe wurden 17 Objekte im Browser wiederhergestellt. Die unabhängige Nachprüfung bestätigte alle 23 Dateiinhalte inklusive sechs unveränderter Kontrolldateien und alle elf Ordner. Die Testobjekte blieben wiederhergestellt. [Paket A mit Prüfsummen](linux-online.json) und [Paket B mit Serverprüfungen](linux-paket-nachtest.json) enthalten auch SHA-256-Werte der lokalen App-Aufnahmen.

Beim ersten OneDrive-Lauf überschnitt sich eine zusätzliche Serverabfrage nach dem Neustart mit der Browser-Wiederherstellung. Der Screenshot zeigt nur die Kontrolle. Die Zusatzabfrage ist für diesen Zeitpunkt nicht verwertbar. Beim separaten Durchlauf mit B war die Serverprüfung vor der Wiederherstellung abgeschlossen. Abbrechen liess die Auswahl auf dem Server und die Historie unverändert. Bestätigen erzeugte genau einen dauerhaften Eintrag. Der private lokale Papierkorb blieb leer.

Die Prüfung auf fehlende Inhaltsdownloads und lokale Wiederherstellungskopien stützt sich auf den Codepfad, automatisierte Befehlsprüfungen und die Historieneinträge. Es gab keinen Netzwerkmitschnitt. Für den Inhaltsvergleich wurden Daten vor dem Löschen und nach dem Wiederherstellen gelesen. Windows-Papierkorb und Sync-Clients sind damit nicht abgedeckt.

## Änderungen und ergänzende Prüfungen

- «Löschen» in der Werkzeugleiste und im Kontextmenü sowie Entf verwenden dieselbe Aktion. «In den Papierkorb legen» nennt die betroffenen Namen, zeigt bei mehr als sechs die vollständige Liste in den Details und hat Abbrechen als sichere Vorgabe. Der endgültige Dialog wurde für Deutsch und Englisch automatisiert geprüft.
- Nach Teilerfolg trennt die Historie bestätigte und unbestätigte Namen und erklärt die Wiederherstellung. Der Fehlerfall wurde kontrolliert simuliert. Die Prüfung auf unklare Sync-Zuordnung und auf den pCloud-WebDAV-Alias deckt die Sperre der lokalen Ersatzlöschung ab.
- Bei OneDrive war die Zugangsfrist abgelaufen. Bei Google wurde nur in einer isolierten Kopie die Ablauffrist vorgezogen. Beide Anbieter erneuerten die Anmeldung tatsächlich und zeigten die Kontrolldatei nach Neustart ohne neue Zustimmung. Die private Konfigurationsdatei hatte Modus 0600. Die direkte Anzeige nach Browserabschluss, Störungen bei der Anmeldung, Kontingentfehler und Reparieren wurden automatisiert geprüft. Ein echter Widerruf des produktiven Zugangs unterblieb.
- Paket B kopierte je eine Testdatei über die bestehenden SMB- und pCloud-EU-WebDAV-Verbindungen. Beide Zielprüfsummen stimmten. Rückgängig entfernte nur die lokalen Kopien. Beide Quellen blieben unverändert. Lokales SFTP mit Passwort, Schlüssel und verschlüsseltem Schlüssel sowie HTTPS-WebDAV liefen in automatisierten Integrationstests.
- Die Sichtprüfung von B umfasste die beiden Dateifenster, aktiven Rahmen, Werkzeugleiste, Orte, Historie, Suchdialog und iCloud-Dialog in heller und dunkler Darstellung. Die iCloud-Anleitung ist scrollbar. Exakte optische Gleichheit zu 723 ist mit den verfügbaren Bildern nicht belegbar.
- Gezielt automatisiert geprüft wurden auch Serveradressen und Protokolle, SMB-Freigaben, Status, Trefferpfad, Hilfelinks, Orte-Scrollleiste, Drag innerhalb der App, Parallelität 1–4, Fortschritt, Neustart, Pausen, Konflikte, Rückgängig und Seitenabbau nach dem Entfernen abgeschlossener Übertragungen. Kein neuer SAFE-06-Dauerlauf.

## Zählweise und offene Abnahme

[149 unterschiedliche automatisierte Tests](linux-automatisiert.csv) bestanden im letzten jeweiligen Lauf. Die 197 Aufrufe enthalten Überlappungen und Nachtests. In der gemeinsamen Gruppe schlugen zuerst sechs von 34 Prüfungen fehl. Einzeln bestanden alle sechs. Nach dem expliziten Freigeben eines zweiten Qt-Testfensters und seiner Ereignisfilter bestanden alle 34 zusammen. Keine Zeitgrenze wurde gelockert. Die letzte Änderung betraf ausschliesslich den Testaufbau. Drei Testadressen sind im Register anonymisiert.

Der [bisherige Linux-Stand](../linux-abnahme-2026-12-24.md) bleibt bei 179 von ursprünglich 191 Fällen, davon drei mit dokumentierten Abweichungen und zwölf ausgenommen. Die Live- und Automatisierungsergebnisse oben erhöhen diesen Zähler nicht.

Die [158 Windows-Fälle](windows-fallabgleich.csv) umfassen 85 P0, 72 P1 und einen P2. Alle 533 Zuordnungen der [300 Regressionseinträge](windows-regressionsabgleich.csv) verweisen auf vorhandene Fall-IDs. In dieser Sitzung wurden auf Windows 0 Fälle und 0 Regressionen ausgeführt. Die Quellprüfung von Windows-Anmelde- und Sync-Schnittstellen ersetzt den Systemtest nicht.

Für die Windows-Abnahme fehlt eine zugängliche Sitzung auf dem physischen Windows-PC mit Checkout, Build-Werkzeugen, EXE und angemeldeten Clients. Offen sind dort insbesondere die fünf direkten Anbieterläufe, Sync-Zuordnung, Online-Platzhalter und ausstehende Uploads in Unterordnern bei OneDrive und Dropbox, Explorer-Drag-and-drop, der geschützte Windows-Speicher samt Fehlerfällen sowie Paketbau und Nachtests. Für einen echten Widerruf ist eine getrennt widerrufbare Testanmeldung erforderlich.
