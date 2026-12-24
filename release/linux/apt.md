# OpenCommander für Ubuntu 24.04 mit APT

Der [signierte Testkanal mit Installationsanleitung](https://github.com/Niclas85/OpenCommander/tree/codex/apt-noble) liefert OpenCommander für Noble auf amd64. Nach einmaliger Einrichtung genügt `sudo apt install opencommander`. APT installiert die versionsgebundene Abhängigkeit `opencommander-qt` mit. Der gemeinsame rclone-Client kann bei Google-Anmeldungen an sein Limit stossen. Persönliche Zugangsdaten und die Google-Desktop-Konfiguration des privaten Testbuilds sind im Paket ausgeschlossen.

Öffentlicher Fingerabdruck `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`

## Prüfung vom 24. Dezember 2026

[Veröffentlichter Stand 346027b](https://github.com/Niclas85/OpenCommander/tree/346027b6b495cf5736583401fcc25733de5334ea) · [SHA-256-Prüfsummen](https://github.com/Niclas85/OpenCommander/blob/346027b6b495cf5736583401fcc25733de5334ea/SHA256SUMS)

Eine isolierte APT-Umgebung akzeptierte die signierte öffentliche Quelle und lud beide Pakete der Version `0.3.25~rc13-1~ubuntu24.04.2` bytegleich herunter. Die Simulation ohne empfohlene Pakete ergab auf dem Testrechner zwei Neuinstallationen und keine Entfernungen. Der gemeinsame entpackte Dateibaum entsprach dem lokalen Einzelpaket. Die Dateisummenprüfung und der Versionsaufruf bestanden. Eine Systeminstallation und ein späteres Upgrade wurden nicht ausgeführt.

## Bau und Signierung

Der geprüfte Linux-Build stammt aus dem lokalen Commit `83dce09db14738b0226ea04058a4f3149497778b`. Den entsprechenden Quellstand enthält [d954585](https://github.com/Niclas85/OpenCommander/commit/d9545857affc2426b3b553e30fd9af153e559c05). Das Skript prüft den SHA-256-Wert des bekannten Archivs. Für spätere Builds müssen Version und Prüfwert gemeinsam aktualisiert werden.

Auf einem Ubuntu-Baurechner mit dpkg, apt-utils und GnuPG das Eingabearchiv und den Fingerabdruck des freigegebenen Signierschlüssels vorgeben. Die folgenden Befehle erzeugen lokal das lokale Einzelpaket und nach der Aufteilung einen signierten Index.

```bash
repo=$(mktemp -d)
bash release/linux/build-deb.sh "$ARCHIVE" "$repo/input"
```

Für den veröffentlichten Stand wurde das Einzelpaket mit der SHA-256-Summe `2ce93701ccc922525dac550f0c44577dba3c93578892bb5191ec32070de0c67d` wie folgt aufgeteilt. Für die Signierung muss GnuPG Zugriff auf den freigegebenen Schlüssel haben. Nur den Inhalt von `$repo/noble` zusammen mit der geprüften Quellenkonfiguration und Anleitung veröffentlichen. Bestehende Paketversionen unverändert lassen.

```bash
(
set -eu
umask 022
base="$repo"
deb="$repo/input/opencommander_0.3.25~rc13-1~ubuntu24.04.1_amd64.deb"
echo "2ce93701ccc922525dac550f0c44577dba3c93578892bb5191ec32070de0c67d  $deb" | sha256sum -c -
mkdir "$base/build"
cd "$base/build";dpkg-deb -R "$deb" main
p=usr/lib/opencommander/_internal
mkdir -p qt/"$p" qt/DEBIAN
mv main/"$p"/PySide6 qt/"$p/"
v=0.3.25~rc13-1~ubuntu24.04.2
sed -i "s/^Version:.*/Version: $v/;s/^Depends: /Depends: opencommander-qt (= $v), /" main/DEBIAN/control
sed -e 's/^Package:.*/Package: opencommander-qt/' -e '/^Depends:/d' -e '/^Recommends:/d' -e '/^Description:/,$d' main/DEBIAN/control > qt/DEBIAN/control
echo 'Description: Private Qt runtime for OpenCommander' >> qt/DEBIAN/control
mkdir -p "$base/noble/pool/main/o/opencommander"
export SOURCE_DATE_EPOCH=1798113600
for pkg in main qt; do
  (
    cd "$pkg"
    chmod 755 .
    sed -i "s/^Installed-Size:.*/Installed-Size: $(du -sk usr | cut -f1)/" DEBIAN/control
    find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums
    dpkg-deb --root-owner-group --threads-max=2 -Zxz -z6 --build . "$base/noble/pool/main/o/opencommander/"
  )
done
)
bash release/linux/index-apt.sh "$repo/noble" "$SIGNING_FINGERPRINT"
```

Vor Freigabe die Signatur, die Paketabhängigkeiten und den Download über APT prüfen. Für neue Versionen auch die Prüfsummen im Testkanal aktualisieren.
