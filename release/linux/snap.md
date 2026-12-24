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

## Audiokorrektur in 0.3.25rc15

Der Snap startet Qt mit dem PulseAudio-Backend. In einer PipeWire-Sitzung
verbindet sich das Backend über den lokalen PulseAudio-Socket mit
`pipewire-pulse`. Dieser Socket ist über die Snap-Schnittstelle
`audio-playback` zugänglich. Ein ausdrücklich konfigurierter
`PULSE_SERVER` bleibt wirksam.

Zum Prüfen den Snap aus `latest/edge` aktualisieren und wie üblich aus dem
App-Menü starten. Eine kurze lokale Audiodatei in der Vorschau abspielen.
Der interne Audiotest lässt sich mit einer vorhandenen Testdatei ausführen.

```sh
testdir=$(mktemp -d "$HOME/OpenCommander-Snap-Audio.XXXXXXXX")
cp /usr/share/sounds/freedesktop/stereo/audio-test-signal.oga "$testdir/test.ogg"
snap run opencommander --state-dir "$testdir/state" \
  --smoke-audio "$testdir/test.ogg" --smoke-report "$testdir/audio.json"
```

Revision `3` ist auf `latest/edge` freigegeben. Der öffentliche Download
stimmt mit dem gebauten Snap überein.

SHA-256 `25009122431c841c1a47bacc75fac4a328dbd3f000e8cf5d84c8797c28e897e3`.

Die Audiovorschau im Linux-Build spielte das vorhandene FreeDesktop-Testsignal
bis zum Ende bei 1.407 Sekunden. Dieser Vorabtest lief im ausgepackten Build
mit derselben Audio-Konfiguration wie der Snap.

### Nachtest der installierten Revision 3

Aktualisierung von Revision 2 auf Revision 3 über `latest/edge` erfolgreich.
Der normale Start zeigte das App-Fenster mit erzwungenem Snap-AppArmor-Profil.
Die isolierte Audiovorschau spielte das Testsignal ohne Wiedergabefehler bis
zum Ende (1,407 Sekunden). Der Host meldete PulseAudio auf PipeWire 1.0.5
und bestätigte einen aktiven, der App zugeordneten Wiedergabestream am
Audioausgang mit 48 kHz und zwei Kanälen. Für den Start und den Nachtest waren
keine zusätzlichen Audio-Umgebungsvariablen nötig.

### Stabiler Kanal

Version `0.3.25rc15`, Revision `4`, ist auf `latest/stable` verfügbar.
Der Store verlangt für diesen Kanal `grade: stable`. Der Vergleich mit
der geprüften Edge-Revision 3 ergab identische Nutzdateien, Verknüpfungen
und Dateirechte. Die Änderung beschränkt sich auf das Feld `grade` der
Snap-Metadaten.

```sh
sudo snap install opencommander --channel=latest/stable
```

Eine vorhandene Edge-Installation kann mit `sudo snap refresh opencommander
--channel=latest/stable` auf den stabilen Kanal wechseln.

SHA-256 `1e5c35ec418dc44930ad14275552cec180fa5021f61b6f6e45e6778ca4528ef9`.

Die vorhandene Edge-Installation wurde auf Ubuntu 24.04 aus
`latest/stable` auf Revision 4 aktualisiert. Der normale Start im
erzwungenen AppArmor-Profil bestand. Die Vorschau spielte das Testsignal
bis zum Ende ab. PipeWire bestätigte den aktiven Wiedergabestream.
Auch der öffentliche Download der stabilen Revision entsprach dem
veröffentlichten Paket bytegenau.
