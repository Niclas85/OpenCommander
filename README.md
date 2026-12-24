# OpenCommander für Ubuntu und Debian mit APT

Der signierte Paketkanal bietet OpenCommander 0.3.25rc15 für Ubuntu 22.04 LTS (Jammy), Ubuntu 24.04 LTS (Noble), Ubuntu 26.04 LTS (Resolute), Debian 12 (Bookworm) und Debian 13 (Trixie). APT installiert die passende Qt-Laufzeit automatisch. Die Paketquelle gehört zum OpenCommander-Projekt. Alle genannten Distributionen werden auf amd64 und ARM64 unterstützt.

ARM64 auf Ubuntu 22.04 und Debian 12 erhält die reparierte WebP-Vorschau mit Paketrevision `0.3.25~rc15-2~jammy22.04.1`. Bei einer bereits eingerichteten Quelle genügt die reguläre APT-Aktualisierung.

## Einmalige Einrichtung

Den Fingerabdruck des öffentlichen Schlüssels unabhängig bestätigen. Er lautet `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`. Die folgenden Befehle prüfen Schlüssel und Quellenkonfiguration vor der Installation. Sie benötigen curl und Administratorrechte.

```bash
(
set -eu
dir=$(mktemp -d)
cd "$dir"
. /etc/os-release
case "${ID:-}:${VERSION_CODENAME:-}:$(dpkg --print-architecture)" in
  ubuntu:jammy:arm64)
    source_file=opencommander-jammy-arm64.sources
    source_hash=e2fd41c93617bbb196bb67ad1c2b4db4047a1be74b0b316f00c95fb8ef760ad8
    ;;
  ubuntu:jammy:amd64)
    source_file=opencommander-jammy.sources
    source_hash=e330a5fa6524b5b0c3591764e698b6a7b405344d8b8fb001dfa33ca599e83a93
    ;;
  ubuntu:noble:arm64)
    source_file=opencommander-noble-arm64.sources
    source_hash=d978b0789b853b24614303490e0ed71021b3ec89bcc3ed0e0dce0c775fd48f8c
    ;;
  ubuntu:noble:amd64)
    source_file=opencommander.sources
    source_hash=d95ae2e2dc817d17d52d14fc868fb86e11ad43513049e0ed6d80326152d4d7ce
    ;;
  ubuntu:resolute:arm64)
    source_file=opencommander-resolute-arm64.sources
    source_hash=a705aa3ae9032587cfa1216979f10645ab12a59746c877b65c081f7e094d8ed2
    ;;
  ubuntu:resolute:amd64)
    source_file=opencommander-resolute.sources
    source_hash=895aa99fbd44a7dd7b17ef63c747be1228b3419d8a92001e0f4423125c71dcfb
    ;;
  debian:bookworm:arm64)
    source_file=opencommander-bookworm-arm64.sources
    source_hash=3c3e2d8243bcf2e2f213e40d2aa01c473fe2d961c48b141faddf5fa640790684
    ;;
  debian:bookworm:amd64)
    source_file=opencommander-bookworm.sources
    source_hash=130753aa67b2a26d0e469bf4a743c65544109725be5ca274c519b4c9f98876a4
    ;;
  debian:trixie:arm64)
    source_file=opencommander-trixie-arm64.sources
    source_hash=c0e1655b74fe1be8d82c81798caa8e4e4b3b34d57e15c8ecab68d9c9006cf113
    ;;
  debian:trixie:amd64)
    source_file=opencommander-trixie.sources
    source_hash=73e8dfd1a7b8547014d1cce34075db7e694c79780375227c135a392a0a02a86a
    ;;
  *) printf 'Diese Distribution ist hier nicht aufgeführt.\n' >&2; exit 1 ;;
esac
url=https://raw.githubusercontent.com/Niclas85/OpenCommander/refs/heads/codex/apt-noble
curl -fsSLo opencommander.gpg "$url/opencommander.gpg"
curl -fsSLo opencommander.sources "$url/$source_file"
echo '632f297a8836110a21c0f788a3bd13bc98e43f1139a941855c404e47839e9754  opencommander.gpg' | sha256sum -c -
printf '%s  opencommander.sources\n' "$source_hash" | sha256sum -c -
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

Die Datei [SHA256SUMS](SHA256SUMS) enthält die Prüfsummen der Pakete, des öffentlichen Schlüssels und der Quellenkonfigurationen.

