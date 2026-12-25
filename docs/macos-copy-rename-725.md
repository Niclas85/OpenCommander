# macOS Build 725 – Mehrfachumbenennen und Kopierstart

## Fehler und Korrektur

Bei mehreren NTFS-Umbenennungen konnte die Prüfung des Originals nach dem Verschieben in den Sicherungsordner abbrechen. Die Reproduktion auf einem FSKit-Abbild zeigte abweichende Attribute nach der Veröffentlichung über zwei Hardlink-Namen. Neue Umbenennungen im selben Ordner ohne Ersetzen verwenden für Dateien die exklusive Neuanlage mit Eigentumsprüfung. Alte Aufträge behalten ihren bisherigen Wiederaufnahmeweg.

Bei neuen Ordnerkopien musste bislang die vollständige Inhaltsprüfung vor dem ersten kopierten Byte enden. Auf demselben lokalen APFS-Volume klont die App geeignete Dateien jetzt beim Durchlaufen der Verzeichnisse. Die Prüfung vergleicht diese Kopien mit der Quelle. Bei einer neuen Kopie von lokalem APFS auf OpenCommander-NTFS mit Hardlink-Unterstützung werden beim ersten Lesen bis zu 64 MiB aus den ersten 256 Dateien in den privaten Arbeitsordner geschrieben. Diese Daten werden beim Fortsetzen byteweise geprüft. Die Grenzen beschränken den Aufwand vor dem ersten dauerhaften Wiederaufnahmepunkt. Eine Unterbrechung vor diesem Punkt kann eine neue Vorbereitung erfordern.

Der erste Schreibvorgang ist unabhängig vom Ende der Gesamtzählung. Die App muss weiterhin die einzelnen Verzeichnisse öffnen, die restlichen Daten prüfen und die Wiederaufnahme vorbereiten. Bei grossen Ordnern kann deshalb nach dem frühen Start noch eine längere Prüfphase folgen. Verschieben, Ersetzen, Cloud- und Netzwerkziele behalten die bisherigen Sicherheitsprüfungen.

## Wiederholbare Prüfung mit synthetischen Dateien

- `sh tests/run-durable-tree-tests.sh` auf APFS. Vor Abschluss der ersten Bestandsaufnahme muss ein privater Klon vorliegen. Unterordner, symbolischen Link und 512 Dateien à 4096 Byte nach Abschluss prüfen. Geänderte Quellen vor der Veröffentlichung zurückweisen.
- `sh tests/run-transfer-queue-tests.sh` prüft unter anderem Pausieren, Abbrechen, Konflikte, Neustart und Fehleranzeige.
- `sh tests/run-ntfs-transfer-tests.sh --fskit-publication` mit aktivem installiertem Treiber auf einem frischen 64-MiB-Abbild. Datei und gefüllten Ordner gemeinsam umbenennen. Journal erneut öffnen, beide zurücknehmen. Im nächsten Lauf den zweiten Namen nach dem ersten Schritt belegen. Die fremde Datei muss erhalten bleiben und der erste Name zurückkehren. Prozessabbruch vor und nach der Quellverschiebung prüfen.
- `sh tests/run-ntfs-transfer-tests.sh --fskit-resume` mit Aushängen, fremdem Ersatzabbild, Wiedereinbinden und Rückgängig desselben Auftrags.

Für Windows und Linux dieselben Dateiinhalte und Konflikte verwenden. Zeiten beziehen sich auf den ersten tatsächlich ausgeführten Schreib- oder Klonvorgang ab Eintritt in die Kopierlogik. Der Zeitpunkt der Mausgeste und die Laufzeit des Finders wurden nicht gemessen.

## Ergebnis am 25. Dezember 2026

Build 725 signiert, von Apple notarisiert, Gatekeeper-Prüfung vor und nach der Installation bestanden. App unter /Applications gestartet. Nach dem Update war ein alter, unbenutzter Modulprozess aus Build 723 übrig. Nach dem Aushängen der Testabbilder wurde er beendet. Die Treiberprüfung vergleicht nun zusätzlich die tatsächlich geladene Datei und deren Inode. Beide NTFS-Suiten liefen danach mit dem installierten Modul 725 und dem separat kompilierten Testprogramm desselben Quellstands durch.

| Prüflauf | Ergebnis |
| --- | --- |
| Ordnerkopie | 24 PASS-Meldungen. Erster Klon nach 3 ms, 512 Dateien mit abschliessendem Inhaltsvergleich in 819 ms. |
| Warteschlange | 86 PASS-Meldungen. |
| NTFS-Veröffentlichung und Umbenennen | 33 PASS-Meldungen inklusive Treiberprüfung. 20 Dateien à 8192 Byte, erster Schreibvorgang nach 22 ms, Pause, Fortsetzen, Inhaltsvergleich und separater Abbruch erfolgreich. Späte Kollision und Rücknahme nach Prozessabbruch bestanden. |
| NTFS-Wiederaufnahme | 9 PASS-Meldungen inklusive Treiberprüfungen. Nach 1 MiB pausiert, getrennt, falsches Medium abgewiesen, dasselbe Medium wieder eingebunden, Auftrag unter gleicher ID beendet und rückgängig gemacht. |

Die PASS-Meldungen enthalten wiederholte technische Prüfungen. Die Laufzeiten sind Einzelmessungen. Kein Test am abgezogenen physischen USB-Laufwerk und keine Bedienung per Maus in diesem Lauf.
