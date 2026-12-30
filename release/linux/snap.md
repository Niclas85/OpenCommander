# OpenCommander im Snap Store

[Öffentlicher Snap Store](https://snapcraft.io/opencommander) für amd64 mit
`core24` und strikter Snap-Isolation.

```sh
sudo snap install opencommander --channel=latest/stable
snap run opencommander
```

## Papierkorb im installierten Snap vom 30. Dezember 2026

### Wiederherstellung aus Revision 7 mit Revision 9

Snap Revision 7 speicherte eine nur innerhalb der damaligen Sitzung gültige
Mount-ID. Für diese Belege verwendet die Wiederherstellung jetzt den
gespeicherten lokalen Fingerabdruck mit Dateiidentität und Inhalt.
Der ursprüngliche Pfad muss frei sein und exakt zum privaten Löschbeleg
passen. Die App prüft zusätzlich den Besitzer des Belegs, die heutigen
Mountgrenzen und das Erstellungsdatum der beteiligten Verzeichnisse.
Ein später neu angelegtes Ursprungsverzeichnis genügt nicht.
Die Ausnahme gilt nur für die Wiederherstellung. Sie erlaubt kein
erleichtertes Leeren des Papierkorbs und schreibt keine alten Belege um.
Die ab Revision 8 verwendeten Verzeichnisidentitäten bleiben unverändert.

**Nachtest unter AppArmor.** Die beiden erhaltenen Originaleinträge aus
dem fehlgeschlagenen GUI-Test der Revision 7 waren vor der Korrektur
weiterhin blockiert. Die Löschbelege und die Inhaltsprüfungen stimmten.
Die korrigierten Module liefen über die Snap-Shell der installierten Revision 8
mit ihrer Qt-Laufzeit und `snap.opencommander.opencommander (enforce)`.
Im Papierkorb wurden die Einzeldatei und der befüllte Ordner gemeinsam
wiederhergestellt. Die SHA-256-Werte beider Dateien stimmten mit denen vor
der Wiederherstellung überein. Die Kontrolle blieb unverändert. Nur die
beiden zugehörigen Papierkorbablagen und Löschbelege wurden entfernt.

**Quelltests.** Zehn gezielte Tests bestanden. Sie decken unter anderem
belegte Namen, geänderte Inhalte, unvollständige Belege, abweichende
Verzeichnisidentität, unbekanntes Format und die Trennung vom endgültigen
Löschen ab.

**Paketprüfung.** Für einen zweiten Lauf erzeugte der unveränderte
Code von Revision 7 zwei zusätzliche Einträge in einem eigenen Testprofil.
Der entpackte Snap stellte sie im Papierkorbdialog unter X11 gemeinsam
wieder her. Beide Inhalte und die Kontrolle waren bytegleich. Der
Paketkurztest bestand unter anderem Kopieren, Umbenennen, SHA-256,
ZIP-Öffnen und Wiederaufnahme. Der entpackte Snap lief ohne erzwungenes
AppArmor-Profil. Die Prüfung unter AppArmor und der Paketlauf sind
getrennte Nachweise.

**Veröffentlichung.** Der [Entwicklungscommit](https://github.com/Niclas85/OpenCommander/commit/f5e4526dff8fbbe3a783b50d39aef31f0d09800b)
hat denselben Git-Baum wie der lokale Paketcommit
`a32d410370d30939b4f5735af1903a6863d0692c`. Die öffentlichen Downloads
von `latest/edge` und `latest/stable` weisen Revision 9 für amd64 aus.
Beide stimmten bytegenau mit dem lokal geprüften Snap überein.
SHA-256 `fb4eefb738ded522ee93f238f920b359c0885faf0b0276800ecf199dff112c89`.

#### Installationsnachtest aus latest/stable am 30. Dezember 2026

**Bestanden.** Ubuntu aktualisierte OpenCommander 0.3.25rc15 für amd64
von Revision 8 auf 9. Die installierte ausführbare Datei und das Quellmanifest
waren bytegleich mit dem geprüften Stable-Paket.

Der unveränderte Papierkorbcode aus Revision 7 (Paketcommit `efadae4ae`)
erzeugte zwei neue Einträge in einem eigenen Testprofil. Die früheren
Originaleinträge waren bereits wiederhergestellt. Der Test startete die
installierte App mit `snap run opencommander` auf einem isolierten
X11-Desktop. Beide Prozesse liefen aus `/snap/opencommander/9/` unter
`snap.opencommander.opencommander (enforce)`, geprüft über
`/proc/<PID>/attr/current`.

1. Der Papierkorb enthielt die Einzeldatei und den befüllten Ordner.
   Beide Originalpfade waren frei. Löschbelege und Inhalte stimmten.
2. Die App beendete sich regulär mit Status 0. Nach dem Start mit neuer
   Prozess-ID und demselben Profil zeigte sie dieselben beiden Einträge.
3. Die gemeinsame Wiederherstellung brachte beide Objekte an ihre
   ursprünglichen Orte zurück. Die Kontrolldatei blieb unverändert.
   Anschliessend waren die beiden Papierkorbablagen, ihre Löschbelege
   und die zugehörigen Einträge in der Testhistorie entfernt.

| Testobjekt | Bytes | SHA-256 vor dem Löschen und nach der Wiederherstellung |
| --- | ---: | --- |
| Einzeldatei | 29 | `b7164933e23dd75e0e3041b2a4732280d27f7483877adb7d28e0ae9da0d1a6c5` |
| Datei im Ordner | 13 | `9cf8ebd844e6d431c668dc68c8b3753de03eecdb2dde78ae75e1ec47e1629dac` |
| Unmarkierte Kontrolle | 7 | `0fcd568a5cb9bdb4677b69354b11ee415af8f784519cff3da49a26f84eaee7f2` |

### Revision 7 auf latest/edge

Der Store lieferte das geprüfte amd64-Paket mit SHA-256
`edce9d9c16e363445c1333d4d32e498d1b146cb1e0ace949a401e04a14919a67`
aus. Der Prozess lief aus Revision 7 mit dem erzwungenen AppArmor-Profil.
Start, Kopieren, Umbenennen, SHA-256 und ZIP-Öffnen bestanden. Beim
Papierkorb gelang das Verschieben einer Datei und eines befüllten Ordners.
Nach dem Beenden und erneuten Starten erschienen beide Einträge wieder.
Die Wiederherstellung wurde jedoch mit `undo_target_changed` abgebrochen.
Die gespeicherten Metadaten und die Inhaltsprüfungen stimmten überein.
Die neue Snap-Sitzung hatte eine andere Mount-ID.

**5 von 6 Funktionsgruppen bestanden, 1 fehlgeschlagen.** Revision 7 wurde
nur auf Edge ausgeliefert. Stable blieb während der Korrektur auf Revision 6.

### Korrektur für Revision 8

Der private Papierkorb prüft die Mountgrenzen innerhalb des laufenden Prozesses.
Für neue Einträge speichert er Gerätekennung, Inode und Erstellungszeit des
Quellverzeichnisses und der drei Papierkorbverzeichnisse. Damit lässt sich
der Ort beim nächsten Start verifizieren. Die Inhaltsprüfung und der Schutz
belegter Ursprungsnamen bleiben aktiv. Alte Belege aus Revision 7 enthalten
diese Verzeichnismerkmale nicht und werden nicht automatisch umgeschrieben.

Vier gezielte Quelltests bestanden, einschliesslich Wechsel der Mount-ID,
Ablehnung einer abweichenden Verzeichnisidentität und Mountgrenzen.
Der Vorabtest mit zwei getrennten Snap-Prozessen stellte Datei und Ordner
mit unverändertem Inhalt wieder her.

Der [Quellstand](https://github.com/Niclas85/OpenCommander/commit/822d88c60aead5076b1c19207483c6b9900a53f4)
entspricht dem lokalen Paketcommit `fc90ad247e7a0d97dd51dc8daf73076126642b7c`.
Der entpackte Snap bestand den Kurztest mit Kopieren, Umbenennen,
SHA-256, ZIP und Wiederaufnahme. Die Store-Bestätigung des Edge-Downloads
weist Revision 8 aus. Das heruntergeladene Paket ist bytegleich mit
dem lokal geprüften Snap und hat SHA-256
`1f9061bf48522868b57cd0be5974a39af7d8be0630ebf71d6c826440101ca0ae`.

### Revision 8 auf latest/stable

Am 30. Dezember 2026 wurde OpenCommander 0.3.25rc15 für amd64 aus
`latest/edge` von Revision 7 auf 8 aktualisiert. Anschliessend wurde der
Updatekanal auf `latest/stable` zurückgestellt. Das installierte Quellmanifest
stimmte mit dem entpackten Kandidaten überein. Die App lief über
`snap run opencommander` auf einem isolierten X11-Desktop mit eigenem Profil.
Die ausführbare Datei kam bei beiden Starts aus `/snap/opencommander/8/`.
Das Prozessprofil war jeweils `snap.opencommander.opencommander (enforce)`.

**6 von 6 Funktionsgruppen bestanden, 0 fehlgeschlagen, 0 blockiert.**
Der installierte Snap bestand Start, GUI-Kopie bis 100 %, Umbenennen,
SHA-256-Vergleich, ZIP-Öffnen und die folgende Papierkorbprüfung.

1. Über Entf eine Datei und einen Ordner mit einer weiteren Datei gemeinsam
   in den privaten OpenCommander-Papierkorb verschoben. Beide Originalpfade
   waren frei. Die beiden Löschbelege enthielten Ursprungspfad und Löschdatum.
2. App regulär beendet und mit demselben Profil neu gestartet. Unter
   Orte → Papierkorb erschienen beide Einträge mit je 13 Byte.
3. Beide Einträge gemeinsam wiederhergestellt. Die ursprüngliche Struktur
   und beide Dateiinhalte stimmten. Die unmarkierte Kontrolle blieb erhalten.
   Die zwei zugehörigen Ablagen und Löschbelege waren anschliessend entfernt.

| Synthetische Datei | SHA-256 vor dem Verschieben und nach der Wiederherstellung |
| --- | --- |
| Einzeldatei | `407fb4b76889389a16a500e3accc73a3ebdc3055f798951bf35b5e1cbfa5b591` |
| Datei im Ordner | `9cf8ebd844e6d431c668dc68c8b3753de03eecdb2dde78ae75e1ec47e1629dac` |
| Kontrolle | `0fcd568a5cb9bdb4677b69354b11ee415af8f784519cff3da49a26f84eaee7f2` |

Geprüft wurden neue Löschungen mit Revision 8. Die Freigabe auf
`latest/stable` erfolgte nach der erfolgreichen Wiederherstellung.
Der öffentliche Stable-Download und der geprüfte Edge-Snap waren bytegleich.

## Revision 6 vom 30. Dezember 2026

OpenCommander `0.3.25rc15` für amd64 mit dem [Linux-Stand zu Build 732](../../docs/linux-build732.md)
wurde auf `latest/stable` und `latest/edge` ausgeliefert. Der Store lieferte
beide Downloads bytegleich zum geprüften Snap aus.

| Datei | SHA-256 |
| --- | --- |
| Linux-Archiv der kompilierten App | `83307ded68c44a337ae2a5ca0b40c08c8fa363cdd293976a2a1ab2cdb5c041f3` |
| opencommander_0.3.25rc15_amd64.snap | `aab3df959872f7e630bf4ec58f3b5f71333afb954a22114d8a50f2081264e322` |

Der Kurztest über den Starter des entpackten Snap lief mit privatem Profil
und Qt Offscreen. Kopieren bis 100 %, Umbenennen, SHA-256-Vergleich,
JPEG, Bildabruf, ZIP/TAR/7z, gespeicherte Kopierpause und Wiederaufnahme
sowie Offlinehilfe bestanden. Die Prüfung lief ohne erzwungenes AppArmor-Profil.
Der frühere Hinweis zu FUSE bleibt relevant.

### Installierte Revision 6 unter AppArmor am 30. Dezember 2026

Ubuntu aktualisierte den amd64-Snap über `latest/stable` von 5 auf 6.
`snap changes` meldete den Abschluss. Die Quellkennung im installierten
Paket lautet `486177bc09b5c16192a082f8f35a27b9aaad5a6a`.
Der normale Start und der eingebaute Kurztest liefen über `snap run opencommander`
auf einem privaten X11-Display mit Testprofil und synthetischen Dateien.
Der Prozesspfad gehörte zu Revision 6. Das aus dem laufenden Prozess gelesene
Profil lautete in beiden Fällen `snap.opencommander.opencommander (enforce)`.

| Prüfung | Ergebnis | Beleg |
| --- | --- | --- |
| Start | Bestanden | Sichtbare Zweifensteransicht und ansprechbare Dateiliste |
| Kopieren | Bestanden | GUI-Auftrag erreichte 100 % |
| Umbenennen | Bestanden | Kopie unter neuem Namen geprüft |
| SHA-256 | Bestanden | Quelle und umbenannte Kopie stimmten überein |
| ZIP | Bestanden | Archivöffnung im Paketkurztest erfolgreich |
| Papierkorb | Fehlgeschlagen | Entf öffnete den Dialog mit gesperrter Papierkorbaktion. Die Quelldatei und die Kontrolle blieben erhalten. Die Papierkorbansicht unter Orte liess sich öffnen. |

Ergebnis im Store-Paket **5 bestanden, 1 fehlgeschlagen, 0 blockiert**.
Die Auswahlprüfung las direkt `/proc/self/mountinfo`. Bei gleichem Profil
reproduzierte der ursprüngliche Code dort `PermissionError` mit errno 13.

### Separater Nachtest der Entwicklungskorrektur

Die Korrektur verwendet bei verweigertem Tabellenzugriff im Snap für jeden
Eintrag die eindeutige Mount-ID von statx ohne Linkverfolgung. Die Prüfung
bricht bei einem Mountwechsel ab. Der private OpenCommander-Papierkorb liegt
unter `$SNAP_USER_COMMON/Trash` und ist auf denselben Mount beschränkt.
Ein fehlender sicherer Ablageort erlaubt keinen automatischen endgültigen Löschvorgang.

Die geänderten Python-Module liefen über `snap run --shell opencommander`
mit der Qt-Laufzeit der Revision 6 unter dem erzwungenen AppArmor-Profil.
Entf und die Bestätigung verschoben eine 7-Byte-Datei. Die Ansicht zeigte Pfad,
Zeit, Grösse und den privaten Papierkorb. Die Wiederherstellung lieferte den
ursprünglichen Inhalt zurück. Eine zweite Prüfung stellte eine Datei und einen
befüllten Ordner nach erneutem Laden der Historie wieder her. Beide Kontrollen
blieben unverändert.

Vier gezielte pytest-Fälle bestanden. Geprüft wurden der private Papierkorb bei
gesperrter Mount-Tabelle, der Abbruch an einer simulierten Mountgrenze, Kopieren
bei gesperrter Tabelle und die bisherige Linux-Wiederherstellung mit Namenskonflikt.
Die Nachtests der folgenden Revisionen stehen oben.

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

### Revision 5 vom 30. Dezember 2026

Der Store hat das bereits geprüfte amd64-Snap `0.3.25rc15` als Revision
`5` angenommen. Es ist in `latest/stable` und `latest/edge` verfügbar.
SHA-256
`be3d3a91ff988b074b0ab0922ad9a02b3976f294c34af48e81d75e781ec1d699`.
Der vorhandene Dialognachweis steht unter [Neue Cloud-Orte](#neue-cloud-orte).
Die Veröffentlichung umfasste den Upload und die Prüfung der Kanalzuordnung.

## Privater Schlüsselbundtest vom 28. Dezember 2026

Dieser Entwicklungsstand ist nicht im Store veröffentlicht. Für den Zugriff
auf den Linux-Schlüsselbund deklariert er optional `password-manager-service`.
Diese Schnittstelle ermöglicht weitreichenden Zugriff auf den Schlüsselbund.
Beim Test blieb die Berechtigung der installierten Version unverändert.
Die Python-Brücke nutzt die GI- und Secret-Bibliotheken der GNOME-Plattform.
Das Profil bleibt über Snap-Revisionen dem gleichen Schlüsselbundeintrag
zugeordnet. Die Anwendung schreibt keine Anmeldedatei nach SNAP_USER_COMMON.
Sie verwendet den revisionsübergreifenden Pfad nur als Suchattribut.
Der Sitzungsordner muss privat sein und auf tmpfs liegen.

GitHub `d1a6ecf9d4d942d32c2ba99a599d2bd6e0dbbdc6`, lokaler Quellstand
`6dac9b4cf6ca8e76285c99eb99c8d4f66f86fc27`, identischer Git-Baum
`9f32116102a4bc61aefdd38b4187f0dc5b0c30cc`.

| Paket | SHA-256 |
| --- | --- |
| amd64-Archiv | `5e656061331dd8cbe4e0c122821baa2766b97feb5cf60f882fc365a760ea6167` |
| Privates Snap | `55d5718df3422dd21bd5eee4d73325c03815888ad8e75287bd1ef5154e7acd85` |

Drei gezielte automatisierte Prüfungen bestanden. Im privaten D-Bus mit
GNOME-Schlüsselbund gelang das Speichern einer synthetischen Anmeldung,
Entfernen der Sitzungskopie, Wiederherstellen nach simuliertem Wechsel des
Revisionsordners und Entfernen des Testeintrags. Die neue Kopie hatte
Modus 0600. Das Desktopportal meldete in der Testsitzung Startfehler.
Der Test lief ohne erzwungenes Snap-Profil.

Paketprüfung bestanden mit snap pack --check-skeleton und snap pack.
Manifest, Metadaten und ausführbare Brücke wurden abgeglichen. Die beiden
kompilierten Funktionen wurden im eingebetteten PyInstaller-Archiv gefunden.
Der Nachtest unter AppArmor folgt unten.

## Snap unter AppArmor am 29. Dezember 2026

[Ubuntu 24.04 amd64, Prüfprotokoll](https://github.com/Niclas85/OpenCommander/actions/runs/52464470562/job/162300997620)
für OpenCommander 0.3.25rc15 aus `6c4470e04c15ceb80737ff33f118205bbb08d2bf`.
Der [Prüfablauf](https://github.com/Niclas85/OpenCommander/blob/57f5a845bd093579dc6217c8386d6068adf7cb25/.github/workflows/linux-fuse.yml)
nutzte ein eigenes Benutzerkonto auf einem temporären Ubuntu-System.

| Paket | SHA-256 |
| --- | --- |
| amd64-Archiv | `2b9ae04764bedcdde6e51630dd6c206bd643fcf2b950845212ea6a1de7c467bf` |
| Privates Snap | `47f00df44f5be0909789a542aea39c6e1ab944ae6b3ff5b8fda92c7dca559b73` |

Dasselbe lokale Paket wurde zweimal installiert. Vor jedem Lauf bestätigte
der Elternprozess für die Snap-Shell `snap.opencommander.opencommander (enforce)`.
Die manuell verbundene Schnittstelle `password-manager-service` blieb verbunden.
Die mitgelieferte Brücke speicherte und las unter x1 je einen synthetischen
Cloud- und Servereintrag im GNOME-Schlüsselbund. Unter x2 las sie beide mit
demselben Profil unter `SNAP_USER_COMMON`, entfernte sie und bestätigte
anschliessend, dass beide fehlten.

Beide App-Starts mit Xvfb und xcb zeigten das Fenster. GUI-Kopie, Umbenennen,
SHA-256, JPEG-Vorschau, ZIP/TAR/7z, Pause und Wiederaufnahme sowie die
Offlinehilfe bestanden. Der Runner meldete fehlende Desktopportale und
keine PulseAudio-Verbindung. Audio und WebP gehörten nicht zu diesem Lauf.
Der Schlüsselbundtest rief die Brücke separat auf. Die Eingabe im Anmeldedialog,
ein Rechnerneustart und ein Update aus dem Store bleiben getrennt zu prüfen.

### Abgleich mit der installierten Store-Revision

Am 29. Dezember zeigte `snap list opencommander` auf dem Ubuntu-Testrechner
`0.3.25rc15`, Revision `4`, Kanal `latest/stable`. Die eingebundenen
Metadaten nennen `confinement: strict`. Revision 4 deklariert weder
`password-manager-service` noch `fuse-support`. Der Schlüsselbundnachweis
oben gilt für das private Entwicklungspaket. Er umfasst den Aufruf der
mitgelieferten Brücke mit verbundenem `password-manager-service` und
synthetischen Einträgen. Anmeldung über den App-Dialog und neue direkte
FUSE-Mounts sind dadurch nicht nachgewiesen.

## Hinweis bei blockierter FUSE-Einbindung

Der Entwicklungsstand zeigt bei einem lokalen FUSE-Fehler in der
Snap-Sitzung die Linux-Paketseite an. Dort stehen der APT-Kanal und
die Linux-Downloads zur Verfügung. Der Dialog öffnet die Seite erst
nach einem Klick. Er hält die gespeicherte Anmeldung und versucht auf
«Erneut versuchen» nur das Einhängen noch einmal. Das aktuelle Snap
deklariert keinen FUSE-Anschluss. Die möglichen Mountpfade und die
manuelle Verbindung dieser Schnittstelle beschreibt
[Canonical](https://snapcraft.io/docs/fuse-support-interface/).

Sechs gezielte Dialogtests bestanden. Das geprüfte amd64-Archiv
`f02f240d7579556b158af633e0cfefe1d91144baec7d6f393cd9ea221560c372`
bestand Paketaudit und Startprüfung. Das privat gepackte Snap
`d9c280235f40a043a7496a69c575356daba6d4a8da3ea57d4d45f177907e00cb`
enthielt die verifizierte Änderung. Im extrahierten Snap bestätigte
ein eigener X11-Dialoglauf die Schaltfläche, die genaue Webadresse
und zwei Mount-Versuche für dasselbe gespeicherte Profil ohne erneute
Anmeldung. Der FUSE-Fehler und die Snap-Umgebung wurden für diesen
Dialoglauf kontrolliert vorgegeben. Der lokale Start unter
AppArmor blieb blockiert, da `snap-confine` in der Testsitzung
`cap_dac_override` fehlte. Die Store-Kanäle sind unverändert geblieben.
[Nachweis](../../docs/linux-nachweise-2026-12-28/snap-fuse-guide.json).

### Direkter Hinweis vor dem Backend-Start

Seit `ead3f611` prüft das Snap zuerst, ob der gespeicherte Ort
bereits eingebunden ist. Für eine neue FUSE-Einbindung zeigt es
dann direkt den Pakethinweis. Es startet dafür keinen Backend-Prozess
und legt keinen leeren Einhängeordner an. Canonicals Schnittstelle
`fuse-support` unterstützt den hier benötigten unprivilegierten
Mountvorgang nicht. Auch rclone dokumentiert diese Grenze seiner
strikten Snap-Ausgabe.
[Canonical](https://snapcraft.io/docs/fuse-support-interface/) ·
[rclone](https://rclone.org/install/#snap-installation).

Acht gezielte Quelltests bestanden. Im privat gepackten und
entpackten Snap lösten Öffnen und Wiederholen denselben Hinweis
für dieselbe synthetische Verbindung aus. Der Pakethinweis öffnete
seinen Link erst auf Klick. Profil und Anmeldung blieben erhalten.
Der Dialoglauf prüfte den Paketcode unter X11 mit Snap-Umgebung.
Ein neuer unprivilegierter FUSE-Mount unter AppArmor bleibt offen.
[Nachweis](../../docs/linux-nachweise-2026-12-28/snap-fuse-preflight.json).

### Neue Cloud-Orte

Beim Einrichten eines neuen Cloud-Orts erscheint der Pakethinweis vor dem
Anmeldevorgang. Die Schaltfläche öffnet die Linux-Downloadseite. Für noch
nicht eingerichtete Konten gibt es keinen Mount-Wiederholungsversuch.

Der gezielte Ubuntu-Nachtest prüfte Google Drive, OneDrive, Dropbox,
pCloud und iCloud Drive mit den Qt-Modulen aus dem entpackten privaten
Snap in einer isolierten X11-Sitzung bei 150 Prozent Skalierung. Keiner
der Einstiege startete die Anmeldung. Die Downloadseite wurde erst
nach Klick angefordert. Der Lauf simulierte die Snap-Umgebung und
prüfte den Dialog ohne erzwungenes AppArmor-Profil.

Quellstand `bca0da3254d48decc1625222db3336447d22fa07`, identischer Programmbaum
im Entwicklungscommit `a11a700d38ae79444a621c2ceb27ee7bd2edd795`.
Privates Snap SHA-256 `be3d3a91ff988b074b0ab0922ad9a02b3976f294c34af48e81d75e781ec1d699`.
