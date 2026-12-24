# OpenCommander für Ubuntu 24.04 mit APT

Der erste Paketkandidat ist für Ubuntu 24.04 (Noble) auf amd64 vorgesehen. Dieses Dokument beschreibt die Vorbereitung. Eine öffentliche Paketquelle ist noch nicht bestätigt. Das Paket enthält keine persönlichen Anmeldungen und keine Google-Desktop-Konfiguration aus dem privaten Testbuild. Bei neuen Google-Verbindungen wird ohne eigene Client-ID der gemeinsame rclone-Client genutzt. Dessen Anmeldelimit kann greifen.

## Geprüfter Paketstand

Am 24. Dezember 2026 wurde `opencommander_0.3.25~rc13-1~ubuntu24.04.1_amd64.deb` lokal geprüft. Der SHA-256-Wert lautet `2ce93701ccc922525dac550f0c44577dba3c93578892bb5191ec32070de0c67d`.

Eine isolierte APT-Umgebung akzeptierte den mit einem temporären Prüfschlüssel signierten Index. Der Download war bytegleich mit dem Originalpaket. Die Installationssimulation ohne empfohlene Pakete löste auf dem Ubuntu-Testrechner nur OpenCommander zur Installation auf. Nach dem Entpacken bestanden die Prüfung der Dateisummen und der Versionsaufruf. Der temporäre Schlüssel wurde verworfen. Die Systeminstallation sowie die Veröffentlichung und der Abruf über eine dauerhafte öffentliche Quelle stehen aus.

## Lokale Installation

Nach Download aus einer vertrauenswürdigen Quelle die SHA-256 mit dem veröffentlichten Prüfwert vergleichen. Im Downloadordner kann APT die Paketdatei mitsamt ihren Abhängigkeiten installieren.

```sh
sha256sum opencommander_0.3.25~rc13-1~ubuntu24.04.1_amd64.deb
sudo apt install ./opencommander_0.3.25~rc13-1~ubuntu24.04.1_amd64.deb
/usr/bin/opencommander --version
```

Das Paket installiert die Anwendung unter `/usr/lib/opencommander` und den Startbefehl unter `/usr/bin/opencommander`. Es ändert weder Benutzerprofile noch den Standard-Dateimanager. Ein früherer persönlicher Starter in `~/.local/share/applications` kann den Paketstarter überlagern. Bei geschlossener Anwendung startet `/usr/bin/opencommander` die Paketversion. Mit `sudo apt remove opencommander` wird die Systeminstallation entfernt.

## Bau und Signierung

Der geprüfte Linux-Build stammt aus dem lokalen Commit `83dce09db14738b0226ea04058a4f3149497778b`. Den entsprechenden Quellstand enthält [d954585](https://github.com/Niclas85/OpenCommander/commit/d9545857affc2426b3b553e30fd9af153e559c05). Das Skript prüft den SHA-256-Wert des bekannten Archivs. Für spätere Builds müssen Version und Prüfwert gemeinsam aktualisiert werden.

Auf einem Ubuntu-Baurechner mit dpkg, apt-utils und GnuPG das Eingabearchiv und den Fingerabdruck des freigegebenen Signierschlüssels vorgeben. Die folgenden Befehle erzeugen lokal eine neue Paketquelle.

```bash
repo=$(mktemp -d)
bash release/linux/build-deb.sh "$ARCHIVE" "$repo/pool/main/o/opencommander"
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT"
```

Für die Veröffentlichung das Paket zuerst bereitstellen, anschliessend die Indizes und zuletzt die signierten Release-Dateien. Nur den öffentlichen Schlüssel verteilen. Den Fingerabdruck auf einem unabhängigen Weg bestätigen und das Vertrauen mit `Signed-By` auf diese Quelle beschränken. Vor der Freigabe den Abruf von `dists/noble/InRelease`, die APT-Signaturprüfung und die heruntergeladene Paketdatei aus der öffentlichen Quelle prüfen. Ein lokales Paket allein aktiviert keine automatischen Updates.
