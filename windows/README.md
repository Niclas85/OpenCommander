# OpenCommander für Windows

Native Windows-App mit derselben Qt-Oberfläche und demselben Funktionskern wie
die Linux-Ausgabe. Die Paketversion steht im Programmfenster. Kein WSL und keine separate Python-Installation für das
fertige Paket nötig. Zielplattform: **Windows 11, x64**. Windows 10 und ARM64
sind mit diesem Paket nicht geprüft.

## Starten

`OpenCommander-windows-x64.zip` vollständig entpacken und `OpenCommander.exe`
öffnen. `_internal`, `helpers`, `tools` und `docs` neben der EXE belassen.
Das Paket ist portabel und benötigt für lokale Dateien keine Administratorrechte.
Es ist noch nicht mit einem Herausgeber-Zertifikat signiert.

Optional `install-local.ps1` im entpackten Ordner ausführen: Es legt einen
Startmenü-Eintrag und einen Explorer-Kontextmenüeintrag für das eigene Konto an.
Der erste reguläre App-Start fragt separat nach der Standardzuordnung für Ordner.
`uninstall-local.ps1` entfernt die Integration und stellt die vorherige Zuordnung
wieder her. Einstellungen und Wiederherstellungsdaten bleiben erhalten.

Für ein bereits vorhandenes Profil außerhalb des Standardpfads unterstützt das
Skript `-StateDirectory "C:\Pfad\zum\Profil"`. Startmenü und Kontextmenü öffnen
dann dasselbe Profil. Die Integration im normalen Windows-Benutzerkontext
ausführen; paketierte Entwicklungsumgebungen können Registry und AppData umleiten.
Der praktische Prüfstand steht in [TESTING.md](TESTING.md), der vollständige
Vergleich mit Linux einschließlich verbleibender Unterschiede in [PARITY.md](PARITY.md).

## Funktionsumfang

Der gemeinsame Code in `linux/opencommander/` stellt auf beiden Plattformen bereit:

- Zwei Dateibereiche mit Ordnerbäumen, Laufwerken, Suche, Filter und eigenen Pfaden.
- Kopieren, Verschieben, Konfliktdialoge, Mehrfachumbenennen, Ordnervergleich.
- Drag-and-drop, Zwischenablage, Tastenkürzel, Vorschau und Eigenschaften.
- Übertragungswarteschlange, parallele Aufträge, Pause, Abbruch und Fortsetzen nach Neustart.
- Persistente Historie, geprüfte Rücknahme und eigener wiederherstellbarer Papierkorb.
- ZIP-Erstellung; ZIP, TAR/TGZ, BZ2, XZ, ZST, 7z und RAR lesen und entpacken.
- Bild-, Audio- und Videovorschau, begrenzte Downloads für Online-Medien.
- Gespeicherte Orte, Deutsch/Englisch, helles/dunkles Design und Offline-Handbuch.
- Google Drive, OneDrive, Dropbox, iCloud und SFTP/FTP/FTPS mit den bestehenden
  Anmelde-, Freigabe- und Verbindungsdialogen.

| Linux-Anbindung | Windows-Umsetzung |
| --- | --- |
| `/`, `/media`, GVFS-Laufwerke | Laufwerksbuchstaben, UNC, Windows-Laufwerksnamen |
| GIO SMB/WebDAV-Anmeldung | Windows-Netzwerkanmeldung; SFTP/FTP über Online-Orte |
| FUSE/rclone | WinFsp/rclone, mitgelieferte rclone-EXE |
| Secret Service | Windows-Anmeldeinformationsverwaltung |
| `renameat2(RENAME_NOREPLACE)` | Windows-Umbenennung ohne Überschreiben |
| `O_NOFOLLOW` | Windows-Dateihandle mit Prüfung von Reparse-Tags |
| POSIX-Zugriffsrechte | NTFS-Zugriffssteuerung für private Cloud-Konfiguration |
| `xdg-mime` | Optionale Ordnerzuordnung für das aktuelle Windows-Konto |
| System-Python-Helfer | Mitgelieferter, unsichtbar gestarteter Windows-Helfer |
| GVFS-MTP für Handys/Kameras | Windows Portable Devices (WPD) mit lokaler WinFsp-Dateianbindung |

## Cloud und Netzwerk

Für Cloud-/SFTP-/FTP-Laufwerke einmal **[WinFsp](https://winfsp.dev/)** installieren.
Das ist die Windows-Entsprechung der FUSE-Voraussetzung unter Linux. WinFsp wird
nicht ungefragt installiert. Die App erklärt eine fehlende Installation beim
Verbinden. Siehe auch die [rclone-Windows-Anleitung](https://rclone.org/commands/rclone_mount/#installing-on-windows).

Cloud-Konten bleiben persönlich. Öffentliche Herausgeber-OAuth-IDs werden beim
Bauen mit denselben `OPENCOMMANDER_*_OAUTH_FILE`-Variablen wie unter Linux eingebettet.
Google-Herausgeber-Builds mit `build.ps1 -RequirePublisherGoogle` prüfen das
Vorhandensein der Desktop-App-Identität ausdrücklich; siehe [PUBLISHER.md](PUBLISHER.md).
Ohne diese Registrierung gelten die bestehenden Experten-/Provider-Verfahren.
SMB verwendet Windows-Anmeldedaten; WebDAV benötigt den Windows-WebClient-Dienst
und dessen unterstützte Authentifizierung. SFTP-Hostschlüssel werden weiterhin
explizit geprüft. Dafür müssen die Windows-OpenSSH-Werkzeuge installiert sein.
Verschlüsselte OpenSSH-Schlüssel werden für rclone ausschließlich im Arbeitsspeicher
entsperrt. Der SSH-Agent-Modus verwendet den von rclone unterstützten Windows-Agenten
(Pageant); siehe [rclone SFTP](https://rclone.org/sftp/).

NTFS wird direkt über Windows gelesen und geschrieben. Normale Windows-Dateirechte
gelten weiterhin. Symbolische Links erfordern gegebenenfalls Windows-Entwicklermodus;
Verzeichnis-Junctions werden beim rekursiven Kopieren und Archivieren abgewiesen,
damit die App keine fremden Verzeichnisbäume unbeabsichtigt durchläuft.
Windows-reservierte Namen, alternative Datenströme und kollidierende Archivnamen
werden bei der Extraktion abgewiesen. Video-Thumbnails benötigen wie unter Linux
optional `ffmpeg`; die Wiedergabe benutzt Qt Multimedia.
Die Windows-Ausgabe verwendet wie Linux den mitgelieferten FFmpeg-Medienbackend.
Software-Dekodierung vermeidet Probleme der nativen Windows-Zeitsuche und von
Hardware-Codecs. `QT_MEDIA_BACKEND` und die Qt-FFmpeg-Hardwarevariablen bleiben
für ausdrücklich konfigurierte Umgebungen verfügbar. Eine separate ffmpeg-EXE
ist nur für optionale Video-Thumbnails erforderlich, nicht für die Wiedergabe.

## Handys und Kameras (MTP/WPD)

Ein entsperrtes Gerät per USB anschließen und am Gerät Dateiübertragung/MTP
freigeben. Es erscheint als eigener Ort mit dem Zusatz „MTP“. Auswählen bindet
seinen Speicher über den vorhandenen WinFsp-Treiber ein; kein Laufwerksbuchstabe
und keine Explorer-Automatisierung sind erforderlich. Die üblichen Dateiwerkzeuge
verwenden diese Einbindung. Unter „Verbindungen“ wird sie wieder getrennt.

Die App spricht über die Windows-Portable-Devices-API direkt mit dem Gerät.
Die interne Dateibrücke lauscht ausschließlich auf `127.0.0.1`, benötigt ein
zufälliges Kennwort und nimmt keine Browser-Anfragen entgegen. Die Zugangsdaten
liegen im privaten Benutzerprofil bzw. in Windows-Anmeldeinformationen.
Uploads werden vor dem Schreiben vollständig in einem privaten lokalen
Zwischenspeicher bereitgestellt; dafür muss ausreichend freier Platz vorhanden sein.
Geräte- und Dateinamen, die Windows nicht darstellen kann, erhalten sichere Aliase.

Geräte bestimmen die verfügbaren Aktionen: Manche Kameras erlauben ausschließlich
Lesen; Umbenennen oder Verschieben kann nicht unterstützt sein. Gerätespeicher
selbst werden nicht gelöscht. Zeitstempel und Rechte bleiben geräteabhängig.
Fehlende Fähigkeiten, Sperren und Verbindungsfehler werden nicht als erfolgreicher
Vorgang ausgegeben. Die Inhalte werden für Rückgängig weiterhin vollständig geprüft.
Die native COM-API und die Dateibrücke sind automatisiert geprüft; die Abnahme
an einem echten Handy oder einer Kamera steht mangels angeschlossenem Gerät aus.

Das Windows-Anwenderhandbuch lässt sich mit **F1** oder über
`docs/handbuch/index.html` im Paket offline öffnen.

## Daten und Wiederherstellung

Einstellungen, Historie und Warteschlange: `%LOCALAPPDATA%\OpenCommander`.
Cloud-Token liegen im zugriffsbeschränkten Unterordner `online`; optionale
Server-Passwörter in Windows-Anmeldeinformationen. Wiederherstellbare Originale
bleiben wie unter Linux in `.OpenCommander*`-Ordnern auf dem jeweiligen Laufwerk.
Den App-Ordner zu löschen entfernt diese Daten nicht.

## Entwickeln und Bauen

Python 3.12+ x64 verwenden:

```powershell
.\windows\run.ps1
.\windows\run.ps1 --left C:\ --right "$env:USERPROFILE\Downloads"
.\windows\build.ps1
```

Der Build führt die Windows-Tests und einen Quellcode-Smoke-Test aus, erstellt
GUI und Helfer mit PyInstaller und prüft dann das fertige Paket. Das ZIP und
seine SHA-256-Prüfsumme liegen unter `windows/artifacts/`.

Für iCloud-Dateiversionen und die Prüfung der OneDrive-Ordnerzuordnung zuerst den
separaten Cloud-Helfer bauen. Benötigt werden Go 1.27.4 für Windows x64 und das
rclone-Quellarchiv v1.75.2. Der Befehl prüft die Quellprüfsumme, wendet die
Provider-Patches an und sammelt die Lizenzhinweise.

```powershell
New-Item -ItemType Directory -Force windows/build | Out-Null
python windows/build_icloud_runtime.py C:/Downloads/rclone-v1.75.2.tar.gz windows/build/icloud-runtime C:/Tools/go/bin/go.exe
.\windows\build.ps1
```

Der Windows-Build übernimmt den Helfer und die Hinweise aus `windows/build/icloud-runtime`.
Ein bereits gebauter Helfer kann mit `-ICloudRuntime` übergeben werden.
[rclone-Quellarchiv](https://codeload.github.com/rclone/rclone/tar.gz/refs/tags/v1.75.2) ·
[Go-Downloads](https://go.dev/dl/)

```powershell
windows/.venv/Scripts/python.exe -m pytest windows/tests -q
windows/.venv/Scripts/python.exe windows/launcher.py --smoke-test
```

Die Windows-Tests übernehmen die gemeinsamen Datei-, Archiv-, Medien-, Transfer-
und UI-Regressionstests und ergänzen native Windows-Prüfungen. Linux-spezifische
Tests werden begründet übersprungen; Linktests ohne Symlink-Recht ebenfalls.
Echte Provider-Anmeldungen, Live-NAS-Zugriff, USB-Auswurf, Explorer-Standardzuordnung
und Wiedergabe sämtlicher Codec-Varianten bleiben manuelle Integrationstests.
Ein erfolgreicher lokaler Build bestätigt daher noch keine vollständige Live-Parität.

## Lizenzen

OpenCommander: MIT. PySide6/Qt: LGPLv3/GPL bzw. die mitgelieferten Modulhinweise;
Bibliotheken liegen austauschbar in `_internal`, Anwendungsquellen in `source`.
pywin32: PSF-Lizenz, psutil: BSD-3-Clause, cryptography: Apache-2.0/BSD-3-Clause,
Paramiko: LGPL-2.1, Invoke: BSD-2-Clause, PyNaCl: Apache-2.0 (Metadaten und
Lizenzhinweise der eingebundenen Pakete unter `_internal`).
Die verwendeten Paramiko-Quellen liegen unter `source/vendor/paramiko`;
Upstream: https://github.com/paramiko/paramiko/tree/5.0.0 . Ein Neubau mit anderen
Bibliotheksversionen ist über den mitgelieferten Quellcode und `requirements.txt` möglich.
rclone: MIT (Hinweise unter `tools`). Windows stellt libarchive über die eigene
Systembibliothek `System32\archiveint.dll` bereit; diese DLL wird nicht kopiert.
Das Paket benötigt eine Windows-Version mit dieser Bibliothek. Weitere gemeinsame
Lizenztexte stehen unter `licenses` und `THIRD-PARTY-LINUX.md`.

[WinFsp - Windows File System Proxy](https://github.com/winfsp/winfsp), Copyright (C) Bill Zissimopoulos.
