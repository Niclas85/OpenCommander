# Linux-Abgleich mit macOS 1.3, Build 732

[Mac-Referenz](https://github.com/Niclas85/OpenCommander/releases/tag/macos-v1.3-build732) · [Änderungen seit Build 725](https://github.com/Niclas85/OpenCommander/compare/c6627c54...1f67a233) · [Mac-Prüfprotokoll](macos-trash-731.md)

Dieser Prüfplan ist für die Linux-App bestimmt. Alle Linux-Ergebnisse sind zunächst offen. Die 157 bestandenen Mac-Fälle aus Build 695 sind kein Linux-Testnachweis.

## Vorbereitung

Den aktuellen Linux-Branch und den Referenz-Tag abrufen. Den Stand mit `git rev-parse HEAD` festhalten. Nur eigene Testordner verwenden. In der Quelle eine Textdatei mit Umlauten, einen Unterordner mit zwei Dateien und eine leere Datei anlegen. Die Prüfsummen ausserhalb des Testordners sichern. Für jede Löschvariante eine frische Kopie verwenden. Bestehende Papierkörbe niemals vollständig leeren.

## Funktionsprüfung in der Linux-App

| ID | Aktion | Erwartetes Ergebnis |
|---|---|---|
| L01 | Mit der Maus in beiden Richtungen auf freie Fläche, dann auf einen Unterordner ziehen | Der angezeigte Zielpfad stimmt jeweils. Kopieren lässt die Quelle unverändert. |
| L02 | Mehrere Dateien auswählen und aus dem Systemdateimanager ablegen | Alle ausgewählten Dateien erscheinen genau einmal. Der aktive Bereich ist erkennbar. |
| L03 | Einen Ordner mit vielen kleinen Dateien kopieren, pausieren und fortsetzen | Bei unterstützten Kopien beginnt der Transfer während der Erfassung. Am Ende stimmen relative Pfade, Anzahl und Prüfsummen. |
| L04 | Konflikte mit Überspringen, Ersetzen und Abbrechen einzeln testen | Keine fremden Dateien verschwinden. Bei Abbruch bleibt die Quelle erhalten. |
| L05 | Lokal in den Linux-Papierkorb verschieben und wiederherstellen | Der Eintrag zeigt ursprünglichen Ort, Datum und Grösse. Inhalt und Name stimmen nach der Wiederherstellung. |
| L06 | Vor der Wiederherstellung den Namen neu belegen | Keine stille Überschreibung. Beide Fassungen bleiben erreichbar. |
| L07 | Endgültiges Löschen zunächst abbrechen, dann an einer Testkopie bestätigen | Abbruch erhält die Datei. Nach Bestätigung gibt es keine private Kopie und keine irreführende Rücknahme. |
| L08 | Löschpräferenz auf zwei Datenträgern getrennt einstellen und die App neu öffnen | Nur die passende Vorauswahl wird übernommen. Die Sicherheitsabfrage bleibt sichtbar. |
| L09 | Bereinigung mit leeren, belegten und unbekannten Hilfsordnern prüfen | Nur bestätigte, leere und eindeutig zugeordnete Hilfsordner verschwinden. |
| L10 | Auf NTFS und exFAT schreiben, sicher trennen, erneut verbinden, lesen, mehrfach umbenennen und wiederherstellen | Inhalt bleibt identisch. Ein belegter Zielname bleibt geschützt. Schreibschutz ergibt eine verständliche Meldung. |
| L11 | Auf SMB und WebDAV getrennt löschen, trennen und wiederherstellen | Kein lokaler Download zum Löschen. Bei fehlender Freigabe bleibt der Eintrag erhalten. Nach Wiederverbindung ist die Wiederherstellung möglich, sofern der Server sie unterstützt. |
| L12 | Google Drive, OneDrive, Dropbox, iCloud Drive und pCloud einzeln prüfen | Pro Anbieter eine eindeutige Testdatei hochladen, online löschen, die Liste aktualisieren und im Web-Papierkorb nachweisen. Beim Anbieter wiederherstellen und Inhalt vergleichen. Synchronisierte Ordner separat prüfen. |
| L13 | Cloud-Verbindung nach App-Neustart öffnen, dann offline testen | Eine gültige Sitzung bleibt erhalten. Netzfehler lösen keine unnötige Neuanmeldung aus. |
| L14 | Mehrere Seiten abgeschlossener Übertragungen entfernen | Seitenzahl und Auswahl aktualisieren sich. Bei einer Seite verschwindet die Seitennavigation. Aktive Aufträge bleiben erhalten. |

Unter Linux die nativen Dateisystemtreiber, den Desktop-Papierkorb und den sicheren Anmeldespeicher der Umgebung verwenden. Die Mac-Komponenten FSKit und Schlüsselbund sind keine Linux-Voraussetzung.

## Nachweise

Je Variante eine eigene Zeile anlegen, insbesondere für L10–L13. Fehlende Hardware oder Anmeldungen als blockiert dokumentieren. Einen Fehler erst nach erfolgreichem Nachtest schliessen.

| ID und Variante | Linux-Commit, Desktop, Dateisystem | Ist-Ergebnis und Beleg | Status | Fehler, Korrektur und Nachtest |
|---|---|---|---|---|
| | | | offen | |
