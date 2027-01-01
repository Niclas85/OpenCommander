# OpenCommander für macOS 1.3 · Prüfung Build 741

## Ordnerbaum

- Gegenprobe mit dem Rendering-Code aus Build 740. Bei fehlenden Angaben zum Dateityp löste die Baumzelle eine synchrone Abfrage aus. Der Testadapter fing den Zugriff ab.
- `python3 tests/check-tree-outage.py` verwendet den Baumzellen-Code und die Warteschlangen aus Pane.swift mit einem Ersatz für UIKit. Zwei blockierte Baum-Worker, 1’000 Darstellungen mit offenen und geschlossenen Knoten, unveränderte Beschriftung für Bedienungshilfen und gleichzeitige lokale Verzeichnisabfrage bestanden. Dies simuliert blockierte Zugriffe, keinen physischen NAS-Ausfall.
- In der installierten App das eigens angelegte 20-MiB-HFS+-Abbild öffnen und einen Unterordner mit Kontroll-Datei anzeigen. Während der Anzeige das Abbild extern regulär aushängen. Kurzzeitig war die alte Liste sichtbar. Die App meldete «Momentan nicht verbunden», wechselte zu Dokumente und der Baum liess sich scrollen. Nach erneutem Einbinden konnten Ordner und Datei in der App erneut angezeigt werden. Der Inhalt wurde separat geprüft. Keine Benutzerdatenträger ausgehängt.

## Google Drive und MCP

Der zuvor blockierte, eindeutig benannte Testordner im Hauptverzeichnis wurde über Einstellungen / Orte → MCP freigegeben. Die bestehende Anmeldung blieb erhalten. Für die Prüfung diente die registrierte App-Sitzung mit Lese- und Anlegerechten. Anders als beim vorigen Nachweis war keine separate rclone-Konfiguration erforderlich.

- Der registrierte Client legte eine synthetische SVG-Datei mit 173 Bytes an, prüfte Grösse und Inhalt, kopierte sie lokal und verglich die Kopie per SHA-256. DrawCompare erkannte die veränderte Geometrie und erzeugte einen PDF-Bericht. Der Test bestand.
- Nach dem manuellen Sperren meldete der Client keine temporären App-Freigaben. Der vorhandene pausierte Auftrag blieb pausiert.
- Alle acht MCP-Testgruppen bestanden ohne ausgelassene Tests. Die Distributionsprüfung bestätigte Developer ID, Profile, NTFS-Hilfsdienst, FSKit, Notarisierungsticket und Gatekeeper. Kein neuer physischer NTFS-Schreibtest.
