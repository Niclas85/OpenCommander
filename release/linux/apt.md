# OpenCommander für Ubuntu und Debian mit APT

Der [signierte APT-Kanal](https://github.com/Niclas85/OpenCommander/tree/codex/apt-noble)
liefert OpenCommander auf amd64 für Ubuntu 22.04, 24.04 und 26.04 LTS
sowie Debian 12 und 13. Für alle fünf Distributionen gibt es
auch ARM64-Pakete. Die Einrichtung der Paketquelle
ist einmalig. Danach installiert `sudo apt install opencommander` auch
die versionsgebundene Qt-Abhängigkeit. Der gemeinsame rclone-Client kann bei
Google-Anmeldungen an sein Limit stossen. Private Zugangsdaten und private
Google-Client-Konfigurationen gehören nicht in die Paketquelle.

Öffentlicher Signierschlüssel `E734 6BE9 7050 10D5 2DEA 0FD4 302F 5121 20CA 100A`

Die Pakete der Revision 4 installieren `python3-gi` und
`gir1.2-secret-1` für die Anbindung an den Schlüsselbund. Die Desktop-Sitzung
braucht dafür einen entsperrten Secret Service und ein privates Laufzeitverzeichnis
auf tmpfs.

## Linux-Stand zu macOS Build 732 vom 30. Dezember 2026

APT liefert OpenCommander `0.3.25rc15` in Revision 4. Die App und ihre private
Qt-Laufzeit haben dieselbe Versionsnummer. Die fünf Distributionen nutzen
vier Binärpaketpaare für insgesamt zehn Kombinationen.

| Distribution | Paketversion für amd64 und arm64 |
| --- | --- |
| Ubuntu 22.04 LTS, Debian 12 | `0.3.25~rc15-4~jammy22.04.1` |
| Ubuntu 24.04 LTS, Ubuntu 26.04 LTS, Debian 13 | `0.3.25~rc15-4~ubuntu24.04.1` |

[Änderungen und GUI-Nachweise](../../docs/linux-build732.md) ·
[Builds auf GitHub](https://github.com/Niclas85/OpenCommander/actions/runs/52819821924) ·
[Signiertes Paketarchiv](https://github.com/Niclas85/OpenCommander/tree/511abbb8354c7d74042d0224372be47400eeae8a) ·
[SHA-256 aller Dateien](https://github.com/Niclas85/OpenCommander/blob/511abbb8354c7d74042d0224372be47400eeae8a/SHA256SUMS)

Die neuere amd64-Variante stammt aus dem lokal geprüften Linux-Archiv.
Die drei weiteren Varianten wurden auf nativen GitHub-Rechnern mit demselben
Linux-Quellbaum `0c35ae531c31be4c4a3650e38eaf07f538d67b01` gebaut.
Alle vier Varianten bestanden die Paketkurzprüfung. Beim lokalen Test der
entpackten DEBs liefen die GUI-Kopie, Umbenennen, SHA-256-Vergleich,
JPEG, Bildabruf, ZIP/TAR/7z, Pause und Wiederaufnahme sowie die Offlinehilfe.
Die zehn isolierten APT-Abfragen wählten jeweils die erwartete Revision beider Pakete.

Die [Pflichtprüfung und Veröffentlichung](https://github.com/Niclas85/OpenCommander/actions/runs/52821405185)
bestand für Ubuntu 22.04 und Debian 12 auf ARM64. APT aktualisierte App und Qt
von Revision 3 auf 4. Normaler Start, beide Ordner, gespeicherte Einstellungen,
Anzeige versteckter Dateien und WebP-Vorschau einschließlich Bildgrösse und
zweier Pixelfarben wurden bestätigt. Die übrigen acht Kombinationen erhielten
in dieser Runde keine eigene vollständige Upgrade-Installation.

Am freigegebenen Commit stimmten acht DEBs, zehn komprimierte Paketindizes,
fünf InRelease-Dateien und SHA256SUMS bytegenau mit dem lokalen Kandidaten
überein. Nach der Veröffentlichung wurden die fünf InRelease-Dateien zusätzlich
über den öffentlichen Branch abgerufen und die Signaturen mit dem bekannten
APT-Schlüssel bestätigt.

## Frühere Revision 3 vom 30. Dezember 2026

Die signierte Paketquelle lieferte Revision 3 von OpenCommander
`0.3.25rc15` für amd64 und ARM64.

| Distribution | Paketversion |
| --- | --- |
| Ubuntu 22.04 LTS, Debian 12 | `0.3.25~rc15-3~jammy22.04.1` |
| Ubuntu 24.04 und 26.04 LTS, Debian 13 | `0.3.25~rc15-3~ubuntu24.04.1` |

Das amd64-Paketpaar für die neueren Distributionen verwendet das
veröffentlichte Linux-Vorabarchiv. Die drei übrigen Paketpaare wurden
mit den passenden Distributions- und Architekturvarianten gebaut.
Die Pflichtprüfung für Jammy und Bookworm auf ARM64 bestätigte
das Upgrade, den App-Start, erhaltene Einstellungen und die WebP-Vorschau. Die fünf öffentlichen Signaturen und die SHA-256 der acht öffentlichen Downloads stimmen mit dem freigegebenen Kandidaten überein.

[Buildprotokoll](https://github.com/Niclas85/OpenCommander/actions/runs/52703660768) ·
[APT-Freigabeprüfung](https://github.com/Niclas85/OpenCommander/actions/runs/52704931638) ·
[Veröffentlichte signierte Quelle](https://github.com/Niclas85/OpenCommander/tree/0e4756192a3e90508ef55b9699a2743bc0643153)

Die folgenden Abschnitte dokumentieren die früheren Paketrevisionen.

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

## ARM64 für Ubuntu 24.04 und 26.04 LTS sowie Debian 13

Die Quellen `noble`, `resolute` und `trixie` bieten OpenCommander 0.3.25rc15
auf ARM64 in der Paketversion `0.3.25~rc15-2~ubuntu24.04.1` an.
Die vorhandenen amd64-Paketlisten bleiben bytegleich. Für ARM64 gibt es
eigene Quellenkonfigurationen mit `Architectures: arm64`.

Die Pakete wurden auf einem nativen Ubuntu-ARM64-Runner gebaut. Die
Installation und der anschliessende GUI-Test liefen in getrennten
ARM64-Umgebungen für Ubuntu 24.04 und Debian 13. Beide haben die
APT-Installation, den normalen Fensterstart, Kopieren über die App bis
100 %, Umbenennen, SHA-256-Vergleich und ZIP-Öffnen mit Inhaltsprüfung
bestanden. Für die Fensterprüfung lief ein virtuelles X11-Display.
[ARM64-Build und Prüflauf](https://github.com/Niclas85/OpenCommander/actions/runs/51611980164)

Ubuntu 26.04.1 nutzt dieselben ARM64-Paketdateien. Auf dem nativen
ARM64-Runner bestanden die APT-Installation und dieselben fünf
Anwendungsprüfungen in einer separaten Ubuntu-Umgebung mit X11.
[Prüflauf für Ubuntu 26.04.1](https://github.com/Niclas85/OpenCommander/actions/runs/51614323959/job/159534110716)

Nach der Veröffentlichung bestanden Signaturprüfung und bytegleicher
Download beider ARM64-Pakete aus beiden öffentlichen Quellen. Die
öffentlichen amd64-Indizes wurden nach dem erneuten Signieren gegen
die unveränderten Ausgangsdateien geprüft.

[Öffentlicher APT-Stand](https://github.com/Niclas85/OpenCommander/tree/d3a0878ce0b6657761dab83a834d7436a3917b28)

| ARM64-Paket | SHA-256 |
| --- | --- |
| `opencommander` | `44ab16d566c7d7923403101537133d367bdeb48226e910e0a1f5a54afa995da2` |
| `opencommander-qt` | `7e2d651d29211a991eca6c5c370a4776edc471c67f0bc7991971f1d51830ed0a` |

Für einen Neuaufbau `linux/build.sh` auf einem ARM64-System mit
Ubuntu 24.04 ausführen und das verifizierte `aarch64`-Archiv paketieren.
Der Paketbau prüft die ELF-Architektur und kann auf amd64 mit der
expliziten Einstellung `OPENCOMMANDER_DEB_ARCH=arm64` ausgeführt werden.
Zur Ergänzung einer vorhandenen Paketquelle die amd64-Paketlisten in
den neuen Staging-Ordner übernehmen. Danach den ARM64-Index mit
`index-apt.sh "$repo" "$SIGNING_FINGERPRINT" noble arm64` erzeugen
und für `resolute` und `trixie` wiederholen.

## ARM64 für Ubuntu 22.04 LTS und Debian 12

Die Quellen `jammy` und `bookworm` verwenden auf ARM64 die gemeinsame
Paketversion `0.3.25~rc15-2~jammy22.04.1`. Das Build-Profil `legacy-arm64`
verwendet PySide6 6.8.0.2 mit einer glibc-2.31-Basis für die ARM64-Wheels.
Der eingefrorene App-Prozess verwendet CPython 3.12.16. Lokale Dateihelfer
verwenden weiterhin das System-Python.

Für einen Neubau auf Ubuntu 22.04 ARM64 den Binärordner der geprüften
CPython-Laufzeit vor das System-Python in `PATH` setzen. Der
[Astral-Build für AArch64](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215)
hat den SHA-256-Wert `377068f63325422b75679c9c1b3f9a73d5630ea545b289cfe4bc6b969dfd1c20`.
Die [CI-Konfiguration](https://github.com/Niclas85/OpenCommander/blob/c5e39deb7935de94fd884e49b7d01dc76e548950/.github/workflows/arm64-rc15-next.yml)
listet die Qt- und Medienbibliotheken für den Bau.
Zum Indizieren pro Distribution einen Staging-Ordner mit den passenden
ARM64-Paketen und den vorhandenen amd64-Listen zusammenstellen.

```bash
OPENCOMMANDER_BUILD_PROFILE=legacy-arm64 bash linux/build.sh
bash release/linux/build-deb.sh "$JAMMY_ARCHIVE" "$repo/pool/main/o/opencommander" \
  '0.3.25~rc15-2~jammy22.04.1' "$JAMMY_ARCHIVE_SHA256" legacy "$PYTHON_LICENSE"
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" jammy arm64
bash release/linux/index-apt.sh "$repo" "$SIGNING_FINGERPRINT" bookworm arm64
```

Auf Ubuntu 22.04.5 und Debian 12 bestanden die APT-Installation, der
Fensterstart, Kopieren über die App bis 100 %, Umbenennen, SHA-256-Vergleich
und ZIP-Öffnen mit Inhaltsprüfung. Die isolierten Distributionsumgebungen
liefen auf einem nativen ARM64-Runner mit virtuellen X11-Displays.
Die neue Paketrevision verwendet das Jammy-WebP-Plugin mit den
WebP-Bibliotheken des jeweiligen Systems. Im installierten Programm
zeigte die interne Vorschau auf beiden Systemen die erwartete Bildgrösse
und die beiden erwarteten Pixelfarben einer verlustfreien WebP-Testdatei.
[ARM64-Build und Prüflauf](https://github.com/Niclas85/OpenCommander/actions/runs/51619027862)

| ARM64-Paket | SHA-256 |
| --- | --- |
| `opencommander` | `6f18cd4570faad3a9d9e8400cb23aa6faebcf8fe1e0f856a37a1aa483112f288` |
| `opencommander-qt` | `d287ffdc5288cb587d14168ec5c90391fbb389c6397bf3d059f6121ad769e849` |

Nach der Veröffentlichung prüfte APT die Signatur und lud für alle drei
Distributionen die beiden ARM64-Pakete bytegleich herunter. Die
öffentlichen amd64-Indizes stimmten mit den bisherigen Listen überein.
[Signierter APT-Stand mit WebP-Korrektur](https://github.com/Niclas85/OpenCommander/tree/6dedc9bc21194f3f883008f3896967f3b1049f69)

### Upgrade aus dem öffentlichen APT-Kanal

Auf Ubuntu 22.04.5 LTS und Debian 12 aktualisierte APT beide Pakete,
`opencommander` und `opencommander-qt`, von
`0.3.25~rc15-1~jammy22.04.1` auf `0.3.25~rc15-2~jammy22.04.1`.
Für den Ausgangsstand wurde der signierte öffentliche APT-Stand von
Revision 1 verwendet. Danach bezog APT die signierten Indizes und das
Upgrade aus dem laufenden öffentlichen Kanal. Die Tests liefen mit
isolierten Profilen und virtuellen X11-Desktops auf nativen ARM64-Runnern.

| System | APT-Upgrade | Normaler Start | Einstellungen erhalten | WebP-Vorschau |
| --- | --- | --- | --- | --- |
| [Ubuntu 22.04.5 LTS](https://github.com/Niclas85/OpenCommander/actions/runs/51621081969/job/159556793298) | Bestanden | Bestanden | Bestanden | Bestanden |
| [Debian 12](https://github.com/Niclas85/OpenCommander/actions/runs/51621081969/job/159556792764) | Bestanden | Bestanden | Bestanden | Bestanden |

Die Protokolle belegen die installierten Paketversionen vor und nach dem
Upgrade. Beide Ordnerpfade, die Einstellung für versteckte Dateien und
die gespeicherte Antwort auf die Standard-Dateimanager-Abfrage wurden
verglichen. Nach dem normalen Start wurde der linke Ordner in der
Oberfläche bestätigt und die Einstellung für versteckte Dateien durch
Umschalten geprüft. Die interne WebP-Vorschau zeigte die erwarteten
Bildmasse und zwei erwartete Pixelfarben der verlustfreien Testdatei.
[Prüflauf mit Protokollen und Vorher-nachher-Nachweisen](https://github.com/Niclas85/OpenCommander/actions/runs/51621081969)

### Pflichtprüfung vor einer APT-Veröffentlichung

Den signierten APT-Kandidaten als direkten Folgecommit des aktuellen
`codex/apt-noble`-Stands vorbereiten und unter `codex/apt-staging`
bereitstellen. Auf dem Quellbranch `codex/apt-release` den vollständigen
SHA des APT-Kandidaten als einzige Zeile in `release/linux/apt-candidate`
committen und diesen Branch pushen. Den Quellbranch aus dem aktuellen
Entwicklungsstand mit dem Workflow erstellen oder aktualisieren. Der
[APT-Workflow](../../.github/workflows/apt-release.yml) übernimmt die
Veröffentlichung auf `codex/apt-noble`.

Für Jammy und Bookworm installiert der Workflow die bisherigen signierten
ARM64-Pakete, speichert Einstellungen in der App und aktualisiert die
Pakete über den signierten Kandidaten. Bei unveränderten ARM64-Paketen
prüft er die identischen Paket-Hashes und verwendet Revision 1 als
Upgrade-Ausgangsstand. Die beiden Prüfjobs dokumentieren den normalen
Fensterstart, die erhaltenen Einstellungen und die WebP-Vorschau.
Erst nach beiden erfolgreichen Prüfungen veröffentlicht der Workflow
genau den getesteten Commit. Verschiebt sich der öffentliche Branch
währenddessen, muss der Kandidat auf dessen neuem Stand vorbereitet
und erneut geprüft werden.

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
