# OpenCommander im Snap Store

[Öffentlicher Testkanal](https://snapcraft.io/opencommander) für amd64 mit
`core24` und strikter Snap-Isolation.

```sh
sudo snap install opencommander --channel=latest/edge
snap run opencommander
```

## Paketprüfung vom 24. Dezember 2026

Version `0.3.25rc13`, Store-Revision `1`, Kanal `latest/edge`.
SHA-256 `6f57da8d8e3fc9fbb7c923be11da8ea0d8f600c5eb33f7741eb52ee9d9919d41`.

- Installation aus dem öffentlichen Kanal auf Ubuntu 24.04 erfolgreich.
- Versionsaufruf und Start mit erzwungenem AppArmor-Profil
  `snap.opencommander.opencommander` erfolgreich.
- Zweifensteransicht mit synthetischer TXT- und ZIP-Datei im linken
  Quellordner und leerem Zielordner rechts bestätigt.
- Der eingebaute Funktionstest bricht bei der ersten lokalen Kopie mit
  `PermissionError: [Errno 13] Permission denied: '/proc/self/mountinfo'`
  ab. Der Stack führt über `linux_mounts` und `mount_identity` zum
  Kopiermodul. Die weiteren Schritte des Laufs blieben offen. Anzeige eines
  ZIP-Eintrags belegt weder Archivöffnung noch Extraktion.

Zur Wiederholung den eingebauten Test aus einer normalen Desktop-Sitzung
starten. Links und rechts nur eigens angelegte Testordner angeben.

```sh
testdir=$(mktemp -d "$HOME/OpenCommander-Snap-Test.XXXXXXXX")
snap run opencommander --smoke-test \
  --left "$testdir/source" --right "$testdir/target" \
  --state-dir "$testdir/state" --smoke-report "$testdir/smoke.json"
```

## Korrektur in 0.3.25rc14

Wenn Snap die Mount-Tabelle sperrt, verwendet OpenCommander für Kopieraufträge
die eindeutige Mount-ID von `statx` und die Kennung des Systemstarts. Die
Kennung eines gespeicherten Auftrags muss mit der aktuellen Kennung
übereinstimmen. Unter dieser Ersatzprüfung bleiben Optimierungen, die einen
bekannten Dateisystemtyp brauchen, deaktiviert. Sie benötigt Linux 6.8 oder
neuer und kann pausierte Aufträge nach einem Neustart des Rechners blockieren.

Der Desktop-Test im entpackten Linux-Paket hat das Kopieren über die
App-Aktion, Umbenennen, den SHA-256-Vergleich und das Öffnen eines erzeugten
ZIP-Archivs bestanden. Ein separater Test prüft den Kopierpfad bei
verweigerter Mount-Tabelle.

### Snap bauen

Das geprüfte Linux-Release-Archiv aus `linux/build.sh` an den Snap-Bau
übergeben. Zum Packen wird `snap pack` verwendet.

```sh
bash release/linux/build-snap.sh ./OpenCommander-linux-x86_64.tar.gz .
```

Revision `2` ist auf `latest/edge` freigegeben. Der öffentliche Download
entspricht dem veröffentlichten Paket bytegenau.

SHA-256 `a8cd8f823e4168712832a8251c2a467f8ba12165f5e80b3d7dd7080d4c74c022`.

### Nachtest der installierten Revision 2

Aktualisierung aus `latest/edge` auf Ubuntu 24.04 erfolgreich. Die App
lief unter `snap.opencommander.opencommander (enforce)`. Der Zugriff auf
`/proc/self/mountinfo` blieb gesperrt. Im Pakettest auf der X11-Sitzung
bestanden der Kopiervorgang über die App-Aktion bis 100 %, das
Umbenennen der Kopie, der SHA-256-Vergleich mit der Quelle und das Öffnen
eines ZIP-Archivs mit Prüfung des Eintragsinhalts.

Der erste Durchlauf brach bei der Initialisierung von Qt Multimedia ab,
weil PipeWire keine Hauptschleife anlegen konnte. Der vollständige
Nachtest startete den installierten Snap mit
`QT_AUDIO_BACKEND=pulseaudio`. PulseAudio meldete einen
Verbindungsfehler. Audioausgabe und Standardstart mit PipeWire bleiben
auf diesem Rechner offen.
