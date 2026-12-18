# OpenCommander macOS 1.3 (Build 723)

Für Apple Silicon mit macOS 13 oder neuer. Das Paket ist mit Developer ID
signiert und von Apple notarisiert. Schreiben auf NTFS benötigt macOS 15.4
oder neuer sowie die Freigabe der mitgelieferten FSKit-Erweiterung und des
NTFS-Hilfsdienstes.

## Cloud-Papierkorb

- In aktiven Sync-Ordnern von Google Drive, OneDrive, Dropbox und iCloud
  Drive verschiebt **In den Papierkorb legen** Dateien und Ordner über
  macOS File Provider in den Papierkorb des jeweiligen Cloud-Dienstes.
  OpenCommander legt dabei keine lokale Wiederherstellungskopie an.
- Bei OneDrive und Dropbox setzt das Löschen voraus, dass die ausgewählten
  Elemente und alle Inhalte ausgewählter Ordner vollständig hochgeladen sind.
  Ausstehende Uploads bleiben im Sync-Ordner.
- Für pCloud EU ist der Anbieter-Papierkorb über **pCloud online** verfügbar.
  In einer eingehängten pCloud-WebDAV-Freigabe verweist die App auf den
  Online-Ort oder die pCloud-Webseite.

## Geprüft am 17. Dezember 2026

Mit jedem der fünf Dienste wurde eine Testdatei und ein befüllter
Testordner gelöscht und im Papierkorb des Anbieters nachgewiesen. Bei
OneDrive wurde die erneute Anmeldung des Sync-Clients und bei Dropbox der
Upload geprüft. Die automatisierten Prüfungen der fünf direkten
Online-Anbindungen sind bestanden. Das NTFS-Paket bestand die Prüfung
von Signaturen, FSKit-Erweiterung, Hilfsdienst, eingebettetem
Notarisierungsticket und Gatekeeper. Der installierte Build 723 startete
erfolgreich.

[Prüfprotokoll](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build723/ios/CLOUD-STORAGE-STATUS.md#initial-provider-trash-audit--17-december-2026)

## Installation

Beende OpenCommander, entpacke das macOS-arm64-ZIP und kopiere
`OpenCommander.app` nach **Programme**. Aktiviere für NTFS-Schreibzugriff
**OpenCommander NTFS 2** unter **Systemeinstellungen › Allgemein ›
Anmeldeobjekte & Erweiterungen › Dateisystemerweiterungen** und bestätige
bei Bedarf den NTFS-Hilfsdienst.

Das passende Quellarchiv enthält den in `SOURCE-COMMIT.txt` dokumentierten
Stand mit NTFS-3G-Quellcode und Build-Skripten. Die SHA-256-Datei enthält
die Prüfsummen beider Archive.
