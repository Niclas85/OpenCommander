# Versionsprüfung beim Verschieben einzelner Cloud-Dateien

Beim bisherigen Dropbox-zu-Google-Drive-Test verzeichnete die Warteschlange 496,25 Sekunden aktive Zeit für 59 Byte. Die Analyse fand mehrfach gelesene Inhalte und Metadaten. Bei der Google-Drive-Dateiprüfung konnte der Download zudem nach einer erfolgreichen Vorabprüfung eine später gelesene Dateiversion verwenden.

Die Prüfung einzelner Dateien bindet den Download jetzt an frisch aufgelösten Namen, Version und Provider-ID. Nach dem Download werden Version, Größe, Provider-ID und Pfad erneut geprüft. Beim Verschieben einer regulären Datei zwischen unterstützten Cloud-Anbietern wird der gespeicherte Byte-Nachweis des Auftrags mit den bereitgestellten Bytes verglichen. Unmittelbar vor dem Verschiebejournal wird die Quelle weiterhin frisch gelesen und gegen denselben Nachweis geprüft. Die Autoritätsprüfungen vor der Quellaufbewahrung und die Prüfungen vor dem Abschluss bleiben erforderlich.

Der gezielte Test erwartet für eine reguläre Datei genau zwei Metadatenabfragen und einen Download. Eine inzwischen nur als Export verfügbare Datei wird vor dem Download abgelehnt. Ein Objekt mit identischen Bytes und einer geänderten Provider-ID nach dem Download wird ebenfalls abgelehnt. Der Test ist über `sh tests/run-cloud-client-tests.sh --file-proof-only` wiederholbar und endete mit Status 0. Der erste Versuch der gesamten Cloud-Client-Suite brach beim Swift-Kompilieren mit Signal 9 ab.

Nachweise unter `ntfs/NTFS3G/.build-native/acceptance-20261030` in `cloud-file-proof-regression-r1383.log`, `cloud-file-proof-script-r1388.log` und `live-cloud-file-proof-r1386.log`.

## Live-Test und Installation

In neuen eigenen Dropbox- und Google-Drive-Testordnern wurde ein Verschiebeauftrag dauerhaft vorbereitet. Ein zweiter Prozess nahm den gespeicherten Auftrag auf, verifizierte das Ziel und bewahrte die Quelle wiederherstellbar auf. Ein dritter Prozess stellte über Rückgängig die ursprünglichen Dropbox-Bytes wieder her und bestätigte den fehlenden öffentlichen Zielnamen in Google Drive. Alle Phasen endeten mit Status 0. Die Aufzeichnung enthält 206 erfolgreiche Transportanfragen, keine fehlgeschlagene Anfrage und 515 Sekunden zwischen der ersten und letzten aufgezeichneten Anfrage. Dieser Wert umfasst Vorbereitung, Verschieben und Rückgängig. Ein vergleichbarer Messlauf vor der Änderung und die ursprüngliche Leistungsabnahme fehlen weiterhin.

OpenCommander 1.3 Build 39 ist signiert, notarisiert und unter `/Applications/OpenCommander.app` installiert. Das Prüfskript bestätigte die vollständige App samt schreibfähiger FSKit-Erweiterung. Build 38 wurde gesichert. Historie und Warteschlangen behielten nach dem Start dieselben Werte. Der gespeicherte OneDrive-Ordner öffnete sich ohne neue Anmeldung. Der Mac wurde nicht neu gestartet.

Installationsnachweis ist `install-b39-r1389.json`. Die Transportmessung liegt in `live-cloud-file-proof-result-r1386.json`. Die sieben eigenen, bereits ausgeworfenen älteren NTFS-Testabbilder wurden erst nach SHA-256-Prüfung der Archive aus den Testordnern entfernt. Archivnachweise liegen in `archived-ntfs-test-images-r1385`. Der vollständige D2-Lauf ist weiterhin offen.

Der Transferlauf mit der installierten NTFS-Erweiterung bestand Lesen, Schreiben, Datei- und Ordnerkopie, Wiederaufnahme nach erneutem Einhängen und Rückgängig auf einem eigenen 64-MiB-Testabbild. Das Abbild wurde ausgeworfen. Es war keine physische NTFS-Festplatte beteiligt. Nachweis ist `installed-ntfs-b39-r1390.log`.

## Vollständige automatische Cloud-Regression

Die bisher gemeinsam kompilierten Prüfabschnitte der Cloud-Client-Suite wurden in kleinere Testfunktionen aufgeteilt. Bestehende Prüfschritte und ihre Reihenfolge blieben erhalten. Der unveränderte Standardaufruf `sh tests/run-cloud-client-tests.sh` endete daraufhin mit Status 0 und 100 PASS-Meldungen. Darunter waren gemeinsame Listen mit bis zu 20.000 synthetischen Einträgen, abgelehnte Konto- und Objektwechsel sowie Wiederaufnahme und Rückgängig nach vier absichtlich beendeten eigenen Testprozessen.

Der vollständige Cloud-Checkpoint-Lauf brach nach 393 PASS-Meldungen mit macOS-Fehler ENOSPC ab. Die sechs ab dieser Stelle betroffenen und nachfolgenden Gruppen liefen mit demselben kompilierten Testprogramm separat durch. Nach Archivierung des eigenen 64-MiB-NTFS-Testabbilds und Entfernen neu erzeugbarer OpenCommander-Compilerzwischendateien lief das gleiche Programm erneut durch alle Gruppen. Es endete mit Status 0 und 484 PASS-Meldungen. Erwartete Abbrüche einzelner Testprozesse betreffen ausschließlich eigene Testdaten und simulierte Anbieter.

Die Protokolle und Prüfsummen stehen in `cloud-suite-results-r1394.json`. Die Linux-Referenz auf GitHub stimmt weiterhin mit dem im Abnahmeprotokoll gespeicherten Commit `4f8a05db4085697646bb1a543f1fc9591d18f62e` überein. Build 39 bestand erneut die Prüfung seiner installierten Signatur und NTFS-Erweiterung. Die Änderungen in diesem Durchgang betreffen die Tests. D2, physische Datenträger und die restliche Live-Abnahme bleiben offen.
