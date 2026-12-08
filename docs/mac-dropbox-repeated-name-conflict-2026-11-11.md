# Zwei gleichnamige Kopien nach Dropbox mit Rückgängig

Die isolierte macOS-Test-App kopierte zwei unterschiedliche lokale Dateien mit dem Namen `CrossMove.txt` per F5 in einen privaten Dropbox-Testordner. Dort lag bereits die 59 Byte große Testdatei gleichen Namens. Beide Dialoge boten „Beide behalten“ als Standard an. Eingabetaste bestätigte die Vorschläge `CrossMove (2).txt` und `CrossMove (3).txt`.

Ein separater Dropbox-Lesezugriff bestätigte nach jedem Transfer die exakten SHA-256-Werte und die unveränderte Objekt-ID des Originals. Beide Transfers wurden dauerhaft als abgeschlossen gespeichert. Nach zweimal Rückgängig bestätigte ein weiterer unabhängiger Dropbox-Lesezugriff das Original mit seiner bisherigen Objekt-ID und das Fehlen beider zusätzlich sichtbaren Kopien. Die Historie verzeichnet beide Kopien als rückgängig gemacht und enthält zwei Wiederherstellungseinträge. Die lokalen Quellen sind unverändert.

Der zweite bestätigte Transfer begann nach Abschluss des ersten. Ein vorheriger Tastendruck während der Verifikation ergab keinen beobachteten zweiten Auftrag. Die parallele Aufnahme ist damit offen. Zwei Versuche, das Testfenster nach Rückgängig zu schließen, ließen die App zunächst geöffnet. Beenden über das App-Menü schloss den Testprozess. Eine Ursache für die Fensterbeobachtung wurde nicht nachgewiesen.

Dieser Lauf prüft Dropbox mit kleinen Testdateien. Der vollständige D1-Aufbau und die übrigen Anbieter-Kombinationen bleiben im Abnahmeprotokoll offen. Die Einzelnachweise liegen unter `ntfs/NTFS3G/.build-native/acceptance-20261030/dropbox-name-conflict-*-r1370.json`.
