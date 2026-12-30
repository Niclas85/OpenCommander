# OpenCommander macOS 1.3 (Build 732)

Für Apple Silicon mit macOS 13 oder neuer. Das Paket ist mit Developer ID
signiert und von Apple notarisiert. Schreiben auf NTFS benötigt macOS 15.4
oder neuer sowie die Freigabe der mitgelieferten FSKit-Erweiterung und des
NTFS-Hilfsdienstes.

## Neu seit Build 725

- **Papierkorb und direktes Löschen** – Wähle beim Löschen den verfügbaren Papierkorb oder bestätige das endgültige Entfernen. Unter **Orte › Papierkorb** kannst du erreichbare Einträge prüfen und wiederherstellen.
- **Externe Laufwerke** – OpenCommander bündelt neue Hilfsdaten. **Datenträger bereinigen** entfernt nach Bestätigung nur geprüfte leere Hilfsordner. Bestehende Wiederherstellungsdaten bleiben erhalten.
- **Kopieren** – Verbesserte Ablage zwischen den Dateifenstern, früherer Kopierstart bei unterstützten Ordnerübertragungen und Korrekturen für exFAT.
- **NTFS** – Verständlichere Meldungen bei verweigertem Schreibzugriff. Unter **Verbindungen › NTFS-Schreiben einrichten** lässt sich die Freigabe erneut prüfen.

## Prüfung

Schreiben, Lesen und Papierkorbfunktionen wurden auf einem physischen NTFS-Laufwerk geprüft. Für fünf Cloud-Dienste wurden Testobjekte über unterschiedliche Zugriffswege im jeweiligen Anbieter-Papierkorb bestätigt. Der SMB-Live-Test steht noch aus.

[Prüfprotokoll und Anleitung](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build732/docs/macos-trash-731.md)

## Installation

Beende OpenCommander, entpacke das macOS-arm64-ZIP und kopiere
`OpenCommander.app` nach **Programme**. Aktiviere für NTFS-Schreibzugriff
**OpenCommander NTFS 2** unter **Systemeinstellungen › Allgemein ›
Anmeldeobjekte & Erweiterungen › Dateisystemerweiterungen** und bestätige
bei Bedarf den NTFS-Hilfsdienst.

Das passende Quellarchiv enthält den in `SOURCE-COMMIT.txt` dokumentierten
Stand mit NTFS-3G-Quellcode und Build-Skripten. Die SHA-256-Datei enthält
die Prüfsummen beider Archive.
