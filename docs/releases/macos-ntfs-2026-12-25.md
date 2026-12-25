# OpenCommander macOS 1.3 (Build 725)

Für Apple Silicon mit macOS 13 oder neuer. Das Paket ist mit Developer ID
signiert und von Apple notarisiert. Schreiben auf NTFS benötigt macOS 15.4
oder neuer sowie die Freigabe der mitgelieferten FSKit-Erweiterung und des
NTFS-Hilfsdienstes.

## Neu in Build 725

- **Mehrfachumbenennen auf NTFS** funktioniert auch mit Dateien und gefüllten Ordnern. Wird ein Zielname während des Vorgangs belegt, bleibt der fremde Eintrag erhalten und die App nimmt die vorherige Umbenennung zurück.
- **Grosse Ordner** starten bei neuen Kopien auf demselben APFS-Volume und von lokalem APFS auf unterstützte OpenCommander-NTFS-Volumes schon während der Bestandsaufnahme. Die abschliessende Inhaltsprüfung bleibt erhalten.
- **Externe Laufwerke** werden auch bei unterstützten NTFS-Partitionen mit MBR ohne DiskUUID erkannt. Bei Schreibschutz zeigt die App den Grund und den Einstieg zur Einrichtung an.
- **FAT32** erhält einen eigenen Kopierweg für neue Kopien von APFS. Er verhindert einen Fehler beim abschliessenden Umbenennen.

## Prüfung

Build 725 wurde unter macOS installiert und mit dem mitgelieferten FSKit-Treiber auf NTFS-Abbildern geprüft. Die Tests umfassten Namenskonflikte, Rückgängig, Abbruch, Pause und Wiederaufnahme nach erneutem Einbinden. Der Test am physischen USB-Laufwerk erfolgte mit Build 724.

[Prüfprotokoll zu Build 725](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build725/docs/macos-copy-rename-725.md) · [Diagnose zu Build 724](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build725/docs/macos-copy-diagnostics-724.md)

## Installation

Beende OpenCommander, entpacke das macOS-arm64-ZIP und kopiere
`OpenCommander.app` nach **Programme**. Aktiviere für NTFS-Schreibzugriff
**OpenCommander NTFS 2** unter **Systemeinstellungen › Allgemein ›
Anmeldeobjekte & Erweiterungen › Dateisystemerweiterungen** und bestätige
bei Bedarf den NTFS-Hilfsdienst.

Das passende Quellarchiv enthält den in `SOURCE-COMMIT.txt` dokumentierten
Stand mit NTFS-3G-Quellcode und Build-Skripten. Die SHA-256-Datei enthält
die Prüfsummen beider Archive.
