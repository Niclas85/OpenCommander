# Spaltenkonfiguration · macOS 1.3 Build 743

Basis ist der Release-Stand 741. In Build 742 wurde eine im Dialog verschobene Zeile nicht zuverlässig übernommen. Build 743 ersetzt die Ziehgriffe durch Pfeile.

## Prüfung der installierten App

1. Unter Werkzeuge → Spalten konfigurieren das Datum zweimal nach oben schieben, Typ abwählen und Pfad, Besitzer und Gruppe einschalten.
2. Mit Fertig übernehmen. In Dropbox online und im lokalen Dateifenster erschienen Name, Datum, Größe, Pfad, Besitzer und Gruppe in dieser Reihenfolge.
3. OpenCommander vollständig beenden und erneut öffnen. Beide Bereiche behielten alle sechs Spalten und die Reihenfolge.
4. Auf Standard zurücksetzen und Fertig wählen. Beide Bereiche zeigten wieder Name, Größe, Typ und Datum.

Alle vier Schritte bestanden. Kein Neustart des Mac. Keine Dateitransfers ausgelöst.

## Automatische Prüfungen

- tests/run-mac-file-columns.sh prüft unter anderem ungültige Einstellungen, die feste Namensspalte, die Pfeiltasten, Sortierung, Breiten, Abbrechen und Standardwerte.
- tests/run-pane-tab-tests.sh und die Sprachprüfungen für Swift, Mobilgeräte und Übertragungen sowie ios/localization_parity_test.py bestanden.
- Developer-ID-Signatur, Apple-Notarisierung, angeheftetes Ticket, NTFS-Modul, Hilfsdienst und Gatekeeper bestanden die Paketprüfung auch nach der Installation. Kein neuer NTFS-Schreibtest.
