# OpenCommander für Ubuntu und Debian mit APT

Der [signierte APT-Kanal](https://github.com/Niclas85/OpenCommander/tree/codex/apt-noble)
liefert OpenCommander auf amd64 für Ubuntu 24.04 LTS, Ubuntu 26.04 LTS
und Debian 13. Die Einrichtung der Paketquelle
ist einmalig. Danach installiert `sudo apt install opencommander` auch
die versionsgebundene Qt-Abhängigkeit. Der gemeinsame rclone-Client kann bei
Google-Anmeldungen an sein Limit stossen. Private Zugangsdaten und private
Google-Client-Konfigurationen gehören nicht in die Paketquelle.

Öffentlicher Signierschlüssel `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`

## Ubuntu 24.04 LTS (Noble)

APT-Paketversion `0.3.25~rc15-1~ubuntu24.04.1`. Die App entspricht dem
Linux-Quellstand der geprüften Snap-Version 0.3.25rc15. Der Snap verwendet
einen eigenen Starter für den durch seine Isolation beschränkten Audiozugriff.

| Paket | SHA-256 |
| --- | --- |
| `opencommander` | `efec61dbd6b369c1972cf27736710086d445157160d2ca5ef50e8f2bc1e4d9d5` |
| `opencommander-qt` | `d1db5b16b6420a97af8ab4421062b27988385c04eb97e0992d1234a6201f9bf1` |

Der [veröffentlichte APT-Stand](https://github.com/Niclas85/OpenCommander/tree/497f70cfa342c73861daf34bda985d08091d9d6d)
bestand die Signaturprüfung und den bytegenauen Download beider Pakete
über die öffentliche Quelle. Die isolierte Installationssimulation wählte beide Pakete. Die entpackte
App bestand den Versionsaufruf und den Kurztest mit Kopieren über die
Oberfläche, Umbenennen, Prüfsummenvergleich und Archivöffnung.

## Ubuntu 26.04 LTS (Resolute) und Debian 13 (Trixie)

Die beiden signierten Quellen `resolute` und `trixie` liefern
OpenCommander 0.3.25rc15 als Paketversion `0.3.25~rc15-2~ubuntu24.04.1`.
Das Anwendungsprogramm stammt aus demselben Linux-Build. Die zweite
Paketrevision deklariert zusätzlich `python3`, das für lokale
Dateiprüfungen auf Minimalinstallationen benötigt wird. Beide Quellen
verwenden dieselben Paketdateien.

| Paket | SHA-256 |
| --- | --- |
| `opencommander` | `d6ad3024c817217b255a718f03f57aa40b66038d95f8efbd383339af3b400717` |
| `opencommander-qt` | `a3d84ba263aae37c7934eb17708ceedb344be4a2e7e2e54914dbb9e5e6b2d2db` |

Am 24. Dezember 2026 wurden die Pakete mit APT in separaten
Ubuntu-26.04.1- und Debian-13.8-amd64-Umgebungen installiert. Die
Anwendung lief anschliessend als regulärer Benutzer auf einem isolierten
virtuellen X11-Display. Auf beiden Systemen bestanden der normale
Fensterstart, Kopieren über die App-Aktion bis 100 %, Umbenennen der
Kopie, SHA-256-Vergleich mit der Quelle und Öffnen eines ZIP-Archivs
mit Inhaltsprüfung. Die Umgebungen teilten den Kernel des Testrechners.
Beide Umgebungen prüften nach der Veröffentlichung die Signatur und luden
die Paketdateien bytegleich aus der öffentlichen Quelle herunter.

[Veröffentlichte APT-Quellen und Pakete](https://github.com/Niclas85/OpenCommander/tree/ddb2b1294383d3cec54f140587cb0a19cc03af7d)

## Bau und Signierung

Das Linux-Release-Archiv und seinen im Bauprotokoll ausgewiesenen SHA-256-Wert
verwenden. Beide Debian-Pakete und den Index in einer neuen Paketquelle
bauen. GnuPG benötigt Zugriff auf den vorgesehenen Signierschlüssel.

```bash
repo=$(mktemp -d)
bash release/linux/build-deb.sh "$ARCHIVE" "$repo/pool/main/o/opencommander" \
  '0.3.25~rc15-2~ubuntu24.04.1' "$ARCHIVE_SHA256"
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" resolute
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" trixie
```

Veröffentlichte Paketversionen unverändert lassen. Bei der Freigabe den
signierten Index, die Paketabhängigkeiten und die Downloads aus der echten
öffentlichen Quelle prüfen.
