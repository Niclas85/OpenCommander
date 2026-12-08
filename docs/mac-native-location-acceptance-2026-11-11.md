# Abnahme der Orte-Kurzbefehle

PLACE-01 ist in der signierten Catalyst-Test-App 173 geprüft. Die Leiste zeigte genau vier Orte. Ein Klick auf jeden Ort öffnete im aktiven linken Bereich die zugehörige Dateiliste. Der lokale Favorit zeigte `LocalProof.txt`, Dropbox zeigte `CrossMove.txt` und Google Drive zeigte die leere Liste des Testordners. Das auswerfbare HFS+-Testlaufwerk zeigte `VolumeProof.txt`. Der rechte Bereich blieb auf seinem Testordner. „Settings / Locations“ ließ sich unabhängig von der Ortswahl öffnen und schließen.

Die beiden Cloud-Profile verwiesen auf vorhandene eigene Testordner bei den echten Diensten. Die Prüfung verwendete die bestehende Anmeldung und las die Ordnerlisten. Sie nahm keine Freigaben oder Dateiänderungen in der Cloud vor. Die Bytes beider lokalen Testdateien wurden separat geprüft. Das HFS+-Abbild wurde regulär ausgeworfen, sein Kurzbefehl verschwand und der Testprozess wurde beendet. Die nur für diesen Test angelegten QA-Einstellungen wurden entfernt.

Als auswerfbares Testlaufwerk diente ein eingebundenes HFS+-Abbild. Die Abnahme physischer USB- und NTFS-Geräte bleibt in den dafür vorgesehenen Gerätefällen offen. Das Abnahmeprotokoll zählt 96 von 158 Fällen als vollständig geprüft. 55 sind teilweise geprüft und 7 benötigen eine andere Testumgebung. Build 36 bleibt installiert.

Die beobachteten Ergebnisse stehen in `ntfs/NTFS3G/.build-native/acceptance-20261030/native-location-result-r1351.json`.

## NTFS-Ort nach dem Auswerfen, 14. November

Build 102 erkannte das eigene, ausserhalb von `/Volumes` eingebundene Abbild als «OC-NTFS-TEST · NTFS · Lesen/Schreiben». F5 kopierte `OwnLocationProof.txt` mit identischer SHA-256-Prüfsumme nach APFS. Rückgängig über die Historie entfernte die Kopie und liess die Originaldatei bytegleich. Beim anschliessenden Auswerfen verschwand der Ort. Der linke Bereich zeigte aber weiterhin Verzeichnisse des getrennten Laufwerks, obwohl der leere Einhängepfad nur noch ein Ordner auf APFS war.

In der signierten und notarisierten Test-App Build 103 wechselte der linke Bereich nach der Trennung zum vorherigen lokalen Ordner zurück. Die alten Einträge sowie der Laufwerksort verschwanden. Der rechte Bereich blieb auf seinem eigenen Testordner. Der erste Auswurf meldete «Ressource ist belegt», nachdem das Volume bereits ausgehängt worden war. Nach Prüfung der Abbildidentität wurde auch das virtuelle Gerät vollständig getrennt.

Build 103 wurde installiert und gestartet. Entwickler-Signatur, Notarisierung und die FSKit-Erweiterung wurden am installierten Paket geprüft. Historie, Warteschlangen und der geprüfte gespeicherte Fensterbereich waren nach dem Start erhalten. Der alte App-Prozess wurde im Leerlauf für den Austausch beendet. Die macOS-Boot-Sitzung blieb gleich.

Nachweise im Abnahmeverzeichnis sind `ntfs-native-detach-baseline-b102-r1867.json`, `ntfs-native-detach-b103-r1867.json`, `mount-removal-b103-r1867.log`, `installed-distribution-b103-r1867.log` und `postinstall-b103-r1867.json`. Der physische USB-Datenträger und das NAS waren nicht verfügbar.

## NTFS schreiben, umbenennen, löschen und wiederherstellen

Build 103 kopierte eine 44-Byte-Testdatei mit F5 von APFS auf ein eigenes NTFS-Abbild und benannte sie mit F2 in `NTFS-Umbenannt-日本語.txt` um. OpenCommander-Papierkorb stoppte vor der Löschung mit Cocoa-Fehler 259. Die Datei war noch am ursprünglichen Pfad und bytegleich. Der Treiber meldete den angelegten Wiederherstellungsordner als `0755`, obwohl die App `0700` angefordert hatte.

Die Löschwarteschlange verwendet für die Wiederherstellungsordner dieselbe Dateisystemprüfung wie die bestehende NTFS-Übertragungslogik. Beide Ordner müssen auf demselben Gerät wie die ausgewählte Datei liegen. Symlinks, fremde Eigentümer und Schreibrechte für andere bleiben ausgeschlossen. Die NTFS-Suite bestand mit 27 PASS-Zeilen, darunter die neue Prüfung der Löschung und Wiederherstellung einer Unicode-Datei. Sechs getrennte Prozessabbruchtests des macOS-Papierkorbs bestanden ebenfalls.

Mit dem signierten und notarisierten Build 104 wurde dasselbe gespeicherte Testprofil geöffnet. «Fortsetzen» schloss den ursprünglich fehlgeschlagenen Auftrag ab. Der sichtbare Name verschwand, und der Wiederherstellungspfad enthielt dieselben Bytes. Rückgängig in der Historie stellte die Datei bytegleich wieder her. Danach wurden auch die Umbenennung und die Kopie rückgängig gemacht. Die APFS-Quelle blieb bytegleich. Das Testabbild wurde ausgehängt.

Nachweise sind `ntfs-delete-baseline-b103-r1868.json`, `ntfs-deletion-fix-r1868.log`, `deletion-crash-r1868.log` und `ntfs-native-delete-b104-r1868.json`. Der Test verwendete den OpenCommander-Papierkorb auf einem Abbild. Der macOS-Papierkorb auf einem physischen NTFS-Gerät bleibt ein eigener offener Fall.

## Schreibgeschütztes NTFS-Abbild

Build 104 zeigte ein über einen schreibgeschützten Blockdatenträger eingebundenes NTFS-Abbild als «Lesen/Schreiben», obwohl der Treiber den Schreibversuch mit `EROFS` abwies. Die App meldete den Fehler, und die Prüfsumme des Abbilds blieb gleich. Bei diesem Test meldete die macOS-Mount-Tabelle trotz des schreibgeschützten Mediums ein beschreibbares Volume.

Die installierte Erweiterung von Build 105 meldete Verzeichnisse mit Modus `0555` und Dateien mit `0444`. In der OpenCommander-Oberfläche stand «NTFS · nur Lesen». F5 kopierte die Testdatei vom Abbild nach APFS. Die Bytes stimmten überein. Der erneut ausgelöste Schreibauftrag wurde abgewiesen, und die Historie erhielt keinen Erfolgsbeleg dafür. Die SHA-256-Prüfsumme des gesamten Abbilds blieb auch nach dem Auswerfen exakt gleich.

Die installierte Fassung ist signiert und notarisiert. Die Prüfung verwendete ein eigenes 64-MiB-Abbild. Nachweise sind `ntfs-readonly-baseline-b104-r1869.json`, `ntfs-readonly-fixed-b105-r1869.log`, `ntfs-readonly-native-b105-r1869.json` und `postinstall-b105-r1869.json`.
