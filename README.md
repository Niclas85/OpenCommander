# OpenCommander für Ubuntu 24.04 (amd64)

Der signierte Testkanal für Noble liefert OpenCommander 0.3.25rc13 als Paketversion `0.3.25~rc13-1~ubuntu24.04.2`. APT installiert die zugehörige Qt-Laufzeit automatisch. Die Quelle gehört zum OpenCommander-Projekt. Sie ist kein offizielles Ubuntu-Archiv.

## Einmalige Einrichtung

Den Fingerabdruck des öffentlichen Schlüssels unabhängig bestätigen. Er lautet `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`. Die folgenden Befehle prüfen Schlüssel und Quellenkonfiguration vor der Installation. Sie benötigen curl und Administratorrechte.

```bash
(
set -eu
dir=$(mktemp -d)
cd "$dir"
url=https://raw.githubusercontent.com/Niclas85/OpenCommander/refs/heads/codex/apt-noble
curl -fsSLo opencommander.gpg "$url/opencommander.gpg"
curl -fsSLo opencommander.sources "$url/opencommander.sources"
echo '632f297a8836110a21c0f788a3bd13bc98e43f1139a941855c404e47839e9754  opencommander.gpg' | sha256sum -c -
echo 'd95ae2e2dc817d17d52d14fc868fb86e11ad43513049e0ed6d80326152d4d7ce  opencommander.sources' | sha256sum -c -
sudo install -D -m 0644 opencommander.gpg /etc/apt/keyrings/opencommander.gpg
sudo install -D -m 0644 opencommander.sources /etc/apt/sources.list.d/opencommander.sources
sudo apt update
sudo apt install opencommander
)
```

Danach erscheinen neue signierte Versionen bei der regulären APT-Aktualisierung. Zum Starten der Paketversion dient `/usr/bin/opencommander`. Eine ältere benutzerspezifische Installation kann im App-Menü Vorrang haben. Die Paketversion enthält keine persönlichen Zugangsdaten und keine private Google-Client-Konfiguration. Der gemeinsame rclone-Client kann bei neuen Anmeldungen sein Limit erreichen.

## Entfernen

```bash
sudo apt remove opencommander opencommander-qt
sudo rm /etc/apt/sources.list.d/opencommander.sources /etc/apt/keyrings/opencommander.gpg
sudo apt update
```

Die Datei [SHA256SUMS](SHA256SUMS) enthält die Prüfsummen der beiden Pakete, des öffentlichen Schlüssels und der Quellenkonfiguration.

