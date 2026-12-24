# OpenCommander für Ubuntu und Debian mit APT

Der [signierte APT-Kanal](https://github.com/Niclas85/OpenCommander/tree/codex/apt-noble)
liefert OpenCommander auf amd64 für Ubuntu 22.04, 24.04 und 26.04 LTS
sowie Debian 12 und 13. Die Einrichtung der Paketquelle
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

## Ubuntu 22.04 LTS (Jammy) und Debian 12 (Bookworm)

Die Kompatibilitätspakete verwenden OpenCommander 0.3.25rc15 aus dem
[veröffentlichten Linux-Quellstand](https://github.com/Niclas85/OpenCommander/commit/7817b9d1121dc1cc54775293769db34abc6807e7).
Der Build läuft auf Ubuntu 22.04 mit glibc 2.35 und hält die PySide6-Version
6.11.2 bei. Der eingefrorene App-Prozess verwendet CPython 3.12.16.
Die lokalen Dateihelfer verwenden weiterhin das System-Python.

Der [CPython-Build von Astral](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215)
wurde mit SHA-256 `482ab7e324d42b0701f9ae88a8a86e9591b84a9a89d69e91d760796474609aad`
geprüft. Er ist für amd64 mit einer älteren glibc gebaut. Beim Neubau in
Jammy den Pfad zu diesem Python vor das System-Python setzen und
`linux/build.sh` in einer frischen Build-Umgebung mit den Qt-Laufzeitbibliotheken
ausführen. Dazu gehören dort `libpulse0` und `libxrandr2`.
Anschliessend aus dem geprüften Archiv die Debian-Pakete bauen.

```bash
repo=$(mktemp -d)
bash release/linux/build-deb.sh "$JAMMY_ARCHIVE" "$repo/pool/main/o/opencommander" \
  '0.3.25~rc15-1~jammy22.04.1' "$JAMMY_ARCHIVE_SHA256" legacy "$PYTHON_LICENSE"
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" jammy
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" bookworm
```

Die signierten Quellen `jammy` und `bookworm` verwenden dieselben
amd64-Pakete. Auf Ubuntu 22.04.5 LTS und Debian 12.15 bestanden die
APT-Installation, der normale Fensterstart, Kopieren über die App bis
100 %, Umbenennen, SHA-256-Vergleich und ZIP-Öffnen mit Inhaltsprüfung.
Die GUI lief als regulärer Benutzer auf separaten virtuellen X11-Displays
in isolierten Distributionsumgebungen mit gemeinsamem Host-Kernel.

Nach der Veröffentlichung prüften beide Umgebungen die APT-Signatur und
luden die beiden Pakete bytegleich aus dem öffentlichen APT-Kanal herunter.

| Paket | SHA-256 |
| --- | --- |
| `opencommander` | `c0fbf9350a97e910c28af8258c9298a67e420e2c1e2742a2733f2edc85db7fdb` |
| `opencommander-qt` | `7a45031bd079467fa4b94d9aad95ca5eb2d52f41a288cb5abbc738653a4c5367` |

[Veröffentlichte Quellen und Pakete](https://github.com/Niclas85/OpenCommander/tree/48816b6f126098267508b40448ad8840354a61ba)

## Bau und Signierung für neuere Distributionen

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
