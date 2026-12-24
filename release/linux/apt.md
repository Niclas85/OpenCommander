# OpenCommander für Ubuntu 24.04 mit APT

Der [signierte APT-Kanal](https://github.com/Niclas85/OpenCommander/tree/codex/apt-noble)
liefert OpenCommander für Noble auf amd64. Die Einrichtung der Paketquelle
ist einmalig. Danach installiert `sudo apt install opencommander` auch
die versionsgebundene Qt-Abhängigkeit. Der gemeinsame rclone-Client kann bei
Google-Anmeldungen an sein Limit stossen. Private Zugangsdaten und private
Google-Client-Konfigurationen gehören nicht in die Paketquelle.

Öffentlicher Signierschlüssel `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`

## Version 0.3.25rc15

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

## Bau und Signierung

Das Linux-Release-Archiv und seinen im Bauprotokoll ausgewiesenen SHA-256-Wert
verwenden. Beide Debian-Pakete und den Index in einer neuen Paketquelle
bauen. GnuPG benötigt Zugriff auf den vorgesehenen Signierschlüssel.

```bash
repo=$(mktemp -d)
bash release/linux/build-deb.sh "$ARCHIVE" "$repo/pool/main/o/opencommander" \
  '0.3.25~rc15-1~ubuntu24.04.1' "$ARCHIVE_SHA256"
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT"
```

Veröffentlichte Paketversionen unverändert lassen. Bei der Freigabe den
signierten Index, die Paketabhängigkeiten und die Downloads aus der echten
öffentlichen Quelle prüfen.
