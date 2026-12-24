# OpenCommander auf Ubuntu im Vergleich mit macOS Build 723

Stand vom 24. Dezember 2026. Dies ist die Fortsetzung der Linux-Abnahme auf dem physischen Ubuntu-Rechner. Die Paket-GUI lief auf einem eigenen X11-Desktop mit temporären App-Profilen. Für echte Online-Orte wurden die bestehenden Anmeldungen und ausschliesslich eigene kleine Testobjekte verwendet. Die Berichte enthalten keine privaten Konto- und Verbindungsdaten.

[Nachtest der 16 Teilnachweise](linux-regressionen-16.md) mit 15 belegten Linux-Funktionszielen und offenem Dropbox-Widerruf. Die ursprünglichen Zähler bleiben unten zum Vergleich erhalten.

## Geprüfte Pakete

Alle drei Pakete tragen die Versionsnummer 0.3.25rc13 für Linux x86_64. Der Quellvergleich des Paketprüfers und der Start aus dem entpackten Archiv waren jeweils erfolgreich. Der Launcher des aktuellen Benutzers zeigt auf das dritte Paket. Die vorherigen Installationen und die Benutzerprofile blieben erhalten.

| Inhalt | Lokaler Build-Commit | SHA-256 des Archivs |
| --- | --- | --- |
| Externe Cloud-Ordner, Anmeldung, Oberfläche | `5f0922f770f6e0382b4b47b5ee5900fbaff8b8f2` | `d27c0e8b81b8ed4b0e8c654883be4b62c52f090a83814837254af02b3a311324` |
| Zusätzlich Erkennung von GNOME-Cloud-Mounts | `74a2afc6f03dec3a1047ea41b618d1db2f182867` | `0ae95ef794f773695d4f16b21d2624ce3faefef857b6897e6b8965ebf449ceeb` |
| Wiederaufnahme, Cloud-Diagnosen und lokale Datei-IDs | `83dce09db14738b0226ea04058a4f3149497778b` | `c262b617503ea578fdc4db42a66b49ecdac9abf2f2b5f2f703606686ac6d821d` |

Die Einzel-Commits bezeichnen die lokalen Quellstände der Pakete. Der Entwicklungsbranch enthält die Änderungen und die bereinigten Prüfberichte zusammen. Die private Google-Anwendung bleibt im lokalen Paket.

## Papierkorb mit echten Konten

Referenz ist `macos-v1.3-build723` bei `b69d3b72631de68053bd55ed62495bfd3c6484e5`. Die Linux-Umsetzung verwendet die Identität des aktiven rclone-Mounts, den lokalen Status des Schreibcaches und die direkte Anbieteroperation. Eine Übereinstimmung des Ordnernamens allein erlaubt keine Löschung. Bei unklarer Zuordnung kann der Benutzer einen passenden gespeicherten Online-Ort, die Verbindungsauswahl oder die Website öffnen. Dabei wird keine Auswahl automatisch auf ein anderes Konto übertragen.

| Anbieter | Direkter Online-Ort | Zusätzlicher Linux-Nachweis | Papierkorb und Rückkehr |
| --- | --- | --- | --- |
| OneDrive | [Entf und gemeinsame Auswahl von fünf Ordnern](linux-online.json), [Dialog-Nachtest](linux-paket-nachtest.json) | Ausstehender Upload in einem Unterordner verhindert das Löschen. Nach Upload eine Datei ohne lokale Cache-Kopie und den Ordner gemeinsam verschoben. | Zwei Einträge im Browser wiederhergestellt, vier Dateien und zwei Ordner geprüft |
| Dropbox | [Werkzeugleiste](linux-online.json) | Ausstehender Upload im Unterordner gesperrt, nach Abschluss gemeinsame Auswahl wie bei OneDrive | Zwei Einträge samt Unterordner und Inhalt wiederhergestellt, vier Dateien und zwei Ordner geprüft |
| Google Drive | [Entf](linux-online.json) | Externer FUSE-Mount, nicht lokal zwischengespeicherte Datei und befüllter Ordner | Zwei Einträge wiederhergestellt, drei Dateien und zwei Ordner geprüft |
| iCloud Drive | [Entf](linux-online.json) | Externer FUSE-Mount, nicht lokal zwischengespeicherte Datei und befüllter Ordner | Zwei Einträge wiederhergestellt, drei Dateien und zwei Ordner geprüft |
| pCloud EU | [Kontextmenü über den direkten EU-Zugang](linux-online.json) | Die echte GNOME-WebDAV-Freigabe zeigte zunächst die falsche lokale Rückfrage. Abgebrochen, SHA-256 unverändert. Nach Korrektur öffnete Entf eine Auswahl mit Verbindungen, Anbieterwebsite und Abbrechen. | Direkter Papierkorb und Rückkehr über die Website sind im Vorlauf belegt. Auf WebDAV wurde keine lokale Löschung bestätigt. |

Bei den vier externen Linux-Mounts waren nach der bestätigten Verschiebung, nach Aktualisieren und beim erneuten Öffnen nur die Kontrolldateien sichtbar. Die Browser-Wiederherstellung und der unabhängige Vergleich bestätigten 14 von 14 Dateien einschliesslich vier unmarkierter Kontrollen und acht Verzeichnisse. Die Namen der Ordner für OneDrive und Dropbox wurden vor der zweiten Phase nach Prüfsummenvergleich eindeutig gekennzeichnet. Das Register zählt pro Anbieter einen Dateisatz. Zwischenschritte oder Nachtests zählen nicht doppelt.

Beim ersten iCloud-Lauf endete das Zeitfenster des Testtreibers nach den Bestätigungen während der Listenabfrage. Der Serverzustand, das erneute Öffnen, Aktualisieren und die Wiederherstellung wurden separat geprüft. Der fokussierte Nachtest mit denselben geprüften Objekten belegte anschliessend den sofortigen Listenwechsel und die Aktualisierung. Die erneute Wiederherstellung ergab dieselben Prüfsummen.

Die Historie enthielt keine lokale Sicherung, der isolierte Papierkorb blieb leer. Die Datei wurde beim Verschieben nicht im VFS-Datencache angelegt. Für den Vergleich vor und nach der Browser-Wiederherstellung wurde der Inhalt separat gelesen. Diese Prüfungen verwenden keinen Netzwerkmitschnitt. Die wiederhergestellten Testobjekte blieben in den Testordnern. Die kurzlebige WebDAV-Testdatei wurde nach dem Vergleich entfernt.

[Prüfsummen, Paketprüfung und Bildnachweise](linux-sync-live.json)

## Änderungen gegenüber dem Vorlauf

- Die Prüfung des Schreibcaches berücksichtigt auch verschachtelte noch unbestätigte Dateien und Dateien ohne lesbare Bestätigung. Sie erfolgt vor dem ersten Auftrag der Gruppe und erneut vor jeder Anbieteroperation. Ein erst später gemeldeter Upload stoppt die verbleibenden Aufträge.
- Die App unterscheidet eine vorübergehend nicht lesbare Konfiguration oder einen Schreibfehler von einem Widerruf. Sie erzeugt beim Wiederöffnen eines fehlenden Cloud-Profils keine leere Ersatzdatei. Bei einem Google-Abfragelimit weist sie auf die Wartezeit hin. Automatisierte Prüfungen decken die Fehlerpfade ab. Die [früheren Live-Nachweise](linux-online.json) decken die Erneuerung von OneDrive und Google und den Neustart ab. Kein echter Zugang wurde widerrufen.
- Die Suche übernimmt die Feldanordnung und die Bedienelemente aus `CommanderToolsController.swift`. Der markierte Text ist im hellen und dunklen Design lesbar. Der Pakettest fand die Datei im Unterordner und zeigte den ganzen Pfad. Das Online-Fenster berücksichtigt die nutzbare Bildschirmgrösse. Die iCloud-Anleitung und die Schaltflächen waren in beiden Designs bei 1640 × 900 vollständig sichtbar.
- Serverdialog, SMB, WebDAV, SFTP, Warteschlange mit Limit 1–4, Fortschritt, Wiederaufnahme, Konflikte, Rückgängig, Abbau überzähliger Seiten, Hilfe, Historie und Orte sind im [vorherigen Linux-Abgleich](README.md) und im [automatisierten Vorlauf](linux-automatisiert.csv) belegt. Der Paketstart prüfte erneut unter anderem Kopie bis 100 Prozent, Persistenz einer pausierten Kopie, Wiederaufnahme und das Handbuch. Für das externe Ziehen gilt der bisherige Nachweis FILE-13 mit Nautilus und Editor. Kein neuer Dauerlauf.

## Zählung und Grenzen

[123 unterschiedliche automatisierte Tests](linux-sync-tests.csv) bestanden im jeweiligen letzten Lauf. 198 Aufrufe enthalten Überschneidungen und Nachtests. Der erste Durchgang zeigte einen fehlenden Qt-Import im Hinweisdialog. Ausserdem liefen deutschsprachige Textprüfungen teilweise unter englischer Prozesssprache. Nach der Importkorrektur und der Korrektur der Prozesssprache im Prüfaufbau waren die betroffenen Tests erfolgreich. Die Zahlen sind wegen Überlappungen nicht zum früheren Ergebnis von 149 zu addieren.

Das [native Register mit 191 Fällen](linux-191.csv) bewahrt den [bisherigen Stand](../linux-abnahme-2026-12-24.md). 179 Fälle haben einen Abschluss, davon FILE-17, DEVICE-04 und SAFE-08 mit Abweichungen. Zwölf sind ausgenommen. Die [300 Regressionseinträge](linux-300.csv) haben 551 gültige Zuordnungen. Im bisherigen Register stehen 141 bestandene Nachweise, sieben Nachstellungen ohne Fehler, 136 Zuordnungen zu Linux-Nachweisen und 16 Teilnachweise. Diese Werte stammen aus der fortgeführten Abnahme und sind kein vollständiger Neulauf auf dem letzten Paket.

Die externen Live-Prüfungen gelten für Linux mit rclone/FUSE. Für andere Sync-Clients ohne nachweisbare Zuordnung gilt der sichere Weg zum Online-Ort. Ein echter Widerruf würde eine unabhängig widerrufbare Testanmeldung erfordern. Cloud-Zugangsdaten liegen weiterhin im benutzerprivaten rclone-Profil mit Modus 0600. Der Server-Schlüsselbund ist eine getrennte Funktion. Eine pixelgenaue Übereinstimmung lässt sich mit den vorliegenden älteren Referenzbildern nicht nachweisen. Die Linux-Implementierung nutzt die Dateisystemtreiber des Systems für NTFS.
