# Linux-Abgleich vom 28. Dezember 2026

Der Stand mit 179 historischen Abnahmen und zwölf Ausnahmen bleibt getrennt
vom aktuellen Nachtest. Die beiden Register enthalten 191 und 300 Zeilen mit Fall-IDs.

## TRASH-11 iCloud-Dateiliste

Quellstand `a3baf4ded4a6c75c627628f5adc68f6ed7d001c9`, GitHub
`ad69a1aeedad69dc1c4f93a20056847aea894234`, gleicher Dateibaum.

Bei zwei eigenen iCloud-Testdateien fehlte die Version in der rclone-Liste.
Die ergänzende Apple-Ordnerabfrage lieferte beide Versionen. Die anschliessende
Vorprüfung bestätigte Identität und Version beider Dateien und des Ordners.
Dabei wurde kein Objekt verschoben.

Vier automatisierte Fälle in `test_icloud_pane_revision_survives_until_trash`
decken unveränderte, geänderte und fehlende Version sowie Abbruch ab.
`test_icloud_pane_passes_displayed_version_to_trash` bestätigte die Übergabe
der ausgewählten Version im Qt-Fenster mit simulierter Anbieterantwort bis
zur Bestätigung. Alle fünf bestanden. Die 179 Abschlüsse und 12 Ausnahmen bleiben erhalten.

## TRASH-11 Paket be63d3ab

Linux x86_64 0.3.25rc15, lokaler Build `be63d3abcc815616cd4aa09fda504ff0b934c9ae`,
identischer Quellbaum auf GitHub `a323d68409423253db82fe732cb6ada6bb2334ad`.
SHA-256 des geprüften Archivs `15ef62f35944fa725b2746f078abc14d0fbd42d724f0b823ce671e40840bdb95`.
Lokaler Prüfbuild ohne eingebettete OAuth-Clients. Keine Veröffentlichung.

- SHA256SUMS und obligatorische Paketprüfung bestanden. Im privaten X11-Profil
  registrierte install-local.sh den Starter. Die daraus gestartete Anwendung
  zeigte links und rechts die zugehörige Testdatei. Der erste Schliessversuch
  betraf die Frage nach dem Standard-Dateimanager. Nach Abbrechen dieser Frage
  und Fokusprüfung schloss Alt+F4 das Hauptfenster mit Exitcode 0.
- Separater Qt-Test mit den aus der ausführbaren Datei geladenen PyInstaller-Modulen
  und einer bestehenden iCloud-Sitzung im temporären Profil. In der Dateiliste
  wurden zwei eigene Dateien und ein Ordner ausgewählt. Alle drei Kennungen
  entsprachen den gesicherten Test-IDs. Die unabhängige Apple-Vorprüfung bestätigte
  alle drei angezeigten Versionen. Der Test fing die Bestätigung ab und führte
  keinen Schreibvorgang aus.
- Nur die Mount-Erkennung war für den Online-Ort simuliert. Der vollständige
  Pfad in der gestarteten App mit echtem FUSE bleibt offen. Die aktuelle
  Sitzung hat NoNewPrivs=1. Dieser Nachweis umfasst keine neue OAuth-Anmeldung.

## TRASH-11 Versionsprüfung bei iCloud

Linux-Quellstand `b72780da2128ee54adc91f958807d85b69424cf3`, GitHub
`53771be2ab3ec2a2c8f0b9f5c604dbbd0e522267`, gleicher Dateibaum.

**Befund.** [rclone 1.76.1](https://github.com/rclone/rclone/blob/v1.76.1/backend/iclouddrive/iclouddrive.go#L827-L841)
fordert bei der iCloud-Entfernung einen [erneuten Versuch mit neuerem ETag](https://github.com/rclone/rclone/blob/v1.76.1/backend/iclouddrive/api/drive.go#L255-L294)
an, wenn Apple einen Versionskonflikt meldet. Im Live-Verzeichnis
lieferte die rclone-Liste für den Ordner eine Version innerhalb der ID.
Bei der Datei fehlte die Versionskennung in der ID und den Metadaten.

**Korrektur.** Vor der ersten Änderung liest OpenCommander die Apple-Metadaten
für die Auswahl, gleicht sie mit den vorhandenen Eintragsdaten ab und
merkt sich die ETags. Es prüft vor jedem Aufruf das Objekt erneut und
sendet pro Objekt genau eine Anfrage mit ID und festgehaltener Version.
Bei einer abweichenden oder fehlenden Bestätigung bleibt der Eintrag
unbestätigt. Für Dateien ohne Versionskennung in der ursprünglichen Liste
beginnt die Bindung an das ETag mit der direkten Apple-Abfrage.

**Kontrollierte Antworten.** Sieben gezielte Tests bestanden. Die vier
zusätzlichen Varianten prüften eine zwischenzeitlich geänderte Version,
ETAG_CONFLICT, abweichende Bestätigungs-ID und fehlende Bestätigung.
Jeweils blieb nur das erste Objekt bestätigt. Die App sendete keine
Anfrage mit einer neueren Version. Die übrigen drei Prüfungen betrafen
die geänderte iCloud-Ausführung, den Ortsnamen und die Listenaktualisierung.

**Live mit einem neuen Testsatz.** Die Linux-Funktionen für die Auswahl
und den Papierkorb meldeten zwei erfolgreiche Antworten mit passender ID
sowie zwei Historieneinträge. Apples Papierkorb enthielt genau die beiden
gesuchten Testobjekte mit ursprünglicher ID und passendem Wiederherstellungspfad.
Im Testordner blieb nur die Kontrolle. Ein getrennter Prüfhelfer stellte
die Auswahl über Apple wieder her. Zwei Ergebnisse bei HTTP 200, keine
Treffer dieser Auswahl mehr im Papierkorb. Alle vier IDs, die Struktur
und alle drei Inhalte stimmten nach der Wiederherstellung überein.

| Inhalt | SHA-256 vor und nach der Aktion |
|---|---|
| Datei | `2a5c44b5b35e84607a68c7a64bf69be0b4f818b436e50fd1e9ccfe6ae51c117d` |
| Member.txt | `cab0223c6bc668b03b2839e968b1d749bcc2ea2c0d60942df811a5cffb82e3f4` |
| Kontrolle | `84bc1965ccdbb681f0fc90e05d9d4a9b84ff324776d7f01a470a82359b6cb77c` |

Keine absichtliche Konfliktauslösung beim Live-Konto. Der Test belegt
keinen Paket-GUI-Lauf, keine Webansicht und keine integrierte Rücknahme.

## TRASH-11 iCloud-Wiederherstellung über Apple

29. Dezember 2026, GitHub `2dc3788ea2fc75a7bee16889f0ec9a7722ca41fe`,
lokaler Stand `1c196bda1da488f9cae580be3c6681dcc4c85dd8` mit gleichem Baum.
Direkter Live-Lauf der Linux-Quellfunktionen mit rclone 1.76.1. Die
Wiederherstellung erfolgte über einen getrennten Prüfhelfer mit bestehender
iCloud-Sitzung. Kein installierter GUI-Lauf und kein Browsernachweis.

Der frühere Testordner enthielt weiterhin nur die Kontrolle mit der erwarteten
Prüfsumme. Die von Apple gemeldete Papierkorbliste enthielt keine Einträge
mit der damaligen Laufkennung oder der zugehörigen Eltern-ID. Die Ursache ist
unbekannt. Dieser frühere Versuch bleibt offen.

Für den neuen Versuch entstand ein eigener QA-Unterordner mit einer Datei,
einem Ordner mit Member.txt und einer unmarkierten Kontrolle. Der Prüfhelfer
bestätigte die drei Inhalte vorab und sicherte Prüfsummen der vier Objekt-IDs.

1. OpenCommander las die Auswahl mit `online_ui.list_cloud`. Die beiden
   ausgewählten IDs stimmten mit dem Ausgangszustand überein.
   `cloud_trash.execute` meldete zwei bestätigte Aktionen und zwei Einträge
   in der Historie. Nur die Kontrolle blieb im Ausgangsordner.
2. Apples Papierkorb enthielt beide Objekte. Der Helfer prüfte vor der
   Wiederherstellung erneut den Testnamen, Typ, die ursprüngliche ID, den
   Bezug zum Testverzeichnis und die aktuelle Versionskennung. Er übergab
   ausschliesslich diese beiden IDs mit den zugehörigen ETags an
   `putBackItemsFromTrash`. Apple antwortete mit HTTP 200 und zwei
   Ergebnissen. Danach fehlten beide Testobjekte im Papierkorb.
3. Ein neuer Prozess bestätigte die ursprüngliche Struktur einschliesslich
   der einzigen Unterdatei, alle vier unveränderten IDs und die bytegleiche
   Übereinstimmung der drei Dateien. Die Rücklesevorgänge dienten nur dem
   Testvergleich. Die wiederhergestellten Testdaten blieben am Ausgangsort.

| Inhalt | SHA-256 vor der Aktion und nach der Rückkehr |
|---|---|
| Testdatei | `c3850f0561b5e670587ac945c911599f281b196c3ffcdf2705ddb18bae1e0b3b` |
| Member.txt | `7a502a71e79548b0bb3e15ee2d6b584386423f3553a1cbd5752ed799ffb46bc3` |
| Kontrolle | `2f175c28ee7614f12e241dc55bc733d4486b8661ef1cd7bb88ffc2120c67ded4` |

Als Referenz für den direkten Wiederherstellungsaufruf diente die
[PyiCloud-Dokumentation](https://pyicloud.readthedocs.io/en/latest/api/services/drive/#pyicloud.services.drive.DriveService.recover_items_from_trash).
Die App selbst bietet weiterhin den Anbieterweg an. Die Beobachtung
belegt keine zusätzliche integrierte Rückgängig-Funktion. Der spätere
[Paketnachtest mit echtem FUSE](#icloud-papierkorb-im-installierten-linux-paket)
bestätigte den Durchlauf im installierten Paket. Die Webansicht
und die echten Sync-Clients bleiben getrennte Prüfpunkte.

## iCloud-Papierkorb im installierten Linux-Paket

Im Ubuntu-X11-Paket `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
öffnete der gespeicherte Testort den vorgesehenen iCloud-Ordner über
einen echten rclone-FUSE-Mount. Die App und der Mount liefen im
privaten Linux-Namespace ohne sudo. Die bestehende iCloud-Anmeldung
wurde nur im flüchtigen Testprofil verwendet.

In einem eigens erstellten QA-Unterordner wurden eine synthetische
Datei und ein Ordner mit einer Unterdatei in der Dateiliste markiert.
Der Dialog nach Entf zeigte die beiden Namen. Die App bestätigte
beide Papierkorb-Aktionen in der Historie ohne lokale
Wiederherstellungskopie. Danach war nur noch die unmarkierte
Kontrolldatei im QA-Unterordner sichtbar. Ihre Prüfsumme blieb gleich.

Apples Papierkorb lieferte für beide Objekte den eindeutigen
Wiederherstellungspfad zum frisch erstellten QA-Unterordner. Der
Prüfhelfer verwendete ausschliesslich diese beiden Objekt-IDs und
ihre Papierkorb-Versionen. Apples Wiederherstellungsaufruf antwortete
mit HTTP 200. Nach der Wiederherstellung entsprachen beide IDs den
Papierkorb-IDs. Dateiinhalte, Unterordnerstruktur und Kontrollinhalt
stimmten mit dem Ausgangszustand überein. Die Kontroll-ID blieb gleich.
Die Prüfung der Rückkehr erfolgte über Apples Schnittstelle. Ein
[separater Nachtest](#wiederhergestellte-icloud-dateien-nach-app-neustart)
bestätigte die Anzeige nach einem regulären App-Neustart. Der
[separate Browsernachtest](#icloud-wiederherstellung-über-den-browser)
bestätigte die Rückkehr einer weiteren Testdatei und eines Testordners.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- [Prüfprotokoll mit den drei Inhaltsprüfsummen](linux-nachweise-2026-12-28/trash-11-icloud-fuse.json)
- [Referenz zum Wiederherstellungsaufruf](https://pyicloud.readthedocs.io/en/latest/api/services/drive/#pyicloud.services.drive.DriveService.recover_items_from_trash)

### iCloud-Wiederherstellung über den Browser

Im angemeldeten Codex-Browser zeigte iCloud Drive unter «Zuletzt
gelöscht» die zwei eindeutig benannten Testobjekte. Die Datei und
der Ordner wurden jeweils über ihre eigene Wiederherstellungsaktion
zurückgeholt. Danach waren beide aus «Zuletzt gelöscht» verschwunden.

Eine unabhängige Anbieterabfrage bestätigte am ursprünglichen Ort die
unveränderten Objekt-IDs, die Unterdatei des Ordners und alle drei
SHA-256-Prüfsummen. Die Kontroll-Datei behielt ihre ID und Bytes. Der
eigens erstellte Testordner wurde anschliessend aus dem aktiven
iCloud Drive entfernt. Die bisherigen Paket- und FUSE-Prüfungen
wurden für diesen Browsernachweis übernommen.
[Browsernachweis](linux-nachweise-2026-12-28/trash-11-icloud-fuse.json).

### Wiederhergestellte iCloud-Dateien nach App-Neustart

Im selben Paket waren die wiederhergestellte Datei, der Ordner mit
Unterdatei und die Kontrolle nach «Aktualisieren» sichtbar. Die drei
Inhaltsprüfsummen stimmten. Nach regulärem Beenden wurde ausschliesslich
der private iCloud-Mount ausgehängt. Ein neuer App-Prozess startete
mit demselben flüchtigen Testprofil ohne vorgegebenen Dateipfad. Er
öffnete den gespeicherten Tab automatisch, band den Ort erneut über
FUSE ein und zeigte die drei Einträge mit identischen Prüfsummen.
Beim erneuten Start wurde keine Anmeldung eingegeben.

Der Testtreiber meldete nach diesen Prüfungen einen Fehler, weil
der Kernel dieselbe numerische Mount-ID wiederverwendete. Aushängen,
Prozesswechsel, erneutes Einhängen und Inhaltsprüfung waren bereits
belegt. Für diesen Lauf wurde ein bestehender Zugang im flüchtigen
Profil verwendet. Die Dauer über einen Rechnerneustart bleibt offen.

[Protokoll für Aktualisieren und Neustart](linux-nachweise-2026-12-28/trash-11-icloud-restart.json)

## iCloud-Speicher im installierten Linux-Paket

Linux x86_64 0.3.25rc15, GitHub `f5b0c3b73728d1712f35a5dba735827847a2b2ce`,
lokaler Build `097cc014155ab1d109a787af11b31291400623ff` mit gleichem Baum.
SHA-256 des Archivs `3de113f6679019f99c1e2fdd80ac4ec74dad462e840e311bccf88145aae0499b`.

Beim früheren Test enthielt die iCloud-Kontoantwort keine Speicherwerte.
Die zusätzliche Abfrage von Apples `storageUsageInfo` lieferte in der
bestehenden Sitzung Gesamt- und belegten Speicher in Bytes. Der
[Kontodienst von PyiCloud](https://github.com/picklepete/pyicloud/blob/master/pyicloud/services/account.py)
diente als Referenz für den Abruf und die Feldnamen. Es wurde keine
zusätzliche Bibliothek installiert. Der Endpunkt kann sich ändern.

Sieben automatisierte Prüfungen deckten gültige Angaben, Nullverbrauch,
überschrittene Kapazität, fehlende und ungültige Werte sowie einen
Dienstfehler ab. Drei weitere Tests prüften die Ergänzung unvollständiger
Daten, den Erhalt vorhandener Werte bei Ausfall der Zusatzabfrage und
das Überspringen des Abrufs bei vollständigen Daten. Keine Ordnersuche.

**Live-Prüfung** über install-local.sh im privaten Xvfb/Openbox-Profil.
Der erste Steuerungsversuch fand den Menüeintrag über AT-SPI nicht.
Nach Rechtsklick auf den iCloud-Ort und Tastaturauswahl im Kontextmenü
zeigte der Eigenschaftendialog eine aktive Verbindung. Eine getrennte
HTTPS-Abfrage verglich die Anzeige mit den direkt von Apple bezogenen
Werten in der jeweiligen Anzeigeeinheit.

| Feld | Vergleich | Ergebnis |
|---|---|---|
| Speicher gesamt | Gesamtkapazität des iCloud-Kontos | stimmt überein |
| Belegt | Belegung des iCloud-Kontos | stimmt überein |
| Frei | Gesamt abzüglich belegt, mindestens null | stimmt überein |

Die App endete regulär mit Status 0. Das temporäre Testprofil lag im
Arbeitsspeicher. Kontoname, Zugangsdaten und Kapazitäten sind nicht im
Bericht enthalten. Die übrigen vier Dienste behalten ihre bestehenden
Live-Belege. Die iCloud-Papierkorbwiederherstellung ist separat offen.

## FUSE-Sperre beim Öffnen eines gespeicherten FTP-Orts

Zusatzprüfung zu SERVER-07 auf Ubuntu, Linux x86_64 0.3.25rc15,
rclone 1.76.1. Die Richtlinie der Sitzung war während des gesamten Tests
unverändert. Kein sudo, keine Installation von Systempaketen.

| Lauf | GitHub | SHA-256 TAR.GZ |
|---|---|---|
| Fehler | `3e6e1f1ec574882bd33ecd8b48deab057c38a4e9` | `85daee051477dbc4872aa4a53efad4edd00cd7566176d4cb2efee5e8c677bdaa` |
| Korrektur | `5f688a8b370363946b64fd8b9dc1b46cec6884ab` | `28451de588eb9a4513109456f6acec9009f770003142e80ca04f4f200fa3082e` |

Beide Pakete wurden über install-local.sh in getrennten Testprofilen unter
Xvfb und Openbox registriert. Der schreibgeschützte FTP-Dienst war nur über
Loopback erreichbar. Das direkte Auflisten des Testordners gelang jeweils
vor dem Start der App.

Im ersten Paket meldete die App beim Öffnen des gespeicherten Orts einen
allgemeinen Fehler und verwies unter anderem auf Anmeldung und SSH-Schlüssel.
Der isolierte Vergleich mit einem eigenen lokalen Ordner ergab im Vordergrund
„fusermount3: mount failed: Operation not permitted“. Im Hintergrund meldete
rclone lediglich den Abbruch des Daemons mit Status 1.

Der korrigierte Build `9db428642174e3c783a68be13af6d99945015902` prüft bei
dieser unspezifischen Meldung das FUSE-Gerät und die Rechte des Prozesses.
Sieben neue automatisierte Varianten bestanden, einschliesslich einer
ausdrücklichen Ablehnung der SSH-Anmeldung und fehlender Prozessinformationen.

Im Paket zeigte der FUSE-Dialog bei vorhandenem Gerät, NoNewPrivs=1 und
fehlendem CAP_SYS_ADMIN die Sperre mit „Erneut versuchen“ und „Schliessen“.
Eine Installation wurde nicht angeboten. Das gespeicherte Profil blieb
vorhanden. Die Konfiguration und die drei SHA-256-Dateiprüfsummen blieben
unverändert. Die App endete mit Status 0.

Damit ist die Diagnose belegt. Der lokale Mount kam nicht zustande.
Das Öffnen der fünf Live-Konten per FUSE bleibt in dieser Sitzung offen.

## TRASH-11 Kontenauswahl aus dem Sync-Ordner

Linux x86_64 0.3.25rc15, GitHub `3e6e1f1ec574882bd33ecd8b48deab057c38a4e9`,
lokaler Build `1bf9350b822b8bf58b57dcfed65125ab79478d2e` mit gleichem Baum.
SHA-256 des Archivs `85daee051477dbc4872aa4a53efad4edd00cd7566176d4cb2efee5e8c677bdaa`.

Bei „Verbindungen öffnen“ aus dem Dropbox-Hinweis blieb eine frühere Suche
nach OneDrive stehen. Der Dialog filtert jetzt anhand des Anbietertyps.
Ein fremdes Konto mit „Dropbox online“ im Anzeigenamen erscheint dabei
nicht. Die nächste Eingabe im Suchfeld erlaubt wieder die freie Suche.

Drei neue automatisierte Qt-Prüfungen scheiterten vor der Korrektur und
bestanden danach. Sie prüften die Weiterleitung ohne gespeichertes Konto,
die Auswahl bei zwei Konten und den Fehlerfall im Online-Kontextmenü.
Wenn kein Browser startet, zeigt dieses Menü die öffentliche Adresse
zum Kopieren an. Den Browserfehler simulierte der Test für pCloud.

Paket über install-local.sh in einem privaten Xvfb/Openbox-Profil
registriert. Die Suche nach OneDrive blieb beim Schliessen des Dialogs
stehen. Entf auf dem befüllten Ordner im synthetischen Dropbox-Verzeichnis
zeigte den Dropbox-Hinweis. „Verbindungen öffnen“ zeigte ausschliesslich
„QA A“ und „QA B“ unter „Online-Konten“, beide mit Status „Aktiv“ aus
dem Testadapter. Kein Anmeldedialog. Die App endete regulär mit Status 0.

| Testdatei | SHA-256 vor Entf und nach dem Beenden |
| --- | --- |
| Folder/first.txt | `ee1af252d0c7b22336f29f8461a27fb70a3850e709e769b50402d1a8bda1ee03` |
| Folder/second.txt | `12741ba4c38e9887292987362dad550593926e05e235243e6f330f4e7657833f` |
| QA-Test.txt (Kontrolle) | `b3cc0475bb78a5026098858e9889acf666d31062d513d303314eca31d36e72f2` |

Die Prüfung belegt den Navigationsweg. Echte Platzhalter und laufende
Uploads eines Sync-Clients sowie die iCloud-Webwiederherstellung bleiben
offen. Der Fall bleibt ein Teilnachweis im Versionsvergleich.

## Anmeldung nach Rückkehr des Schlüsselbunds speichern

Linux x86_64 0.3.25rc15, GitHub `634a4d425e93cf2ba2380ca4c9a056bea9dde301`,
lokaler Build `cbda6440f43245738323085391aa230c1be6c24e` mit demselben
Dateibaum. SHA-256 des Archivs
`4a1ca49e8e8cac11861e6ec0f296045bd8fbc1995b1bee64d22302478b31bd92`.

Der neue Qt-Test `test_keyring_retry_keeps_completed_browser_login[translatepending]`
zeigte vor der Korrektur «Retry» nach dem Wechsel auf Deutsch. Jetzt bleiben
Meldung und Speicheraktion beim Wechsel durch alle 20 Sprachen in der
gewählten Sprache. Die OAuth-Einstellungen bleiben bis zum erfolgreichen
Speichern gesperrt. Der Test bestätigte zwei Speicherversuche bei nur einer
Autorisierung. Die Konsistenzprüfung der Übersetzungen bestand.

Im per install-local.sh registrierten Paket lief die Oberfläche unter
Xvfb und Openbox mit eigenem Sitzungsspeicher und D-Bus. Die simulierte
Dropbox-Autorisierung endete bei nicht verfügbarem Secret Service.
«Speichern erneut versuchen» war sichtbar und aktiv. Nach Start des privaten
GNOME-Schlüsselbunds und Klick auf diese Schaltfläche stimmte die über
die Paketbrücke gelesene Anmeldung mit der Sitzungskopie exakt überein.
Die Einstellungen enthielten die Profilkennung und kein Testgeheimnis.
Der Adapter zählte einen einzigen Anmeldeaufruf. Auch der aktualisierte
Handbuchtext lag im Paket. Dieser Test prüfte weder den Live-Anbieter
noch das Einhängen über FUSE.

Das Offline-Handbuch beschreibt die Kontensuche, das Hinzufügen weiterer
Konten desselben Dienstes und die getrennten Wege zur Reparatur einer
Verbindung und zum erneuten Speichern. Diese Zusatzprüfung ändert keine
Bewertung der 191 Hauptfälle.

## Thunar und SFTP in Ubuntu-CI

Die archivierten [Thunar-Protokolle](https://github.com/Niclas85/OpenCommander/actions/runs/52362534462/artifacts/18078528382)
stammen aus einem Ubuntu-X11-Lauf mit Openbox und Thunar 4.18.8.
Paket `e1910b1b2d60745ddb1227e6653df1e502fcba5a`, SHA-256 `1273dcdfb04cf13555e8a8ee190a99cfa5ab862cdb8f1ced668884e124057874`.
Strg-Ziehen kopierte zwei Dateien aus Thunar in OpenCommander.
Umschalt-Ziehen verschob beide Dateien. Eine einzelne Datei wurde
aus OpenCommander nach Thunar kopiert. Die Dateimanifeste bestätigten
die erwarteten SHA-256-Werte. Escape beim Aufklappen eines Ordners und
beim Scrollen am Rand liess beide Verzeichnisse unverändert. Die beiden
Bildschirmaufnahmen stimmen mit den protokollierten Prüfsummen überein.

Der [SFTP-Pakettest](https://github.com/Niclas85/OpenCommander/actions/runs/52362534462/artifacts/18078728619)
derselben CI-Ausführung bestätigte Anmeldung, Einbindung, Upload und
Download am privaten Testserver. Beide Verzeichnisse enthielten am Ende
die erwarteten Inhalte. Der Test speicherte kein Passwort.

| Protokoll | SHA-256 |
|---|---|
| Thunar-Übergaben | `567b9de32b746f8c3f9a92f4fc3083c294ed47e247b609eb860edef1121d54a6` |
| Thunar-Abbruch und Scrollen | `b6957df6535f5f796616ac358268cbb6190819365297046d3749f75fb0757008` |
| SFTP-Upload und -Download | `16f1ff7ef69ff00ebdfc95626b85136edf7c5bfe17d6fcf1c73889ccc8f2605d` |

Der vorhandene Verify-Workflow startet bei Push plattformübergreifende
Prüfungen. Einen separaten Aufruf für einen neuen SMB-Einzelnachtest
gibt es in diesem Workflow derzeit nicht. Der
[native Nachtest](#smb-wiederanlauf-ohne-schreibcache) deckt den
Wiederanlauf über SMB mit rclone-FUSE und deaktiviertem Schreibcache ab.

## WebDAV-Fehlerhistorie und iCloud-Freigabe

Vorhandene Ubuntu-Paketläufe mit privatem WebDAV-Server und simulierten Apple-Antworten. AUTH-06 mit echter Gerätebestätigung bleibt separat offen. REG-XP-070 ersetzt keinen NAS-Nachweis für PROP-08.

**REG-XP-070** Privates HTTPS-WebDAV über rclone-FUSE. Fünf Paketläufe mit HTTP 507 oder HTTP 403. Die Historie der blockierten Übertragung zeigte den konkreten Grund, Quelle und logisches Ziel. Keine Zieldatei, kein Abschlussbeleg und keine rohe Anbieterdiagnose. Quelle unverändert.

**REG-XP-071** Abgelaufene Sitzung, fehlender Webzugriff und abgelehnter synthetischer Gerätecode. Der private Browser-Handler empfing die Adresse. Die passende Anweisung blieb im iCloud-Assistenten sichtbar, und kein weiterer Login startete.

**REG-XP-078** Kontrollierte Apple-Antworten für HTTP 503, Verbindungsfehler und fehlende Webfreigabe. Dienst- und Netzfehler liessen sich im Assistenten ausdrücklich wiederholen. Die Geräteanweisung erschien nur bei einer passenden Freigabeantwort.

**REG-XP-079** Zwei zuvor geladene iCloud-Ansichten bei abgelaufener Gerätebestätigung und fehlendem Webzugriff geleert. Reparatur öffnete den eingebauten Assistenten. Beim Schliessen blieben Konfiguration und Kontrollinhalt erhalten.

**REG-XP-142** Vier kontrollierte Varianten zur Apple-Gerätefreigabe im Assistenten. Beide Schreibweisen der Diagnose und fehlender Webauth-Cookie führten zur Geräteanweisung. HTTP 503 und Netzfehler blieben wiederholbar. Separate Paketansichten für ausstehende Freigabe und fehlenden Cookie.

**REG-XP-154** Kontrollierte Apple-Sitzungsprüfung mit HTTP 421 ohne Erklärung. Der gespeicherte Ort und der Assistent führten zur erneuten Bestätigung. Eine HTTP-421-Antwort ohne entsprechende Apple-Diagnose blieb im Klassifizierertest ein allgemeiner Fehler.

- `cec22c7b2ea1484c81d2f4be4789f6fb38173ecf` · Paket-SHA-256 `aec2406b285df6cb915726efa6f13ac1709e33961d257d2eb58de469bb784391`
- `902f5c0954a101dd5bb812b574878a0d25483fe3` · Paket-SHA-256 `8325947bfe513c13dde8f268e0a6f45ae3eed745cc98248e6fed4b58612ca9a8`

Der spätere [SCP-Nachtest](#scp-dateikopie-über-einen-bekannten-pfad)
ergänzt die SFTP-Prüfungen um den Download einer einzelnen Datei von
einem Server ohne SFTP.

## IPv6 mit Freigabepfad

Der Linux-Verbindungsdialog akzeptiert eine IPv6-Adresse mit direkt
angehängtem Pfad. Bei einer separaten Portangabe steht die IPv6-Adresse
weiterhin in eckigen Klammern. Das gilt etwa für
`[2001:db8::1]:2222/files`.

Im privaten Ubuntu-X11-Profil wurde `2001:db8::1/Team%20Share` im
SMB-Dialog des gebauten Pakets eingegeben. Der kontrollierte Ersatz
für GIO erhielt `smb://[2001:db8::1]/Team%20Share`. Die aktive
Dateiansicht wechselte in den synthetischen Freigabeordner. Die
Testdatei war lesbar und ihre SHA-256 lautete
`1251d52d511cae35a5e4a312cfc9c97ba8961ee2d4d41c88d66f65eb6d604b6f`.
Im späteren Paket `721c875f` lief derselbe Verbindungsdialog über
echtes SMB auf IPv6-Loopback. Eine private Samba-Instanz war nur über
`::1` erreichbar. Die App fand beim Durchsuchen der Serveradresse eine
Freigabe mit Leerzeichen. Der direkte Aufruf mit Port und kodiertem
Freigabepfad öffnete die Datei im gemounteten GVFS-Ordner. Die über
OpenCommander kopierte Datei stimmte per SHA-256 mit der unveränderten
Quelle überein. Eine erneute Verbindung hinterliess genau eine
Einbindung. Geprüft wurden die eingebetteten Qt-Module des Ubuntu-Pakets
in einer privaten X11-Sitzung. Der Live-Test nutzte eine IPv6-Adresse in
eckigen Klammern mit separatem Port und lokalen Testserver.
[Maschinenlesbarer Nachweis](linux-nachweise-2026-12-28/smb-ipv6.json).

- Lokaler Build-Commit `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
- Entwicklungsbranch mit demselben Quellbaum `45c87f4c8763ed6afb67c2fc8cc672f320575db5`
- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- 24 bestandene Adressprüfungen, vier bestandene Dialogprüfungen und bestandener Paket-Selbsttest

## Vorschau-Bedienung und Zeitformate

**MEDIA-05** Im extrahierten Ubuntu-Paket `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
zeigte ein synthetisches 12-Sekunden-Video dekodierte Bilder und
die Wiedergaberegler. Die Leertaste pausierte und setzte fort. Der
Zeitregler sprang vorwärts und nach dem Ende startete das Video wieder
am Anfang. Die linke Pfeiltaste am Lautstärkeregler stellte 55 Prozent
ein. Die Stummschaltung blieb beim Öffnen der Audio-Vorschau erhalten.
Beim Wechsel zum PNG leerte der Player seine Quelle und blendete die
Wiedergaberegler aus. Die Bildnavigation blieb bedienbar. Der lokale
Teil ist belegt. Die direkten Online-Varianten pro Anbieter bleiben
offen.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- Privates X11-Profil. Prüfprotokoll `qa-media-controls.gbTRx0Fh/acceptance.json`
- Video-SHA-256 `170e252d26e7ad2312aef431ddd8b27da3e0c9ae35e035cd62b15a885739e611`

**JOB-02** Drei vorhandene Paketbelege aus `d6e01c2` zeigen
die Übergänge 59/60, 3599/3600 und 86399/86400 Sekunden. Bei einem
laufenden Kopierauftrag mit vorübergehend blockierter synthetischer
Quelle zeigte die Warteschlange zweimal 0 B/s ohne Restzeit. Nach
Freigabe schloss derselbe Auftrag mit der erwarteten Zielprüfsumme ab.
Zwölf Formatprüfungen am aktuellen Quellstand decken zusätzlich
negative und nicht endliche Werte ab. Zwei gezielte Qt-Prüfungen
bestätigen die Darstellung und die unterdrückte Restzeit ohne
Fortschritt.

- Paket-SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`
- Vorhandene Protokolle in `candidate-d6e01c2.bMkcIu/evidence`. Jeweils `acceptance.json` für `duration-minute`, `duration-hour`, `duration-day` und `job02-live-stall`.

## Online-Dokumentation und Linux-Paketwege

Der Linux-Leitfaden und das Dokumentationsportal verlinken im
Entwicklungsstand den APT-Kanal für Ubuntu und Debian sowie den
Snap Store. Die Linux-Seite nennt die fünf direkt unterstützten
Cloud-Anbieter. Das Offline-Handbuch erklärt die IPv6-Eingabe für
SMB-Freigaben und unterscheidet den gespeicherten Schlüsselbundzugang
von einer erneuten Bestätigung beim Anbieter.

Der Handbuchgenerator und der lokale Website-Build liefen erfolgreich.
Die generierten Seiten enthalten die neuen Installationslinks, die
Handbuchanker und die aktualisierten strukturierten Linux-Angaben.
Der Qt-Test für die sprachabhängigen Hilfe-URLs und die Rückmeldung
bei Browserfehlern bestand. Das öffentliche Dokumentationsportal
antwortete auf Deutsch und Englisch mit dem vorgesehenen
Handbuchanker. Beide Sprachfassungen von haenggi.vip enthielten den
OpenCommander-Verweis. Das Offline-Handbuch war in diesem Stand deutsch. Die
Website-Änderungen liegen im Quellstand und wurden nicht veröffentlicht.

### Englisches Offline-Handbuch

Das Linux-Paket enthält eine englische Fassung mit denselben
18 Kapitelankern wie die deutsche Fassung. Bei deutscher
Oberfläche öffnet F1 die deutsche Fassung. Andere Sprachen
verwenden den englischen Handbuchtext bei jeweils lokalisierten
Bedienelementen. Beim Sprachwechsel bleiben der gewählte
Kapitelanker und der Suchbegriff erhalten. Im Browser verlinken
sich beide Sprachfassungen gegenseitig.

Acht gezielte Hilfetests bestanden. Im neuen Ubuntu-Paket
`d9de9d5a` wurden beide Dateien geladen. Beim Wechsel zu Englisch
blieb die Hilfe über denselben Cloud-Anker erreichbar.
Die Suche nach pCloud blieb erhalten und die englische
Druckausgabe enthielt sechs Seiten. Das lokal gebaute
Website-Verzeichnis enthielt die englische Fassung und den
Sprachlink. Die Website wurde nicht veröffentlicht.

- Paket-SHA-256 `eae2bc264eb5a7808def1656000ee81ec5279076353a1d9e27234edde2b27cf6`
- Quellbaum auf dem Entwicklungsbranch `25b2aec589c0910ab1aa3b0edb82791abdc0ecdb`
- [Paketnachweis für Sprachwechsel, Suche und PDF](linux-nachweise-2026-12-28/handbook-english.json)

## START-09 ohne optionale Desktop-Komponenten

Die drei getrennten Prüfprotokolle aus dem Ubuntu-Paket
`5592f400bf75048d01f913088c9a7db46c14dc7c` wurden per SHA-256
verifiziert. Sie bestätigen den Ausfall der Videominiatur ohne externes
FFmpeg, den Hinweis bei fehlender Netzwerk-Einbindung und die Meldung
bei nicht verfügbarem Schlüsselbund. In allen drei Profilen funktionierte
die lokale Kopie. Das synthetische Kennwort blieb ungespeichert.

Im neueren Paket `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
zeigte die Dateiliste ohne FFmpeg weiterhin Bildminiaturen und der
Qt-Player dekodierte ein Videobild. Mit lokalem GIO erschien der
Hinweis auf die fehlende SMB-Einbindung. Der echte Secret-Service-Aufruf
im privaten D-Bus ohne Dienst meldete den Speicherfehler mit
Wiederholungsmöglichkeit. Das synthetische Zugangsmaterial blieb in
einer Datei mit Modus 0600 im flüchtigen Laufzeitordner. Im dauerhaften
Profil wurde es nicht gefunden. Die lokale Kopie war bytegleich.
Zwölf aktuelle Prüfungen für den Linux-Schlüsselbund bestanden.

- Paket-SHA-256 `5592f40` · `f45c5267946e85e5ae3eafa04a23d9ec0b9cc35b66d2b20939f7340405aed3d0`
- Paket-SHA-256 `5a85040` · `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`

[Paketnachweise und verifizierte Prüfsummen](linux-nachweise-2026-12-28/start-09.json)

## TRASH-11 mit unabhängiger Übertragung

Im Ubuntu-X11-Paket `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
blieb ein echter lokaler Kopierauftrag am kontrollierten Lesepunkt
aktiv. Währenddessen wurde die ausgewählte synthetische Datei in der
pCloud-Dateiliste per Entf zum Papierkorb verschoben. Der Dialog
hatte «Abbrechen» als Vorauswahl. Nur die bestätigte Datei verschwand
aus der Liste. Die unmarkierte Kontrolle blieb sichtbar. Die Historie
nannte pCloud und enthielt für die bestätigte Aktion keine lokale
Wiederherstellungskopie.

Nach Freigabe schloss derselbe Kopierauftrag regulär ab. Quelle und
Zieldatei hatten identischen Inhalt. Die pCloud-Antwort wurde für
diesen Paralleltest kontrolliert erzeugt. Die separaten Live-Belege
zur Anbieterwiederherstellung stehen im
[Live-Test](#live-test-trash-11). Der iCloud-Browserweg und die
echten Sync-Clients bleiben offen.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- Zieldatei SHA-256 `d0ff60d9d91de15641bd95724b916b8e79f3f968feb4f0bb477cddc7addb2536`
- Prüfprotokoll `qa-pcloud-parallel-trash.6ADrXZrd/acceptance.json`

## Fünf OneDrive-Ordner im installierten Linux-Paket

Im Ubuntu-X11-Paket `5a85040` wurde der vorhandene OneDrive-QA-Ort
über einen echten rclone-FUSE-Mount geöffnet. Fünf neu angelegte
Ordner mit je einer Unterdatei waren gemeinsam markiert. Entf
verschob alle fünf in den OneDrive-Papierkorb. Die Historie
bestätigte fünf Aktionen ohne lokale Wiederherstellungskopie.
Nach Aktualisieren zeigte der QA-Unterordner nur die unmarkierte
Kontrolldatei mit unverändertem Inhalt.

Der Prüfhelfer stellte die fünf vorab geprüften Anbieter-IDs
am ursprünglichen QA-Pfad über Microsoft Graph wieder her.
Alle fünf Aufrufe lieferten HTTP 200. Die Dateiliste zeigte
die Ordner nach Aktualisieren erneut. Ordnerstruktur, Anbieter-IDs
der fünf Ordner und der Kontrolle sowie die sechs SHA-256
stimmten mit dem Ausgangszustand überein.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- [Prüfprotokoll mit sechs Inhaltsprüfsummen](linux-nachweise-2026-12-28/trash-11-onedrive-fuse.json)
- [Microsoft Graph für die Wiederherstellung](https://learn.microsoft.com/en-us/graph/api/driveitem-restore?view=graph-rest-1.0)

## Google-Drive-Papierkorb im installierten Linux-Paket

Das Ubuntu-X11-Paket `5a85040` öffnete den Google-Drive-QA-Ort über
einen echten rclone-FUSE-Mount. Der gespeicherte QA-Zugang wurde mit
eigener OAuth-Registrierung und dem Zugriffsumfang `drive.file` im
flüchtigen Testprofil verwendet.

Die gemeinsame Auswahl aus einer synthetischen Datei und einem
befüllten Ordner wurde per Entf in den Anbieter-Papierkorb verschoben.
Die App bestätigte zwei Aktionen in der Historie ohne lokale
Wiederherstellungskopie. Nach Aktualisieren blieb die unmarkierte
Kontrolldatei sichtbar und unverändert.

Google Drive bestätigte `trashed=true` für die beiden vorab
geprüften Objekt-IDs am ursprünglichen QA-Pfad. Der Prüfhelfer
stellte beide Objekte über die Drive API wieder her. Nach
Aktualisieren waren sie in der App wieder sichtbar. Anbieter-IDs,
Ordnerstruktur und drei Inhaltsprüfsummen stimmten mit dem
Ausgangszustand überein.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- [Prüfprotokoll mit drei Inhaltsprüfsummen](linux-nachweise-2026-12-28/trash-11-google-fuse.json)
- [Wiederherstellung über die Google Drive API](https://developers.google.com/workspace/drive/api/guides/delete)

## Dropbox-Papierkorb im installierten Linux-Paket

Das Ubuntu-X11-Paket `5a85040` öffnete den gespeicherten
Dropbox-QA-Ort über einen echten rclone-FUSE-Mount. Entf
verschob eine synthetische Datei und einen Ordner mit
Unterdatei in einer gemeinsamen Auswahl. Die Historie
bestätigte beide Aktionen ohne lokale Wiederherstellungskopie.
Nach Aktualisieren blieb nur die unmarkierte Kontrolle sichtbar.

Im Browser-Papierkorb wurden die zwei eindeutig benannten
Testobjekte am ursprünglichen QA-Pfad ausgewählt und
wiederhergestellt. Dropbox bestätigte drei Elemente
einschliesslich der Unterdatei. Die beiden Testzeilen
verschwanden danach aus dem Papierkorb. Die ursprüngliche
Struktur, die IDs von Datei, Ordner und Kontrolle sowie die
drei SHA-256 stimmten überein.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- [Prüfprotokoll mit drei Inhaltsprüfsummen](linux-nachweise-2026-12-28/trash-11-dropbox-fuse.json)

### Direkte Anbieter-Papierkörbe im selben Linux-Paket

| Dienst | Live-Auswahl über FUSE | Wiederherstellung | Inhaltsprüfung |
| --- | --- | --- | --- |
| OneDrive Personal | Fünf befüllte Ordner | Microsoft Graph | 6 SHA-256 |
| Google Drive | Datei und befüllter Ordner | Google Drive API | 3 SHA-256 |
| Dropbox | Datei und befüllter Ordner | Dropbox im Browser | 3 SHA-256 |
| iCloud Drive | Datei und befüllter Ordner | Apple-Schnittstelle | 3 SHA-256 |
| pCloud EU | Datei und befüllter Ordner | pCloud im Browser | 3 SHA-256 |

Damit sind direkte Löschung und Rückkehr für alle fünf Anbieter
am selben Paket belegt. Die Browserprüfung für iCloud sowie
die Prüfung der echten Sync-Clients bleiben offen. Für die
Fehler- und Teilbestätigungsfälle gelten die getrennten Belege
in TRASH-11.

## pCloud-EU-Papierkorb im installierten Linux-Paket

Im Ubuntu-X11-Paket `5a85040` öffnete der gespeicherte
pCloud-EU-QA-Ort einen echten rclone-FUSE-Mount. Die Auswahl
aus Testdatei und Ordner mit Unterdatei wurde per Entf in den
pCloud-Papierkorb verschoben. Die Historie bestätigte beide
Aktionen ohne lokale Wiederherstellungskopie. Nach Aktualisieren
blieb die unmarkierte Kontrolle sichtbar und ihr Inhalt unverändert.

Der Aufruf zur Berechnung des Wiederherstellungspfads über die
EU-API antwortete mit HTTP 404. Im Browser-Papierkorb wurden
beide Testzeilen über ihre zuvor gesicherten pCloud-IDs zugeordnet
und einzeln wiederhergestellt. Beide Bestätigungen erschienen,
danach fehlten diese IDs im Papierkorb. Am ursprünglichen
QA-Ort stimmten beide wiederhergestellten IDs, die Ordnerstruktur
und alle drei Inhaltsprüfsummen einschliesslich der Kontrolle.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- [Prüfprotokoll mit drei Inhaltsprüfsummen](linux-nachweise-2026-12-28/trash-11-pcloud-fuse.json)
- [pCloud-Dokumentation zum Wiederherstellungspfad](https://docs.pcloud.com/methods/trash/trash_restorepath.html)

## Rückmeldung bei nicht unterstütztem Ziehen

Ergänzung zu REG-DROP-03. Bietet eine Desktop-App beim Ziehen nur
Text oder einen Weblink an, lehnt OpenCommander das Angebot ab und
zeigt an, dass Dateien oder Ordner aus dem Dateimanager gezogen werden
können. Der Hinweis erscheint beim Betreten des Dateibereichs oder
Ordnerbaums. Der abgewiesene Inhalt wird weder angezeigt noch
in die Warteschlange aufgenommen.

Acht gezielte Qt-Prüfungen bestanden. Die Linux-Paketmodule aus
`bffb90d88a48bf6f62ff55f450a89d2412a713a1`, Archiv-SHA-256 `77380895494f89fbb0d2f3b06804080356e7fcab7877892fa5f75afd6bfc36ff`, bestätigten
in einem isolierten Ubuntu-X11-Profil die sichtbaren französischen
und arabischen Meldungen im Dateibereich und im Baum. Alle 20
App-Sprachen enthalten den Hinweis. Die verwendeten Desktopangebote
waren synthetische Qt-Ereignisse. Die vollständige Prüfung mit
einer zweiten externen Desktop-App bleibt offen.

## Ordner und Datei gemeinsam ziehen

**REG-DROP-03.** Gemischte Auswahl aus Datei und Ordner samt Unterordner per Mausgeste auf eine Ordnerzeile im anderen Dateibereich abgelegt. Kopieren, Verschieben und Rückgängig im Quell- und Pakettest bestätigt. Frühere native Nachweise zeigen OneDrive-Export unter Wayland und ZIP-Export unter X11 nach Nautilus. Weitere externe Kombinationen sind unten und im Ubuntu-CI-Protokoll dokumentiert.

### Gemischte Auswahl mit Nautilus

Im entpackten Linux-Paket `5a8504075642015602c9bf3d382f4d5a1a2f11f7`
wurde eine Datei zusammen mit einem Ordner per Strg nach Nautilus
kopiert. In der Gegenrichtung kopierte Strg die gemischte Auswahl
und Umschalt verschob sie in den rechten Dateibereich. Die Dateien
stimmten jeweils per SHA-256 überein. Der leere Unterordner, die
verschachtelte Datei und vorhandene Zieldateien blieben wie erwartet
erhalten. Die Prüfung lief mit Mausgesten in einer privaten
Ubuntu-X11-Sitzung. Der Ordnertransfer mit Thunar und die noch nicht
belegten Cloud-Exporte bleiben offen.

[Manifeste für alle drei Ziehgesten](linux-nachweise-2026-12-28/file13-nautilus-mixed.json)

### pCloud-Datei und Ordner nach Nautilus

Im Ubuntu-X11-Paket `5a85040` war der eigene pCloud-EU-Testordner
über einen echten rclone-FUSE-Mount geöffnet. Eine Datei und ein
Ordner wurden gemeinsam mit Strg nach Nautilus gezogen. Die
Ordnerstruktur mit einem leeren und einem befüllten Unterordner
kam vollständig an. Datei, Unterdatei und die bereits vorhandene
Kontrolldatei am Ziel stimmten per SHA-256.

Ein zweiter Drag einer eigenen Testdatei wurde vor dem Loslassen
mit Escape abgebrochen. Das Ziel blieb unverändert. Beim
anschliessenden Rücklesen aus pCloud stimmten die Quellinhalte
und IDs mit dem Ausgangszustand überein. Die Fortschrittsanzeige
während der Vorbereitung war in diesem Durchgang nicht belegt.

[Paketnachweis mit Zielmanifest und Prüfsummen](linux-nachweise-2026-12-28/file13-pcloud-nautilus.json)

In der privaten Ubuntu-X11-Sitzung lief die Mausgeste mit den
eingebetteten Paketmodulen `bc25f57afdbf03214376f7150f3f7a8225014735`, Archiv-SHA-256
`af7b9b6b8e4a985de04001f0ea39ccb9eb7d30b44a5f1fc26b4fc47aae65f94a`. Je eine ausgewählte Datei und ein Ordner mit verschachtelter
Datei und leerem Unterordner kamen am Ziel an. Die Inhaltsprüfsummen
stimmten. Nach dem Verschieben waren beide ursprünglichen Einträge
entfernt. Rückgängig stellte sie wieder her. Beim Kopieren gab es keinen
Verlust an der Quelle. Nach Rückgängig blieb der unabhängige öffentliche
Zielinhalt übrig. Private Wiederherstellungsordner sind Teil dieses
Rücknahmewegs. Beide Qt-Tests bestanden.

Die früheren Cloud- und Archiv-Exporte nach Nautilus sind im Abschnitt
zu REG-DROP-06 nachgewiesen. Der neue
interne Test stellt keine Desktop-Übergabe dar.

## Trefferpfade bei gleichen Dateinamen

Ergänzung zu TOOLS-01. Die zweite Zeile eines Suchtreffers zeigt den
übergeordneten Ordner. Damit bleiben bei zwei langen identischen Dateinamen
die unterschiedlichen Ordner auch im schmalen Dialog erkennbar. Bei 200 Prozent
war die zweite Ordnerzeile nach kurzem Scrollen sichtbar. Tooltip und
Bedienungshilfen erhalten den vollständigen Trefferpfad.

Der Qt-Test legte zwei eigene Dateien gleichen Namens in den Ordnern
Nord und Süd an. Die Eingabetaste öffnete den gewählten Ordner im
ursprünglichen Dateibereich und markierte die richtige Datei. Der zweite
Bereich und beide Inhalte blieben erhalten. Zehn gezielte Varianten
bestanden. Drei ältere Erwartungen an fest verdrahtete deutsche Meldungen
verwenden jetzt die aktive App-Sprache.

Die Linux-Paketmodule aus `bc25f57afdbf03214376f7150f3f7a8225014735` mit Archiv-SHA-256
`af7b9b6b8e4a985de04001f0ea39ccb9eb7d30b44a5f1fc26b4fc47aae65f94a` bestätigten den Ablauf in einer privaten X11-Sitzung
bei 1366 × 768 und 200 Prozent Skalierung. Eine zusätzliche synthetische
Drive-Zeile zeigte den Ordner auf dem Anbieter und behielt den vollständigen
Online-Trefferpfad als Tooltip. Es gab keinen Live-Anbieterabruf.
SHA-256 der ersten Aufnahme des Suchdialogs `7dc8bf6b86bc4f454b7e0e648be68ce23ac02e3cf433457a57175693b8931171`.

## Ordnerverknüpfung bei hoher Skalierung

**REG-NAV-01.** Im Ubuntu-Paket öffnete ein Unicode-Verknüpfungspfad den eigenen Ordner. Versteckte und sichtbare Datei, Filter, Unterordner, übergeordneter Ordner und Verlauf bestätigt. Eine getrennte Verknüpfung ohne vorhandenes Ziel zeigte den Fehler und erhielt den letzten gültigen Pfad. Der andere Dateibereich blieb unverändert. Die Prüfsummen beider Dateien und der unabhängigen
Kontrolldatei blieben identisch.

Der Qt-Quelltest und die eingebetteten Module aus Linux x86_64
`bd13adea6fb61c3ba50b3de2a7b1a04242227951` bestanden unter Ubuntu X11 bei
1366 × 768 und 200 Prozent Qt-Skalierung. Paket-SHA-256 `470e873c0446301d3122f91313482bcd28f435f7d8d9d9a8e296023560e72727`.
Der zusätzliche Paketlauf bestätigte auch den Wechsel des aktiven
Rahmens. Die Orte-Leiste hatte eine eigene sichtbare Scrollspur.
Nach Scrollen zur Leiste liess sich ihr Griff im sichtbaren Fenster ziehen.
Der Lauf verwendete ausschliesslich lokale Testdateien. Das Verhalten
einer Verknüpfung auf einer physischen SMB-Freigabe wurde hier nicht geprüft.

- `alias-navigation.png` · SHA-256 `c47874aee4e41561bf8affc1178760aac480642d862060d4dddfd1cc528baf40`
- `alias-and-scrollbar.png` · SHA-256 `a602d6f2fc21c0f0dd725b60073ef9bfb89a086109bd0203f95b879b2f73ec2b`

## pCloud-Konten in zwei Regionen

Der Qt-Nachtest verwendet ein EU-Profil und ein USA-Profil mit getrennten
Anzeigenamen. Beide Sitzungen wurden über die Schlüsselbundschnittstelle
gespeichert. Vor dem nächsten Fensterstart wurden die flüchtigen
rclone-Konfigurationen entfernt. Beim Öffnen der Eigenschaften wurden
sie aus der simulierten Schlüsselbundschnittstelle wiederhergestellt.

Die erste EU-Abfrage scheiterte lokal. Gleichzeitig zeigte die USA-Verbindung
ihren Kontonamen und 16 KiB Gesamtspeicher vom USA-Testadapter. Nach
Wiederherstellung des Schlüsselbunds zeigte die EU-Verbindung ihren
eigenen Namen und 8 KiB. Für den jeweils fehlenden freien Speicher
blieb die Anzeige «nicht verfügbar». Jeder Host erhielt nur das zugehörige
Testtoken. Die App startete keinen Anmeldeassistenten, änderte keine
gespeicherten Zugangsdaten und fragte keine Dateiliste ab.

Quelltest und eingebettete Linux-Paketmodule in privatem X11 bestanden.
Paket `bd13adea6fb61c3ba50b3de2a7b1a04242227951`, Archiv-SHA-256 `470e873c0446301d3122f91313482bcd28f435f7d8d9d9a8e296023560e72727`.
Der frühere pCloud-EU-Live-Nachweis bleibt im Bericht erhalten.
Ein echtes USA-Konto war bei dieser Prüfung nicht beteiligt.

## Rückmeldung beim Auswerfen

Bei einer nur teilweise bestätigten Trennung zeigt die Linux-App die
verbliebenen eingebundenen Volumes unter der Meldung an. Die Anzeige
unterscheidet eine vollständige Trennung, ein weiterhin verfügbares
Laufwerk und eine nicht prüfbare Warteschlange. Die Hinweise stehen in
20 App-Sprachen zur Verfügung. Ein pausierter Auftrag auf einer zweiten
Partition blockiert das Auswerfen des gemeinsamen Geräts weiterhin.

Sechs gezielte Qt-Prüfungen bestanden. Die Varianten auf Deutsch,
Französisch und Arabisch zeigten bei teilweiser Trennung den Namen der
verbliebenen Partition. Dateiauswahl und Bytes blieben erhalten. Der
Paketnachtest mit simulierter GIO-Rückgabe bestätigte die französische
Meldung und die Dateiauswahl mit den eingebetteten Modulen.
Linux x86_64, Quellstand `bd13adea6fb61c3ba50b3de2a7b1a04242227951`,
Paket-SHA-256 `470e873c0446301d3122f91313482bcd28f435f7d8d9d9a8e296023560e72727`. Der physische Zweipartitionstest DEVICE-02
bleibt im vereinbarten Umfang ausgenommen.

## Cloud-Verbindungsfehler und Vorschau

Abgleich früherer Ubuntu-Paketläufe auf eigenen Testobjekten. Live-Antworten und kontrollierte Störungen sind jeweils angegeben.

**REG-XP-096** Dropbox live. Privater TLS-Tunnel schloss nach ClientHello. Datierte Ersatzliste und lokale Navigation blieben verfügbar. Automatischer Wiederholungsversuch nach Freigabe zeigte beide Dateien.

- `2b0f9793100819c155195e64272cbd468b19f223` · Paket-SHA-256 `d6b3462d8539a22cfb2ae03095547027625f2532e5a71fa375a88defe68f32e0`

**REG-XP-100** Synthetische Diagnose mit Unauthorized im Dateinamen. Transportfehler behielt den datierten Cache bis zur erfolgreichen Wiederholung. Berechtigungsfehler blieb ein Berechtigungsfehler. Echte Anmeldeablehnung im Testadapter leerte die Liste und bot Anmeldung an. Keine rohen Diagnosen.

- `10f852eb767ee34af3a141b1fbf0e9690ca7bb08` · Paket-SHA-256 `0fc18e8e12d0a34eb7d8e61947c7f246a5556dc57e28e1ebd3a0f36f9ac4afa3`

**REG-XP-123** 32 echte OneDrive-Testbilder mit 3264 Byte. Upload in 17,784 s, 2,81 s App-CPU. Erste und letzte Miniatur nach Scrollen sichtbar. Separater Abbruch bereinigte den privaten Zwischenordner. Der unabhängige Inhaltsvergleich war erfolgreich. Ein zusätzlicher Download entfiel wegen eines fehlenden Imports des Prüfprogramms.

- `0b063a2c83c80d1b92d2c023a733285fab2ef50c` · Paket-SHA-256 `047cb80f36d59201f3a19995e39b09a17e2d940519df96df49dc9417e602ff5f`

**REG-XP-127** Drei Anbieter mit kontrollierter Ablehnung und Erneuerungsversuch. Nach Ablehnung blieb die alte Liste ausgeblendet und nur das betroffene Konto bot eine Anmeldung an. Die jeweilige zweite Verbindung zeigte frische Einträge. Konfigurationen, Kontrollen und vertrauliche Diagnosen geschützt.

- `f857efc6c7119a893adf12358337117eb9123b2b` · Paket-SHA-256 `0a0d4f7060faeb84b2346e7869ae00c7106dcb60632b3b68c58f39e134bca779`
- `8badc25675fec320938f92caccc850db0505bdc4` · Paket-SHA-256 `85d6792528f4b894cb62c3f228cb0342f38465a843d4cd9fe5eef670e1ddb848`

**REG-XP-138** Dropbox lehnte synthetische Zugangsdaten am echten Dienst ab. Beide Listen wurden geleert. Keine automatische Anmeldung. Die Verbindung öffnete die Anmeldeaktion in der App. Nach Rückkehr zum Testzugang erschienen die Listen wieder. Bestehende Freigaben blieben erhalten.

- `ba054370efff9ec22d647910036440dcee034702` · Paket-SHA-256 `b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588`

**REG-XP-144** Schreibfehler beim Speichern der Wiederaufnahmedaten. Lokalisierter Hinweis vor der Veröffentlichung, auch nach Neustart. Nach Rückkehr des Schreibzugriffs gleiche Auftrags-ID, genau eine Historienaktion und identische Prüfsummen.

- `f857efc6c7119a893adf12358337117eb9123b2b` · Paket-SHA-256 `0a0d4f7060faeb84b2346e7869ae00c7106dcb60632b3b68c58f39e134bca779`

**REG-XP-148** Echter OneDrive-Testordner. Bei 14 von 37 geprüften Dateien zeigte die Karte 37 Prozent, obwohl fast alle Bytes gelesen waren. 100 Prozent erst nach Abschluss. Inhalt unabhängig beim Anbieter bestätigt.

- `0b063a2c83c80d1b92d2c023a733285fab2ef50c` · Paket-SHA-256 `047cb80f36d59201f3a19995e39b09a17e2d940519df96df49dc9417e602ff5f`

**REG-XP-152** OneDrive-Video live. Simulierter Stillstand nach 32 KiB, 5 Prozent sichtbar und Timeout nach 30,31 s. Erneuter Abruf bestätigte 592 385 Byte, SHA-256 und Revision. Hilfsprozess, Teilkopie und vollständige temporäre Kopie bereinigt. Vollständiges Abspielen gehörte nicht zu diesem Fall.

- `031df0ce34c41e6da6ebbf9021c9cec39ec1eb8f` · Paket-SHA-256 `7514a577ca1f21efa313df4edef262180c06cf562f41678891cee6812a2c8623`

## Cloud-Ordnerbaum und Kontobindung

Wird die gespeicherte Anmeldung beim Laden abgelehnt, verwirft die
Dateiansicht die Ordner des bisherigen Anbieters. Der aktuelle Pfad bleibt
als Orientierung erhalten. Noch laufende Anfragen des Ordnerbaums werden
abgebrochen. Ihre verspäteten Antworten können die Anzeige nicht verändern.

Ubuntu X11, Paket `aaae49b26b0e63658592ef35d469738a2a36a9dd`, Archiv-SHA-256
`15f8fbef64b765e31822eaae7f3f6b820ba8afeb355eea9837035a8341c3aae7`. Der neue Qt-Test scheiterte vor der Änderung am noch
sichtbaren Unterordner. Nach der Korrektur bestanden dieser Test und vier
betroffene Nachbarfälle. Die entpackten Paketmodule bestätigten
denselben Ablauf mit simulierter abgelehnter Anmeldung und
anschliessender erfolgreicher Antwort. Kein neues Live-Konto.

**REG-XP-121.** Bei zwei synthetischen abweichenden Kontobindungen blieb der Auftrag blockiert. Die Karte nannte die ursprüngliche Verbindung. Nach Rückkehr derselben Bindung schloss derselbe Auftrag bytegleich ab. Beide Fehler blieben in der Historie. Rückgängig unter falscher Bindung erhielt Quelle und Ziel. Dieser vorhandene X11-Paketbeleg stammt aus
`fc32c754080c98b96882f97cf783f7a1e052bb9e`, Paket-SHA-256 `2f914cf0bf14e7d455633c0583b54a659ccb6cc38e321af1fc9583107e8c5d26`.
Die nebenläufigen Leseanfragen der Dateiansicht sind vom Kopiervorgang
getrennt. Der Live-Widerruf für CLOUD-05 bleibt offen.

## Gemeinsames Limit für lokale und Cloud-Übertragungen

Ergänzung zu JOB-03 im privaten Ubuntu-X11-Profil. Vier lokale Kopien
und ein Auftrag für ein simuliertes Drive-Ziel liefen über die normale
Warteschlange. Der Prüfadapter hielt die Bestätigung der veröffentlichten
Cloud-Datei zurück. Die native Dateiliste und die lokale Schreibroutine
verwendeten ausschliesslich eigene Testdateien.

Bei den Einstellungen 1 bis 4 belegte der wartende Cloud-Auftrag jeweils
einen Platz. Beim Senken von 4 auf 1 durften bereits aktive Aufträge
abschliessen. Der letzte wartende Auftrag startete erst nach abgeschlossener
Cloud-Bestätigung. Alle fünf Kopien stimmten bytegenau und erschienen je
einmal in der Historie.

`test_cloud_readback_and_local_copies_share_parallel_limit` bestand als
X11-Quelltest und mit den Modulen des entpackten Pakets
`2b9d0c293a72c517f4fe18fc3c1f578852087832` mit SHA-256 `3a03292c01044a9014879df25096f583bad80ec61ca8199bde135109105d10f8`.
Der Paketversuch benötigte eine explizite Anfangseinstellung auf 1.
Die Prüfung verwendete keine neue FUSE-Einbindung und kein echtes Cloud-Konto.

## Freigabemenü und Abbruch

Vorhandene Ubuntu-Paketnachweise anhand der jeweiligen Fallkriterien geprüft. Live-Läufe nutzten eigene Testordner. Die kontrollierten Varianten verwendeten Anbieteradapter. Für CLOUD-10 bleibt der Wechsel zwischen Live-Konten offen.

**REG-XP-047** Nach dem Abbruch der bereits beim Anbieter eingegangenen OneDrive-Freigabe blieb der Link in der App verborgen. Der Anbieter bestätigte den gezielten Widerruf. Der Listenabruf am Elternordner bestätigte die Entfernung des eigenen Testordners.

- `fe65fcd35fdfdda27da5e5c1087c6ab183d0ffa3` · Paket-SHA-256 `f280b5a0e4e21ba512859e486733be6111a63a8a7734bac9991f636680c0dd55`

**REG-XP-048** Echtes Google Drive. Beim Rechtsklick blieben beide Dateien ausgewählt. Die Pfadaktion kopierte beide Pfade. Weder die Mehrfachauswahl noch die echte Drive-Verknüpfung konnte eine öffentliche Freigabe anfordern. IDs, Daten und Rechte unverändert.

- `8badc25675fec320938f92caccc850db0505bdc4` · Paket-SHA-256 `85d6792528f4b894cb62c3f228cb0342f38465a843d4cd9fe5eef670e1ddb848`

**REG-XP-049** Früheres Dropbox-Paket. Der Klick auf die deaktivierte Freigabe öffnete keinen Dialog. Beide Dateien blieben ausgewählt und das Menü des Stammordners zeigte keine Freigabeaktion. Der Bericht zu zwei getrennten Dateien und der Inhaltskontrolle ist vorhanden. Die Einzeldateien des späteren Laufs auf Elements sind nicht erreichbar.

- `0de1b2a70e6021c402f67122b7b09009ce1ee8f2` · Paket-SHA-256 `56af4cdcdb95b7c4441cee02fb88d066b087c4f3eb052d39fbd2bf71d5c34c22`

**REG-XP-050** Natives OneDrive-Paket mit eigenem Stammordner. Nach Ende des Testprozesses waren der Anbieterordner und das zugeordnete isolierte Profil entfernt. Alle sechs Prüfsummen des Nachweisabgleichs bestätigen die gespeicherten Protokolle.

- `fe65fcd35fdfdda27da5e5c1087c6ab183d0ffa3` · Paket-SHA-256 `f280b5a0e4e21ba512859e486733be6111a63a8a7734bac9991f636680c0dd55`

**REG-XP-072** Warnung im sichtbaren Dialog bei einer bereits abgesendeten Anfrage. Kein Erfolgsstatus und keine Kopieraktion. Auch nach vorherigem Schliessen der Verbindungsverwaltung bestätigt. Dropbox live bestätigte den Fortbestand bis zum gezielten Widerruf und unveränderte Testbytes.

- `8badc25675fec320938f92caccc850db0505bdc4` · Paket-SHA-256 `85d6792528f4b894cb62c3f228cb0342f38465a843d4cd9fe5eef670e1ddb848`
- `0de1b2a70e6021c402f67122b7b09009ce1ee8f2` · Paket-SHA-256 `56af4cdcdb95b7c4441cee02fb88d066b087c4f3eb052d39fbd2bf71d5c34c22`

**REG-XP-119** Fehlende und leere Objekt-ID, fehlende Version und Verknüpfung geprüft. Pfad kopieren blieb verfügbar. Der gültige Ordner öffnete den Dialog, Escape beendete ihn ohne Anfrage. Die echte Drive-Verknüpfung und die unveränderten Berechtigungen sind separat belegt.

- `1b8901280352ca86ab2fcd26ea307c3d0b096123` · Paket-SHA-256 `6d2bc39ac8bf8339d45638bb565def44e6a1b19e8dec5df8916c5d41220be30a`
- `8d444cc52caa3a041926e9c819af85f13538457e` · Paket-SHA-256 `4ba3d117b0c7c82db6dc624aa7ef4b34c2d57ee7620e4446f04acb1ed802aaf3`
- `417f42a2ece72a2d47dd3c36af382ee2d314fe47` · Paket-SHA-256 `2a8b4025cc79dd7db17922383703adcbd029ba357c96757a8c3b4cc1212be648`

## Externe Datenträger und iCloud auf Linux

Vorhandene Ubuntu-Nachweise aus den jeweiligen Paketen. In der iCloud-Mount-Prüfung waren die Anbieterangaben simuliert. Der NTFS-Rundweg wurde auf physischer Hardware ausgeführt.

**REG-XP-014** Früherer Paketbericht zu NTFS-3G. Nach schreibgeschütztem Einhängen Erstellungsdatum 31.12.1969 23:59:58 und Änderungsdatum 02.03.2024 15:05:07 UTC korrekt. Datei und Abbild laut Bericht bytegleich. Einzelprotokolle von NTFS-Abbild und Paket derzeit auf Elements nicht erreichbar.

- `17a0822ce2c5106a710cb71dd1290abbc7e2c83a` · Paket-SHA-256 `26e031d0824aced4cb572fff21381dda099a9f8e13d8527737c655f461f03f37`

**REG-XP-094** Zwei lokale schreibgeschützte FUSE-Mounts und synthetische Anbieterangaben. Standard und Drive mit iCloud-Aktionen. Fotos ohne Drive-Aktion. Das Dropbox-Menü blieb verfügbar, beide Dateien bytegleich. Qt prüfte zusätzlich leere, doppelte und unbekannte Dienstangaben.

- `23e92a9d992a1a81e00a3916933b7e1268a7dd5f` · Paket-SHA-256 `aed85c4017beb67f865ffc6f3a4d493efdbca1019ca4fcc979b7d0ef2501902b`

**REG-XP-095** Das extern eingehängte exFAT-Abbild öffnete im aktiven Bereich. Datei und Abbild per SHA-256 geprüft. Der spätere Paketbericht belegt die Rückkehr zum vorherigen Ordner und den Hinweis beim inzwischen entfernten Testabbild. Die Einzelprotokolle für den späteren Lauf sind derzeit nicht erreichbar.

- `10f852eb767ee34af3a141b1fbf0e9690ca7bb08` · Paket-SHA-256 `0fc18e8e12d0a34eb7d8e61947c7f246a5556dc57e28e1ebd3a0f36f9ac4afa3`
- `df710a7f2e22fd8b73242c8e2a6054262d58f2ff` · Paket-SHA-256 `803c77f672647a8d88cca155ff1bd0ca60b896ae9af5c8640a912b109422f636`

**REG-XP-124** Früherer Paketbericht über Kopie und Ersetzen aus einer privaten SMB2-Freigabe auf die physische WD Elements. Beide Aufträge abgeschlossen. Rückgängig stellte die erste Version wieder her. Quellen und Kontrolle laut Bericht bytegleich. Das Einzelprotokoll liegt auf Elements und ist derzeit nicht erreichbar.

- `4baa9eea977e80acddb539280dda19030f05f84c` · Paket-SHA-256 `b23460ac8fbb644176d257c80c21a18cf56cbbcaad2429cbb3d5e54ec5bed4f8`

**REG-XP-131** Echter USB-NTFS-Lauf mit zwei Verschiebungen einer Unicode-Datei. Beide Rücknahmen nach getrennten Neustarts stellten den ursprünglichen Namen und Inhalt wieder her. Eine unabhängige Ersatzdatei mit denselben Bytes wurde abgelehnt und blieb erhalten.

- `9a7bd9921ca4e22867fa6a21e6c2e7f8b3582b03` · Paket-SHA-256 `5916203a18516a600f67ca5b795bb70b30ed9bb0a0f4819c1d4d90876585cb3c`

## Linux-Hilfe zur Cloud-Anmeldung

Das deutsche Offline-Handbuch beschreibt die Auswahl eines alternativen
Browsers, den verbleibenden Kopierweg für den Anmeldelink und die
Reparatur einer gespeicherten iCloud-Sitzung. Im Kapitel zum direkten
Online-Zugriff erklärt es auch, wann alte Dateilisten ausgeblendet werden.

Der Handbuchgenerator erzeugte die HTML-Fassung mit 18 Kapiteln und
20 Bildschirmbildern sowie eine eigenständige HTML-Datei. In der
Ubuntu-X11-Hilfe fand die Suche jeden der drei neuen Hinweise. Suche,
PDF-Druckvorschau und lokalisierte Schaltflächen bestanden. Ein getrennter
Qt-Test prüfte für alle 20 App-Sprachen die Navigation zur Onlinehilfe
und zu haenggi.vip sowie die Anzeige bei simulierter Launcher-Störung.
Die Qt-Tests prüften die übergebenen Adressen ohne Seitenabruf.
Das Offline-Handbuch war in diesem Paket deutsch. Der spätere
[Nachtest](#englisches-offline-handbuch) belegt die englische Fassung.

## Alternativer Browser bei der Anmeldung

**REG-XP-157.** Früherer Paketlauf mit tatsächlichem Google-Rückruf und separatem Firefox. Neues Paket ergänzt «Öffnen mit …». Eine isoliert registrierte GIO-Anwendung empfing die Adresse derselben Anfrage. Abbruch entfernte die Aktionen. Ein alter Menüeintrag war wirkungslos. Der optionale Menüeintrag erscheint nach einem
fehlgeschlagenen Start des Standardbrowsers. OpenCommander liest die für
HTTPS registrierten Anwendungen aus der Linux-Desktopumgebung. Die Wahl
ändert die Standardzuordnung nicht.

- Im früheren Ubuntu-Paket `39e1f529f1f42487b6ee564a6bec4b9b2a4dee33` mit SHA-256
  `bf692ed2b71882bfeca611df826733647974bc94554d456b59f38f43c8823542` öffnete der kopierte Link die echte
  Google-Seite in Firefox. Die Zuordnung zum Rückruf wurde geprüft.
  Nach Abbruch wurde der Port nach 1,407 Sekunden frei und die
  Zwischenablage war leer. Die Anbieterfreigabe blieb aus.
- Zwei gezielte Qt-Tests bestanden. Im lokalen Linux-x86_64-Paket
  `2b9d0c293a72c517f4fe18fc3c1f578852087832`, Archiv-SHA-256 `3a03292c01044a9014879df25096f583bad80ec61ca8199bde135109105d10f8`, empfing eine
  private Desktopregistrierung die synthetische Rückrufadresse über GIO.
  Beliebige externe Adressen wies der Helfer ab. Abbrechen schloss das
  Menü und leerte die Zwischenablage. Kein erneuter Start über die alte
  Menüaktion. Die Launcher-Ausgabe enthielt keinen Einmallink.
  Der Live-Lauf mit einer zweiten eigenen Google-Registrierung bleibt offen.

## Gespeicherte iCloud-Sitzung

**REG-XP-156.** Früheres Ubuntu-Paket mit simulierter Apple-Antwort HTTP 421. Beide zuvor geladenen Dateilisten geleert, Reparatur zum Apple-ID-Feld, Rückkehr nach Abbruch. Im neuen Paket bietet auch der Verbindungsdialog bei eindeutig abgelehnter Sitzung «Erneut anmelden» an. Temporäre Störungen erlauben eine erneute Prüfung.

- Der frühere Paketlauf verwendete `902f5c0954a101dd5bb812b574878a0d25483fe3`, SHA-256
  `8325947bfe513c13dde8f268e0a6f45ae3eed745cc98248e6fed4b58612ca9a8`. Der simulierte Grund «Invalid global session»
  leerte beim Laden beide Bereiche und führte zur geführten Anmeldung.
- Der aktuelle Linux-x86_64-Build `ea17afd8fc067c30cc22df71e0514a60a7fda5a2` hat
  Paket-SHA-256 `b230a3334e93aab0113a55cbfd9d747dddb98ea69cc8888d9fe775aa59110180`. Im privaten Ubuntu-X11-Dialog verwendeten
  die eingebetteten Paketmodule zwei synthetische gespeicherte Konten.
  HTTP 421 mit Apples ausdrücklichem Sitzungsfehler bot «Erneut anmelden».
  Bei HTTP 503 prüfte die Schaltfläche nur das gewählte Konto erneut.
  Profile und lokale Konfiguration blieben unverändert. Der Test erfasste
  den Aufruf des Assistenten. Die Gerätebestätigung wurde nicht ausgeführt.
- Die sieben neuen Quellprüfungen deckten gültige Sitzung, HTTP 401,
  zwei HTTP-421-Varianten, HTTP 403, 429 und 503 ab. Acht bestehende
  Prüfungen zur Dateiliste und die Prüfung des Verbindungsdialogs bestanden.
  Der Live-Nachweis für AUTH-06 bleibt separat offen.

## Dateisysteme und Vorschauen

Die folgenden Linux-Nachweise stammen aus früheren Ubuntu-Paketläufen. Die Vorschau mit verzögerter HTTP-Antwort verwendet einen Testadapter. Dropbox wurde live geprüft. Für NTFS und exFAT kamen private Testabbilder zum Einsatz.

**REG-FS-01** NTFS und exFAT auf privaten Abbildern. Beide Kopierrichtungen per SHA-256 bestätigt. Gross-/Kleinschreibung erzeugte zwei erhaltene Dateien. Nach Pause und erneutem Einhängen setzte dieselbe ID die Kopie fort.

- `153f162a60b18f2224d6ccabdd2948252633804e` · Paket-SHA-256 `6dc86bb47c17c6049e68bd46a605e11eab65101968ffbd79617d367b788275d5`

**REG-FS-02** Echter Platzmangel auf eigenem exFAT-Abbild. Die helle englische und nach Neustart die dunkle deutsche Karte zeigten Dateiname, fehlenden Platz und Fortsetzen. Dieselbe ID schloss nach Freigabe ab. Rückgängig erhielt Quelle und Kontrolle.

- `f95052a6b048d3f29abe8f0a02e7fb1a7b10887e` · Paket-SHA-256 `37b592961d061ce5c1ecca5a9646e4a38e1b2605f7cc0488a644661a4f4bf17d`

**REG-FS-04** Fehlende und fremde exFAT-Quelle nach Ende des Testprozesses getrennt erkannt. Sogar ein bytegleiches Ersatzobjekt blieb unberührt. Erst die Wiedereinbindung des Originals erlaubte Fortsetzen mit derselben ID. Rückgängig entfernte die bytegleiche Kopie.

- `823a865cc44e9b3692891271e564a24e69cc0017` · Paket-SHA-256 `652eceaf771c022c7671b28f48063da2ddd82dd9eb4787db162e3b7db4f077c4`

**REG-OPEN-01** Echte Dropbox-Testdateien als Text und PNG. Der ausgewählte Empfänger erhielt die verifizierte lokale Kopie. Speichern und Anwendungsauswahl separat abgebrochen. Standardanwendung, Anbieterobjekt und Kontrolle blieben unverändert.

- `57ffc77fc1f381639237d909c00dff3814d21a9f` · Paket-SHA-256 `b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5`
- `b720e28060a44dc04e001a1cc2ad3f4b79550814` · Paket-SHA-256 `d0900661c323b44461ce5b315b89d0ab118cb70dd395ca2bcbbeeba866c3a4c6`

**REG-PREVIEW-01** Unicode-Text ohne bekannte Endung, gültiger und ungültiger UTF-8-Grenzfall an 2 MiB. Externes Öffnen verfügbar. Nach FTP-Zeitüberschreitung und verspäteter Antwort blieb die zweite Vorschau erhalten.

- `57ffc77fc1f381639237d909c00dff3814d21a9f` · Paket-SHA-256 `b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5`

**REG-PREVIEW-02** Kontrollierte direkte Online-Vorschau. Schliessen, Stillstand und zu grosse Antwort beendet, temporäre Kopie entfernt. Späte Antwort änderte die nächste Vorschau nicht. Ergänzende Komponententests für Gesamtzeitlimit und belegte Miniaturplätze.

- `57ffc77fc1f381639237d909c00dff3814d21a9f` · Paket-SHA-256 `b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5`

**REG-THUMB-01** BMP bei gleicher Grösse und Schreibzeit atomar ersetzt und anschliessend am selben Inode überschrieben. Separater Lauf mit absichtlich später Dekodierung bestätigte die aktuelle Miniatur beim Scrollen und unveränderte Nachbardatei.

- `49b4433af2a354c6628621197df1388900272811` · Paket-SHA-256 `9cf4e63376c677930dd158d1bdd413e853a1882df676be62e2e57aedb928f2db`

**REG-THUMB-04** Private Samba-Freigabe über GVFS. Nach einer Zeitänderung erschien die neue Miniatur automatisch. Bei geändertem Umfang konnte der zweite Bereich lokal weiterarbeiten. Ein Ordnerwechsel überstand die verspätete Antwort.

- `a125b8c567229cfc1e2b3cb9e6b9b44537ee7134` · Paket-SHA-256 `44b8f8108c67ee8da06200648e3f0b4c996e13974e5e33ee42728780d1a372f0`
- `49b4433af2a354c6628621197df1388900272811` · Paket-SHA-256 `9cf4e63376c677930dd158d1bdd413e853a1882df676be62e2e57aedb928f2db`

**REG-THUMB-05** Private Samba-Freigabe über GVFS. Nach gleich grossem Überschreiben mit identischer Kennung und Zeit zeigte der erste sichtbare Treffer beim Wiederöffnen die neuen Bytes. Nachbarbild blieb korrekt. Innerhalb der Liste kein erneuter Abruf.

- `d30c706b7a5bcfa9579ff0253b076c5e373fc454` · Paket-SHA-256 `c55b0ae5552dea7ae6d86915b47f1bd4fa9d2f71a86ca28a85eeed1e0ac0dd0c`

## SMB-Wiederanlauf ohne Schreibcache

**REG-NAS-25 bestanden.** Das ausgepackte Linux-Paket `5a85040`
kopierte eine 24-MiB-Testdatei auf eine private Samba-Freigabe. Der
Mount-Typ war `fuse.rclone`. rclone 1.76.1 lief vor dem Abbruch und
nach dem erneuten Einhängen ausdrücklich mit `--vfs-cache-mode off`.
Die Mounts lagen in einem privaten Linux-Namespace ohne sudo.

Bei 4 190 208 geschriebenen Bytes wurde der Test-Mount unterbrochen.
Der Auftrag blieb blockiert und die Oberfläche zugänglich. Nach dem
normalen App-Neustart meldete «Fortsetzen», dass die Einbindung fehlte.
Der leere Mountpunkt und die Teilkopie auf der Freigabe blieben
unverändert. Nach Wiederverbindung schloss derselbe Auftrag ab.
Ein einzelner Historieneintrag und die identische SHA-256 von Quelle
und Zieldatei wurden geprüft. Die unmarkierte Kontrolldatei blieb erhalten.

- Paket-SHA-256 `1853b1e037fee0adefe567350230bb247e3d15b9b8612b01f9ff0bf9973d3001`
- Datei-SHA-256 `5b1f799a8f78c747523aa702c2fc79193245a0f1c9139c1e3ae0fa6f9097ddea`

[Maschinenlesbarer Paketnachweis](linux-nachweise-2026-12-28/reg-nas-25.json)

## Geschlossener Schreibzugriff

Der rclone-Mitschnitt des früheren REG-NAS-25-Laufs nennt EBADF
im Schreibzugriff auf die Teilkopie.
In [rclone v1.76.1](https://github.com/rclone/rclone/blob/v1.76.1/vfs/write.go#L138-L142)
entspricht diese Meldung einem bereits geschlossenen Handle. Der Auslöser ist
aus dem Protokoll nicht ersichtlich.

Linux versucht den Schreibvorgang bei diesem Fehler höchstens einmal erneut.
Das gilt für den Neustart einer unvollständigen rclone-Teilkopie mit gespeichertem
Zwischenstand. Die Einbindung muss noch dieselbe sein. Der normale Abgleich
von Quelle und vorhandenen Teilbytes erfolgt erneut. Bei Pause, getrennter
Einbindung oder vollständiger Länge nach einem Schreibfehler gibt es keinen
automatischen Neuversuch. Verschiebungen sind ausgenommen.

Quellstand `37bdaaf702a181dceeace84e99b9c79205a3a287`, GitHub `a84e7b9be2cb0d5a7d08f05826383cfc3b86cf9c` mit identischem
Dateibaum. Linux x86_64, SHA-256 `cfad869d87b8cbee88f35b4a389b5d50d5b38e1fae004e0bb86de6c574b720a7`.

- Drei von fünf neuen Testvarianten scheiterten zuvor. Nach der Korrektur
  bestanden sechs neue Varianten und ein betroffener bestehender Test.
  Darunter sind die einmalige und die anhaltende Störung, Trennung, Pause,
  lokales Ziel und Fehler nach dem letzten Byte.
- Paketstart und Registrierung im privaten Profil geprüft. Im X11-Fenster
  mit eingebetteten Paketmodulen wurden Einbindung und Schreibfehler simuliert.
  Nach der ersten Pause blieb 1 MiB gespeichert. Nach zwei fehlgeschlagenen
  Schreibversuchen blieb die Karte gesperrt, ohne veröffentlichtes Ziel oder
  erfolgreichen Historieneintrag. Die deutsche Meldung und die Texte aller
  20 Sprachen enthielten keinen rohen Systemfehler. Manuelles Fortsetzen nach
  Ende der Störung ergab dieselbe ID und einen Eintrag. Quelle und Ziel hatten
  jeweils SHA-256 `b51dcfaa08856bd5003cd62393fc957ff49fccd60dfa161ff1429dec3465ce4e`.
- Noch erforderlich ist ein nativer Linux-Lauf mit erlaubtem FUSE-Mount
  und privater Samba-Freigabe bei deaktiviertem rclone-Schreibcache.
  Die aktuelle Umgebung hat NoNewPrivs=1 und keine effektiven Capabilities.

## SMB und Abschlussprüfung

Frühere Ubuntu-Paketläufe mit privatem Samba auf demselben Rechner.
Kein physisches NAS und kein neuer FUSE-Mount. REG-NAS-22 kombiniert
den SMB-Nachweis mit einem zusätzlichen lokalen Test bei der Belegerstellung.
Im privaten X11-Fenster hielten wir die Verzeichnisauflistung der eingebetteten
Paketmodule während der Fingerabdruckberechnung an. Der zweite Dateibereich
öffnete einen unabhängigen Ordner mit Markierungsdatei. Der neue automatisierte
Test `test_receipt_folder_wait_keeps_reservation_and_other_pane_available`
hält denselben Schritt am Eingang zur Ordnerprüfung an. Er bestand separat.

**REG-NAS-03** (`9657d36c`) 64 MiB auf privates Samba über rclone-FUSE. Abbruch nach 4 190 208 Byte bei Kopie und Ersetzen. Nach Neustart und Offline-Abbruch bereinigte derselbe Auftrag bei Wiederverbindung den Teilstand. Original und Kontrolle unverändert, kein Erfolgseintrag. Im verbundenen Fall verschwand der Arbeitsordner automatisch.

**REG-NAS-04** (`9657d36c`) Isolierte GVFS-Sitzung. Lokale Textvorschau nach 2,415 s bei wartender SMB-Verbindung. Endgültiger Fehler im Dialog. Zwei Verbindungsversuche zur gültigen Freigabe ergaben eine Einbindung.

**REG-NAS-22** (`746d0571`) SMB-Kopie und Pause aus REG-NAS-27. Ergänzender lokaler Qt-Pakettest während der Abschlussprüfung. Beide Kartenansichten zeigten den Zielordner Ordner-日本語. Die Reservierung sperrte konkurrierendes Schreiben. Navigation im anderen Bereich funktionierte. Erst nach Freigabe entstand ein Eintrag. Beide Dateipaare per SHA-256 bestätigt.

**REG-NAS-24** (`ac4e6cfd`) Zwei wartende SMB-Dateisystemabfragen über Gio und stat am GVFS-Pfad. Währenddessen links 41 Byte und rechts 5 Byte nach Aktualisierung. Drei Prüfsummen gesichert und Samba wieder verfügbar.

**REG-NAS-25** (`9657d36c`) SMB-Abbruch nach rund 4 MiB. Wiederverbindungshinweis und GUI verfügbar. Ohne Freigabe blieb der lokale Pfad mit und ohne Zwischenstand leer. Nach Rückkehr je eine Historie mit derselben ID und identischer SHA-256. Variante mit Zwischenstand nur mit Schreibcache bestätigt. Zusatzlauf mit rclone-VFS-Cache off scheiterte beim Fortsetzen mit EBADF. Der [spätere Nachtest ohne Schreibcache](#smb-wiederanlauf-ohne-schreibcache) bestand. Aus dem alten Mitschnitt geht der genaue Auslöser für das geschlossene Handle nicht hervor.

**REG-NAS-27** (`7589de85`) Privater Samba-Mount mit angehaltener Zielordnerprüfung. Kompakte und erweiterte Karte zeigten Seite und Ordner. Wartezeit 0, 1, 2 Sekunden auch während der Pause-Anforderung. Nach Freigabe pausiert, nach Neustart neuer Zähler bei null. Eine Historie, beide Dateien und Kontrolle per SHA-256 bestätigt.

| Quellstand | Paket-SHA-256 |
|---|---|
| `9657d36c001b515ffbe5d12ae5f94d9f126d74a1` | `f017018f46efbabfd629891cb8169dd0cdc488447d70544647518a6eac3b48b9` |
| `ac4e6cfdd5c56066d2fb6866a4393772c3b3fd3d` | `592a53d65aa1c0746bb4781f873394fecd75bcfe9b86b1e2744be3f70d7da825` |
| `7589de85a75b14967f75c3299bf8e14d74ccc4ad` | `9669bb737c39467a559eea0f0c0f13192a18c9f9bede7f73989e28fe5b299cb3` |
| `746d0571d085a342b1b93850ec58edfbf0b5862a` | `111411534ff73071804ee11c35a2b81922aae4c14a9f48ad302347d883c62328` |

## Ordnergrössen und Cloud-Abschlüsse

Zuordnung früherer Ubuntu-Läufe zu den Linux-Kriterien in
[cross-platform-regressions.md](cross-platform-regressions.md). Ergänzende
[Nachweise zu Build 723](abnahme-723/linux-regressionen-16.md) mit
[Messwerten](abnahme-723/linux-regressionen-16.json). Kein neuer App-Lauf.
Die Kennung A steht für das Paket 74a2afc6, B für 83dce09d. Bei den
Quelltests zu 085 und 136 dient die Prüfsumme von B nur zur Zuordnung.

**REG-XP-007** (d6a83b8b) Lokale Verknüpfung und synthetische Dropbox-Liste über FUSE. Vor dem Klick keine Abfrage des gewählten Unterbaums. Je 7 Byte aus einer Datei, kein Unterordner, kein Zugriff auf das Verknüpfungsziel.

**REG-XP-028** (74a2afc6, d6a83b8b) Google Drive live mit echter Ordnerverknüpfung. 99 Byte aus zwei Dateien und zwei Unterordnern, 255 Byte am Linkziel ausgeschlossen. Separater Paketlauf mit verweigertem Lesezugriff ergab ein Teilresultat von 40 Byte und genau einen Fehler. Nach gespeicherter Inhaltsprüfung endete der Starter des Live-Laufs mit Status 1 und einer X11-Meldung. Die Ursache blieb offen.

**REG-XP-085 (Teilnachweis)** (83dce09d) NTFS-Testabbild im Quelltest. Alle
200 Datei-IDs stimmten ohne weitere Metadatenabfragen im Indexpfad. Die zwei
Einzelbelege des Ubuntu-Pakets `17a0822ce2c5106a710cb71dd1290abbc7e2c83a`
sind wieder verifiziert. Bei beschreibbarer und schreibgeschützter Einbindung
stimmten je 201 Zeilen mit dem unabhängigen Vergleich von Namen, Metadaten
und IDs überein. Unicode- und Gross-/Kleinschreibungsvarianten blieben
unterscheidbar. Die frühere Prüfung nutzte ntfs-3g 2022.10.3 über FUSE
(`fuseblk`). Die Belege wurden von Elements schreibgeschützt gelesen.
Eine separate Namensliste ohne Metadaten fehlt in der Linux-Oberfläche.

| Artefakt | SHA-256 |
| --- | --- |
| Ubuntu-Paket | `26e031d0824aced4cb572fff21381dda099a9f8e13d8527737c655f461f03f37` |
| Einzelbeleg beschreibbare Einbindung | `f3b41a55567529da8bf9f0e9a27afc7f94deadfa6e52b2343cbd86338eee36ad` |
| Einzelbeleg schreibgeschützte Einbindung | `161ef4b1a6e6d3e3ced81c39cf2019228e6725d6058afd75057e6ae835cf0940` |

**REG-XP-091** (650862b8) OneDrive-Adapter über privates FUSE. Eine Datei mit 5 Byte, keine Unterordner und genau ein Fehler für den gelöschten Eintrag. Weder Linkziel noch gelöschter Ordner wurden abgefragt.

**REG-XP-135** (eea75a36) OneDrive live, privates 8-MiB-Profil. SQLITE_FULL vor Abschluss, Auftragsindex unverändert. Ein Block für die Profilsperre freigegeben. Speichern stellte dieselbe pausierte ID mit reserviertem Ziel wieder her. Erst Fortsetzen schloss einmal ab. Zieldatei und Identität blieben erhalten.

**REG-XP-136** (eea75a36, 83dce09d) OneDrive live mit zwei fehlgeschlagenen Schreibversuchen für die Historie. Nach doppeltem Fortsetzen genau ein Abschluss und ein Eintrag. Identität, Grösse, Zeit und Inhalt beim Anbieter unverändert. Ergänzender Quelltest nach gespeichertem Dateiziel mit nur einer Veröffentlichung. Linux schreibt die Abschlusskarte nach der Historie.

**REG-XP-146** (0339e508, 74a2afc6) iCloud live ohne ETag. Nach Ordnerwechsel weiter Rot, nach Austausch Blau trotz gleicher Zeit und Länge von 27 812 Byte. Im FUSE-Adapter blieb der zweite Abruf derselben Revision ohne Nutzdatenabruf. Neue Revision und beide Listen ohne Revision luden die Bytes jeweils neu.

**REG-XP-155** (83dce09d) Kontrollierte Apple-Antworten über privaten Socket. HTTP 413 mit QUOTA_EXCEEDED, gewöhnliches 413 und HTTP 429 ergaben drei unterschiedliche Historientexte ohne Rohdaten. Kein Live-Überlauf. Ohne eindeutige HTTP-Information bleibt bei EIO der allgemeine Hinweis.

| Quellstand | Paket-SHA-256 |
|---|---|
| `d6a83b8b275b9404b7ada59cf56a5f7479d69822` | `f8d49c6346cbb6bcc8766d8fee143864bb629b7104a8c9b6528db9718e18bb9f` |
| `74a2afc6f03dec3a1047ea41b618d1db2f182867` | `0ae95ef794f773695d4f16b21d2624ce3faefef857b6897e6b8965ebf449ceeb` |
| `83dce09db14738b0226ea04058a4f3149497778b` | `c262b617503ea578fdc4db42a66b49ecdac9abf2f2b5f2f703606686ac6d821d` |
| `650862b8a390044b6e7a1bad66e379cd8fce2370` | `deaaf7ab85ff932fafe4d1b091e6f8e43061c36e29b0084201788f0db8a39f68` |
| `eea75a36f8b4159cd039b929b8029a84b3f25d81` | `7852f9dd0e39d0fe99d86800258950086435f52d3d7ec758ef679978e8621b20` |
| `0339e508075570cf0d8ec6e09706c5b04c4737bf` | `3281128a4e621e0cad43ba5fd2686c77ed9ee29301389c6302fc5bf195ec06f4` |

## Ablauf nach dem letzten Versuch

REG-CLOUD-41, zusätzlicher Grenzfall. Nach dem dritten automatischen
Wiederholungsversuch endete der Countdown auch dann, wenn die Ersatzliste
noch gültig war. Damit fehlte der spätere Ablauf. Ein eigener Timer leert jetzt
Dateiliste und Ordnerbaum am Ablaufdatum ohne weiteren Abruf. Neue Abrufe
entwerten den alten Timer. Ablaufmeldung, Hinweis zur letzten Liste und
Countdown sind in 20 Sprachen hinterlegt. Sprachdateien auf Konsistenz geprüft.

- Drei neue Qt-Fälle vor der Korrektur fehlgeschlagen, danach alle bestanden.
  Testuhr mit 300 Sekunden für Ersatzliste, beibehaltene Liste bei Fehler
  und erneuten erfolgreichen Abruf. Zwei betroffene bestehende Tests bestanden.
- Linux x86_64, Quellstand `746d0571d085a342b1b93850ec58edfbf0b5862a`,
  GitHub `034e7dc8f167aa09e2067defb2e234830334e211` mit identischem Dateibaum.
  Archiv-SHA-256 `111411534ff73071804ee11c35a2b81922aae4c14a9f48ad302347d883c62328`, Startprüfung bestanden.
- Eingebettete Paketmodule in privater X11-Sitzung mit simulierter
  OneDrive-Liste und echtem Qt-Timer bei 1366 × 768. Restfrist 1,2 Sekunden.
  42 ms nach Ablauf waren Liste und Unterordner leer, die französische
  Meldung und die manuelle Aktion sichtbar. Keine weitere Anfrage.
  Frisch geladene Liste und Unterordner überstanden den alten Termin.
  Kein neuer Live-Zugriff, keine systemweite Installation.

## REG-XP-087

Die folgenden früheren Ubuntu-Belege ergänzen sich. Die beiden ersten
belegen nur den Upload und die Statusanzeige. Der dritte ergänzt die Rücknahme.

- F5 von lokal auf Dropbox mit Schreibcache. Nach 3,897 s zeigte die kompakte
  Karte die unbestätigte Synchronisierung. Anbieterinhalt nach 23,086 s
  unabhängig per SHA-256 bestätigt. Nach Neustart dieselbe ID und ein
  Historieneintrag. `75d60653318d5599b570d36f626968e06fc9bc56`, Paket-SHA-256 `699ab2a83a03480d57460566e4f6cec0599d1aac3914a5fa8b7b7abeecd023ad`.
- Direkte Dropbox-Quelle auf externen Dropbox-Mount. Abschluss nach 4,904 s
  mit Warnung. Anbieterinhalt nach 30,948 s bestätigt. Ziel vor Neustart
  ausgehängt. Warnung, ID, Quelle und Ziel erhalten.
  `6a9b2c17fabd3da1e5f0e17181af47847b0131c5`, Paket-SHA-256 `c814c3a4ba93bdc9068ef77dc9c863e0c1fc11faf7d2562c4ab3b9aa17da1dd5`.
- [Ubuntu-Nachtest B](abnahme-723/linux-regressionen-16.json) mit privatem FUSE.
  Nach Aushängen und Neustart blieb Rückgängig auf einem anderen Datenträger
  bei gleichen Bytes und gleichem Änderungszeitpunkt gesperrt.
  `83dce09db14738b0226ea04058a4f3149497778b`, Paket-SHA-256 `c262b617503ea578fdc4db42a66b49ecdac9abf2f2b5f2f703606686ac6d821d`.

Damit ist die Linux-Funktion belegt. Der Google-Drive-NFS-Lauf der Mac-Referenz
und das frühere Aushängen in REG-XP-088 sind dadurch nicht für Linux nachgewiesen.

## Cloud-Freigaben und Dateilisten

Frühere Ubuntu-Läufe, den jeweiligen Quellständen zugeordnet. Die Archivprüfsumme bezeichnet bei Quelltests das begleitende Paket. Keine erneuten Anbieterzugriffe.

**REG-CLOUD-30** OneDrive, sieben simulierte Graph-Antwortfolgen. 403 und 429 unterschieden, bei Verbindungsabbruch, 503 oder unklarer Bestätigung Warnung. Nur bestätigten Link öffnen und kopieren.

`00bdae53d5c34f1d38f9400b4eda52fde452f871` · Paket-SHA-256 `0a490465a2848622c9c61e4db4f4329caa94bd1be539f5297e6c0bc95e0a821f`

**REG-CLOUD-32** Qt-Assistent mit simuliertem OneDrive. Ablehnung und Ablauf über beide Fehlerwege unterschieden. Verspätete Antwort verworfen, nur neu bestätigtes Konto gespeichert. Quelltest, Paket separat auf Start geprüft.

`ac4e6cfdd5c56066d2fb6866a4393772c3b3fd3d` · Paket-SHA-256 `592a53d65aa1c0746bb4781f873394fecd75bcfe9b86b1e2744be3f70d7da825`

**REG-CLOUD-33** Dropbox live mit FUSE und 24 s Schreibverzögerung. Upload nach 3,355 s noch offen. Neustart erhielt ID, Warnung und Historie. Vorzeitiges Rückgängig beliess Kopie und Historie. Anbieterkopie per SHA-256 bestätigt. Lokale Rücknahme erfolgreich. SHA-256 der Testdatei `6e0a2a009e35f4904a4e99c74ad1f3b5ab14df0c4da83bf39bab573c97003acd`.

`49b4433af2a354c6628621197df1388900272811` · Paket-SHA-256 `9cf4e63376c677930dd158d1bdd413e853a1882df676be62e2e57aedb928f2db`

**REG-CLOUD-34** Privates FUSE mit simuliertem OneDrive. Nach 503 datierte Liste mit Grund und Countdown. Zweimal Aktualisieren ohne Zusatzanfrage, danach ein automatischer Abruf. Nach Verlassen bei 429 für 21 s keine Anfrage, beim Wiederöffnen genau eine.

`fa2ce1b96353b89dfe954d3d55b4321be15e0e67` · Paket-SHA-256 `c30f8677ef428c430df7f6fd0fe01a024dfc742d47f68af58490a50107c13d6b`

**REG-CLOUD-35** Dropbox, acht simulierte Abläufe. 401 und 429 unterschieden. Abbruch nach Versand, Timeout, Verbindungsverlust und 503 mit Warnung. Linkaktionen erst bei Erfolg.

`fbd2a31aada434b9b3f3c9bac55d4386d7ebb72b` · Paket-SHA-256 `181f648ae1fb93fa5e99d6632b614244ef6f76f2f4d9194682c2411e29dfcc3d`

**REG-CLOUD-41** Qt-Quelltest mit Testuhr und simuliertem Anbieter. Vor 300 s datierte Liste, danach keine alten Einträge während der Wiederholungen oder nach deren Ende. Ergänzender Paketbeleg für 503 und 429 bei gültigem Cache.

`ae88a21e3ca75fd5ed9ff4d5368d43aa8973013c` · Paket-SHA-256 `3629c33b37a374e6cc6bb2b6cef1d42a071850603735876c03a9e26f44713822`

**REG-CLOUD-46** Google Drive live mit eigenem nativem Dokument. Zweite Metadatenantwort angehalten. Beide Auswahlen vor dem Umbenennen stabil, erst nach vier Metadatenabfragen eine Liste. Identität und Inhalt erhalten, beide Bereiche aktualisiert.

`77a85294fc896bbc51455911fde7facae4b00db1` · Paket-SHA-256 `894a290dcdce4c9ec0900c8e16211e89e2a268752ddad198870025793a916a8e`

## Profilstart und Warteschlange

REG-QUEUE-03, Linux x86_64 0.3.25rc15, GitHub 8309f2da8fad26d767f5277d055ac8f0b3de1af4,
lokaler Build 436e0be2e5b3822940a68c39267da796c7e3bdf3, Paket SHA-256 0381f270d7360e944ee5a49bad37620a20e4ac275b3d66bed9bd3235ffaf64f1.

Das Vorgängerpaket 1df8cacb beendete sich bei einem schreibgeschützten
Testprofil vor der Sitzungssperre mit Exitcode 1 und einer Terminalmeldung.
Die neue ausführbare Datei zeigte im isolierten X11-Desktop den deutschen
Hinweis auf Speicherplatz und Schreibrechte. Nach Wiederherstellung des
Schreibzugriffs allein für das temporäre Testprofil und Klick auf «Speichern
erneut versuchen» entsprach die Prozess-ID der Sitzungssperre dem ursprünglichen
Prozess. Die Dateiliste zeigte die Kontrollprobe. Regulärer Abschluss mit
Exitcode 0, Sperre entfernt, Sprache erhalten. Kontroll-SHA-256
0fcd568a5cb9bdb4677b69354b11ee415af8f784519cff3da49a26f84eaee7f2.

Fünf Qt-Tests bestanden. Zweimal simulierter ENOSPC beim Anlegen des Profilordners
mit anschliessendem Erfolg, Abbruch, unbeaufsichtigter Start sowie bestätigte und
abgelehnte Übergabe bei vorhandener Sperre. Keine doppelte Übergabe. Katalog und
Hinweis für 20 Sprachen geprüft. Vor Anlegen der Sperre wurde kein echtes
Dateisystem gefüllt.

**Übernommene Paketbelege mit echtem Platzmangel nach Anlegen der Sperre**
aus 73c3ac86b43ed548d66952cfccb4dbeb8ad5d0c1, Paket SHA-256 7336c3484204c264624dce60065f77f29a868c72d3ac3b8c59da0e2c2f985331.

- REG-QUEUE-03-profile-enospc-resume/acceptance.json belegt den erneuten
  Versuch bei weiterhin vollem isoliertem 8-MiB-Profil. Nach Speicherfreigabe
  blieb der Auftrag pausiert und schloss erst nach Fortsetzen einmal ab.
- REG-QUEUE-03-live-onedrive-profile-enospc-verified/acceptance.json bestätigt
  dieselben beiden pausierten Aufträge nach der Wiederherstellung. Je ein
  Historieneintrag nach explizitem Fortsetzen. Kontrollobjekte und Anbieter-IDs
  unverändert. OneDrive-Ziel SHA-256 ba112fba7f10df9f562c45365d70316b15fc01ba779095ef3a5b4c8fe6e09e24,
  lokales Ziel SHA-256 a8c1841dc82085f7ff572f9259faa2aa318034704dfdb26dee5da1a6d599baeb.

## Zeit und Konflikte in der Historie

**REG-HISTORY-01** Paket df710a7f2e22fd8b73242c8e2a6054262d58f2ff,
SHA-256 803c77f672647a8d88cca155ff1bd0ca60b896ae9af5c8640a912b109422f636.
Ubuntu-Bericht, register-history-01.py und [historisches Register](abnahme-723/linux-300.csv)
bestätigen erfolgreiche Kopie, Uhrzeit, Einzelaktion und deutschen Konflikthinweis
nach Bearbeitung der Kopie. Nach Neustart und Sprachwechsel blieb derselbe
Eintrag mit gleicher Uhrzeit, englischem Hinweis und Undo sichtbar. Die
Originalbilder von reg-history-01 auf Elements waren beim Abgleich nicht zugänglich.

**REG-HISTORY-02** Paket a1552a314be7d83381cecb321282da6b4d62ec4e, SHA-256 314413cabd41bc7fd2d30563984de61752c8f3668116f1b39ed6c16f0880b985.
Vier lokale exFAT-Protokolle aus hist02-copy2, hist02-copy-footer,
hist02-move1 und hist02-move-footer abgeglichen. Ein geändertes Byte bei
gleicher Länge und Änderungszeit und ein neu belegter Quellname führten
zu den getrennten Ursachen undo_target_changed und undo_source_occupied.
Die Statuszeile und der wieder geöffnete Verlauf zeigten den jeweiligen
Konflikt. Nach Bereinigung gelang die Rücknahme. Originale, neue Inhalte und
Kontrolle wurden byteweise geprüft. Keine Wiederholung der Datenträgertests.

## Google Drive vor dem Speichern

REG-XP-108, Linux x86_64 0.3.25rc15, GitHub acaba0f8e86e7ff6d1d1d7ffd78c872a28d3bad7,
lokaler Build 1df8cacb74890b9f7ca7073c73f61f16d4233ad8. SHA-256 817a816e61808523e1f0c2b0e4c5d275ffef2d35ed24556e98cf89bc9970dd46.

Bisher konnte die App eine neue Verbindung unmittelbar nach der Browserantwort
als gespeichert melden, obwohl der erste Abruf noch ausstand. Der Dialog prüft
jetzt die oberste Ebene ohne rekursive Abfrage. Auch eine leere Liste ist gültig.
Beim Google-Anfragelimit wartet die Schaltfläche 60 Sekunden. Nach der Wartezeit
prüft die App denselben autorisierten Entwurf. Das separate Limit für neue
Browseranmeldungen vor Erteilung einer Freigabe kann dieser Ablauf nicht aufheben.

Vier Qt-Varianten von test_drive_first_listing_precedes_account_publication
schlugen vorher fehl und bestanden nach der Änderung. Erstabruf erfolgreich,
Wiederholen nach Limit, Abbrechen und erneuter Speicherungsversuch bei gesperrtem
Schlüsselbund. In diesen Tests wurde das Fristende vorgezogen. Drei weitere
Tests für den Wechsel über Verbindungen, die gemeinsame Google-Anmeldung und
die Abfragebegrenzung bestanden. Der neue Hinweis ist für 20 Sprachen geprüft.

Im isolierten X11-Fenster mit Qt-Modulen aus dem geprüften Paket, 1366×768,
Französisch, wurde die volle Frist abgewartet. Der Standardweg beantwortete
die Rückfragen für gemeinsamen Client und lokalen Browser automatisch.
Die simulierte OAuth-Rückgabe führte zum ersten Listenabruf. HTTP 403 mit
Anfragelimit zeigte den Hinweis direkt im Dialog. Während der Wartezeit
kein neuer gespeicherter Ort. Freigabe nach 60,366 Sekunden. Ein Klick,
zwei Listenabrufe insgesamt, derselbe Entwurf einschliesslich Dateihash.
Einmal im simulierten Schlüsselbund gespeichert, einmal zum Öffnen übergeben
und in der Liste ausgewählt. Die bestehende Konfiguration blieb bytegleich.

Browserantwort, Anbieter, Schlüsselbund und Einbindung wurden simuliert.
Der Paketstart wurde separat geprüft. Dieses Testpaket enthält keine
Herausgeberregistrierung. Die frühere Live-Anmeldung aus AUTH-01 mit eigener
QA-Registrierung belegt den neuen Standardweg nicht. Live-Erstanmeldung,
Anbieterliste und Wiederöffnen nach Prozessneustart bleiben für diesen Stand offen.

## FTP, OneDrive, SMB und Freigaben

Sieben bereits dokumentierte Ubuntu-Ergebnisse aus dem Dezember wurden
mit den Anforderungen in cross-platform-regressions.md abgeglichen. Alle fünf
Paketstände liegen in der Linux-Entwicklungshistorie. Die Wertung bezieht sich
auf die genannten Stände. Die 191 Hauptfälle bleiben unverändert.

| REG-XP | Linux-Commit | Paket SHA-256 laut Testbericht |
| --- | --- | --- |
| 102, 103 | c99220be692a4846b5bcab7e228f3e0cc99c4ab3 | 89264085d5f31bc766bc88e30de01346a0a72597df8bbb09e1a97bc4406775b0 |
| 105 | e5ad6f3a3c0ff2e8e82cd87b7f5a78515d42fb0f | a076815cc58ad7644629003dc8bd8de4250c93c32be92315a1aeb3a0e32c16da |
| 106, 107 | 10f852eb767ee34af3a141b1fbf0e9690ca7bb08 | 0fc18e8e12d0a34eb7d8e61947c7f246a5556dc57e28e1ebd3a0f36f9ac4afa3 |
| 109 | 4baa9eea977e80acddb539280dda19030f05f84c | b23460ac8fbb644176d257c80c21a18cf56cbbcaad2429cbb3d5e54ec5bed4f8 |
| 111 | 36a65b54736289391a365a55ffad94c3ec5d340e | b337eac16892137774db4040582d9f9fb74737edb748f20a78ac2f98735babf7 |

Für 105 bis 107 lagen die lokalen Einzelprotokolle xp105-verified, xp106 und xp107
vor. Paket-SHA und Commit stimmen mit dem jeweiligen Bericht überein.

- **105** Zwei Samba-Freigaben mit unterschiedlicher Beachtung der Schreibweise.
  Prüfung-Äz.txt → prüfung-äz.txt behielt Server-ID und Inhalte. Rückgängig nach
  Neustart stellte die Schreibweise wieder her. Ein anderes belegtes Ziel blieb erhalten.
- **106** Einfügen im Umbenennen-Dialog per X11-Zwischenablage funktionierte.
  Escape verwarf den zweiten eingefügten Namen. Beide Freigaben blieben lesbar.
- **107** Das Paket verweigerte den belegten Namen und bestätigte den freien.
  Nach Neustart stellte Strg+Z die Quelle wieder her. Zusätzlich bestätigt
  [der Nachtest auf dem physischen NAS](abnahme-723/linux-regressionen-16.json)
  bei e171a5f einen Konflikt während des Wartens. Alle vier Prüfsummen blieben
  gleich. Kein Ausweichname und kein Historieneintrag. Dieser Teil lief an der
  Linux-Dateifunktion.

Für die übrigen vier Einträge sind die damaligen Ubuntu-Berichte, Prüfskripte
und das [Abnahmeregister](abnahme-723/linux-300.csv) die Grundlage. Die auf
Elements abgelegten Rohdaten waren beim Abgleich nicht verfügbar. Ihre Prüfsummen
wurden nicht erneut berechnet.

- **102** xp102-ftp-selection mit drei Dateien auf eigenem FTP-Server. Auswahl
  im geöffneten Menü und Einzelauswahl der zuvor unmarkierten Datei bestätigt.
  Name, FTP-Pfad und Grösse korrekt, Historie leer, unabhängige SHA-256 unverändert.
  Der Nachweis betrifft FTP. Keine Übertragung der Mac-Ergebnisse für SFTP oder FTPS.
- **103** xp103-onedrive-history am direkten OneDrive-Ort. Der vorherige Stand
  hatte die Rücknahme wegen abweichender FUSE-Attribute abgelehnt. Nach der
  Korrektur blieb die Anbieter-ID des älteren leeren Ordners bei der Rücknahme
  erhalten. Der jüngere Ordner mit neu hinzugefügter Datei blieb einschliesslich
  beider IDs und der Kontrollbytes erhalten.
- **109** xp109-authenticated-mount-f5 und xp109-current-dropbox-cache-observed.
  Direkte SMB-Kopie mit Testanmeldung und einem Historieneintrag, ohne Warnung.
  Gastfreigabe separat wegen fehlender Schreibrechte blockiert. Die Dropbox-Datei
  lag zunächst nur im Cache. Der unabhängige Abruf bestätigte später die Zielbytes.
- **111** xp111-de, xp111-fr und xp111-ja mit simuliertem Dropbox-Ordner.
  «QA 100% %@» erschien unverändert neben dem lokalisierten Hinweis auf die
  Freigabe des Ordnerinhalts. Beim Abbruch nur Metadatenabrufe, kein Auftrag,
  kein Link in der Zwischenablage.

## PROP-08

Linux x86_64 0.3.25rc15, lokaler Build 9781c719143062ac40bffa6e34c4ef26b25b6045,
GitHub a1f27fde59371c5ee6b59d80b58507e42c4b11d4, Paket SHA-256 84a795e2dfdec5fe10d314b0ddcb10912f358e26b5c1bacd818d04f1635b0d50.

Bei einem Lesefehler und in der Ordnergrössenberechnung erschien der ungefilterte
Diagnosetext des Hilfsprogramms. Drei neue Qt-Prüfungen schlugen vor der Korrektur
fehl und bestanden danach. Die App nennt den ausgewählten Eintrag, zeigt einen
Handlungshinweis und behält bekannte Anbietermeldungen bei. Die zusätzliche
Online-Prüfung bestätigte sichtbaren OneDrive-Pfad, Netzwerkausfall, verweigerten
Zugriff und Zertifikatshinweis mit simulierten Antworten. Ausserdem bestanden
21 betroffene Klassifikationstests. Der Katalogvergleich und die Laufzeitwerte
für properties_read_failed und history_error_quota decken alle 20 Sprachen ab.

Der Paketstart wurde geprüft. Mit den Qt-Modulen des Pakets unter isoliertem
X11 wurden Verbindungsfehler, EACCES und EDQUOT bei der Metadatenabfrage
synthetisch ausgelöst. Französisch, hell und dunkel, jeweils 1366×768 und
1920×1080 bei 100, 150 und 200 %. In allen 36 Kombinationen waren Pfad und
übersetzte Meldung vorhanden, der Diagnosemarker fehlte und die Schaltfläche
zum Schliessen war erreichbar. Die SHA-256 der Testdatei blieb gleich.

Frühere Übertragungsbelege aus den jeweiligen acceptance.json, separat ausgewertet

- prop08-physical-smb-{dark,light}-action, ebcc9bd30924892df3c75e253aa6a7e788c8f249 · SHA-256 540698bdaab8a4ae021ed62e8c1f109fe2aed49d4e584eeef44212435f7b89ec.
  Physisches NAS, Zugriffsfehler, Vorgang und Pfade, nächster Schritt, keine
  geheimen Diagnosefelder. Gleicher Auftrag fortgesetzt und unabhängig nachgelesen.
- PROP-08-current-dropbox-offline-{dark,light}, ba054370efff9ec22d647910036440dcee034702 · SHA-256 b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588.
  Echte Dropbox über unterbrochenen Testtunnel. Fehlermeldung, Quelle, Ziel und
  Fortsetzen sichtbar, keine Tokenmarker. Eine Kopie, Quelle unverändert.
- PROP-08-gui-quota-final, a1904f984e0040a5a93756ca57ed2ec621e19970 · SHA-256 93c283808ca6f6ac126376d4d1f98980ed50ca41d5f7b84c8140dd4f7228086d.
  Simuliertes Speicherlimit, textlicher Stopp und Fortsetzen in beiden Farbschemata.
  Identischer Zielhash nach Fortsetzung.
- prop08-*-click, fb96c9324c6459566d2f9b2b45215231e6747101 · SHA-256 7cb16daaab37404685cbcf369bc2c397e23651f9902f69bee0552bccebc0610b.
  Zwölf Anzeigevarianten mit Berechtigungsfehler. Details und Kopieren der Details
  geprüft, keine Testmarker, jeweils derselbe Auftrag mit 37 Dateien und vier Ordnern.

## PROP-01 und REG-XP-027

Bestehende Paketbelege ohne Wiederholung. Die sechs Anzeigevarianten verteilen
sich auf SMB und lokale Dateien. Kein Anspruch auf alle Kombinationen pro Anbieter.

- prop01-smb-context-1366 und prop01-smb-context-1920-200,
  d6e01c2ce08794965231d1485ccc3648023b35cb · SHA-256 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19.
  Jeweils andere Zeile markiert und Eigenschaften am Ziel per Kontextmenü geöffnet.
  Drei Messungen einschliesslich Änderung und Ersatz stimmten mit GIO überein.
- PROP-01-display-*-input und PROP-01-display-1920x1080-1-gui,
  ba054370efff9ec22d647910036440dcee034702 · SHA-256 b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588.
  Vier erfolgreiche lokale Läufe mit Name, Pfad, Typ, 137 Byte und Änderungszeit.
  Bei 1366×768 und 200 % wurde das Fenster für die Zeilenauswahl verschoben.
- PROP-01-dropbox-file-properties-verified und PROP-01-dropbox-delayed-properties-tab,
  ba054370efff9ec22d647910036440dcee034702 · SHA-256 b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588.
  Im echten Dropbox-Ordner war die erste Zeile markiert. Die Eigenschaften der
  zweiten zeigten die geprüften Anbieterdaten. 137 und 219 Byte bei gleicher ID
  mit geändertem Datum, nach Ersatz neue ID und 311 Byte. Die veraltete Auswahl
  wurde abgewiesen. Die lokale Kontrolle blieb laut separatem Bytevergleich
  unverändert. Nach Tabwechsel während der Anfrage erschien der Hinweis auf
  den Ortswechsel. Beide gleichnamigen Dateien blieben erhalten.

## REG-DROP-06

Linux x86_64, 0.3.25rc15, GitHub 242f7fb013097a00adbd018ad573f39babdf81d0,
lokaler Build 70ac07c19291aa9c066f732152cf6779c5cf65f2. Paket SHA-256
d5457414fb506db280f75f8742e3697ae67872edf2a303c9ea1175b17df91b5b.

Der erste Klick auf Rückgängig funktionierte bereits vor der Änderung.
Beim Ziehen einer Cloud-Datei auf eine lokale Unterordnerzeile lief die
Namensprüfung aber im GUI-Thread. Der Test mit verzögerter Antwort fand
keine sichtbare Abbruchschaltfläche. Die Prüfung nutzt jetzt den vorhandenen
Hintergrundauftrag. Abbrechen verwirft die spätere Antwort der alten Prüfung.

Drei Varianten von linux/tests/test_ui.py::test_cloud_drop_immediate_undo
bestanden im isolierten X11-Fenster mit simulierter OneDrive-Liste und
synthetischen Dateiinhalten. Direkt nach dem Drop reagierte die Werkzeugleiste.
Nach Abbruch blieben Ziel und Historie leer. Beim zweiten Drop entstand trotz
verspäteter erster Antwort genau ein Eintrag. Die Rücknahme über die Historie
gelang ohne Zwischenklick in die Dateiliste und nach erneutem Öffnen des Fensters.

Zusätzlicher Prozesswechsel im privaten Profil zwischen Qt-Lauf mit den Modulen
aus dem Paket und Start der entpackten ausführbaren Datei. Die Frage nach dem
Standard-Dateimanager wurde abgelehnt. Rückgängig in der wiederhergestellten
Historie entfernte die öffentliche Kopie. SHA-256 von Kopie und erhaltener Quelle
edfa1616ee36eb69e3c8d42da305ddb3e3875d86c4a1fc619d746dafee0a31df,
Kontrolldatei 6ca7ea2feefc88ecb5ed6356ed963f47dc9137f82526fdd25d618ea626d0803f.

Separat übernommene Exportbelege mit geprüftem Zielnamen und Inhalt in Nautilus

- FILE-13-live-onedrive-external-shift/acceptance.json, Wayland, b7f72f3d,
  Paket 843e63d0700f62859fd56cbb5a4201cd12c02dbfb04643a66c997a9fe030c152.
  Live-OneDrive, Anbieter-ID und Quelle blieben erhalten. Ziel-SHA-256
  bf481788e6c976ced331ea9a81e4e1f53586266d4dc02113d4981ebfe18056d1.
- FILE-13-ARCH-09-X11/acceptance.json, archive-file, 090ec86f,
  Paket 3169ac3861f8a5a9a1417892e79221a0a59cef5eebf7c38a5a8cb972b88da073.
  ZIP-Mitglied bytegleich, Archiv und Kontrolle unverändert. SHA-256
  49e6154cac6c485620d71503d8d0fec51e09b775ae9157c6a56699fbf68ea84e.

## Ortssuche beim Aktualisieren

PROP-07, GitHub dd5b2ffd5a805789bbb91f162c7a447e830a9daa, lokaler Build 14ced80a5c22085700648e9324c92673d46ba700.
Paket SHA-256 227da31dbc359d876f698d1c30d772a56b2b66d8729386b2d3aa8667131c3c35. Paketstart geprüft.

Wenn der bisher markierte Ort nach einem Namenswechsel nicht mehr zum Filter passte,
löschte die automatische erneute Auswahl den Suchtext. Beide Varianten von
test_location_refresh_keeps_filter_when_selected_name_stops_matching schlugen vor
der Änderung fehl und bestanden danach. Explizites Auswählen kann den Filter weiterhin aufheben.

Im isolierten X11-Dialog mit Modulen aus dem Paket blieb der Fokus nach Strg+F
und Eingabe von «team» bei null und danach einem Treffer in der Suche.
Enter und Leertaste schalteten nur den zweiten, sichtbaren Ort um. Die Mitte
der Zelle lag im sichtbaren Bereich. Beide Testdateien blieben laut SHA-256 unverändert.
1366×768 und 1920×1080 mit jeweils 100, 150 und 200 % bestanden.
Lokale Testorte, keine Aussage über Live-NAS und Cloud bei allen Skalierungen.

REG-NAS-20 übernimmt nas20-visible/acceptance.json vom Ubuntu-Paket
ac4e6cfdd5c56066d2fb6866a4393772c3b3fd3d, SHA-256
592a53d65aa1c0746bb4781f873394fecd75bcfe9b86b1e2744be3f70d7da825.
Während die isolierte Samba-Freigabe über GVFS wartete, blieben die lokale
Ansicht und die simulierte Cloud bedienbar (drei HTTP-Listenabrufe).
Die Aktualisierung setzte ausschliesslich den getrennten Ort zurück.
Kontrolldatei der ähnlich benannten Freigabe, SHA-256
62603e1ede6bce5b967f455b3e4756b9fe3a695f45f8287787022cf525383fa7.
Bereinigung bestätigt. Kein erneuter SMB-Lauf.

## Papierkorb auf kleinen Bildschirmen

PROP-06 und Teilprüfung TRASH-11, Linux 0.3.25rc15 amd64. Build
`5273a94fd7d0d1283fb12a0303f1b6326eee5df7`, GitHub
`c49f6f36863859372f5790603ac856897c37cd1e`, identischer Dateibaum.
Paket-SHA-256 `ba5114f8a5ec22fc659569973fc0e9a64454b0f014bec01e1d5785c12d377d57`. Startprüfung im Build bestanden.

Bei 1366×768 und 200 Prozent standen 683×384 logische Pixel zur
Verfügung. Im Vorgängerpaket a0443537 war der Bestätigungsdialog
mit fünf langen OneDrive-Namen 414 Pixel hoch. Mit sechs Namen waren
es 470 und mit 18 Namen 484 Pixel. Beide Schaltflächen lagen jeweils
ausserhalb der Arbeitsfläche. Die neue Linux-Ansicht zeigt lange Texte
und sämtliche Namen in einem schreibgeschützten, scrollbar bedienbaren
Bereich. Die Schaltflächen bleiben darunter fest. Abbrechen ist die
Voreinstellung.

**Gezielte Prüfung.** Die drei neuen Varianten von
`test_long_cloud_trash_prompt_scrolls_with_actions_in_view` bestanden
nach der Korrektur. Die zwei Kontrollen für die bisherige kurze
Bestätigung bestanden ebenfalls. Die Paketprüfung verwendete eingebettete
Qt-Module im privaten Xvfb mit Openbox. Je fünf, sechs und 18 synthetische
OneDrive-Einträge bei 1366×768 und 1920×1080 mit jeweils 100, 150 und
200 Prozent ergaben 18 erfolgreiche Dialogprüfungen. Vollständiger Rahmen,
beide Schaltflächen, Kontobezeichnung, vollständige Namen und Strg+Ende
geprüft. Eingabe auf Abbrechen und Escape lieferten Abbruch, direkter
Klick auf die Bestätigung lieferte Zustimmung. Getestet wurde nur der
Rückgabewert. Kein Anbieteraufruf und kein Löschauftrag. Zusätzlicher
lokaler Langpfad bei 1366×768 und 200 Prozent vollständig erreichbar,
nach Abbruch identische SHA-256 und leere Historie.

**Übernommene Ubuntu-Nachweise.** Keine erneute Ausführung der
erfolgreichen Paketabläufe. Frühere Fehlversuche nicht als Erfolg gewertet.

* d6e01c2ce08794965231d1485ccc3648023b35cb, SHA-256
  `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.
  Lange Namen in beiden Listen und Kopfzeilenaktionen bei sechs
  Anzeigeprofilen, Umbruch der Dateibefehle, Scrollen und Eingabe im
  kompakten Serverformular. In der Warteschlange war der älteste Auftrag
  erreichbar, sieben weitere blieben pausiert.
* 8a36b49f55cac08f00e320ccfc83876806c60c9c, SHA-256
  `9fd9dd1b589565077cf1fddea1ff6580ac9e56a83a5030bbc8ef307448277541`.
  Nach Scrollen im kompakten Mehrfach-Umbenennen Zähler auf 7 geändert.
  Vorschau und Anwendung stimmten überein. Rückgängig stellte die
  ursprünglichen Namen und Prüfsummen wieder her.
* d6a83b8b275b9404b7ada59cf56a5f7479d69822, SHA-256
  `f8d49c6346cbb6bcc8766d8fee143864bb629b7104a8c9b6528db9718e18bb9f`.
  REG-XP-012 verwarf den Nulltest und bestätigte beide erwarteten
  GUI-Methoden für Kopfzeile und Serveradressfokus. REG-XP-051 laut
  nativem Prüfbericht mit 18 verschachtelten Karten in 900×600 und
  1200×720, hin und zurück gescrollt und drei Kopfaktionen erreicht.
* 4baa9eea977e80acddb539280dda19030f05f84c, SHA-256
  `b23460ac8fbb644176d257c80c21a18cf56cbbcaad2429cbb3d5e54ec5bed4f8`.
  Laut nativem Prüfbericht für REG-XP-010 je 80 Einträge in beiden
  Dateilisten und 80 Orte in hellen und dunklen Fenstern per Maus
  gescrollt. Zweite Liste unabhängig, Schliessen erreichbar. REG-XP-055
  bestätigte den Neustart mit gespeichertem 2162×1157-Fenster auf sechs
  kleineren Arbeitsflächen mit sichtbarer Leiste.

Bei REG-XP-010, REG-XP-051 und REG-XP-055 lagen die früheren Berichte
vor. Die extern abgelegten Rohbelege waren nicht erneut lesbar.

## Tastaturfokus und aktive Dateiliste

PROP-05, Linux 0.3.25rc15 amd64. Build
`28301f207009f37ca04b1b444ac264871a3ed02a`, GitHub
`a04435379a9f3d699bf44fd118906c2f0b586e71`, identischer Dateibaum.
Paket-SHA-256 `5e1935b3ee197c20c06b2789faa966c246175894d8038a4e367fcd192e68b232`. Vier isolierte Qt-Läufe mit den eingebetteten
Paketmodulen, eigenen lokalen Dateien und Qt offscreen. Keine neue
Verbindung zu einem Anbieter. Keine Änderung am Produkt erforderlich.

* REG-XP-099. Links eine markierte Datei. Tab nach rechts in die leere
  Liste und Strg+F bestätigten den rechten Suchpfad. F2 und Entf meldeten
  jeweils die fehlende Auswahl. Nach Tab zurück erschienen der richtige
  Dateiname im Umbenennen-Dialog und der richtige Pfad in der Löschabfrage.
  Beide abgebrochen. SHA-256 identisch und Verlauf leer.
* REG-XP-009. Entf entfernte nur ein Zeichen im Pfadfeld. Nach einer
  lokalen Kopie entfernte Entf den markierten Testort in den Einstellungen
  und danach die fokussierte abgeschlossene Karte. Beide Dateien und der
  vollständige Kopierverlauf blieben unverändert. Die Bestätigung in der
  aktiven Liste ist durch den vorigen Lauf belegt.
* REG-XP-101. Je ein frisches Profil mit derselben Testeingabe
  `Ordinary report.txt`. Einmal F5, einmal Mausklick auf die sichtbare
  Kopieraktion des Kontextmenüs. Je ein abgeschlossener Kopierauftrag,
  ein passender Historieneintrag und eine Zieldatei mit identischer SHA-256.

**Übernommene Paketbelege.** Die historischen 179 Hauptfälle bleiben erhalten.

* d6e01c2ce08794965231d1485ccc3648023b35cb, SHA-256
  `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.
  Strg+D liess die vorhandene Kopie stehen, Strg+Z stellte den vorherigen
  Bestand wieder her. Lokaler und SMB-Fokus jeweils in sechs Kombinationen
  von 1366×768 und 1920×1080 mit 100, 150 und 200 Prozent. Entf, Strg+Entf
  und Zwischenablage erreichten das Textfeld oder die aktive Liste.
  Die früheren SMB-Versuche mit Zeitüberschreitung vor der Bestätigung
  zählen nicht. Ausgewertet wurden die sechs erfolgreichen Läufe mit
  bestätigtem Bereich und Rückgängig.
* 22470dffccbff2d496150e367815dcf84d54ffc4, SHA-256
  `09b497d00331619ba66e4b6ea9683a62bde34ca4178f35425093a2009138a8d4`.
  Tastaturbelege für Navigation, Tabwechsel, Auswahl, versteckte Dateien,
  Anlegen, Umbenennen, Eigenschaften, Aktualisierung und Einstellungen.
* ba054370efff9ec22d647910036440dcee034702, SHA-256
  `b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588`.
  Dropbox live mit unabhängiger Kontrolle von Zwischenablage, Duplikat,
  vorhandener Kopie, Rückgängig und beiden Löschgesten im Anbieterpapierkorb.
* REG-XP-099, a2f9aac704cf2cfb2ca438c3b1b39c388ed218f3, SHA-256
  `285fa346435f036ddce7c3115c87bf0f66a52a1ebeb03baac7e2637309d535fb`.
  Private beschreibbare Samba-Freigabe mit GVFS. Suchpfad, inaktive
  Auswahl, Dialoge nach Tab zurück, beide Dateien und leere Historie geprüft.
* REG-KEY-03, a07fbb75695721223932f2d416f035f675b55152, SHA-256
  `7b2a0bf0be1fde0ba70a758ceefc68f5b962e8d935d2e3b9a8a624f15cfc4b0c`.
  OneDrive live über privaten Nur-Lese-Mount. Zwei verschiedene Ordner
  führten zu je einem Abruf. Bei gleichem Ordner bestätigten Protokoll
  und Screenshot einen Abruf und zwei Ladeanzeigen. Nach Navigation links
  blieb der lokale Inhalt links erhalten, rechts erschien die Antwort.
  Auch mit aktivem lokalen Bereich wurde rechts aktualisiert. Anbieter-IDs
  und unabhängige Kontrolle stimmten.
* REG-XP-101, 4baa9eea977e80acddb539280dda19030f05f84c, SHA-256
  `b23460ac8fbb644176d257c80c21a18cf56cbbcaad2429cbb3d5e54ec5bed4f8`.
  Der frühere native Bericht dokumentiert den per F5 angenommenen
  Dropbox-Auftrag, Unterbrechung ohne sichtbares Teilziel, Fortsetzung
  mit gleicher Auftrags-ID, identische Bytes und eine Historienbuchung.
  Testtreiber gegen den registrierten Hash geprüft. Das externe Laufwerk
  mit dem Rohbeleg war nicht verfügbar. Die registrierte Beleg-SHA-256
  `e0662cad023347fe7476422df469e0557d1f751ddd7d4f46d621cc9ceeb871db`
  wurde daher nicht erneut am Original gemessen.

## Eigenschaften nach einem Dateiwechsel

PROP-02 und REG-XP-098, Linux 0.3.25rc15 amd64. Build
`28301f207009f37ca04b1b444ac264871a3ed02a`, GitHub
`a04435379a9f3d699bf44fd118906c2f0b586e71`, identischer Dateibaum.
Paket-SHA-256 `5e1935b3ee197c20c06b2789faa966c246175894d8038a4e367fcd192e68b232`. Paketstart im Build geprüft.

**Korrektur.** Bei ausgefallenem GIO verwendete die App zunächst die
Dateimetadaten und übernahm danach die Zugriffsrechte eines neu am selben
Ort angelegten Ordners. Bei ersatzlosem Entfernen meldete sie fehlenden
Zugriff. Der lokale Ersatzweg prüft nun nach den getrennten Abfragen Gerät,
Inode, Modus und Änderungszeit der Metadaten. Bei einem Wechsel zeigt er
die ursprüngliche Grösse und den ursprünglichen Typ. Nicht zuordenbare
Rechte und Volumeangaben bleiben unbekannt.

* Der neue Quelltest in test_properties.py zeigte vor der Korrektur zwei
  Fehler und eine erfolgreiche Kontrolle. Danach bestanden alle drei.
* Eingebettete Qt-Module im isolierten Profil mit dem GIO-Helfer des
  Pakets sowie mit simuliertem GIO-Ausfall. Ein Testadapter benannte
  die eigene Datei nach dem ersten Metadatenabruf um. Die drei Varianten
  unveränderte Datei, leerer Ersatzordner und ersatzloses Entfernen
  bestanden auf beiden Wegen. 17 B, Dateityp und SHA-256 blieben erhalten.
* REG-XP-057 mit dem durch install-local.sh im temporären Benutzerprofil
  eingerichteten Starter unter Xvfb und Openbox. Profilmodus 0700,
  tatsächlicher Programmpfad aus /proc und aktive Fenster-PID vor Eingaben
  geprüft. Ein erster Versuch ohne explizite Zeilenauswahl blieb ohne
  Nachweis. Nach Auswahl zeigte Strg+I die richtige 137-B-Datei an.
  SHA-256 unverändert, Programm regulär beendet.
* Für PROP-02 wurden die früheren SMB-Feldwerte im Qt-Paketdialog unter
  Xvfb nachgebildet. 1366×768 und 1920×1080 bei jeweils 100, 150 und
  200 Prozent bestanden. Geprüft wurden Feldtexte, unbekannte Angaben,
  Scrollende und die erreichbare Schliessen-Schaltfläche. Die Testumgebung
  lud die mitgelieferte XCB-Bibliothek. Ein zunächst zu allgemeiner
  Textvergleich erfasste auch die Erläuterung zu POSIX-Rechten. Gewertet
  wurde die Prüfung der eigentlichen Moduszeile.

**Wiederverwendete native Belege.** Kein neuer SMB- oder FUSE-Lauf.

* REG-XP-056 und PROP-02, d6e01c2ce08794965231d1485ccc3648023b35cb,
  SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.
  Auf der privaten SMB-Freigabe über GVFS und FUSE stimmten 137 B und
  19.06.2024 12:34:56 nach unabhängigem Rücklesen mit GIO und der
  abschliessenden Serverprüfung überein. Schreibzugriff wurde gemeldet,
  Eigentümer, Gruppe, Erstellungszeit und Leserecht fehlten beim Anbieter
  und erschienen als unbekannt. Keine erfundenen POSIX-Rechte.
* REG-NAS-06, ursprünglicher Fehler ac4e6cfd, korrigiertes Paket
  9657d36c001b515ffbe5d12ae5f94d9f126d74a1, SHA-256
  `f017018f46efbabfd629891cb8169dd0cdc488447d70544647518a6eac3b48b9`.
  Vorher vermischte die Abfrage 20 B der SMB-Datei mit tmpfs-Angaben.
  Mit instrumentiertem Helfer blieben bei Ersatz und Trennung Dateisystem,
  freier Platz und Schreibschutz unbekannt. Wiederverbinden und frische
  Abfrage der ursprünglichen Datei im Paket bestätigt. Abgleich des
  damaligen Helfers mit dem neuen Stand bestätigt den Erhalt der Prüfung.

## Ordnergrösse in der gewählten Sprache

PROP-03, Linux 0.3.25rc15 amd64. Build
`9698325c3780098b21b0ededbb2dd0005ea209c0`, GitHub
`b43d0eae294599ce3843c816ad3d5e9d499ae8f0`, identischer Dateibaum.
Paket-SHA-256 `64885ce16e009c4d29923bdafa52a3c750e7f37857768511ff4490795a0ada63`. Startprüfung im Paketbau bestanden.

Die Schaltfläche war übersetzt, das Ergebnis blieb in 18 Sprachen englisch.
Der Katalog übernimmt passende Texte aus dem macOS-Sprachbestand und ergänzt
Fortschritt, Tiefengrenze und Ortswechsel. Der Katalogabgleich und
`test_folder_size_report_uses_desktop_language` bestanden. Geprüft wurden
alle 20 Katalogeinträge für die Sprachauswahl und je 18 Sprachvarianten
für vollständige Ergebnisse, Zeit-, Eintrags-, Tiefen- und Grössenlimit
sowie Lesefehler. Deutsch und Englisch behalten ihre bisherige Zählweise.

**Paketdialog.** Der erste Testaufbau unterdrückte versehentlich auch die
lokale Eigenschaftenabfrage und wurde verworfen. Mit freigegebener lokaler
Abfrage berechnete der Helfer des Pakets im Qt-Dialog auf Französisch,
Arabisch und vereinfachtem Chinesisch jeweils 2’176 B. Leserichtung,
Fortschritt, übersetztes Teilresultat mit Tiefenlimit, Zeitüberschreitung,
Abbruch und Ordnerwechsel geprüft. Die vier Sonderfälle verwendeten
kontrollierte Helferantworten. Alte Grössen verschwanden. Qt offscreen
mit eingebetteten Paketmodulen, keine neue Live-Abfrage.

**Übernommene Nachweise aus früheren Paketen.** Keine Umbuchung auf den
aktuellen Build. Die historische Abnahme bleibt unverändert.

* d6e01c2ce08794965231d1485ccc3648023b35cb, SHA-256
  `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.
  Abbruch und erneuter Scan mit 24’576 Dateien. Links und private
  Wiederherstellungsdaten ausgeschlossen. REG-PROP-01 zeigte nach Austausch
  keine veraltete Zahl, nach erneutem Öffnen 777 statt 111 B.
  Privates SMB über FUSE mit drei Dateien, einem Unterordner und 788 B
  unabhängig mit GIO abgeglichen.
* ba054370efff9ec22d647910036440dcee034702, SHA-256
  `b12387effb2b0f09db5efcbe289d13fa351e6d1ad15c98d6ba1b74ac81152588`.
  Dropbox live mit 358 B, geänderter Ordner-ID und 512 B nach Aktualisierung.
  Inhalte und Kontrolle erhalten. Sechs erfolgreiche Anzeigeprüfungen
  mit 137 B bei 1366×768 und 1920×1080 mit je 100, 150 und 200 Prozent.
  Unvollständige Vorläufe nicht gewertet.
* fa2ce1b96353b89dfe954d3d55b4321be15e0e67, SHA-256
  `c30f8677ef428c430df7f6fd0fe01a024dfc742d47f68af58490a50107c13d6b`.
  REG-CLOUD-38 im OneDrive-Testadapter mit 5 B nach 10,772 s und 12 B nach
  Wiederholung. Späte Antwort ersetzte die 12 B nicht. Bei Abbruch vor
  erster Metadatenantwort 0 B bestätigt.

## Verspätete Antwort und Ordnerwechsel

Ergänzung am selben oben ausgewiesenen Paket 9698325c, GitHub b43d0eae.
SHA-256 vor beiden Qt-Prüfungen erneut verglichen. Die Tests verwenden die
eingebetteten Paketmodule, Qt offscreen und eigene Testdaten. Der
Anbieter wurde lokal simuliert. Kein Zugriff auf ein Microsoft-Konto.

**REG-CLOUD-38.** Der neue Test
`linux/tests/test_ui.py::test_cloud_size_late_reply_preserves_visible_listing`
bestand im Quelltest und mit den Paketmodulen. Der lokale HTTP-Testanbieter
hielt die erste Unterordnerantwort über die echte Abfragefrist hinaus zurück.
Der Dialog meldete die Zeitgrenze und 5 B. Vor Freigabe der alten Antwort
lieferte die Wiederholung 12 B und zwei Dateien. Direkt davor und nach der
Freigabe stimmten die angezeigten Spaltenwerte aller sichtbaren Zeilen,
der Ort und die Auswahl samt Objektkennung mit dem Ausgangsstand überein.
Keine weitere Listenabfrage. Der vollständige Ergebnistext und beide
unabhängig ermittelten Dateiprüfsummen waren unverändert. Der frühere
Paketlauf fa2ce1b9 deckt die anfängliche Metadatenverzögerung ab.

**PROP-03.** Im zweiten Dialogversuch blieben alle Anbieterabfragen unter
dem konfigurierten Startordner. Erst während die Unterordnerabfrage
ausstand, wechselte der Testanbieter die Kennung des ausgewählten Ordners
unter gleichem Namen. Der offene Dialog meldete die geänderte Auswahl
und zeigte weder die bisherigen 5 B noch die 11 B des neuen Ordners an.
Nach Aktualisierung der Liste und erneutem Öffnen ergab die Berechnung
11 B. Die SHA-256 beider Testdateien blieben gleich.

Zusammen mit den oben aufgeschlüsselten lokalen, SMB-, Dropbox- und
Bildschirmnachweisen ist PROP-03 im Versionsvergleich abgedeckt. Die
zusätzlichen Volume- und Verknüpfungsvarianten sind im [Nachtest von REG-PROP-01](#reg-prop-01-mit-volumewechsel-und-symbolischer-verknüpfung) belegt.

## Erneuerung vor der Anmeldeaufforderung

CLOUD-05 und REG-AUTH-02, Linux 0.3.25rc15 amd64. Build
`8e7143603f823ac251c441d0318b947f8a58acf5`, GitHub
`54944ab094d6e08c97359033522c59008f5dd4bf`, identischer Dateibaum.
Paket-SHA-256 `ee6118a341eab91fd7c2f4628b25eb72c5f2addf648b816597bfe1cfd87c0a29`. Paketstart im Build geprüft.

Dropbox meldete bei einem abgelehnten Zugriff sofort Anmeldebedarf.
Die Statusabfrage übersprang die Erneuerung auch für Google Drive und
OneDrive. Nach bestätigter Ablehnung im Dialog blieben alte Ordnerlisten
verfügbar. Die Korrektur prüft eine vorhandene Erneuerungsmöglichkeit
einmal und verwirft bei Anmeldebedarf die Listen der geprüften Sitzung.

**Automatisierte Prüfung mit kontrollierten Antworten.** 17 neue
Varianten in test_cloud_listing.py und ein angepasster Dialogtest in
test_ui.py bestanden. Fünf Varianten der Dropbox-Ordnerabfrage decken
Erfolg mit erneuter Abfrage nach Tokenwechsel, Ablehnung, Netzausfall,
fehlende und zwischenzeitlich gewechselte Konfiguration ab. Der normale
Ordnername invalid_access_token bleibt sichtbar. Neun Statusvarianten
prüfen je Anbieter Erfolg, invalid_grant und HTTP 503. Drei Varianten
prüfen die Gültigkeit der zwischengespeicherten Stamm- und Unterordner
bei Widerruf, Netzfehler und zwischenzeitlichem Sitzungswechsel.

**Qt-Dialog aus Paketmodulen.** Privater GNOME-Schlüsselbund mit drei
synthetischen Dropbox-Profilen, isolierter D-Bus, Qt offscreen. Je Profil
genau eine Metadatenanfrage und ein Erneuerungsversuch. Nach simulierter
Anbieterantwort waren die Zustände aktiv, reparieren und vorübergehend
nicht verfügbar. Erneut versuchen prüfte ausschliesslich das dritte
Profil. Kein Anmeldedialog. Alle drei Schlüsselbundeinträge blieben
unverändert. Kein Live-Widerruf oder Austausch echter Zugangsdaten.
Der durchgängige Nachweis am separaten Dropbox-Konto bleibt offen.

## Unterbrochene Sitzungsspeicherung

AUTH-07 und REG-AUTH-04, 0.3.25rc15 amd64. Build
`cd874dfcafc6ee5dd80285ffbc3f97cd16f7a9c0`, GitHub
`d46dda2e13a2f99864d87828df11e0f7416703f4`, identischer Dateibaum.
SHA-256 `48114cbf8b27ae3d33f6b730fb8636338d54e13980376ed0a34860a4df0b0f18`. Paketstart im Build geprüft.

Beim gemeinsamen Speichern durch Timer und App-Ende wartete B trotz
getrennter Sperren auf A. Der neue Test mit blockiertem A scheiterte vor
der Änderung. Bis zu vier Profile werden nun gleichzeitig gespeichert.
Die App wartet vor dem Beenden auf alle Ergebnisse. Beide gezielten
Tests in test_cloud_vault.py bestanden, einschliesslich Fehleranzeige
an den Aufrufer und erneutem Versuch nur für die fehlgeschlagene Speicherung.

**Paketmodule, privater GNOME-Schlüsselbund und zwei synthetische
Dropbox-Profile.** Die Teststeuerung lud die eingebetteten Module in
drei frischen Python-Prozessen unter derselben isolierten D-Bus-Sitzung.

1. Beide Zugangswerte im Laufzeitordner erneuert. Speicherung A vor dem
   Schlüsselbundaufruf angehalten, direkt nach Speicherung B Prozess mit
   Code 42 beendet.
2. Schlüsselbund enthielt A alt und B neu. Beide Laufzeitdateien waren
   aktuell. Erneute Speicherung sicherte beide neuen Werte unter den
   richtigen Profil-IDs. Danach beide temporären Konfigurationen entfernt.
3. Beide Profile allein aus dem Schlüsselbund korrekt zurückgelesen.

Kein Anbieterzugriff und kein Systemneustart. Der Versuch belegt die
Wiederaufnahme im selben Linux-Login. REG-AUTH-04 verlangt zusätzlich
eine unverändernde Vorschau, die Bestätigung beider bekannten Stände,
eine neue Identität für unbekannte Stände mit Erhalt der bisherigen
Auftrags- und Rückgängig-Zuordnung sowie Ablehnung veralteter Bestätigungen.
Diese Schritte bleiben offen.

## Gleichzeitiger Schlüsselbundzugriff

AUTH-07 und AUTH-12, Linux 0.3.25rc15 x86_64. Build
`91221d0be51c1248451857a1a0b5b891e0c1b874`, GitHub
`fbf26d402560aece2eeb432c5ba1d8f92add9703`, gleicher Dateibaum.
Paket-SHA-256 `327ca91853cbd2ffd61dc5ffe6d885b456c9d0c7b556fb467bec1f58320639f0`. Paketprüfung bestanden.

Vor der Korrektur wartete die Verbindungsprüfung eines zweiten Kontos auf
die ausstehende Schlüsselbundabfrage des ersten Kontos. Der Qt-Test erreichte
sein Zeitlimit. Die Sperre gilt nun pro Sitzungspfad. Gleichzeitige Anfragen
für dieselbe Sitzung bleiben geordnet.

* test_cloud_status_during_another_accounts_keyring_lookup — Konto B erschien
  im gefilterten Dialog als aktiv, während A noch geprüft wurde. Für A gab es
  trotz zweier Aufrufer nur einen Schlüsselbundabruf. Kein Anmeldedialog.
* test_pending_keyring_write_does_not_delay_other_profiles — Während die
  Speicherung von A wartete, wurde B gespeichert. Nach einem kontrollierten
  Fehler bei A gelang der erneute Versuch. Nach Entfernen beider temporären
  Sitzungsdateien stimmten beide wiederhergestellten Testkonfigurationen
  bytegenau. Beide automatisierten Fälle nutzten einen Testadapter.

**Paketmodule mit GNOME-Schlüsselbund.** Ein isolierter D-Bus und ein
privater GNOME-Schlüsselbund unter /dev/shm enthielten zwei synthetische
Dropbox-Profile. Die Qt-Oberfläche, der Sitzungsspeicher und die
Secret-Service-Brücke stammten aus dem geprüften Paket. Ein Testhelfer
hielt den ersten Abruf vor dem Aufruf der Brücke an. Die Anmeldung von B
wurde währenddessen aus dem Schlüsselbund geladen. Anschliessend waren
beide Profile aktiv. Jeder Eintrag wurde für die Statusprüfung genau einmal
gelesen. Eine unabhängige Kontrolle bestätigte beide gespeicherten Inhalte.
Der Anbieterstatus wurde simuliert. Kein Zugriff auf persönliche Konten,
kein Rechnerneustart und kein Widerruf. Beide Hauptfälle bleiben im
Zusatzabgleich teilweise offen.

## Zwei Konten nach Neustart des Schlüsselbunds

AUTH-07 und AUTH-12, 29. Dezember. Linux x86_64 0.3.25rc15, GitHub
`cbdfd30b37dd36b9208cafe4235f7dcb7fda3412`, lokaler Build
`c583d927a76e3d9d452ef6631d0449316dadba1a`, SHA-256 des Archivs
`c25ed72d35a91e0506333152b9c9edf379cca0892667ce09a4a7cbc70b80265a`.

Zwei getrennte Versuche unter Xvfb und Openbox. Beide nutzten die mit
install-local.sh registrierte App, ihre Secret-Service-Brücke und einen
eigenen GNOME-Schlüsselbund. Vor dem App-Start endeten der erste
Schlüsselbundprozess und sein D-Bus. Der zweite Sitzungsbus startete mit
neuem, leerem Laufzeitverzeichnis und einem neuen Schlüsselbundprozess.
Nur das private Testprofil und die Schlüsselbunddaten blieben erhalten.
Das Testprogramm entsperrte den Schlüsselbund vor dem Start der App.

| Ausgangslage | Beobachtung im Dialog Verbindungen | Kontrolle |
|---|---|---|
| Zwei gespeicherte Dropbox-Profile | Zwei aktive Konten | Beide Angaben aus dem Schlüsselbund stimmten. Der Testadapter bestätigte für beide Anfragen die Zuordnung der jeweiligen Sitzung zum richtigen Konto. |
| Nur A im Schlüsselbund verfügbar | A aktiv, B nicht erreichbar. Keine Aufforderung zur Anmeldung. | Nach Bereitstellung des Eintrags für B und Klick auf «Verbindung reparieren» wurde nur B abgefragt. Anschliessend waren beide aktiv. |

In beiden Versuchen lagen je zwei korrekt zugeordnete Sitzungskopien mit
Modus 0600 vor. Keine Testzugänge in den allgemeinen Einstellungen, keine
belegte gemeinsame rclone-Konfiguration. Alt+F4 beendete die App mit Status 0.
Die Statusabfragen nutzten einen lokalen Dropbox-Testadapter. Echte
Anbieteranmeldungen, das automatische Entsperren durch die Desktop-Anmeldung
und ein vollständiger Rechnerneustart waren nicht Teil dieser Prüfung.
Die Fallbewertungen bleiben unverändert.

## 29. Dezember – Anbietersuche und ungespeicherte Anmeldungen

Die Liste für neue Verbindungen enthielt nur OneDrive und iCloud Drive.
Google Drive, Dropbox und pCloud liessen sich über das Menü hinzufügen,
fehlten jedoch in der Suche. Die Einrichtung steht jetzt über den gespeicherten
Konten. Für bereits vorhandene Anbieter bleibt das Menü für weitere Konten
verfügbar. Eine noch zu speichernde Anmeldung bleibt bei Aufruf eines anderen
Cloud-Anbieters, von WebDAV oder SFTP erhalten.

| Linux x86_64 0.3.25rc15 | GitHub | lokaler Build mit gleichem Baum | SHA-256 TAR.GZ |
|---|---|---|---|
| Anbietersuche | `29986ea48c74db2438e4b91065675d28bbb7036b` | `85104ef7a533fb8230ffecdbbd070d90579b7133` | `e10a94fa645cc172767b96e4d88c3775989c4de127aff3708fdb78998109b9ed` |
| Beschriftung | `cbdfd30b37dd36b9208cafe4235f7dcb7fda3412` | `c583d927a76e3d9d452ef6631d0449316dadba1a` | `c25ed72d35a91e0506333152b9c9edf379cca0892667ce09a4a7cbc70b80265a` |

- Qt automatisiert, vier Prüfungen zur Anbietersuche, Gruppierung in DE/EN
  und zum Wechsel bei ausstehender Speicherung. Alle vier bestanden nach
  der Korrektur. Drei gezielte Prüfungen der geänderten Rückfrage bestanden,
  ebenso die Konsistenzprüfung der Sprachdateien für 20 Sprachen.
- Beide Pakete per install-local.sh in jeweils eigenem Profil registriert
  und über die dort eingetragene ausführbare Datei unter Xvfb/Openbox
  gestartet. Private D-Bus-Sitzung, gesperrter Zugriff auf Secret Service,
  simuliertes Dropbox-Backend, keine persönlichen Daten.
- Im ersten Paket waren alle fünf Einträge sichtbar. Die Suche nach Dropbox
  und Doppelklick öffneten den richtigen Assistenten. Bei der Rückfrage
  erschienen englische Standardschaltflächen im deutschen Dialog.
- Im korrigierten Paket erschienen «Abbrechen» und «Anmeldung verwerfen».
  Eingabe behielt die Sitzung. Nach Alt+F4 entfernte erst ein Klick auf
  «Anmeldung verwerfen» die temporäre Sitzung. Ein einziger Anmeldeaufruf,
  kein Testgeheimnis in settings.ini.

Dieser Zusatzbefund verändert keine frühere Abnahme. Die kontrollierte
Anbieterantwort belegt weder die Live-Anmeldung noch einen Rechnerneustart.

## 29. Dezember – Bestätigte Anmeldung bei gesperrtem Schlüsselbund

Entwicklungsbranch `d92e3d1b4fae96a1ca5278ff25c6c0e8aa8fbc96`, identischer
Baum zum lokalen Build `9af01cbcf49214bb202001b25c3836f4c1276b36`.
Linux x86_64 0.3.25rc15, TAR.GZ SHA-256
`a088ac224bb49e7d688eeab68b8caf9f2a0b05fa4eecf736ab2a4f0583b8de4d`.

- Vier neue Varianten von `test_keyring_retry_keeps_completed_browser_login`
  mit synthetischem Dropbox-Backend scheiterten zuvor und bestehen nach der
  Änderung. Hauptfenster schliessen zeigt die ausstehende Anmeldung wieder.
  Dialog schliessen und Escape fragen vor dem Verwerfen nach. Bei Ablehnung
  gelingt der zweite Speicherversuch ohne zweite Browserfreigabe. Bewusstes
  Verwerfen entfernt die temporäre Datei. Sprachprüfung für 20 Sprachen bestanden.
- Entpacktes Programm unter Xvfb/Openbox, privater D-Bus, Secret Service
  unerreichbar. Die Steuerung erreichte den Dropbox-Eintrag nicht. Über den
  iCloud-Assistenten mit simuliertem Backend erschienen nach Escape und Alt+F4
  die Rückfragen. Eingabe auf «Nein» und Escape behielten die temporäre Sitzung.
  Ein einziger Anmeldeaufruf, kein Testgeheimnis in settings.ini.
- Der Schutz gilt während der laufenden Sitzung. Vor erfolgreichem Speichern
  ist ein Rechnerneustart nicht abgesichert. Kein zusätzlicher Live-Fall,
  keine Änderung an den 179 Abnahmen oder zwölf Ausnahmen.

## Abgleich der Register am 29. Dezember

Die Spalte «Ubuntu-Stand 2026-12-24» in der [Hauptmatrix](linux-abnahmefaelle.csv)
übernimmt den damaligen Status aus dem [Abschlussregister](abnahme-723/linux-191.csv)
über die Fall-ID. 179 von 191 sind dort abgedeckt, darunter FILE-17, DEVICE-04
und SAFE-08 mit dokumentierten Abweichungen. Zwölf Fälle waren ausgenommen.
Alle 191 IDs, Schritte und Sollkriterien stimmen mit dem nativen Register überein.
«Linux-Stand» behält seine eigene Bewertung je Prüfstand. Die zwei Spalten
dürfen weder addiert noch als Vollprüfung eines neuen Pakets gelesen werden.

Die [Regressionsmatrix](linux-mac-regressions-nachtest.csv) führt den
[früheren Stand](abnahme-723/linux-300.csv) für alle 300 IDs und den
[Nachtest zu Build 723](abnahme-723/linux-regressionen-16.md) getrennt auf.
Die Zuordnung zu den Linux-Fällen stimmt für alle 300 IDs überein. 15 der
16 ergänzten Linux-Funktionsziele waren belegt. Bei REG-AUTH-02 fehlte der
echte Widerruf. Die 284 leeren Nachtestfelder bedeuten, dass der damalige
Zusatzlauf diese Fälle nicht erneut geprüft hat. Die Build-Kürzel sind in
der [Paketübersicht](abnahme-723/linux-723.md) erklärt.

Für den [früheren Linux-Sync-Test](abnahme-723/linux-sync-live.json) sind
14 SHA-256-Vergleiche nach Wiederherstellung über vier Anbieter belegt.
OneDrive und Dropbox blockierten das Löschen bei laufendem Upload im
Unterordner. Auch iCloud hatte in diesem früheren Lauf drei passende Inhalte.
Geprüft wurden externe rclone/FUSE-Mounts. Diese Ergebnisse bleiben getrennt
von nativen Drittanbieter-Clients und dem aktuellen iCloud-Testordner.

## AUTH-07 und AUTH-12 im installierten Linux-Paket

Entwicklungsstand [33153c26](https://github.com/Niclas85/OpenCommander/commit/33153c26d87d858333dca2e64c8d30f1e683e80b).
Der lokale Build nennt `b5f7f6281630677a93c37e349485513453b42ca6` mit identischem
Git-Baum. Das amd64-Archiv hat SHA-256
`fcdd08fcd5818dfe42ba8dd0d0f9b5fab8f453ae82257431ead09b7bf11dd66f`.
Die Paketprüfung bestätigte 110 Quelldateien. Die Registrierung erfolgte mit
`install-local.sh` unter Xvfb und Openbox in einem isolierten Benutzerprofil.
Das Paket enthält keine private Google-Konfiguration.

Die Statusabfrage nutzt für einen Startordner `lsjson --stat` und verlangt
ein Verzeichnis. Ohne Startordner fragt sie Kontoinformationen über `about`
oder die iCloud-Sitzungsprüfung ab. In der Quell-App waren die Kontoabfragen
für Google, OneDrive und pCloud EU sowie die Ordnerabfragen für Dropbox und
iCloud aktiv. Im Paket waren je Anbieter ausschliesslich QA-Ordner konfiguriert.
Die Tabelle zeigt die über AT-SPI gelesenen Zustände in «Verbindungen».

| Dienst | Bisheriges Profilformat im Testprofil | Schlüsselbund beim Start | Schlüsselbund nach App-Neustart |
| --- | --- | --- | --- |
| Google Drive | aktiv | aktiv | aktiv |
| OneDrive | aktiv | aktiv | aktiv |
| Dropbox | aktiv | aktiv | aktiv |
| pCloud EU | aktiv | aktiv | aktiv |
| iCloud Drive | aktiv | aktiv | aktiv |

Ein eigener Secret Service erhielt vor dem Start Kopien der fünf vorhandenen
QA-Anmeldungen. Vor beiden Starts fehlten die Sitzungskopien. Nach jedem
regulären Schliessen waren fünf nicht leere Dateien mit Modus 0600 vorhanden.
Der Test entfernte diese Kopien nach dem Prüfen. Die gemeinsame Konfiguration
enthielt dabei keine Zugangsdaten. Der zweite Start brauchte keine Anmeldung.
Der private Testschlüsselbund wurde anschliessend entfernt.

Automatisiert bestanden vier gezielte Qt- und Speichertests sowie fünf
zusätzliche Prüfungen zur Kontotrennung, leeren Konfiguration und
iCloud-Sitzung. Vor der Korrektur löste leerer Speicher bei Dropbox, pCloud
und iCloud fälschlich eine Reparaturaufforderung aus. Die Quelltests mit
simulierten Antworten decken unter anderem Widerruf und Netzfehler ab.

Offen bleiben das Öffnen der fünf Orte in den Dateifenstern per FUSE, ein
Rechnerneustart, die Erneuerung bei den übrigen drei Anbietern und der Live-Wechsel
zu einem zweiten Konto. Ein Anbieter-Widerruf wurde nicht ausgelöst.
Die Register zählen hier keinen neuen vollständigen Fall.

Die ergänzende Negativkontrolle über die Statusfunktion mit je einem
nicht vorhandenen Unterordner im QA-Bereich meldete für alle fünf
Dienste `unavailable`. Kein Ordner wurde dafür angelegt.

## Live-Test TRASH-11

Die Abnahme nutzte die Linux-Quell-App mit Qt und X11, einen isolierten Prozess
und einen flüchtigen Arbeitsbereich je Konto. Der Papierkorb-Code entspricht
`c72e7d3cba7e2a58bd7d11cf4e6827e43856a147`. Die ergänzte Namensabfrage
für die Eigenschaften war beim Lauf bereits im Arbeitsverzeichnis.
Die Quelle der Einträge war die direkte Online-Liste der App. Der Testtreiber
setzte die Liste im Fenster und rief den Bestätigungsdialog sowie die
Papierkorbaktion der App auf. Er prüfte vor der Zustimmung die exakten
Testnamen und die Vorauswahl Abbrechen. Die lokale Sitzung erlaubte keinen
eigenen FUSE-Mount. Tastatur, Menü und Werkzeugleiste wurden in diesem Lauf
nicht einzeln bedient.

Je Dienst wurden eine Datei, ein Ordner mit einer Datei und eine Kontrolle
isoliert angelegt. Inhaltsvergleich mit SHA-256 vor dem Entfernen, danach
Prüfung der Rückmeldungen, der sichtbaren Liste und der Historie ohne lokale
Wiederherstellungskopie. Eine neue Anbieterabfrage sowie eine weitere Abfrage
in einem frischen Prozess bestätigten nur die unveränderte Kontrolle.

| Anbieter | Datei und Ordner | Kontrolle | Kontoname | Gesamt, belegt, frei | Browser und Wiederherstellung |
| --- | --- | --- | --- | --- | --- |
| Google Drive | bestätigt | identisch | erhalten | alle drei | bestätigt am 29.12. |
| OneDrive | bestätigt | identisch | erhalten | alle drei | bestätigt am 29.12. |
| Dropbox | bestätigt | identisch | erhalten | alle drei | bestätigt am 29.12. |
| iCloud Drive | bestätigt | identisch | erhalten | [alle drei im Nachtest](#icloud-speicher-im-installierten-linux-paket) | [direkt bei Apple bestätigt](#trash-11-icloud-wiederherstellung-über-apple), Browser offen |
| pCloud EU | bestätigt | identisch | erhalten | alle drei | bestätigt am 29.12. |

Beim ersten iCloud-Upload fehlte die Datei im Ordner. Der Treiber ergänzte
nur diese Datei und bestätigte alle drei Inhalte vor der Papierkorbaktion.
Bei OneDrive brach eine zusätzliche Auswahl von fünf Ordnern nach zwei
Entfernungen ab. Die genaue Ursache ist ungeklärt. Nach Prüfung der verbliebenen
Objekte gelang die Aktion für die drei übrigen Ordner. Bei einem unabhängigen
Nachtest mit fünf neuen befüllten Ordnern wurden alle fünf in einer einzigen
Auswahl bestätigt. Der unmarkierte Kontrollinhalt blieb auch nach Prozesswechsel
identisch.

| Kontrollinhalt | SHA-256 |
| --- | --- |
| Hauptlauf | `a986223c93efbec64bd4d463949d0bee218e20a391356cd1cd4781187a7a0337` |
| Fünfernachtest | `9c7cd729e62db20dfca9924361d54d4426c5327c8f5fbaa5160468dd405f67c8` |

### Direkte Anbieternachweise für TRASH-11

Am 28. Dezember wurden vorhandene Testobjekte über die Anbieter-Schnittstellen
lesend geprüft. Die Abfrage löschte keine weiteren Objekte.

* **Google Drive** zeigte Testdatei und Testordner mit dem Papierkorbfilter.
  Die Drive-API bestätigte die eindeutige Zuordnung über Namen und jeweilige
  Eltern-ID. Datei, Ordner und enthaltene Datei hatten `labels.trashed=true`,
  die Kontrolle `false`. Der erste Hashvergleich hatte die Testlaufkennung
  im Inhalt ausgelassen. Nach Abgleich mit dem ursprünglichen Testdatengenerator
  stimmten die SHA-256-Werte des Anbieters für alle drei Dateien.
* **Dropbox** meldete bei `files/get_metadata` mit `include_deleted=true`
  für beide exakten QA-Pfade `deleted` und für die Kontrolle `file`.
  Das belegt den Löschstatus. Die Wiederherstellbarkeit des Ordnerinhalts
  ist damit noch offen.
* **OneDrive, pCloud EU und iCloud** haben weiterhin nur die oben beschriebenen
  Nachweise zur Entfernung und zur unveränderten Kontrolle im aktuellen Lauf.

| Google-Drive-Objekt | SHA-256 laut Anbieter und Testdatengenerator |
| --- | --- |
| Testdatei | `5f3b9d4b6016ff1d5d9917e3ea58ba7b7aacaba87ab0257af0a62fa3687f966b` |
| Datei im Testordner | `ed124f42e03c68784fcb884969505567116bb5498e5ffa0b18be13782bcf648e` |
| Kontrolle | `a986223c93efbec64bd4d463949d0bee218e20a391356cd1cd4781187a7a0337` |

## Live-Wiederherstellung am 29. Dezember 2026

TRASH-11, Nachprüfung des Quell-App-Laufs vom 28. Dezember auf
`c72e7d3cba7e2a58bd7d11cf4e6827e43856a147`. Keine erneute Löschung.
Die Kennung stammte aus dem privaten Testprotokoll live-evidence.json.
Nur die zugehörigen Testobjekte wurden im jeweiligen Web-Papierkorb ausgewählt.
Die anschliessende Inhaltsprüfung erfolgte über den jeweiligen Online-Zugang,
getrennt vom Browser. Sie prüft keine automatische Aktualisierung der Paket-GUI.

| Dienst | Browserbefund | Rücklesen im ursprünglichen Testverzeichnis |
| --- | --- | --- |
| Dropbox | Datei und Ordner ausgewählt, Dialog mit Member.txt, drei Elemente wiederhergestellt | 3/3 SHA-256 identisch |
| Google Drive | Zwei ausgewählte Elemente als wiederhergestellt bestätigt | 3/3 SHA-256 identisch |
| pCloud EU | Member.txt im Papierkorb sichtbar, zweimal 1/1 wiederhergestellt | 3/3 SHA-256 identisch |
| OneDrive | Zwölf ausgewählte Elemente wiederhergestellt, einschliesslich beider Fünfergruppen | 3/3 SHA-256 identisch, Zusatzprüfung unten |
| iCloud Drive | Browser zeigt «Anmelden» | Nur die unveränderte Kontrolle bestätigt. Wiederherstellung offen |

Für alle vier vollständigen Hauptvergleiche stimmen File.txt, Folder/Member.txt
und die unmarkierte Kontrolle mit den drei oben dokumentierten SHA-256-Werten
des Hauptlaufs überein. In beiden OneDrive-Serien lagen Batch0 bis Batch4
mit je einer Member.txt wieder am Ausgangsort. Alle zehn Inhalte entsprechen
dem Muster aus Ordnerindex, Leerzeichen und jeweiliger Laufkennung.
Das Muster wurde anhand der ersten wiederhergestellten Datei rekonstruiert.
Für diese zehn Unterdateien liegen keine unabhängigen Vorher-Hashes vor.
Die zweite Kontrolle stimmt mit dem dokumentierten SHA-256 des Fünfernachtests
überein. Die anschliessende [Wiederherstellung bei Apple](#trash-11-icloud-wiederherstellung-über-apple)
bestätigte beide iCloud-Testobjekte samt ursprünglichen IDs und Inhalten über
die Anbieterschnittstelle. Der erneute Browserabruf in der vorhandenen
Codex-Sitzung zeigte das Apple-Anmeldeformular. Offen bleiben die
iCloud-Wiederherstellung über die Webseite und die Varianten mit echten
Sync-Clients.
Die [älteren Nachweise](abnahme-723/linux-723.md) zu Sync, Browser und
Wiederherstellung gelten für die dort genannten Builds.

## Paket und Dateisysteme

### Lokales Ersetzen und Sync-Ordner

Geprüft wurde das Linux-amd64-Paket 0.3.25rc15 aus
[`3dc000e4`](https://github.com/Niclas85/OpenCommander/commit/3dc000e4e71abbf812446b33976229dcd1b2ce9f)
mit lokalem Build-Commit `2c7e7945e14dc489bed52c048bde28306f0a58ec`
und identischem Git-Baum. Archiv-SHA-256
`b42806d863080f6b187046ad0f501cf99bf60c623a2cea41e5f9ec2259f757c3`.
110 Quelldateien im geprüften Manifest, Installation per `install-local.sh`
in isolierten Benutzerprofilen, X11 mit Xvfb und Openbox.

**TRASH-05 und REG-HISTORY-06, Teilnachweis.** Der
[Linux-Lauf vor der Korrektur](https://github.com/Niclas85/OpenCommander/actions/runs/52339368680/job/161878421687)
meldete 1’862 bestandene Tests und einen Fehler. Beim Ersetzen auf demselben
Laufwerk verwiesen Quelle und neu veröffentlichtes Ziel vor Abschluss des
Verschiebens auf dieselbe Datei. Im neuen Test zeigte sich das an zwei
Hardlinks. Die App legt nun eine unabhängige Kopie an und prüft sie. Erst
nach der Sicherung des Originals tauscht sie die Dateien auf geeigneten
Linux-Dateisystemen atomar aus und aktualisiert den Historieneintrag.
Während des Vorgangs ist zusätzlicher Platz für eine Dateikopie erforderlich.
Ist der atomare Austausch nicht verfügbar, bleibt die Kopie am Ziel und
die ursprüngliche Datei-ID kann sich ändern. Beide Varianten bestanden
im Quelltest `test_history06_local_publication_is_independent_until_commit`.

Im installierten Paket wurde links mit Strg+X ausgeschnitten, rechts mit
Strg+V eingefügt und «Ersetzen» gewählt. Geprüft wurden die Ziel-ID, die
gesicherte Vorgängerdatei und der einzelne Eintrag in der Historie.
Nach regulärem Schliessen und erneutem Start stellte Strg+Z die beiden
ursprünglichen Datei-IDs wieder her und leerte die Historie. Die unmarkierte
Kontrolle blieb unverändert. Beide Prozesse endeten mit Status 0.

| Inhalt | SHA-256 vor dem Verschieben und nach der Rücknahme |
| --- | --- |
| Quelle | `095c5703b443dce5c2814435c43e938397ce1bbe0b0c8a646a15e9e8f7d0c2c9` |
| Altes Ziel | `a58542c8d4f65ba86c28d8c6e4eb01bffd2687edeb39b88246ac5792f85489e3` |
| Kontrolle | `b78c77c8ceac7f72d780c3d4682e9a1823cbf1920ef50242e3df3e49fdff707d` |

**TRASH-11, Sync-Ordner.** Das Paket erkannte zwei individuell benannte
Verzeichnisse aus synthetischer Dropbox- und OneDrive-Konfiguration. Entf
zeigte je den passenden Dienst mit Auswahl zwischen Website und Verbindungen.
Abbrechen liess beide Dateimanifeste unverändert. Zehn Quellprüfungen
bestanden, darunter eine mehrdeutige Zuordnung, bei der kein Anbieter
vorausgewählt wird. Die Konfiguration dient ausschliesslich der Navigation.
Installierte Sync-Clients mit echten Platzhaltern und Uploads bleiben offen.
Der OneDrive-Pfad folgt der Option
[`sync_dir` des Linux-Clients](https://github.com/abraunegg/onedrive/blob/master/config).

### Privater Paketnachtest mit Kontonamen

Die für die Kontonamen getestete Ubuntu-amd64-Anwendung ist 0.3.25rc15 aus lokalem
Commit `d59acb264d7b2196a3c99b0a9a2beacbf7b1e044`. Der GitHub-Commit
[`e11d77c4`](https://github.com/Niclas85/OpenCommander/commit/e11d77c4ed31963fdce7ff59fb1186fd6ea6105a)
hat denselben Git-Baum. Das private Archiv hat SHA-256
`bf9b2720faf6ce373b1c6c02cf6fd3f8c356268af09e332c124ee5b600a6a12b`.
Die Paketprüfung bestätigte alle 110 Quelldateien und die mitgelieferte eigene
Google-Desktop-Registrierung. Diese Konfiguration und das Paket bleiben lokal.

Nach dem erfolgreichen Kurztest folgte die Installation über install-local.sh
in einem isolierten Benutzerprofil mit eigenem X11-Desktop und D-Bus.
Ein Rechtsklick auf jeden der fünf Online-Orte und die Auswahl von
„Eigenschaften“ ergaben im echten Paket fünf aktive Konten mit Namen.
Google Drive, OneDrive, Dropbox und pCloud lieferten je drei Speicherwerte.
iCloud meldete keine Speicherwerte und die App kennzeichnete alle drei Felder
entsprechend. Die Messung protokollierte weder Kontonamen noch Kapazitäten.
Der Testtreiber versuchte nach der fünften Abfrage irrtümlich, auf ein
fehlendes Prozessobjekt zu warten. Zwei getrennte Starts mit regulärem
Schliessen über Alt+F4, Exitcode 0 und freigegebener Profilsperre bestanden.

### Frühere Teilprüfungen

* Privates amd64-Paket aus lokalem Commit `d6e17d899a6c1aa8bc221197de15db250d38ac55`,
  inhaltsgleicher GitHub-Baum `c72e7d3cba7e2a58bd7d11cf4e6827e43856a147`.
  SHA-256 `aeff327bc3116e12892a14ca9025a93c448286ee994be6bfd101b104bc6fb596`.
  109 Quelldateien im Manifest, Paketprüfung ohne Fehler. Private bestehende
  Google-Desktop-Registrierung erkannt. Keine neue Browserfreigabe geprüft.
  Entpackter X11-Kurztest bestanden. Nach Installation im isolierten Benutzerprofil
  kopierte F5 einen Ordner mit 40 Dateien zu je 2048 Byte. Strg+Z entfernte die
  Ausgabe aus der normalen Ansicht und erhielt alle 40 Dateien in der privaten
  Rücknahmeablage. Der anfängliche Test auf ein vollständig leeres Verzeichnis
  war zu streng. Der nachträgliche Vergleich derselben Ausgabe mit
  `verify_copy_undo` bestätigte Inhalt, Originale und leere Historie.
* [NTFS und exFAT](https://github.com/Niclas85/OpenCommander/actions/runs/52336523560)
  bestanden auf zwei neuen 64-MiB-Abbildern mit dem Linux-Dateimodul aus
  `c72e7d3c`. Je 20 Dateien, drei abgewiesene ungültige Namenspläne,
  Umbenennen, erneutes Öffnen der Historie, Rücknahme und SHA-256-Vergleich.
  Hardwareauswurf und NAS bleiben getrennt.
* [FILE-11](https://github.com/Niclas85/OpenCommander/actions/runs/52336010209/artifacts/18066349807)
  bestanden am Paket `b28cc64b` mit SHA-256
  `5cd2eb806258f35ccd0b4cf4d4f308d56735e87195fc3eeae1531e9511431c91`.
  Schreibschutz, voller Datenträger, Fortsetzen und Integrität geprüft.
* [Externe Dateigesten](https://github.com/Niclas85/OpenCommander/actions/runs/52334649394/artifacts/18067211621)
  und [Installation](https://github.com/Niclas85/OpenCommander/actions/runs/52334649394/artifacts/18065493751)
  am Paket `068f21ed` bestanden. Fünf Thunar-Teilprüfungen, Export nach
  Ristretto und sieben Installations- und Navigationsprüfungen. Nautilus bleibt
  für den aktuellen Stand separat offen.

## Automatisierung und Grenzen

Die 20 gezielten Nachtests zu Laufwerksanzeige, Transferansicht, Drag-and-drop
und OneDrive-Menü bestanden auf X11. Die vier Prüfungen für Baum und Ablageziel
bestanden nach Korrektur der Testgeometrie auch ohne Bildschirm. Die
13 Kontonamen- und Eigenschaftstests bestanden mit kontrollierten Antworten.
Die Zahlen überlappen und werden nicht zum Fallzähler addiert.

Der [Linux-Lauf zu 3dc000e4](https://github.com/Niclas85/OpenCommander/actions/runs/52344716338/job/161896733017)
endete mit 1878 bestandenen und zwei fehlgeschlagenen automatisierten Tests.
Der Fehler beim Ersetzen mit Hardlinks trat nicht mehr auf. Beide Fehler
betrafen die iCloud-Testkonfiguration. Der lokale Nachtest zu baa5e051
bestand für beide. Separat scheiterte der Desktop-Schritt START-03 mit
Thunar. Details unten bei „Ausstehende Bestätigungen und Ordnerstandard“.
Kein gezielter
FILE-14- oder F6-Wiederanlauf. Die lokalen Prüfungen belegen keine vollständige
Freigabe. Der öffentliche APT- und Snap-Stand blieb unverändert.

## Debian-Paket und Schlüsselbund

Das Paket benötigte für die Schlüsselbundbrücke zwei bisher nicht deklarierte
Abhängigkeiten. Der Paketbau verlangt jetzt die ausführbare Brücke und
deklariert `python3-gi` und `gir1.2-secret-1`. Die Upgrade-Prüfung lädt bei
entsprechenden Paketen die Secret-Schnittstelle mit dem System-Python.

Quellbaum `ebcce4b80601de9218d54362301a0beb9cb84255` mit ergänztem
Paketbau, private Version `0.3.25~rc15+qa1` auf amd64, ohne OAuth-Datei.

| Bestandteil | SHA-256 |
| --- | --- |
| Archiv | `dfe9ac386ef951748a6cf3119eb935a3667e134d0abe460c242a4900438a2996` |
| opencommander | `6d56fa66f1abea28268e043e80fa8bb4d1b45f3acee4e2b004b81f643c13a26a` |
| opencommander-qt | `e684f43b1a6bc687d272a11a6a618daa617ed90cf14a3a343113ea5627c9fb92` |

Beide Pakete mit dpkg-deb in ein gemeinsames Testverzeichnis entpackt.
Unter Xvfb und Openbox mit eigenem D-Bus und GNOME-Schlüsselbund zwei
synthetische Drive-Profile angelegt. Beide Einträge fehlten anfangs im
Schlüsselbund. Vor jedem der zwei Starts wurde je Profil eine eigene
Sitzungsdatei auf tmpfs mit einer neuen Testkennung bereitgestellt. Nach
Alt+F4 endete die App jeweils mit Status 0. Alle vier Vergleiche der
Schlüsselbundeinträge über die Paketbrücke mit dem erwarteten Inhalt
bestanden. Die Werte blieben nach Entfernen der Sitzungsdateien abrufbar.

Der Versuch belegt das Speichern aktualisierter Sitzungen. Die Wiederanmeldung
nach einem Rechnerneustart, die Token-Erneuerung beim Anbieter und ein
APT-Upgrade auf diesen privaten Build bleiben unbestätigt.

Die [ARM64-Upgradeprüfung](https://github.com/Niclas85/OpenCommander/actions/runs/52341458681)
auf Ubuntu 22.04 und Debian 12 bestand mit den bereits öffentlichen Paketen.
Der Veröffentlichungsschritt wurde übersprungen.

## Anbieterwechsel bei gesperrtem Schlüsselbund

Der X11-Dialog liess nach einem simulierten Speicherfehler einen Anbieterwechsel
zu, während die nächste Aktion noch die vorherige Anmeldung speicherte.
Der neue Test war vor der Korrektur rot. Beide Varianten bestanden danach
mit simulierter Dropbox-Anmeldung und simuliertem Schlüsselbund. Erneut
versuchen speicherte nach nur einem Anmeldeaufruf im zweiten Versuch.
Eine explizite neue Anmeldung verwarf die ungespeicherte Sitzungsdatei
und gab die Anbieterauswahl wieder frei. Kein Live-Widerruf.

## Ausstehende Bestätigungen und Ordnerstandard

Lokales amd64-Paket aus `1f3a88185df01760079df0ebc972c83803a4adad`,
gleicher Git-Baum `051b8312efdebf8b0d49a32c5eeafd14d49bea20` wie
`baa5e051c44c1c32643867bb2a0f4a13af3f74ce` auf GitHub.
SHA-256 des Archivs
`64dd28aa49ccd6297840c18e65f85564997edfc376c171e284297a1639d71dee`.
Privates X11 mit Xvfb und Openbox, Benutzerinstallation per install-local.sh.

**TRASH-11 bleibt teilweise geprüft.** Die automatisierten Tests reproduzierten
den Verlust der ausstehenden Namen bei fehlender erster Antwort und bei
Teilerfolg. Nach der Korrektur bleiben die Namen bei 0/2 und 1/2 erhalten.
Bei einem simulierten Schreibfehler vor dem Versand ging keine Anfrage ab.
Ein fehlgeschlagener Browserstart bot in fünf getesteten Sprachen die
Adresse zum Kopieren an. Die Zwischenablage änderte sich erst beim Klick.
Die neuen Hinweise sind in allen 20 Sprachkatalogen vorhanden.

Im installierten Paket zeigte eine synthetische Historie pCloud, Datum,
Uhrzeit, 0/2 und QA one.txt. Der Klick übergab
`https://my.pcloud.com/#page=trash` an einen isolierten xdg-open-Testempfänger.
Beide offenen Namen blieben gespeichert. Das Paket beendete sich regulär.
Die Kartenbeschriftung wurde visuell geprüft, da die Bedienungshilfe bloss
den Listentitel meldete. SHA-256 des Bildausschnitts
`9a83c903f9698eac86faebb3d346f36b2cabe0abe6be14f1f2fef2f1af3ebc23`.
Zum späteren Live-Nachweis siehe die Wiederherstellung am 29. Dezember.

**START-03 mit Nautilus bestanden.** Der ältere
[Linux-Lauf mit Thunar](https://github.com/Niclas85/OpenCommander/actions/runs/52344716338/job/161896733017)
überschritt beim Schliessen die Wartezeit. Sechs weitere Installationsszenarien
bestanden dort. Lokal ersetzte OpenCommander nach Zustimmung im isolierten
Profil Nautilus als Ordnerstandard. Nach regulärem Neustart erschien keine
erneute Frage. GIO öffnete den Testordner im bestehenden Fenster mit
unveränderter Datei (SHA-256
`20d0d559fc2c8aef5e614ff0631734215996cdfbf8ba91385471b040d4796e4d`).
Die erste lokale Belegsicherung scheiterte am fehlenden ImageMagick.
Der vollständige Nachtest einschliesslich GDK-Fensteraufnahme bestand
(Bild-SHA-256 `d5c736e3d2fd95e719fde85940689d006cc4d94d40593f275fb0b2f09ae1f93d`).
Die Ursache der Zeitüberschreitung mit Thunar ist damit nicht geklärt.

**iCloud, automatisiert.** Zwei simulierte Tests zu Anbieterlimits und
Fehlerbehandlung samt Abbruch bestanden mit einer eigenen Drive-Konfiguration.
Ein leeres Profil bleibt ein Speicherfehler. Keine neue Live-Anmeldung.

## Schlüsselbund im Snap

Der [private Snap-Test](../release/linux/snap.md#privater-schlüsselbundtest-vom-28-dezember-2026)
zu `d1a6ecf9` belegt die Kontentrennung bei simuliertem Revisionswechsel,
die Prüfung des flüchtigen Speichers und den Paketinhalt. Die
Store-Installation und die Hostberechtigungen blieben unverändert.
Der [Nachtest mit AppArmor](../release/linux/snap.md#snap-unter-apparmor-am-29-dezember-2026)
belegt zwei echte App-Starts und separat den Zugriff der Paketbrücke auf
zwei synthetische Anmeldungen nach dem Wechsel von x1 auf x2. Beide
Revisionen verwendeten dasselbe lokale Paket aus `6c4470e0`.

## FUSE-Einrichtung und erneuter Verbindungsversuch

GitHub `75e85cb97b91883db46971c6cda28e17855a9513`, lokal
`468dbf4ab384962781d3c0bc4a67cf12f6261dae`, gemeinsamer Git-Baum
`2d5f557fc9e2c88b9ec7e0afec24b58c3e2a4261`.
SHA-256 des amd64-Archivs
`9e4ba3eecc5aff1d4535d72c11dd0903af5bfdf65940926290dba78934c47aaa`.

* Vier automatisierte X11-Fälle bestanden. Die App bietet bei fehlendem
  Hilfsprogramm auf Ubuntu und Debian die Paketverwaltung an. Eine fehlende
  Zuordnung führt zur manuellen Anleitung. Bei verweigertem Einhängen entfällt
  die Paketaktion. Eine simulierte Dropbox-Anmeldung mit anschliessendem
  Mount-Fehler ergab einen Anmeldeaufruf, zwei Mount-Aufrufe und genau ein
  unverändertes Profil. Die neuen Texte sind in 20 Sprachen vorhanden.
* Im über install-local.sh eingerichteten Paket öffnete der Klick auf einen
  synthetischen Alias in der Orteleiste den Dialog. Im Suchpfad der App fehlte
  das Hilfsprogramm absichtlich. Erst nach dem Klick empfing das isolierte
  Ersatzprogramm `apt:fuse3`. Die Wiederholung zeigte erneut den FUSE-Hinweis.
  Konfiguration und Datei blieben bytegleich, die App schloss regulär.
  SHA-256 der Datei `c836b4e656f974b4f0195cf8732db50c7c0291f7cd5250885bc0bdce306fddcf`.
  Es gab keine Systeminstallation. Das lokale Einhängen für die fünf
  Live-Konten bleibt offen.

### Nachtest der Ordnerzuordnung und SFTP

Der [Paketbeleg für die Installation](https://github.com/Niclas85/OpenCommander/actions/runs/52347259029/artifacts/18071937318)
für `e4e38486b2e4dcffb15e3aeb070d9380a370ec15` enthält sieben bestandene
Szenarien (START-02, START-03, START-04, START-05, START-07, START-10,
NAV-02). START-03 mit Thunar bestätigte nach Neustart OpenCommander als
Ordnerstandard und öffnete den Zielordner. Der frühere Timeout trat in
diesem Lauf nicht auf. Die Ursache bleibt ungeklärt.

[SERVER-01](https://github.com/Niclas85/OpenCommander/actions/runs/52347259029/artifacts/18072865535)
bestand auf dem Ubuntu-Runner mit demselben Paket. Upload und Download
stimmten lokal und über SFTP per SHA-256 überein. Die Anmeldung wurde
in diesem Test nicht gespeichert. SHA-256 des Pakets beider Nachweise
`a9a677f1b9732dbcbaaff27cbb84655643f7a13e610857535044b1681f2dee9a`.

## TRASH-11 mit mehreren Online-Orten

GitHub `fa14229dcc170f507adac41ebd6f931401a6aa92`, lokal
`03736c8207c3de1c3d43aa2010133e7581e79261`, gemeinsamer Git-Baum
`28b0c170344e33258c34fe1fa7168ba0528581b7`. SHA-256 des amd64-Archivs
`8dccae867c5c8979230b6016ba4bc6d0d4c5fd37158bc4cfc82b1d2b19381b52`.

Ein neuer X11-Test zeigte, dass nach einer Umbenennung der Quellpfad
den neuen Namen verwendete, während die Wiederherstellungshilfe den
ursprünglichen Namen nannte. Der gespeicherte Name und die zugehörige
Wurzel bestimmen jetzt die Darstellung des damaligen Pfads. Bestehende
Einträge ohne diese Daten bleiben lesbar. 13 gezielte Tests bestanden
nach der Korrektur. Die Katalogprüfung bestätigte beide neuen Hinweise
in allen 20 Sprachen. Die Bezeichnung „Zuletzt gelöscht“ entspricht der
[deutschsprachigen Apple-Anleitung](https://support.apple.com/de-ch/guide/icloud/mmae56ea1ca5/icloud).

Das per install-local.sh eingerichtete Paket öffnete eine synthetische
Historie mit zwei konfigurierten iCloud-Orten im privaten X11-Desktop.
Die [Historie](linux-paritaet-2026-12-28/trash11-history.png) und
[Info](linux-paritaet-2026-12-28/trash11-info.png) zeigten durchgehend
„QA B original“ für die frühere Aktion, obwohl der Ort jetzt „QA B renamed“
hiess. Der lokale Testempfänger bestätigte exakt die öffentliche Adresse
`https://www.icloud.com/iclouddrive/`. Der Verlauf blieb unverändert.
Keine neue Live-Löschung. Die App kann das im Browser angemeldete Konto
nicht prüfen. Die iCloud-Wiederherstellung bleibt offen.

## AUTH-07 und AUTH-12 beim Beenden

GitHub `98a31a2ed98281ec804611b8b97c6310dbd145c9`, lokaler Build
`6fe97ad6ce37eef8d4d67c72a71a45b648cca8e4`, identischer Git-Baum
`b36a5e24739de3aea52292224eb0a878e11b6d21`.
SHA-256 des amd64-Archivs
`89cea64711869a23fc046875289fdd77af581430002a010aecfed1e9eb4b68bc`.

**Fehler und Korrektur.** Die App hatte das Fenster vor dem letzten
Speicherversuch geschlossen. Ein Fehler war dann nur im Terminal sichtbar.
Wenn der Anbieter die Sitzung während des Schreibens erneuerte, konnte
die ältere Version im Schlüsselbund verbleiben. Drei neue Tests
reproduzierten diese Fehler. Die App prüft jetzt nach dem Schreiben nochmals
den Sitzungsstand. Sie begrenzt die Zahl der Versuche und bietet bei einem
Fehler vor dem Schliessen einen erneuten Speicherversuch an. Wer ausdrücklich
„Trotzdem beenden“ wählt, kann beim späteren Start eine erneute Anmeldung
benötigen.

**Automatisiert.** Sechs unterschiedliche Fälle bestanden lokal. Geprüft
wurden eine simulierte Erneuerung während der Speicherung, erneutes Speichern
und ausdrückliches Beenden nach Fehler, getrennte Behandlung zweier Konten,
die Texte in 20 Sprachen und der gespeicherte Stand paralleler Kopieraufträge
beim Schliessen. Der simulierte Schlüsselbundfehler bei einem Konto verhinderte
die Speicherung des zweiten Kontos nicht.

**Installiertes Paket.** Isolierter X11-Desktop, eigener D-Bus, privater
GNOME-Schlüsselbund und synthetisches Drive-Profil. Eine vorübergehend leere
Arbeitsdatei löste die Warnung aus. Hauptfenster und Profilsperre blieben
erhalten. Nach Bereitstellung des gültigen synthetischen Sitzungsstands und
Klick auf „Retry saving“ beendete sich die App mit Code 0 und gab die Sperre
frei. Die Prüfung entfernte die Sitzungsdatei, las den gespeicherten Wert
über die mitgelieferte Brücke aus Secret Service und bestätigte die exakte
Übereinstimmung. Der Testeintrag wurde entfernt und seine Abwesenheit geprüft.
Kein echter OAuth-Widerruf, keine Live-Erneuerung und kein Rechnerneustart.

### Abgeschlossener Linux-Lauf zum früheren Paket e4e38486

Der [Linux-Job 161905448017](https://github.com/Niclas85/OpenCommander/actions/runs/52347259029/job/161905448017)
bestand einschliesslich der beiden korrigierten iCloud-Testprofile. Pytest
meldete 1889 bestandene Tests und zwei Warnungen zu os.fork im
HISTORY-06-Test. Diese Zahlen gehören zum früheren Commit. Sie werden
weder als Live-Tests noch als zusätzliche Abnahmefälle gezählt.

## Live-Erneuerung für Google Drive und OneDrive

Paket zu `98a31a2ed98281ec804611b8b97c6310dbd145c9`, lokaler Build
`6fe97ad6ce37eef8d4d67c72a71a45b648cca8e4`. Archiv-SHA-256
`89cea64711869a23fc046875289fdd77af581430002a010aecfed1e9eb4b68bc`.

Beide vorhandenen QA-Profile enthielten beim Start bereits abgelaufene
Zugänge. Die Prüfung änderte keine Ablaufzeit. Sie verwendete Kopien im
privaten GNOME-Schlüsselbund und einen begrenzten QA-Startordner je Dienst.
Die Google-Konfiguration verwendete eine eigene Client-ID und drive.file.
Die installierte Linux-App fragte unter X11 im Dialog „Verbindungen“
nur den jeweiligen QA-Ordner per Metadatenabfrage ab. Der erste Testtreiber
ermittelte die beiden aktiven Zustände, scheiterte jedoch an der fehlenden
Prozessreferenz. Die Tabelle stammt aus dem vollständigen Folgelauf.

| Anbieter | Erststart | Neuer Zugang mit künftiger Ablaufzeit | Nach Neustart ohne Sitzungskopie | Übereinstimmung mit Schlüsselbund |
| --- | --- | --- | --- | --- |
| Google Drive | aktiv | ja | aktiv | ja |
| OneDrive | aktiv | ja | aktiv | ja |

Beide Prozesse beendeten sich mit Code 0 und gaben die Profilsperre frei.
Nach dem ersten Beenden unterschied sich der Zugang jeweils vom
ursprünglichen, und die QA-Wurzel blieb gleich. Der Test verglich die
erneuerten Werte im Speicher mit den privaten Sitzungsdateien (0600)
und entfernte die Dateien. Beim erneuten Start erhielt die App exakt
die im ersten Lauf erneuerte Sitzung, ohne Browseranmeldung. Die gemeinsame
Konfiguration blieb leer. Der Test entfernte beide Schlüsselbundeinträge
und die privaten Testbereiche. Keine Änderung der Originalprofile.
Dieser Nachweis betrifft den App-Neustart und den Online-Status. Ein
Rechnerneustart und das Öffnen der Ordner über FUSE bleiben offen.

## AUTH-09 und REG-AUTH-03 im Google-Dialog

GitHub `7810c0ab40d44890a06a53d582ef6d0c8ba83127`, lokaler Build
`0429977f8f0ec1565aad7c0f19440a4460c85883`, identischer Git-Baum
`af6d393754fea4954a803e460bfbf5564dace3b4`. SHA-256 des amd64-Archivs
`4aa150e5c5d49dab706f5a7495431719753d49876a60070e8547e7ca981a151f`.

**Korrektur.** Beim erneuten Anmelden startete die Vorbereitung des Backends
trotz fehlendem oder nur aus Leerzeichen bestehendem Secret. Beim expliziten
Clientwechsel fehlte im neuen Profil der bisherige Zugriffsumfang.
Drei gezielte Tests schlugen zunächst fehl. Nach der Korrektur bestanden
17 automatisierte Tests zu OAuth-Feldern, Konfiguration, bisherigem Profil
und erneuter Anmeldung. Fehler beim Lesen des bisherigen Google-Profils
stoppen die Anmeldung. Der Hinweis zum erforderlichen Paar liegt in 20
Sprachen vor.

**AUTH-09 mit gleichwertigem Nachweis.** X11, Openbox, install-local.sh,
synthetische Registrierung und ein lokaler Ersatz für rclone. Die Prüfung
bediente den gespeicherten Google-Ort über das Kontextmenü und die erweiterten
Felder des installierten Pakets. Der Ersatz prüfte die tatsächlich übergebene
Konfiguration beim Aufruf von config update und beantwortete die Anfrage
vor dem Browserstart.

| Bedienung | Nachweis |
| --- | --- |
| Nur Client-ID | Hinweis nennt das fehlende Secret. Kein Backendstart. |
| Vollständiges anderes Paar | Eigener Autorisierungsvorgang für eine neue Profil-ID mit dem zweiten Paar und drive.file. Kein bisheriger Zugang im neuen Profil. |
| Beide Felder leer bei erneuter Anmeldung | Bestehendes Paar und drive.file übernommen. Alte Konfiguration blieb bytegleich. |
| Expertenoption nach Eingabe aus- und einschalten | Beide Felder über die Bedienungshilfe als leer bestätigt. Anschliessend nur die ID eingegeben und vor dem Browserstart abgewiesen. |

Die örtliche Prüfautomatisierung erreichte das Kontextmenü zunächst nicht
per Tastatur. Der Klick auf „Bearbeiten“ funktionierte. Alle drei abgeschlossenen
Paketläufe beendeten sich regulär. Kein Dialog der Originalkonten wurde
geöffnet. Der frühere 723-Abgleich zählt AUTH-09 bereits als gleichwertig
geprüft. Der historische Fallzähler bleibt unverändert.

**Getrennt offen.** REG-AUTH-03 verlangt zusätzlich den Wechsel zwischen zwei
echten Desktop-Registrierungen. Die Live-Erneuerung einer vorhandenen
Google-Verbindung belegt diesen Wechsel nicht. REG-XP-108 erfordert zusätzlich
den Standard-Browserweg, den Erstanmeldepfad und die Kontingentprüfung.

### Lokalisierte Hinweise im Google-Anmeldedialog

Die Hinweise zur normalen Browser-Anmeldung, zur gebündelten
Registrierung, zum Google-Anmeldelimit und zur eigenen Desktop-App
verwenden alle 20 Oberflächensprachen. Ein Sprachwechsel aktualisiert
den sichtbaren Hinweis im geöffneten Dialog. Die Client-Felder
bleiben bei der Standardanmeldung eingeklappt.

Sieben gezielte Qt-Tests bestanden. Im entpackten Ubuntu-Paket
`a93d2c59` wurde der Dialog bei 1366 × 768 und 150 Prozent auf
Französisch, Arabisch und vereinfachtem Chinesisch geprüft.
Die Browser-Schaltfläche war sichtbar. Nach Öffnen der
Expertenoption lag das maskierte Secret-Feld vollständig im
sichtbaren Scrollbereich. Arabisch verwendete die Leserichtung
von rechts nach links. In diesem Durchgang wurde keine
Autorisierung gestartet.

- Paket-SHA-256 `25a61d741d3af6ceaec11d706128a6482c1df743f2251acb02fdb9a7c20df1fb`
- Quellbaum auf dem Entwicklungsbranch `afd7b57d0d884fcb9aa3eb367ca2781f3f5a5a62`
- [Paketnachweis der Dialogprüfung](linux-nachweise-2026-12-28/google-oauth-dialog-locales.json)

## Kopieren und Tastaturstart

**JOB-01.** Entwicklungscommit `c9f5654b266c2d32619d4f845d5f99a73d559dda`,
lokaler Build `801b4f6197bf49cb158073e9e433457e533e1a0e`, x86_64-Paket
SHA-256 `df8e0642ad58f680a03526004e452b11a726caa8993b09a87bc0fc166af4920a`.
Acht gezielte X11-Tests bestanden. Beim Zählen des zweiten Ordners waren
1 MiB bereits anonym geschrieben. Das Zielverzeichnis war leer. Die fertige
Datei hatte dieselbe Inode. Die Karte zeigte gezählte Mengen ohne erfundene
Gesamtsumme. Abbruch, Änderung und fehlende Unterstützung wurden mitgeprüft.
Der zeitliche Ablauf ist im Engine-Test belegt. Im privat installierten Paket
unter Xvfb und Openbox wurden zwei Ordner per Strg-Klick ausgewählt und mit
Strg+C und Strg+V kopiert. Alle 22 Dateien, Quellen und Zielkontrolle stimmten
per SHA-256. Das Manifest der relativen Namen und SHA-256-Werte hatte den Hash
`eb9930cb7dac75270162902a07848970bc2449adeefa776d234758c3c62cd41a`.

**PROP-07.** Ohne Mausklick scheiterte dieselbe Kopie nach Start des ersten
Pakets. Der linke Bereich war als aktiv markiert, die Dateiliste hatte keinen
Fokus. Entwicklungscommit `3f09416b15a58d9299ad8bd0a1a46ecc8ddc7921`,
lokaler Build `ea864b0217061421b3966cd279c0e2634e599493`, x86_64-Paket
SHA-256 `bb11b4efd06184dff13bb5ed010098f6dc759e29efd05e75e54ad4be405b1dd3`.
Mit Strg+A, Strg+C, Tab und Strg+V direkt nach dem Start stimmten im neuen
Paket alle 22 Dateien und die Kontrolle mit demselben Manifest überein.
Regulärer Abschluss per Alt+F4. Sechs von neun Fokusprüfungen scheiterten
unter Xvfb ohne Fenstermanager. Mit Openbox und separat im Qt-Offscreen-Test
bestanden jeweils alle neun. Die gesamte Auflösungs- und Dialogmatrix ist
damit nicht erneut geprüft. Der historische Zähler bleibt unverändert.

**REG-QUEUE-07.** Entwicklungscommit `dfd75e4d2864891f87f1ef95e8fd9fca599a029f`,
lokaler Build `882db42509ee3cb9280035239ee2991a3e50283d`, x86_64-Paket
SHA-256 `e43d0ee7110daccd0eddf549b7af1b63629eec6751d9416f09aa95b20cf8bd35`.
Die alte Anzeige leitete die Restzeit allein aus den Bytes ab. Jetzt müssen
bei mehreren Dateien beide Hochrechnungen innerhalb eines Faktors zwei liegen.
Fünf gezielte X11-Tests bestanden. Zwei echte Kopien mit je acht Dateien
lieferten die Zähler. Kontrollierte Zeitwerte prüften die Anlaufphase,
Stillstand, erneuten Fortschritt, den Ausschluss früherer Arbeit und den
Wechsel von höchstens 99 Prozent auf 100 Prozent nach Bestätigung.

Im isoliert installierten Paket 0.3.25rc15 auf ext4 wurden die Details über
den Pfeil der laufenden Karte geöffnet. Der erste Beobachtungsversuch mit
800 Dateien auf tmpfs lieferte keinen sichtbaren Beleg. Die kompakte Karte
beim Folgelauf mit 2000 Dateien zeigte nur den Fortschritt. Für die Wertung
zählen die beiden Läufe mit ausgeklappten Details.

| Daten | Während der Kopie | Abschluss |
| --- | --- | --- |
| 1200 × 16 KiB | 321 Dateien, 5,0 MiB, 2,5 MiB/s, ca. 5 s. Später 887 Dateien, 13,9 MiB, ca. 1 s | 1200/1200, 100 %, keine Restzeit |
| 1199 × 128 B und 1 × 16 MiB | 308 Dateien, 38,5 KiB, 19,0 KiB/s, keine Schätzung. Auch beim Abschliessen der Schreibvorgänge keine Schätzung | 1200/1200, 100 %, keine Restzeit |

Alle Quellen, Zieldateien und die unmarkierte Kontrolle stimmten per SHA-256.
Manifestwerte für gleich grosse und gemischte Dateien in dieser Reihenfolge
`62c2e61b7874822219a5b99bd7f7fd9a9ad67f34e463ab5990eee9b66a13c4ab` und
`25a35fcdc911fb21bea7ed08c65d3bad1c66a432834e9a8ee342278b7506cf13`.
Die Zeitgrenzen bei Unterbrechung und Wiederaufnahme sind automatisiert
belegt. Ein echter Netzausfall war kein Teil der lokalen Paketprüfung.

## Abschlusskarte nach Neustart

REG-QUEUE-08, Teilnachweis mit Entwicklungscommit
`e8844ee5cd3a1716652d9afee2590ddce599092d`, lokal
`00a033a6eaca8697c79ff6da0ba4522458a62a55`. Paket 0.3.25rc15 x86_64
SHA-256 `6969a4fc54c00e30712147dc9585468dc02a19d5f2ee4e5da31b1c8eefb586ac`.

Die lokale Kopie war abgeschlossen, doch beim Abbrechen nach dem Neustart
erschien die Karte als abgebrochen. Vor der Korrektur schlug der Test
`test_cancel_after_history_commit_finishes_card_once` mit diesem Befund fehl.
Die App sichert jetzt die abschliessenden Zähler nach Bereinigung und
Speichern der Historie. Der späte Abbruch akzeptiert den Beleg nur bei
passenden abgeschlossenen Wurzeln, Historieneinträgen und bei Cloud-Zielen
auch bestätigten Anbieterwerten. Für unbekannte Grössen zeigt die Karte
einen Strich. Sieben gezielte Prüfungen bestanden, einschliesslich lokaler
Rücknahme, normalem Abbruch, simuliertem Drive- und Dropbox-Ziel und Qt-Karte.

**Paketprüfung.** Der Testtreiber bereitete mit der Kopierengine einen
isolierten Auftrag mit simuliertem Google-Drive-Ziel vor. Er unterbrach
vor dem Speichern der Abschlusskarte und hinterlegte als letzten sichtbaren
Fortschritt 0/1. Das privat installierte Paket startete auf X11 mit Openbox.
Nach Klick auf Abbrechen zeigte die Karte auch nach Neustart 100 %, 12 B von
12 B und 1 von 1 Dateien. Genau ein Historieneintrag blieb erhalten. Inodes,
Änderungszeiten und Prüfsummen von Quelle, Ziel und Sicherung blieben gleich.
SHA-256 für Quelle und Ziel
`6a5f63424a0c878f3b23b7a85dd453523605762e73f536f968f874e57f565d7e`,
für die Sicherung
`f726aa6fad8d88087929664b2f5cc7095d440fabc943f777697caae8475f7945`.
Die Prüfung umfasste keine Live-Verschiebung zwischen Dropbox und Google
Drive. Die beidseitige Rücknahme mit echten Anbieter-IDs bleibt offen.

### Suchzeit der Desktopprüfung

Im [älteren Linux-Lauf](https://github.com/Niclas85/OpenCommander/actions/runs/52350572602/job/161916891381)
bestanden 1902 automatisierte Tests mit zwei Warnungen. Die Desktopgruppe
lief bei ARCH-04 in das Vier-Minuten-Limit. Der Testtreiber beendet die Suche
für Einzelbedienelemente jetzt beim ersten sichtbaren, vollständig geprüften
Treffer. Abfragen nach mehreren Treffern behalten ihre bisherige Bedeutung.
Im Paket e8844ee5 lieferten beide Sucharten dasselbe erste AT-SPI-Objekt für
Hilfe, rechte Adresszeile, linke Ordnerzeile, rechte Dateizeile und den
Kartentitel. Die Suche nach einem fehlenden Element blieb leer. Die lokale
Einzelprüfung belegt keine Laufzeit der ganzen Gruppe auf GitHub.

## NTFS und Schreibschutz

**REG-NTFS-02 bestanden.** Fünf automatisierte Beispiele mit unterschiedlichen
Treiberangaben schlugen vor der Korrektur fehl. Danach bestanden zehn
gezielte Prüfungen. Bei fehlendem GNOME-Dateidienst ergänzt Linux die
Eigenschaften anhand des geöffneten Eintrags und seiner Einhänge-ID.
Bestätigter Schreibschutz hat Vorrang vor widersprüchlichen Angaben.
Fehlende Schreibrechte einer einzelnen Datei ändern den Einhängemodus nicht.

* Lokal `84a7a5ce8478871cf8f7223b7759ba5556adf8ec`, Entwicklungscommit
  `ad514a369454a30b8b947210c7abbdc9cfa823ec`, Paket x86_64 SHA-256
  `42ba2c146baaf8d0b6f541895a96debe4cf87e58a14080dea600ae26e494d669`.
  Die installierte App zeigte auf ext4 nach Strg+I Schreiben für eine
  Testdatei mit Modus 0600 und verweigerte es für die Datei mit Modus 0400.
  Beide Angaben zum Dateisystem lauteten beschreibbar. Inodes, Modus,
  Änderungszeiten und SHA-256 der beiden Dateien blieben erhalten.
* [Ubuntu 24.04, Paketprüfung auf NTFS](https://github.com/Niclas85/OpenCommander/actions/runs/52357411371/job/161940364185)
  mit `25293b70f39c1b4428129daab63faea634af3d3d`, Paket SHA-256
  `1e2db4d071cfd0b29d22ca543c0449fa7d9c0b7ea26979c400b34b155154484b`.
  Das isoliert installierte Paket öffnete vier Eigenschaftendialoge auf
  demselben 64-MiB-Abbild über ntfs-3g. Bei beschreibbarer Einbindung war nur
  die Referenzdatei beschreibbar, eine separate Schreibprobe konnte wieder
  gelesen werden. Bei schreibgeschützter Einbindung waren beide lesbar und
  keine beschreibbar. Die Linux-Dateioperation lehnte die Neuanlage mit
  `history_error_read_only` ab. Die Dateiinhalte stimmten jeweils mit
  `3c369d812b3ecdab762b76765cf3e1aa4c3a400a31df0bee41237e1f1baa7145`
  überein. SHA-256 des Abbilds vor und nach dem Nur-Lese-Durchgang
  `c74a452b7e739ff27ddc56fc0548c0cd54f5345e627e098f927ad188feb6a5c5`.

**Kopierstart und Pause.** Im [GitHub-Lauf zu dfd75e4d](https://github.com/Niclas85/OpenCommander/actions/runs/52354468162/job/161930222991)
bestanden 1911 Tests, zwei scheiterten. Beide Fehler wurden lokal reproduziert.
Die Vorabkopie übernahm eine ganze 2-MiB-Datei vor dem ersten Pausenpunkt
und liess den regulären zweiten Schreibschritt entfallen. Seit
`66bed35b4095c1135364ebc99a8ec092c8d9f498` bleibt die erste Grenze bei 1 MiB.
Beide unveränderten Tests und sechs verwandte Prüfungen bestanden lokal.
Das Ergebnis des früheren CI-Laufs bleibt als Fehlschlag dokumentiert.

**Schreibschutz in der Auftragskarte.** Zwei Qt-Tests reproduzierten die
fehlende Ursache in der kompakten Kopierkarte. Seit
`f75b71ddd6c8cd1d50f16b1ab461f10af2e624b8` nennt die Karte bestätigten
Schreibschutz auch nach Neustart. Angezeigt wird nur die aktuelle Ursache.
Die Meldung hat in allen 20 Sprachen einen eigenen Text, getrennt vom
Eigenschaftsfeld für Archive. Die beiden korrigierten Qt-Fälle und der
Sprachvergleich bestanden.

**Dateiaktionen auf ext4.** Im Paket zu `f75b71dd` blieb nach Rücknahme der
Löschung ein leeres privates Papierkorbverzeichnis zurück. Die App erfasst
jetzt auf lokalen Dateisystemen die dauerhafte Identität ihres Verzeichnisses.
Sie entfernt es nach erfolgreicher Rücknahme nur dann, wenn Identität und
Pfad stimmen und es leer ist. Bei fehlendem Identitätsbeleg bleibt es erhalten.
Sieben gezielte Prüfungen mit leerem und belegtem Ordner sowie WebDAV bestanden.

**Lokaler Paketnachtest** mit `9f56db28fade033df8c814bf8db5431e704145c6`,
lokal `22d8305c4e94de9e4b43e9322eeed952289e99bd`, SHA-256
`c2de0980b3d2f5682e244826c828c47ea372fe5381ab66feafb667c82acee3ef`.
Das installierte Paket kopierte per F5, benannte per F2 um, nahm die
Umbenennung zurück, verschob die Kopie in den privaten Papierkorb und
nahm Löschung und Kopie einzeln zurück. Nach jedem Schritt stimmten
Historie und Inhalt. Die leere Papierkorbablage war entfernt. Die private
Rücknahmeablage der Kopie enthielt genau die erwarteten Bytes, SHA-256
`0a772d9ce8bb6d2bc00e5e2b1d1841cd54ecaec7d16e26305f1484a95b5529e7`.

**Wiederaufnahme auf ext4.** Der Testprozess mit der Linux-Dateiengine
endete ohne Aufräumen nach dem ersten MiB. Der erste Teilblock war
bytegleich vorhanden. Das installierte Paket setzte Auftrag
`28a4ec1dff4b42f8bd13b1b9344d6a72` fort, meldete 1 MiB übernommen und
veröffentlichte 6 MiB mit SHA-256
`d7b36a2987928013c6f9f72e9a766669b281e2cc08ca5a1ca9657d1a9a261711`.
Strg+Z entfernte das Ziel, liess die Quelle unverändert und leerte die
Historie. Dieser Teillauf belegt keinen Wechsel des Datenträgers.

### NTFS-Dateiaktionen im installierten Paket

[REG-NTFS-03 und REG-NTFS-04 auf Ubuntu 24.04](https://github.com/Niclas85/OpenCommander/actions/runs/52358529345/job/161944186097)
bestanden mit `9f56db28fade033df8c814bf8db5431e704145c6`, Paket x86_64
SHA-256 `fc1dc2706e142c236ec7eba415a88c58f3426ccfc18a9af28dad26637983e68f`.
Der Testtreiber bediente das isoliert installierte Paket mit Maus und
Tastatur auf X11. Das Testmedium war ein neues 64-MiB-Abbild mit ntfs-3g.

* **REG-NTFS-03.** Die Kopie auf NTFS stimmte mit der oben genannten
  Prüfsumme der Aktionsdatei überein. Umbenennung, Verschieben in den
  privaten Papierkorb und Kopieren wurden jeweils über die Historie
  zurückgenommen. Ohne dauerhaften Identitätsbeleg blieb genau der leere
  Papierkorbordner stehen. Die getrennte Referenzdatei blieb unverändert.
  Bei schreibgeschütztem NTFS waren Lesen, Kopie nach lokal und deren
  Rücknahme möglich. Kopieren auf das Abbild und Umbenennen meldeten
  ausdrücklich den Schreibschutz. Kein neues Ziel und kein Erfolgseintrag.
* **REG-NTFS-04.** Nach dem Löschversuch stand der Schreibschutz in der
  kompakten Karte. Nach regulärem Neustart mit demselben Profil erschienen
  dieselbe Meldung und die Auftrags-ID `810c3d1f03ac49cab3b093d329e7ca9c`.
  Abbrechen entfernte den Auftrag. Historie und abgeschlossene Karten
  blieben leer. Die SHA-256 des Abbilds vor und nach der Nur-Lese-Prüfung
  war `cc2d844a85b193c3d5dfdcc174dc2b467a87735f5bc0299949e2c38e5ab6c00f`.

### Wiederverwendete native Nachweise

Die folgenden lokalen Protokolle wurden anhand der Einzelergebnisse
geprüft. Die genannten Paketstände bleiben getrennt vom aktuellen Paket.

* **DEVICE-04 und DEVICE-06**, `678b42e1fe71c6935ef1eeb782281dee952a7808`,
  Paket `f364b6feeb8edbbbd42a17e957444568245469691b2a4b0df5c8b16898efe356`.
  Das Protokoll zum Nur-Lese-Lauf bestätigt den Fehlercode, unveränderte
  Kontrolldaten und Abschluss desselben Auftrags nach Wiederherstellung
  des Schreibzugriffs bei gleicher NTFS-UUID. Die physische NTFS-Anzeige
  stimmte mit dem Kernel überein. Der D1-Konflikttest erhielt auf ext4,
  physischem NTFS und exFAT je 39 Dateien, vier Unterordner, beide
  Unicode-Normalformen und das vorherige Verzeichnis.
* **REG-NTFS-01**, `a2f9aac704cf2cfb2ca438c3b1b39c388ed218f3`,
  Paket `285fa346435f036ddce7c3115c87bf0f66a52a1ebeb03baac7e2637309d535fb`.
  Die beiden Wiederanlaufprotokolle für Quelle und Ziel zeigen je 16 MiB
  von 112 MiB vor der Unterbrechung. Ersatzmedium unverändert, gleicher
  Auftrag blockiert und nach Rückkehr des Originals abgeschlossen. Ziel-
  und Quellhash stimmten überein, Rücknahme erfolgreich. Die Meldung zur
  Quelle fordert ausdrücklich zum Verbinden des ursprünglichen Laufwerks
  auf. Die Zielmeldung nennt das fehlende oder ersetzte Laufwerk.
* **Ersetzen und Rücknahme**, `d10b64a9fe71d63082b18901e3301608a129c4f8`,
  Paket `298e59306e06f080336b19a043e33fd759f1bc52be217064b06ca327e3db1ded`.
  Im normalen Lauf entsprach der Zielhash nach Rücknahme dem ursprünglichen
  Zielhash und die Historie war leer. Bei zwischenzeitlicher Bearbeitung
  blieben die geänderten Bytes und genau derselbe Historieneintrag erhalten.
  Quell- und Kontrollhash stimmten in beiden Läufen mit den Ausgangswerten
  überein.

### REG-NTFS-01 in beiden Richtungen

[Ubuntu-Pakettest](https://github.com/Niclas85/OpenCommander/actions/runs/52359161939/job/161946336813)
mit `d3f5ec59fef8d23412f3048b1fccb0f5290cc02d`, Archiv-SHA-256
`bb20f2497685c3fcb9e7f7286c709d42fe88e6ad6bf11791a50354ec58b738ef`.
Zwei private Dateisystemabbilder zu je 64 MiB waren mit ntfs3 und exfat
eingebunden. Der Test beendete den Kopierprozess des Quellstands nach dem
ersten MiB ohne geordnetes Schliessen. Zwischen diesem Abbruch und dem Start
des installierten Pakets wurde NTFS ausgehängt und wieder eingebunden.

| Richtung | Auftrags-ID vor und nach Neustart | Fortsetzung | Rückgängig |
| --- | --- | --- | --- |
| exFAT → NTFS | `18dd3715225344e7af8c34ba9fc41903` | 1 von 6 MiB | bestanden |
| NTFS → exFAT | `24775720feaa40459c6361415ce9b7f9` | 1 von 6 MiB | bestanden |

Jeweils gleiche SHA-256 von Quelle und Ziel
`d7b36a2987928013c6f9f72e9a766669b281e2cc08ca5a1ca9657d1a9a261711`.
Strg+Z im Paket entfernte Ziel und Historieneintrag. Die Quelle blieb
bytegleich. Zusammen mit den oben getrennt ausgewiesenen älteren Protokollen
zum Ersatzmedium und Ersetzen ist REG-NTFS-01 bestanden.

### Linux-Handbuch

Der Generator enthält nun auch die vorhandenen Hilfetexte zu Schlüsselbund,
FUSE, Google-OAuth, Online-Eigenschaften und Wiederherstellung. Ergänzt sind
Vorabkopie, Restzeit, Abbruch nach Abschluss und Schreibschutz. Der lokale
Build erzeugte 18 Kapitel und 20 Abbildungen. Suche und Druckvorschau im
Qt-Test unter Xvfb mit Openbox bestanden. Die Online-Hilfe mit Anker
`handbuch` und haenggi.vip mit OpenCommander-Verweisen antworteten mit HTTP 200.
Keine Veröffentlichung.

### SAFE-09 im installierten Paket

[Entwicklungsstand e0a2019e](https://github.com/Niclas85/OpenCommander/commit/e0a2019efbab641c6a84f02e3121757f8487cbf3)
mit demselben Git-Baum wie der in SOURCE-REVISION.json verzeichnete lokale
Commit `cfde556f485318cecbb522f0c6c6327d368e303d`. Alle 110 Quelldateien
stimmten überein. SHA-256 des geprüften x86_64-Archivs
`02f99df01ce89ff40c94fc56260d2c617625c1fc9090a2942d29c107ee2340ce`.
Der Starttest aus dem entpackten Archiv unter X11 bestätigte sichtbares
Fenster, lokales Bild, Suche und PDF-Ausgabe. Keine privaten OAuth-Daten
im Paket. Installation mit install-local.sh unter isoliertem Xvfb und
Openbox bei 1440 × 900.

* F1 öffnete das mitgelieferte Handbuch. Die Suche nach OneDrive zeigte
  1/10, 2/10 und wieder 1/10. «Drucken» öffnete die sichtbare Vorschau
  «Handbuch drucken». Es wurde kein Druckauftrag ausgelöst.
* «Übertragungen» und «Im Browser öffnen» übergaben die lokale URL des
  installierten Handbuchs mit dem Anker uebertragungen an den Testhelfer.
  Ein isoliertes WebKitGTK-Fenster öffnete diese URL. Kapitel 05 war im
  sichtbaren Bereich, alle 25 Bildquellen waren geladen und der neue
  Abschnitt über Schreibrechte war vorhanden.
* Bei sichtbarem Handbuch wurde Proof.txt in Changed.txt umbenannt und
  mit Strg+Z zurückbenannt. Dateiname und Testinhalt stimmten anschliessend.
* Vorher führte die Online-Hilfe immer auf die deutsche Seite. Nun werden
  alle 20 Oberflächensprachen berücksichtigt. Die öffentlichen Seiten lieferten
  jeweils HTTP 200, das erwartete Sprachkennzeichen und den Handbuchanker.
  «Weitere Apps» nutzt die deutsche oder englische Seite von haenggi.vip.
  Zwei Qt-Tests bestanden einschliesslich eines simulierten Browserfehlers
  mit kopierbarer Adresse und lokalisiertem Hinweis. Für Französisch,
  Arabisch und vereinfachtes Chinesisch wurden beide Schaltflächen je einmal
  im installierten Paket angeklickt und die URLs am Testhelfer geprüft.
  Der externe Browser wurde bei diesen sechs Klicks ersetzt.

SAFE-09 ist im historischen Register bereits mit gleichwertigem Nachweis
enthalten. Der Paketnachtest erhöht den historischen Zähler nicht.
Der Text des lokalen Handbuchs ist deutsch. Das Angebot der beiden Websites
wurde geprüft, keine Website wurde veröffentlicht.

### AUTH-08 mit zwei gespeicherten Verknüpfungen

[Linux-Änderung e1910b1b](https://github.com/Niclas85/OpenCommander/commit/e1910b1b2d60745ddb1227e6653df1e502fcba5a),
lokaler Paketstand `28b2b19514fe2fdfccbfbd89daa48c9c4f964da8` mit gleichem
Git-Baum. Das x86_64-Paket enthält 110 geprüfte Quelldateien und hat SHA-256
`0e66452afd7c3fbc014ef85574bfdd668d2f3108655ade339d24aa2d09985cdf`.
X11 mit Openbox und eigenem Benutzerprofil. Die beiden lokalen Dropbox-Einträge
enthielten keine Zugangsdaten. Für diesen Teilnachweis war kein Anbieterzugriff nötig.

* Im Dialog «Verbindungen» war die Bearbeitung für gespeicherte Online-Orte
  deaktiviert. Jetzt öffnet sie die Verwaltung für den gewählten Eintrag.
  Zum Entfernen einer Verknüpfung zeigt die App den Namen und wählt Nein vor.
  Ein frisch angemeldetes Konto konnte beim Zurücksetzen des Dialogs mit
  einer abgebrochenen Anmeldung verwechselt werden. Jetzt wird der Dialog
  vor dem Entfernen der Verknüpfung zurückgesetzt.
* Fünf gezielte Qt-Prüfungen bestanden. Ein Wechsel des Eintrags, ein
  eingehängter Ort, ein gespeicherter Transfer oder ein laufender Login
  während der Bestätigung verhinderten jeweils das Entfernen. Alle 20
  Sprachkataloge stimmen mit dem Generator und den Linux-Ergänzungen überein.
* Der erste Pakettreiber suchte die Bestätigung nur als Dialog. Die Oberfläche
  meldet sie als Alert. Danach bestätigte der Test die Vorauswahl mit Enter,
  prüfte beide Einträge und entfernte anschliessend nur QA Second. Nach dem
  Neustart blieb QA First erhalten. Beim Aufräumen leerte Esc den Filter
  und das Schliessen des Dialogs lief ins Zeitlimit.
* Der Folgelauf übernahm die geprüften Einstellungen und dieselbe synthetische
  Konfiguration in einem frischen Profil. QA First wurde über «Bearbeiten»
  in QA Renamed umbenannt. Die Liste zeigte nach erneutem regulärem Start
  genau diesen Eintrag. Die Fenster liessen sich mit Alt+F4 schliessen.
  Vor und nach beiden Änderungen blieb die SHA-256 der Konfiguration
  `af162b2aa7754547d2eca1c00c390cc7ff49b663224f4b5828f8a749d8435587`.
  Kein neuer Nachweis zum Datenbestand beim Live-Anbieter.

### START-03 und fehlender Downloadordner

[Linux-Job 161942503114](https://github.com/Niclas85/OpenCommander/actions/runs/52358040091/job/161942503114)
zu `66bed35b` bestand mit 1926 automatisierten Tests und zwei Warnungen.
Im [Installationsartefakt zu 9f56db28](https://github.com/Niclas85/OpenCommander/actions/runs/52358480686/artifacts/18077593201)
bestanden sechs von sieben Szenarien. Bei START-03 wurde die Zuordnung
gespeichert. Das Schliessen vor dem Neustart überschritt das Zeitlimit.
Archiv-SHA-256 `6f83275d895b720f00e3894d1c98dc1ebdd4f4c5fe31f2351e5077e7dd7bbd06`.

Der Screenshot zeigte unabhängig davon im rechten Fenster einen fehlenden
Downloads-Ordner. Die Qt-Prüfung reproduzierte ausserdem den Wechsel ins
Arbeitsverzeichnis bei leerer XDG-Angabe. Beide Fälle öffnen jetzt den
persönlichen Ordner. Ein vorhandener Downloadordner, explizit angegebene
Ordner und gespeicherte Pfade behalten ihr Verhalten. Die fünf Varianten
sind geprüft. Ein Zusammenhang mit dem Timeout ist nicht belegt.

[START-03 im korrigierten Paket bestanden](linux-nachweise-2026-12-28/start-03.json).
GitHub `743c49d1d897f10fe7a4342ee96b93d83a5f35c6`, lokaler Commit mit
identischem Git-Baum `2a03f1b16874047a7ef3a942e2635555f4439ddf`.
SHA-256 des x86_64-Archivs
`f50268da142a606385652cfe2d35a01663db49dfaf50645c9db8ed4a0719dd42`.
Im privaten Ubuntu-Profil unter Xvfb und Openbox war zunächst Nautilus
für Ordner zuständig. Nach Installation und Zustimmung schloss sich das
Fenster mit Alt+F4. Beim Neustart erschien keine erneute Frage. Rechts war
der persönliche Testordner sichtbar und Downloads war weiterhin nicht
angelegt. GIO öffnete den Testordner im bestehenden OpenCommander-Fenster.
Die Testdatei blieb bytegleich. Die Zuordnung der normalen Sitzung blieb
unverändert. Der frühere Timeout mit Thunar bleibt separat dokumentiert.

### AUTH-08 und späte Erneuerung einer entfernten Verknüpfung

[Entwicklungsstand 4a29dcf3](https://github.com/Niclas85/OpenCommander/commit/4a29dcf34688912da708009bb954aac9bb0243d9),
lokaler Commit `b6b2e8b4ef8f8cdf0ca4af2b27af6d11eaee2dfb` mit gleichem
Git-Baum. Archiv-SHA-256
`51dc768ee99423dc02bb51ee257bd2ba3115eb3d4718ff56bd7f745c119c22fa`.
Der neue Qt-Test reproduzierte den Verlust einer Erneuerung, die erst nach
dem Entfernen der Verknüpfung eintraf. Der Schlüsselbund enthielt nach dem
Beenden nur den alten Stand. Jetzt bleiben Anbieterart, interne ID und
Schlüsselbundkennzeichen bis zum Beenden für die Speicherung verfügbar.
Die Verknüpfung verschwindet aus der Liste. Alle drei gezielten Tests zur
Erneuerung und zum Beenden bestanden nach der Korrektur.

Im installierten Paket auf X11 nutzte der Test eine eigene D-Bus-Sitzung,
einen eigenen GNOME-Schlüsselbund und einen synthetischen Google-Eintrag.
Die Schaltfläche «Nur Verknüpfung entfernen» und die Bestätigung entfernten
den Listeneintrag. Der ursprüngliche Schlüsselbundwert blieb gespeichert.
Bei einer vorübergehend leeren Arbeitsdatei hielt die App beim Schliessen
das Fenster und die Profilsperre offen. Nach Bereitstellung der erneuerten
synthetischen Sitzung und Klick auf «Retry saving» endete der Prozess mit
Code 0. Die Kontrolle entfernte die Arbeitsdatei und las den neuen Wert
bytegenau über die mitgelieferte Secret-Service-Brücke zurück. Der Test
entfernte seinen Schlüsselbundeintrag und bestätigte dessen Abwesenheit.
Dies prüft das lokale Speichern, keine neue Anbieterautorisierung.

### START-03 auf dem Ubuntu-Runner mit Thunar

Die [Installation zu d3f5ec59](https://github.com/Niclas85/OpenCommander/actions/runs/52359094271/artifacts/18077633738)
zeigte denselben Timeout beim Schliessen nach der Standardauswahl wie
9f56db28 und denselben Screenshot-Hash. Paket-SHA-256
`abaaec840ef181377de1927015ff82839485f78ed936f7cb04980cc86dcf6eeb`.
Der [Linux-Job zu 9f56db28](https://github.com/Niclas85/OpenCommander/actions/runs/52358480686/job/161944027677)
meldete 1928 bestandene automatisierte Tests und zwei Warnungen. Der Job
scheiterte separat an START-03. Seit 4a29dcf3 richtet der Treiber die
Schliessanforderung auf Systemen mit wmctrl an das konkrete Fenster und
prüft vor dem Neustart zusätzlich die Freigabe der Profilsperre. Eine
Ursache für die sporadische Zeitüberschreitung ist nicht nachgewiesen.

Im [Paket zu e0a2019e](https://github.com/Niclas85/OpenCommander/actions/runs/52360908128/artifacts/18080495548)
mit SHA-256 `83c83e57770f147e1bd33581e1afc8c8bff389b99743fe20af220040e0ad99c9`
bestand START-03 mit Thunar unter Xvfb und Openbox einschliesslich Neustart.
START-04 nach Ablehnung lief beim regulären Schliessen in denselben Timeout
in desktop_installation.py, Zeile 174. Dieser Lauf liegt vor der Umstellung
auf wmctrl.

### AUTH-08 beim Wechsel zwischen zwei Konten

Paket 0.3.25rc15 x86_64, GitHub `f56d0844ca86ac7a4cc94564913539cefaca58ff`,
lokaler Stand `58c0aa966a9ea80d202cf554577ac5688ae29406`, SHA-256
`0bc6c489cf095525f4ae9b8e17181dbfc287bdfb6a0890814d53a7b59b3a0e42`.
Vor der Korrektur blieb beim Wechsel im WebDAV-Dialog die Speicheraktion
sichtbar. Bei Drive konnte der Entwurf den anderen Eintrag umbenennen.
Beide Qt-Tests zeigten den Fehler und bestanden nach der Korrektur. Mit
zwei weiteren WebDAV-Prüfungen und dem Test der Bearbeitungsaktion in
20 Sprachen bei 660 × 580 bestanden 5 von 5. Sprachgenerator geprüft.

Installiertes Paket unter Xvfb und Openbox bei 1440 × 900, je zwei
synthetische Einträge. Beim Wechsel vom ersten Entwurf auf den zweiten
Eintrag verschwand die Speicheraktion und die Namen blieben erhalten.
Nach expliziter Bearbeitung des zweiten Eintrags und regulärem Neustart
war nur dieser umbenannt. Die Konfigurationen blieben bytegleich.

| Verbindung | SHA-256 vor und nach dem Neustart |
| --- | --- |
| Google Drive | `3b8f06db6f6c81eb6bb22034eaa7b761d2aee7e1b79f9fba10e6596a8b32d942` |
| WebDAV | `878c9471b527b559ad9b8878efaba156d8f985d8e356be8a49c3379f88293083` |

Der Schutz vor Verwechslungen ist im Paket belegt. Der Nachweis zu
unveränderten Dateien beim echten Anbieter bleibt separat offen.

### AUTH-09 – Sprache und Browserstart im Linux-Dialog

Vor der Korrektur blieb beim Wechsel von Englisch auf Deutsch der englische
Hinweis im Feld für das App-Geheimnis stehen. Der Qt-Test vergleicht in
20 Sprachen die acht Texte für Browseranmeldung, erweiterte Optionen,
eigene Anwendung, App-Geheimnis, Anleitung, Linkkopie, Browserfenster und
Neuanmeldung. Bei 660 × 580 blieben Eingabe und laufender Anmeldeschritt
erhalten. Die sichtbaren Schaltflächen hatten Platz. Die Sprachdateien
bestanden die Generatorprüfung.

Fünf gezielte Qt-Prüfungen im Offscreen-Modus bestanden. Unter Xvfb und
Openbox bestanden 15 Prüfungen mit teilweise gleicher Abdeckung, darunter
der kompakte Dialog bei 550 × 390 auf Deutsch und Englisch. Bei simuliertem
Fehlschlag des Browserstarts wies die App auf die Linkkopie hin. Die
Diagnose enthielt keine Anmeldeadresse. Dies sind Quelltests mit Testdaten.
Eine echte Google-Zustimmung und ein Paketnachtest sind davon getrennt.

### Installierter Nachtest der Google-Eingabe

GitHub `5ffdfa64e9c7aed881b33d2eeeacbb695142f0ee`, lokaler Build
`5e4deb96178a0dba1beec6a303fa4fd3a42a434b`, 0.3.25rc15 Linux x86_64.
Das Archiv mit SHA-256 `4aa96d79fd36b017bcf782e81211b2e26f0413e2bf0a609423102660d519f02e`
bestand den Paketcheck mit 110 Quelldateien und den integrierten Starttest.
Es enthält keine OAuth-Registrierung des Herausgebers.

Drei isolierte Benutzerinstallationen unter Xvfb und Openbox bei 1440 × 900.
Über «Verbindungen» den ersten von zwei synthetischen Google-Einträgen
bearbeitet und die eigene OAuth-Anwendung unter «Erweitert» aktiviert.
AT-SPI bestätigte folgende vertikale Bereiche in Pixeln, Ende jeweils exklusiv.

| Sprache | Kontrollkästchen | Feld für App-Geheimnis | Anleitung |
| --- | --- | --- | --- |
| Französisch | 221–243 | 290–322 | 328–358 |
| Arabisch | 221–243 | 290–322 | 328–358 |
| Vereinfachtes Chinesisch | 223–245 | 292–324 | 330–364 |

Alle drei Felder erhielten per Mausklick den Eingabefokus und behielten
ihn bei synthetischer Eingabe. Abbruch liess beide Einträge und die
Konfigurationsdatei unverändert. Es wurde kein Browser aufgerufen.

### START-05 mit Ordnerübergabe beim Schliessen

Der [Linux-Job zu e1910b1b](https://github.com/Niclas85/OpenCommander/actions/runs/52362534462/job/161957898364)
bestand mit 1934 automatisierten Tests und zwei Warnungen. Die
[Installationsbelege](https://github.com/Niclas85/OpenCommander/actions/runs/52362534462/artifacts/18079492721)
zum Paket `1273dcdfb04cf13555e8a8ee190a99cfa5ab862cdb8f1ced668884e124057874`
bestätigen START-02, START-03, START-04, START-05, START-07, START-10
und NAV-02. Bei START-05 erreichte die erste Übergabe das Profil vor
dem ersten Fenster. Beim Schliessen wechselte die Prozess-ID und das
separate Profil erhielt ein eigenes Fenster.

Im [Thunar-Lauf auf 743c49d1](https://github.com/Niclas85/OpenCommander/actions/runs/52363440813/artifacts/18078963790)
mit Paket `f05eb28ff405aae194dbb3f325926ad6f14c216db0d0cccd6ffae245bedd6191`
bestanden die übrigen sechs Prüfungen. START-05 scheiterte am fehlenden
Nachweis eines Prozesswechsels. Im Screenshot war der richtige Ordner
«During quit» sichtbar. Die Ursache bleibt offen. Der Treiber verwendet
nun dieselbe gezielte Schliessanforderung wie bei START-03, startet die
Ordnerübergabe aber weiterhin sofort, ohne auf das Beenden zu warten.

**Lokaler START-05-Nachtest bestanden.** Dasselbe Paket wie beim
Google-Eingabetest auf 5ffdfa64, Benutzerinstallation im privaten
X11-Desktop mit Nautilus als vorheriger Ordnerzuordnung. Der erste
Versuch lief vor dem Abschluss des separaten Profils ins äussere
Treiberzeitlimit von 85 Sekunden. Mit lokaler GIO-Umgebung und erweitertem
Treiberzeitlimit bestand die vollständige Funktionsprüfung. Der erste
Aufruf erfolgte vor dem Fenster, der zweite im laufenden Profil. Beim
Schliessen über Alt+F4 wechselte die PID von 149102 auf 149349. Das neue
Fenster zeigte den richtigen Ordner samt Testdatei. Das zweite Profil
öffnete Fenster 12582919 unabhängig davon. Die Zuordnung blieb Nautilus.
Screenshot-SHA-256 `bfd46f9d92f8845d0878eb7c433facac276002f39afb2eb0a03fa6b7885b772e`.
Der separate Thunar-Nachtest mit wmctrl steht noch aus.

### Abgleich der Installations- und Dateitests

Das [Register für e1910b1b](linux-nachweise-2026-12-28/e1910b1b.json)
nennt die SHA-256-Werte der vier geprüften GitHub-Artefakte und der
einzelnen Ergebnisdateien. Alle 48 Beobachtungen gehören zum selben
Paket. Darunter sind mehrere Teilprüfungen pro Fall. Sie erhöhen den
historischen Zähler der Hauptfälle nicht.

* FILE-11. Nach Schreibschutz und Platzmangel entsprachen die Zielmanifeste
  nach Wiederaufnahme jeweils den Quellmanifesten.
* SERVER-01. Der SFTP-Upload und der Download verwendeten getrennte Aufträge.
  Anschliessend enthielten beide Seiten die Vereinigungsmenge der Quelldateien
  mit identischen Prüfsummen. Sitzung ohne gespeichertes Passwort.
* FILE-13 und ARCH-09. Thunar, Ristretto, die beiden abgebrochenen
  Hover-Vorgänge sowie der Abbruch der Exportvorbereitung bei ZIP und TAR
  sind belegt. Die vier Abbrüche liessen beide Manifeste jeweils unverändert.
  Für den Cloud-Export ergibt sich daraus kein neuer Nachweis.

Der [Installationsnachtest auf 4a29dcf3](https://github.com/Niclas85/OpenCommander/actions/runs/52364374688/artifacts/18078639973)
mit SHA-256 `d32ba80002eb9e3916867c2425899f797acd76f7e922fdbfe660dbf17ffb3640`
bestand alle sieben Prüfungen. START-03 und START-04 schlossen das Fenster
über den Fenstermanager. START-05 verwendete in diesem Stand noch Alt+F4.

### NAV-10 und REG-NAV-04 bei ausgeblendeten Schaltflächen

Im französischen Dialog des installierten Pakets `6b137d9e23d65174c2b7ecc5679d8d9349ffc644`
(lokal `dbf21513d3cae921903428722d58ac01fecab272`, Paket-SHA-256
`693c95dd972f61535dc7e694fd45bccf076ae549e5de3a728b338be15be883dd`)
erhielt die laufende Instanz einen noch nicht verfügbaren Testordner.
Nach dem Anlegen öffnete «Réessayer» den Ordner links. Die nächste
Übergabe eines Unicode-Ordners erschien rechts. Das App-Bild mit SHA-256
`a238bd25f73c873a21883999c5ce03456e5d00045ff79c99c1c2bfaf49fe4a3a`
bestätigte die geänderte aktive Seite.

Zwei X11-Quelltests reproduzierten den Wechsel des aktiven Bereichs, sobald
die fokussierte Schaltfläche zum Abbrechen oder Wiederholen verschwand.
Die Schaltfläche zum Abbrechen hatte zuvor auch keinen zugänglichen Namen.
Die Ladeanzeige, der Abbruch und die Verwaltung sind in 20 Sprachen
hinterlegt. Die Wiederholung verwendet die vorhandene Übersetzung.
Die Korrektur gibt den Fokus vor dem Ausblenden an die Dateiliste im
selben Bereich zurück. Neun X11-Prüfungen bestanden einschliesslich der
separaten Eingabefelder.

Für die verzögerte Ordnerantwort hielt der Test eine echte lokale
Auflistung im Hintergrund zurück. Die zweite Instanz übergab den Ordner
an den ersten Prozess. Nach dem Abbruch übergab ein weiterer Prozess den
neueren lokalen Ordner. Dessen Inhalt blieb auch nach verspäteter Freigabe
der ersten Liste sichtbar. Ein erneuter Aufruf des ersten Ordners und
der getrennte Klick auf «Erneut versuchen» waren erfolgreich. Eine
angehaltene Netzfreigabe war an dieser Prüfung nicht beteiligt.

**Paketnachtest bestanden.** Ubuntu x86_64, Xvfb mit Openbox, 1440 × 900.
Version 0.3.25rc15, GitHub `b3fc31ca1d3215b1c5d2f44d72aef8e6a91efbe5`,
lokal `cc71961ca5e8e76ee33077c8d70995b923293813`, 110 Quelldateien geprüft.
Archiv-SHA-256 `80b094167d76905de744b4061f97ccd54cd70500ce4afcc97e01235ebc7fbc2c`.
Installation im eigenen Benutzerprofil. Die beiden weiteren Programmaufrufe
endeten regulär. Nur das ursprüngliche Fenster mit PID 159279 blieb geöffnet.
Nach Klick auf «Réessayer» war Retry.txt links sichtbar. Die zweite Übergabe
öffnete «Grüße – Été» mit New.txt im gleichen linken Bereich. Rechts blieb
Controle.txt sichtbar und das Manifest unverändert. Regulär beendet.
Screenshot-SHA-256 `b2daab819272be1d42cf131dd1ca49819d6cda0a4f276c1ff392b9defd04e0c5`.

| Prüfdatei | SHA-256 |
| --- | --- |
| Retry.txt | `06b29bb318814108e94270528fe7994c096308b3692923723bf1ae6f98d50b4f` |
| New.txt | `11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437` |
| Controle.txt | `0fcd568a5cb9bdb4677b69354b11ee415af8f784519cff3da49a26f84eaee7f2` |

NAV-10 ist mit kombiniertem Nachweis abgedeckt. REG-NAV-04 bleibt für
die Übergabe bei einer tatsächlich pausierten Netzfreigabe teilweise offen.

### TRASH-11 nach Wiederherstellung mit unveränderter Anbieter-ID

Linux-Quellstand GitHub `1ace7aaed268a29a5c0831d852e02dd9b18d0a1b`,
lokal `e43480d8a85ca77c544df858b5fd98971e9f98d1`.
Vor der Korrektur blieb die wiederhergestellte Datei im Test für alle fünf
Anbieter innerhalb der 30-sekündigen Ausblendung unsichtbar. Das galt auch
dann, wenn der Anbieter zwischenzeitlich das Fehlen bestätigt hatte.

Jetzt beendet eine neue Auflistung nach der bestätigten Papierkorbaktion
die Ausblendung einzeln für jeden fehlenden Namen. Dafür müssen Ordner und
Kontokonfiguration übereinstimmen. Antworten aus dem Cache, ältere Anfragen,
Warnungen und Listen mit fehlenden Namen reichen nicht. Kommt dasselbe
Objekt anschliessend mit unveränderter ID und Version zurück, erscheint es
beim Aktualisieren. Die Löschbefehle und die Historie bleiben unverändert.

Zwölf gezielte Prüfungen der Abfrage und Zwischenspeicherung bestanden.
Zusätzlich wurden die drei Bedienwege im Qt-Fenster auf X11 geprüft.
Die Anbieterantworten und die Erkennung des Online-Orts waren simuliert.

| Anbieter im Test | Werkzeugleiste | Kontextmenü | Entf |
| --- | --- | --- | --- |
| Google Drive | bestanden | bestanden | bestanden |
| OneDrive | bestanden | bestanden | bestanden |
| Dropbox | bestanden | bestanden | bestanden |
| iCloud Drive | bestanden | bestanden | bestanden |
| pCloud | bestanden | bestanden | bestanden |

Die Auswahl enthielt eine Datei und einen Ordner. Der Bestätigungsdialog
nannte beide und bot Abbrechen als Vorgabe an. Nach Bestätigung blieb in
beiden Bereichen die unmarkierte Datei sichtbar. Der Ordner verschwand
auch aus dem Baum. Nach Rückkehr der ursprünglichen Listeneinträge waren
beide Bereiche und der Baum wieder vollständig. Die Historie enthielt nur
die zwei bestätigten Einträge ohne lokale Sicherung oder lokale Rücknahme.
Die drei OneDrive-Wege bestanden auch im Offscreen-Modus der CI.

Keine zusätzlichen Cloud-Objekte gelöscht. Die spätere Browserprüfung vom
29. Dezember ist oben separat dokumentiert. Dieser Quellnachweis hat keine Paket-SHA.

## Nachtest der Ordnerübergabe am 29. Dezember 2026

Im [Linux-Lauf auf a2a3592c](https://github.com/Niclas85/OpenCommander/actions/runs/52372487868/job/161992029759)
bestand START-05 im Paket mit Schliessen über den Fenstermanager. Im
anschliessenden Quelltest bestanden 1966 Prüfungen. Ein Test scheiterte.
Der zweite Interpreter bei NAV-10 fand vom Repository-Stamm aus das Modul
`opencommander.main` nicht. Das liess sich lokal ohne PYTHONPATH reproduzieren.

Der Test startet den zweiten Prozess nun im Linux-Quellverzeichnis. Vom
Repository-Stamm ohne PYTHONPATH bestand der gezielte Qt-Nachtest mit
isoliertem Profil. Nach Abbruch der verzögerten Ordneranzeige öffnete die
zweite Übergabe den neuen Ordner im aktiven Bereich. Der alte Rückgabewert
überschrieb ihn nicht. Das andere Fenster blieb unverändert. Keine Änderung
am Produkt und kein neuer Hauptfall. Der CI-Nachtest wird getrennt bewertet.

## Unabhängige Verbindungszustände

Auf [a2a3592c](https://github.com/Niclas85/OpenCommander/commit/a2a3592cc6a0614daa8dfe8f073d473a90e6a32b)
mit lokalem Quellbaum von `3b9f521c432c9fb773edccefd06a9e1c20f9f227`
zeigt jede Verbindung ihr Ergebnis sofort. Zuvor verzögerte ein langsames Konto
die übrigen Meldungen und ein einzelner Abfragefehler konnte alle Konten betreffen.
Der Qt-Nachtest prüfte ausserdem die unveränderte Suche und Auswahl sowie die
Wiederholung bei Nichterreichbarkeit. Fünf gezielte Quelltests bestanden.

Das privat installierte amd64-Paket 0.3.25rc15 mit SHA-256
`a70f22a215dc1e21da45e9fad08c6268e37373bb0c0de7522257c94a7e08bcc4`
lief in Xvfb mit Openbox bei 1440 × 900. Über Strg+K und AT-SPI wurden
die Antworten dreier synthetischer Profile mit simulierten Anbieterabfragen
geprüft. Während Google A noch geprüft wurde, war Google B aktiv und Dropbox
wegen HTTP 503 nicht erreichbar. Nach der verzögerten Antwort invalid_grant
zeigte nur Google A die nötige Anmeldung an. Kein Anmeldedialog startete.
Die Konfiguration blieb bytegleich. Dies belegt die Statusanzeige im Paket,
keinen echten Widerruf oder Rechnerneustart.

## AUTH-10 mit echter SFTP-Freigabe über FUSE

Auf einem isolierten Ubuntu-24.04-Runner startete das gebaute Linux-Paket
als unprivilegierter Benutzer mit eigenem GNOME-Schlüsselbund, Openbox und
Xvfb. Der SFTP-Server lauschte lokal. Der Treiber verglich den Hostschlüssel,
öffnete die Freigabe rechts und verglich die Prüfsumme einer synthetischen Datei.
Die private rclone-Konfiguration enthielt kein Passwort. Die Prüfung betraf
keinen persönlichen Server.

**Fehler vor der Korrektur.** Der [Paketlauf](https://github.com/Niclas85/OpenCommander/actions/runs/52456322415/job/162274314529)
auf `f56d0844ca86ac7a4cc94564913539cefaca58ff` mit Archiv-SHA-256
`d8c272fe8460791bd07d21050abe7da534887d360de7dcf1ae618f4ff32aa357`
bestätigte genau eine FUSE-Einbindung. Nach «Actions → Disconnect → Yes»
meldete die App eine geänderte Verbindung. Die Gerätebezeichnung begann mit
der erwarteten Profilkennung, enthielt vor dem Doppelpunkt aber einen
Optionszusatz. Deshalb verweigerte die App das Aushängen bereits vor der
Prüfung auf geöffnete Dateien.

**Korrektur** in [831faf13](https://github.com/Niclas85/OpenCommander/commit/831faf13f8df5e6208a9df686cb0fc2a0094fbc2).
Neue verwaltete Linux-SFTP- und FTP-Mounts bekommen einen ausdrücklichen
Gerätenamen aus Profilkennung, Protokoll und einem SHA-256 über Protokoll,
Host, Port, Benutzer und Startverzeichnis. Die Prüfung auf die exakte
Profilkennung bleibt erhalten. Bereits laufende Einbindungen werden nicht
verändert. Beide neuen Quelltests scheiterten zuvor und bestanden nach der
Änderung. Fünf ergänzende Qt-Tests mit simulierten Einbindungen bestätigten
Erfolg, belegte Freigabe, unbestätigtes Aushängen, pausierten Auftrag und
abweichenden Mount. Bei blockierter Trennung blieben Auswahl, Navigation
und Profil erhalten. Beim Wiederverbinden öffnete sich derselbe Unterordner.

**Paketnachtest bestanden.** Im [Ubuntu-Lauf 52456733268](https://github.com/Niclas85/OpenCommander/actions/runs/52456733268/job/162275679332)
auf `831faf13f8df5e6208a9df686cb0fc2a0094fbc2` hatte das amd64-Archiv
SHA-256 `a42f4292a0a2b907ec528f137b8587ffe59e4faba94324f334183998b04236f9`.
Der Treiber startete die entpackte Anwendung des Pakets. Die Gerätekennung
stimmte exakt. Der Startordner /data wird im neuen Gerätenamen nur über
den Hash repräsentiert. Die frühere Klartextendung fehlt daher wie vorgesehen.

1. Bei offener Testdatei meldete die App nach bestätigtem Trennversuch
   «Location is busy and could not be disconnected.» Die Freigabe blieb
   eingebunden, die Datei ausgewählt und die Konfiguration bytegleich.
2. Nach Schliessen der Datei verschwand der Mount. Die Oberfläche meldete
   «Disconnected. The location is saved.»
3. «Reconnect» öffnete dieselbe SFTP-Freigabe ohne erneute Passworteingabe.
   Genau ein rclone-Mount war aktiv. Das Servermanifest blieb unverändert.
   Die sichtbare Download test.txt hatte vorher und nachher SHA-256
   `7495cf83e6c4643939dd312188ef92aa54e123669c939f76b541e3892516deff`.

AUTH-10 ist durch den Paketlauf und die ergänzenden Qt-Prüfungen abgedeckt.
Die Pause eines Auftrags und die tiefer verschachtelte Ansicht wurden im
Qt-Test geprüft. Der reale Mount war SFTP. Für FTP liegt hier nur der
Quelltest vor. Der ausgenommene Zwei-Partitionen-Fall REG-XP-132 bleibt
getrennt. Der historische Zähler erhöht sich nicht.

## SERVER-07 und die FTP-Warnung

Im [Paketlauf mit lokalem FTP-Server](https://github.com/Niclas85/OpenCommander/actions/runs/52457928473/job/162279569607)
auf `831faf13f8df5e6208a9df686cb0fc2a0094fbc2`, SHA-256 des amd64-Archivs
`3924dc1547e5cf7f1f0f29720d6be918eb8fcf3fc4edeb30c91e0a645363130d`,
lief das Paket im isolierten X11-Desktop eines Ubuntu-Runners. Der temporäre
FTP-Dienst war nur auf der Loopback-Adresse erreichbar. Die App zeigte
im Formular den Hinweis auf unverschlüsselte Übertragung und verlangte
eine gesonderte Bestätigung mit «No» als Vorauswahl. Ein vorheriger Treiber
hatte diesen zweiten Schritt ausgelassen und erreichte die Dateiliste nicht.
Ein Zwischenstand des Treibers scheiterte vor dem Test an einem Syntaxfehler.

Die echte FUSE-Freigabe blieb bei geöffneter Datei mit unveränderter Auswahl
und Konfiguration erhalten. Nach Schliessen der Datei funktionierten Trennen
und Wiederverbinden. Es war genau ein Mount aktiv. Zwei getrennte Aufträge
in der Warteschlange kopierten in beide Richtungen. Die vollständigen
lokalen und entfernten Manifeste stimmten überein.

| Testdatei | SHA-256 nach der Übertragung |
| --- | --- |
| Upload test.txt | `c7c5a09fa54f60ffbf816854bbe00e92c9b34229487e121713e6ec1404f79db7` |
| Download test.txt | `7495cf83e6c4643939dd312188ef92aa54e123669c939f76b541e3892516deff` |

**Sprachnachtest.** Der Hinweis im Formular und die Rückfrage waren
nur auf Deutsch und Englisch vorhanden. Die englische Bestätigung erklärte
die betroffenen Daten nicht. [b894e5d5](https://github.com/Niclas85/OpenCommander/commit/b894e5d587beae492ba80d6dd08e01bc7c24f71b)
nennt Passwort, Dateien und die Alternativen SFTP und FTPS in allen 20
Sprachen. «Abbrechen» ist die Vorgabe. Der erste französische Paketversuch
suchte vor dem Öffnen des Formulars die englische Pfadbezeichnung und zählt
nicht als Dialogtest.

Der erweiterte Qt-Test zeigte, dass beim Sprachwechsel im offenen Formular
zunächst die alte Warnung stehen blieb. Nach [6c4470e0](https://github.com/Niclas85/OpenCommander/commit/6c4470e04c15ceb80737ff33f118205bbb08d2bf)
wechselten die Texte und zugänglichen Feldnamen bei unveränderten synthetischen
Eingaben. In 20 Sprachen bestätigte Enter jeweils den Abbruch. Der gezielte
Linux-Quelllauf bestand alle vier Tests einschliesslich FTPS-Profilwechsel
und WebDAV mit Passwort oder Token.

**Französischer Paketnachtest bestanden.** Der [Lauf 52458843811](https://github.com/Niclas85/OpenCommander/actions/runs/52458843811/job/162282560566)
auf `6c4470e04c15ceb80737ff33f118205bbb08d2bf` nutzte das amd64-Archiv
mit SHA-256 `5fcfc410459de1749f93a327879116f62012e9e5a0c21b353503afd445721bb2`.
Der Treiber adressierte das französische Pfadfeld «Chemin» und erreichte
über Strg+K das FTP-Formular. Die Warnung war sichtbar. Im Dialog hatte
«Annuler» den Fokus. Enter schloss den Dialog ohne Serverkontakt und ohne
Mount. Erst die ausdrückliche Auswahl von «Connecter» öffnete den Ordner.
Die Datei stimmte mit dem oben genannten Download-Hash überein.

Der erste FTPS-Treiber scheiterte an einer Namenskollision zwischen dem
Schlüsselpfad der Testumgebung und der Tastaturfunktion vor dem Öffnen
des Verbindungsdialogs. Daraus folgt kein FTPS-Ergebnis.

### Explizites FTPS über FUSE

Der [korrigierte Treiber auf Ubuntu 24.04](https://github.com/Niclas85/OpenCommander/actions/runs/52459913630/job/162286050419)
startete das entpackte Paket auf `6c4470e04c15ceb80737ff33f118205bbb08d2bf`.
Das amd64-Archiv hatte SHA-256
`671e167551bba5c7abb7ba3256546930bff3a627b279d764a14797c58cb5bcfe`.
Der isolierte FTPS-Dienst verlangte TLS für Steuer- und Datenkanal.
Ohne Angabe der privaten Test-CA zeigte die App den Zertifikatsfehler
und es gab keine Einbindung. Nach Eingabe des PEM-Pfads im CA-Feld und
erneuter Anmeldung erschien die Datei rechts. Es war genau ein FUSE-Mount
aktiv. Die zwei F5-Aufträge lieferten identische Manifeste auf beiden Seiten.

| Testdatei | SHA-256 im FTPS-Paketlauf |
| --- | --- |
| Upload test.txt | `c7c5a09fa54f60ffbf816854bbe00e92c9b34229487e121713e6ec1404f79db7` |
| Download test.txt | `7495cf83e6c4643939dd312188ef92aa54e123669c939f76b541e3892516deff` |

**Ergänzender Linux-Quelltest** auf [313cf76f](https://github.com/Niclas85/OpenCommander/commit/313cf76f6c3c58592afa370b4b0f1aed6ce145a9)
mit rclone 1.76.1 und einem temporären TLS-Endpunkt auf Loopback.
`test_explicit_ftps_rejects_untrusted_server_and_invalid_login` bestand lokal
in 2,33 Sekunden. Eine andere CA und ein abweichender Servername führten
je zum Zertifikatsfehler vor der Anmeldung. Bei passender CA und korrektem
Namen meldete die App die Ablehnung der Anmeldung nach FTP-Antwort 530.
Nach Austausch der ausgewählten CA-Datei stoppte die App bereits vor dem
nächsten Verbindungsversuch. Der Test läuft nur mit rclone und OpenSSL.

Der vorhandene Qt-Nachweis zum Bearbeiten eines gespeicherten Profils prüfte
mit simulierten Serverantworten, dass eine geänderte Adresse das Passwortfeld
leert, erst nach erfolgreicher Anmeldung ein neues Profil erhält und die
alte Verbindung samt Schlüsselbundeintrag unberührt lässt. SERVER-07 ist
durch diese Kombination abgedeckt. Der historische Zähler bleibt unverändert.

## Linux-CI am 29. Dezember

| Stand | Ergebnis der Linux-Quelltests | Ergänzende Paketbelege im selben Auftrag |
| --- | --- | --- |
| [79d9cb8a](https://github.com/Niclas85/OpenCommander/actions/runs/52456113351/job/162273616774) | 1967 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [831faf13](https://github.com/Niclas85/OpenCommander/actions/runs/52456711569/job/162275608873) | 1969 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [6c4470e0](https://github.com/Niclas85/OpenCommander/actions/runs/52458675663/job/162282009371) | 1970 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [b894e5d5](https://github.com/Niclas85/OpenCommander/actions/runs/52458314978/job/162280833643) | 1970 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [313cf76f](https://github.com/Niclas85/OpenCommander/actions/runs/52461045705/job/162289754580) | 1971 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [70457d76](https://github.com/Niclas85/OpenCommander/actions/runs/52461411977/job/162290964618) | 1972 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [e218dab3](https://github.com/Niclas85/OpenCommander/actions/runs/52466467575/job/162307566970) | 1976 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [d97ac266](https://github.com/Niclas85/OpenCommander/actions/runs/52467688521/job/162311562967) | 1977 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [1f6c2558](https://github.com/Niclas85/OpenCommander/actions/runs/52468674941/job/162314801822) | 1978 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [f3145f8c](https://github.com/Niclas85/OpenCommander/actions/runs/52469393567/job/162317123692) | 1979 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [32abf93e](https://github.com/Niclas85/OpenCommander/actions/runs/52470468899/job/162320640127) | 1980 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [2837ff1b](https://github.com/Niclas85/OpenCommander/actions/runs/52472028012/job/162325749149) | 1980 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [677e8452](https://github.com/Niclas85/OpenCommander/actions/runs/52474233190/job/162332948416) | 1989 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [2e2c4d17](https://github.com/Niclas85/OpenCommander/actions/runs/52473447122/job/162330386822) | 1986 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [27d09828](https://github.com/Niclas85/OpenCommander/actions/runs/52474981285/job/162335433545) | 1993 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [bdb883ed](https://github.com/Niclas85/OpenCommander/actions/runs/52476341769/job/162339898199) | 1999 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [71b3dd54](https://github.com/Niclas85/OpenCommander/actions/runs/52479442304/job/162350093656) | 2006 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [a7af056f](https://github.com/Niclas85/OpenCommander/actions/runs/52481870400/job/162358192937) | 2013 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [f2700250](https://github.com/Niclas85/OpenCommander/actions/runs/52483108468/job/162362364415) | 2015 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [2d06429b](https://github.com/Niclas85/OpenCommander/actions/runs/52484045288/job/162365487658) | 2021 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |
| [b3385a06](https://github.com/Niclas85/OpenCommander/actions/runs/52485044325/job/162368811137) | 2023 bestanden, zwei Warnungen | START-05 und NAV-02 bestanden |

Damit ist der Nachtest des zweiten Programmstarts aus dem Repository-Stamm
auch auf Ubuntu in der CI belegt. Beide Warnungen betreffen den Aufruf von
fork im mehrthreadigen Testprozess in test_linux_723.py. Die Läufe überlappen
sich. Ihre Zahlen werden weder summiert noch zum Hauptregister addiert.

**Übersetzungsquelle.** Die Warnung war im ausgelieferten Sprachkatalog,
fehlte aber im Eingabedokument des Generators. Der Abgleich mit
`python3 linux/docs/tools/build_desktop_localization.py --check` schlug
deshalb fehl. Nach [70457d76](https://github.com/Niclas85/OpenCommander/commit/70457d76e029210b51dd8c716512424143f5b464)
erzeugt der Generator den Katalog bytegleich. Die neue lokale Prüfung
`test_linux_desktop_supplement_matches_shipped_catalog` bestand für 46
Einträge in jeder der 20 Sprachen. Sie funktioniert auch ohne die ältere
macOS-Git-Historie. Die ausgelieferten Texte blieben gleich.

## AUTH-08 mit OneDrive am 29. Dezember

[GitHub 0ff6f725](https://github.com/Niclas85/OpenCommander/commit/0ff6f725c37167263a1d3ac6a1cf529bb113b4ea)
und lokaler Build `958a1fd689f9194039b28516bd6f33e642029cc6` haben denselben
Git-Baum `5b5d434ebd64efb7e93b94b23eb743b3d692f840`. SHA-256 des lokal
gebauten und entpackten Linux-x86_64-Archivs 0.3.25rc15
`bd0feaf92e2134746f5e927215d0cb29103d92d9f841ab898ba2cd83ec842025`.

Das Paket lief unter Ubuntu in einem eigenen Xvfb mit 1440 × 900 Pixeln.
Die Sitzungskopie der auf den QA-Ordner beschränkten Verbindung lag auf
tmpfs. Die App zeigte den OneDrive-Eintrag unter «Connections» als aktiv.
Nach Auswahl und «Remove shortcut only» nannte die Bestätigung den richtigen
Testeintrag. Nach «Yes» war die gespeicherte Liste leer. Auch nach Schliessen
und erneutem Öffnen der Verwaltung mit Strg+K fehlte die Verknüpfung.
Es erschien keine Anmeldeaufforderung.

Eine unabhängige Sitzung las die vorhandene synthetische Kontrolldatei vor
und nach dem Entfernen sowie nach erneutem Öffnen der Verwaltung. Die
OneDrive-ID blieb gleich, ebenso SHA-256
`a986223c93efbec64bd4d463949d0bee218e20a391356cd1cd4781187a7a0337`.
Die ursprüngliche Verbindungskonfiguration blieb bytegleich.
Die isolierte Sitzung meldete Fehler beim Desktopportal. Der Test nutzte
die direkte OneDrive-Verbindung und benötigte weder Portal noch Mount.
Der Rechner wurde nicht neu gestartet.

Zusammen mit dem [Umbenennen und Neustart](#auth-08-mit-zwei-gespeicherten-verknüpfungen)
und dem [Wechsel der Auswahl](#auth-08-beim-wechsel-zwischen-zwei-konten)
ist AUTH-08 vollständig belegt. Die ältere OneDrive-Prüfung auf a0b4b919
wird dafür nicht erneut gezählt.

## FILE-12 und DEVICE-06 mit Samba

Am 29. Dezember wurden vier vorhandene Ubuntu-Paketprotokolle gegen die
Ausgangsmanifeste geprüft. Alle vier Kopien führten von einem echten Online-Ort
zu einer privaten Samba-Freigabe über GVFS. Die Kontrollen über den Anbieter
und die unabhängige SMB-Rücklesung bestätigten jeweils alle 37 Dateien und
vier Unterordner. «Beide behalten» erhielt das vorhandene Ziel und die
ursprünglichen Anbieter-IDs.

| Online-Ort | Paketcommit | SHA-256 des Linux-Archivs |
| --- | --- | --- |
| Dropbox | `563333c97a0ea9469255897f0530c7025442cbc4` | `e962169bd7c4bc6e04319fdca5b5dc9311efa03cb67a5bfce16e5a0504335d2d` |
| Google Drive | `930d7212e8a23ad3ede3f7d1e23b27cbf3279de7` | `6b414b7e00658225f14f0714693399e3260be07ca9f4c9b1fd92bcda11394646` |
| OneDrive | `e166b43c1755be072ee788c37d3557f19482e2ba` | `0f94edd7f5e926fe4584499093927e426de2e2470f2942c39ea8d39df2defb98` |
| pCloud EU | `678b42e1fe71c6935ef1eeb782281dee952a7808` | `f364b6feeb8edbbbd42a17e957444568245469691b2a4b0df5c8b16898efe356` |

Die vier D1-Manifeste enthalten je 1’050’361 Byte Nutzdaten. Ihre SHA-256
nach Sortierung mit `json.dumps(manifest, sort_keys=True).encode()` ist
`422147fbe56d5bd1f4dcfdb9508eb72dda7def14b4350112fb1757120d0b8518`.
Die JPEG-Datei hat SHA-256 `10b62853a761ae7b25867298b000cf4da5efa9e34355ae6aeed0ce148366ded4`,
die WebP-Datei `6560f9850edf3ef2309ca3ffc7a69312466593681dc0e74ef8b5bd8ea7dc8ba6`.

**FILE-12.** Die schreibgeschützte Samba-Freigabe verweigerte den pCloud-Lauf
auf 678b42e1 mit `history_error_permission`. Es entstand keine Zieldatei.
Quelle und Kontrolle blieben erhalten. Die Linux-Tests in `test_operations.py`
prüfen zusätzlich fehlende Unterstützung für chmod, follow_symlinks und fsync.
Vier neue [Warteschlangenprüfungen](https://github.com/Niclas85/OpenCommander/commit/e218dab3386a94a95a22c06543e5274405fc75f5)
bestanden lokal mit simulierten Rückgabewerten. Bei EOPNOTSUPP blieb nach
erneutem Öffnen die Warnung in der abgeschlossenen Karte und der Historie
erhalten. Die getrennt benannte Kopie liess sich rückgängig machen. Bei EIO,
ENOSPC und EACCES blieb der Auftrag blockiert, ohne neue fertige Datei oder
Erfolgseintrag. Quelle und vorheriges Ziel blieben in allen vier Fällen gleich.

**DEVICE-06.** Der SMB-Lauf enthielt Unicode-Namen und einen langen Namen.
Der ergänzende SMB-Namenstest mit `d6e01c2ce08794965231d1485ccc3648023b35cb`,
Paket `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`,
erhielt bei exakter Kollision das Original und erzeugte eine Kopie mit (2).
Bei reiner Änderung der Grossschreibung nahm die Freigabe beide Namen an.
Beide Dateipaare wurden über SMB zurückgelesen und per SHA-256 überprüft.
Die [drei übrigen Dateisysteme](#wiederverwendete-native-nachweise)
enthielten zusätzlich zwei unterschiedliche Unicode-Normalformen und
damit jeweils 39 Dateien. Die SMB-Prüfung belegt keine NFC/NFD-Dublette.

Beide Fälle sind mit kombinierten Nachweisen abgedeckt. Das physische NAS
war am 29. Dezember nicht als SMB-Freigabe eingehängt und die Verbindung
zu TCP-Port 445 kam innerhalb von drei Sekunden nicht zustande. Die vier
Samba-Läufe sind keine aktuellen Tests auf diesem Gerät. Die umfangreicheren
Wiederaufnahmeprüfungen des Mac-Regressionsregisters bleiben separat.

## PROP-07 bei hoher Skalierung

Bei 1366 × 768 und 200 % lag die erste fokussierte Zeile nach dem Start
und nach Tab bei y = 434. Der sichtbare Bildschirm endete bei 384 logischen
Pixeln. Das Ubuntu-Archiv aus `958a1fd689f9194039b28516bd6f33e642029cc6`
hat SHA-256 `bd0feaf92e2134746f5e927215d0cb29103d92d9f841ab898ba2cd83ec842025`.
Ein neuer Qt-Test bestätigte den Fehler beim Wechsel der Dateiliste.

[Linux-Korrektur d97ac266](https://github.com/Niclas85/OpenCommander/commit/d97ac26632cbac83945e0742ed09ace8d96bf56b)
scrollt die fokussierte Liste nach der Layoutänderung ins Bild, sofern sie
noch den Fokus besitzt. Mausklicks lösen dieses Nachführen nicht aus.
Das lokal gebaute amd64-Archiv 0.3.25rc15 aus
`825e02fd6a5cbe6f05a15d1481891bd39c654fa2` hat SHA-256
`ef4bb78345996f0cf47d6db53725c9f6f372c2fc6ab1ba809d1a721ef1d90447`.
Gegenüber dem veröffentlichten Git-Commit unterscheidet sich ausschliesslich
`linux/tests/test_ui.py`. Es erfolgte keine Paketveröffentlichung.

Das entpackte Programm lief mit Xvfb, Openbox und einem eigenen Profil je
Kombination. AT-SPI bestätigte den Fokus und die Positionen, X11 die
Bildschirmabmessungen. Die Tabelle nennt die Oberkante des jeweiligen Ziels
in logischen Pixeln. Alle 48 Ziele lagen auf dem Bildschirm. Die Testdatei
blieb erhalten, alle sechs Programmstarts endeten regulär mit Exitcode 0.

| Auflösung | Qt-Skalierung | Start links | Tab rechts | Strg+Umschalt+T | Escape rechts | Strg+K Adresse | Strg+F Filter | Escape Liste | Escape rechts |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1366x768 | 150 % | 331 | 331 | 453 | 296 | 99 | 62 | 100 | 296 |
| 1366x768 | 100 % | 371 | 371 | 614 | 371 | 164 | 127 | 165 | 371 |
| 1366x768 | 200 % | 202 | 202 | 324 | 167 | 98 | 61 | 99 | 167 |
| 1920x1080 | 150 % | 369 | 369 | 565 | 369 | 144 | 107 | 145 | 369 |
| 1920x1080 | 100 % | 450 | 450 | 847 | 450 | 320 | 283 | 321 | 450 |
| 1920x1080 | 200 % | 358 | 358 | 480 | 323 | 98 | 61 | 99 | 323 |

Der neue Qt-Test bestand nach der Korrektur. Die kompakte Ansicht zeigt
bei 200 % zunächst die fokussierte Liste. Zwei bisherige Prüfungen gingen
von einer oben stehenden Scrollleiste aus und scheiterten zunächst. Sie
prüfen jetzt die vollständige Erreichbarkeit der Werkzeugleiste nach
Umschalt+Tab und warten auf das Ende der Layoutänderung der Warteschlange.
Beide bestanden mit den bisherigen Anforderungen an die Sichtbarkeit
(Deutsch hell und Englisch dunkel).

Die früheren Ubuntu-Nachweise auf d6e01c2 für gefilterte Favoriten und
Escape aus der Warteschlange bleiben erhalten. Der neue Paketlauf verwendete
eine lokale Testdatei und eine leere Warteschlange. Der Paketnachtest mit mehreren Karten folgt unten. D1 auf NAS und
Cloud in den sechs Anzeigevarianten ist damit nicht vollständig geprüft.

### PROP-07 mit drei Auftragskarten

Im oben genannten Paket aus 825e02fd waren drei lokale Aufträge mit
je 450 synthetischen Dateien vor dem Start als pausiert gespeichert.
Der Test lief unter Xvfb mit Openbox bei 1366 × 768 und 200 % Qt-Skalierung.
Neben der sichtbaren Auswahl wurde das Transferjournal lesend geprüft.

* Strg+Umschalt+T wählte C. R startete nur C, P pausierte ihn wieder.
  Umschalt+R startete A und B bei Parallelität zwei. Umschalt+P pausierte
  alle drei. Pfeil ab und Leertaste öffneten B. C als Tastenbefehl brach
  ausschliesslich B ab.
* Umschalt+R setzte A und C fort. Die SHA-256-Manifeste der 900 Zieldateien
  entsprachen vollständig den beiden Quellen. B hatte keine Zieldatei.
  Alle 1350 Quelldateien und eine separate Kontrolle blieben unverändert.
  Strg+Umschalt+Entf entfernte die zwei abgeschlossenen Karten. Die
  abgebrochene Karte blieb im Journal.
* Beim Aufklappen von B war nur der Anfang des Pfads sichtbar. Der
  Detailtext begann bei y = 375 unterhalb des Fensters. Auch der neue
  Qt-Test erreichte die Schaltfläche zum Kopieren der Details nicht.

[1f6c2558](https://github.com/Niclas85/OpenCommander/commit/1f6c25580afc3527810d1bd87cacd28871fd7bd8)
zeigt die geöffnete Karte im sichtbaren Bereich. Bild ab und Bild auf
scrollen innerhalb der ausgewählten Karte. Das Linux-Handbuch enthält die
neuen Tasten. Drei gezielte Qt-Tests bestanden nach der Korrektur.
Lokaler Paketcommit `e923e923eda028e5d0ba17862d67b8de582ca200` mit identischem
Git-Baum, Linux amd64 0.3.25rc15, Archiv-SHA-256
`0faf1135c049757025573fa068f63f99ac5d6d5554b69f2c7a8f0699041f6ce1`.

Der Nachtest mit drei kleinen pausierten Aufträgen zeigte bei gleicher
Skalierung den vollständigen Detailbereich für B. Bei gespeicherter Höhe
135 erreichte zweimal Bild ab das untere Ende mit «Copy details».
Weitere Eingaben blieben an dieser Grenze. Nach Bild auf war die Aufnahme
wieder bytegleich mit dem Ausgangsbild. Alle Aufträge blieben pausiert.
Quellen und leeres Ziel blieben unverändert. Beide Starts endeten mit Code 0.

| Aufnahme im verkleinerten Bereich | SHA-256 |
| --- | --- |
| Aufgeklappt und nach Rückkehr | `444d94a52c1baa9e58f1912d3ca42fe2948ef40a5c28b3ac4bc139b951d4d8a0` |
| Unteres Ende | `792564ed836aa3e2abbe4ee0970c249745b335dee95d9cb2d95522a2c3f12400` |

Dies ist ein lokaler Tastaturnachweis. Für REG-XP-052 und REG-XP-053
unterscheidet sich die Linux-Auswahl mit Pfeiltasten vom beschriebenen
Tab-Wechsel auf macOS. Die ursprünglichen Einzelaufnahmen auf dem externen
Laufwerk waren beim Abgleich nicht verfügbar.

### REG-XP-052 und REG-XP-053 mit Tab

Die [Mac-Referenz](https://github.com/Niclas85/OpenCommander/blob/c6627c54c7c114661068d5af680e0cacd9558a14/ios/OpenCommander/TransferQueuePanel.swift#L99-L102)
führt Tab und Umschalt+Tab zusätzlich zu den Pfeiltasten. Im Linux-Paket
aus e923e923 verliess Tab den Kartenbereich. Ein neuer Qt-Test reproduzierte
den Fokusverlust. Nach der [Korrektur](https://github.com/Niclas85/OpenCommander/commit/f3145f8c6f3084aa4ef96387ec19dd738f65cc9d)
bestand er mit gefilterter Liste, Umlauf in beiden Richtungen, beiden
Qt-Varianten von Umschalt+Tab, Leertaste und Escape. Die Tasten sind im
Linux-Handbuch beschrieben.

Paketcommit `c67163e99976201a05edd254cd933d908b88df36` mit identischem
Git-Baum wie f3145f8c, Linux amd64 0.3.25rc15. SHA-256 des Archivs
`cfefdb7b2315c9da5a6150c90189f7867747d15a2364fbd2dd6a71a328ae2302`.

Vier frische Profile unter Xvfb und Openbox enthielten je drei pausierte
Aufträge und einen abgeschlossenen. Strg+Umschalt+T fokussierte die erste
Karte. Tab, Umschalt+Tab und erneut Tab erreichten die zweite, erste und
zweite Karte. Die Messung bezog die obere Rahmenkante auf das Ende der
Filterleiste. Mindestens 80 von 90 horizontal geprüften Pixeln trugen
die Fokusfarbe, dunkel `#88baff`, hell `#185bb5`.

| Fenster | Ansicht | Rahmenposition in Pixeln | SHA-256 der zweiten Aufnahme |
| --- | --- | --- | --- |
| 900x600 | Dunkel | 8 → 54 → 8 | `280360b1440656d0cdc5a592665d59f3b98a2c61c26834923a60be88e93cedf6` |
| 900x600 | Hell | 8 → 54 → 8 | `261c0c881831e4a957184cc02045739528cc672ca3cb4c830a513aa3609085d4` |
| 1366x768 | Dunkel | 8 → 54 → 8 | `d3268a53bb47203000908b1bea96b33758c5c8b32227cff0c08eb9c6df196969` |
| 1366x768 | Hell | 8 → 54 → 8 | `767e4ffd410a2043852da53cb317afabf155a4f2d787501c8602cd0a22a36f7f` |

Leertaste änderte nur den gespeicherten Aufklappzustand der zweiten Karte.
Die Prüfung mit Python 3.12.3 verglich die vollständigen sortierten
Journaleinträge sowie die SHA-256-Manifeste beider Ordner vor und nach
der Bedienung und nach dem Beenden. Sie blieben gleich. Escape brachte den
Fokus zurück in die Dateiliste. Alle vier Programmstarts endeten regulär.
Damit sind die beiden Regressionen am aktuellen Paket nachgewiesen.
Die übrigen Voraussetzungen von PROP-07 bleiben getrennt.

### REG-KEY-01 und REG-KEY-02

[GitHub 32abf93e](https://github.com/Niclas85/OpenCommander/commit/32abf93ed77e7d7eaf871754da30df7c669d4033),
lokal `a17dd72bc4c01524be588b08e4c133d379026107`, Linux amd64 0.3.25rc15.
SHA-256 des entpackten Testarchivs
`53cccabfb4266712d8a38ea8fe6e3fe468b3595d716e166638ee6c569b5cb66d`.
Nur die Testdatei linux/tests/test_ui.py änderte sich nach dem Bau.
Die Prüfläufe verwendeten separate Profile in Xvfb mit Openbox bei 1440 × 900.

**REG-KEY-01, Paket.** F2 und Escape liessen die ausgewählte Textdatei
und die leere Historie unverändert. F1 öffnete die Hilfe. Weder dort noch
im Suchfeld öffnete F2 einen Dateidialog. Ein Klick in die Dateiliste
erlaubte das Umbenennen mit F2 bei geöffneter Hilfe. Strg+Z stellte
Dateinamen, Inhalt und leere Historie wieder her. Die Suche nach OneDrive
zeigte Treffer 1 von 10. Nach erneutem Klick in die Liste brachte F1
dieselbe X11-Fenster-ID zurück. Escape schloss die Hilfe.

**REG-KEY-02, Paket.** Strg+I zeigte den Ordner zunächst ohne rekursive
Grösse. Tab und Umschalt+Tab wechselten zwischen Berechnen und Schliessen.
Im hellen und dunklen Modus zeigte die fokussierte Schaltfläche jeweils
1276 Pixel in der Fokusfarbe im oberen Messstreifen. Enter und nach dem
erneuten Öffnen die Leertaste ergaben jeweils 555 Bytes aus zwei Dateien
mit 187 und 368 Bytes. Schliessen mit Enter sowie Escape gaben den Fokus
an die Dateiliste zurück. Die Dateiinhalte blieben unverändert.

**REG-KEY-02, Qt und simulierte Anbieterantworten.** Vor der Korrektur
brach ein zweites Enter die laufende Grössenberechnung ab. Nun bleibt
Berechnen deaktiviert und ein eigener Abbrechen-Knopf steht bereit.
Der OneDrive-Test startete für die verzögerte Unterordnerabfrage einen
echten lokalen Leseprozess. Das zweite Enter löste weder einen Abbruch
noch einen weiteren Abruf aus. Escape beendete den Prozess. Nach erneutem
Öffnen ergab die simulierte Antwort 555 Bytes und zwei Dateien.
Der lokale Abbruch über die Schaltfläche bestand ebenfalls.

Die ergänzenden Qt-Tests prüften die angeklickte Datei bei vorheriger
anderer Auswahl, frische Metadaten, fehlende Angaben und die Zurückweisung
geänderter Anbieter-IDs oder Typen. Insgesamt bestanden zwölf gezielte
Qt-Fälle. Fünf davon hatten anfangs deutsche Meldungen trotz englischer
Prozesssprache erwartet. Die sprachgebundenen Tests wählen jetzt Deutsch.
Es wurde kein neues Live-Konto eingerichtet.

## Papierkorb-Abgleich 29-12

TRASH-02, TRASH-03 und TRASH-10 sind durch bestehende Ubuntu-Paketbelege
und ergänzende Prüfungen abgedeckt. Die historischen Paketstände sind
unten einzeln aufgeführt. Es gab keinen neuen Löschlauf. TRASH-11 bleibt
für die iCloud-Wiederherstellung und die echten Sync-Clients offen.
Die vier anderen Browser-Wiederherstellungen vom 29.12. ergänzen den
älteren Dropbox-Nachweis.

**TRASH-02** · `TRASH-02-live-dropbox-refresh/verified.json`

Commit `651eb761a50365475874e075badb840803797fb8`

Paket-SHA-256 `c16c3ad7ba671e6e07d4c9101cb0cc958148202782c2125d7433d7490f124552`

Beleg-SHA-256 `0e9fd01d01d2c22ab87cd2f43f3f5c9613492100046c7bb039f00c5d1dbdb390`

Nach Aktualisieren fehlte nur die entfernte Datei. Die unabhängige Dropbox-Liste bestätigte das Ergebnis. Nach Wiederherstellung aus Gelöschte Dateien stimmten Datei (`e09971ad051e66618ecccc1046cb5a55b11cfcc6f6a2b1b8cbae519f3e9bcea7`) und Kontrolle (`e18de91a10c6dd4988308f89cfb5a0a78c7323ff7511bf7f30ae3d1da7c4aa4d`) mit den ursprünglichen SHA-256 überein.

**TRASH-03** · `TRASH-03-live-dropbox-stale/verified.json`

Commit `b720e28060a44dc04e001a1cc2ad3f4b79550814`

Paket-SHA-256 `d0900661c323b44461ce5b315b89d0ab118cb70dd395ca2bcbbeeba866c3a4c6`

Beleg-SHA-256 `9befd92dc1a154eb0abfd9dc410bde31c9ebc1e3ac6ccb0a4a20d01273a20023`

Die alte Dropbox-Abfrage enthielt beide Einträge und wurde vor Rückgabe abgebrochen. Nach Freigabe und erneutem Aktualisieren blieb nur QA-B-keep.txt. Alle fünf referenzierten Belegdateien wurden per SHA-256 geprüft. Den Fall einer tatsächlich ausgelieferten veralteten Antwort deckt zusätzlich `linux/tests/test_cloud_listing.py::test_inflight_listing_before_deletion_cannot_restore_removed_file` ab. Die zweite Abfrage und der Cache bleiben leer.

**TRASH-10** · `trash10-webdav-offline/acceptance.json`

Commit `d6e01c2ce08794965231d1485ccc3648023b35cb`

Paket-SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`

Beleg-SHA-256 `dad060e5631996a896ea4b693011993ec94886254e73ac3594a3b49da09e977c`

Der unabhängige WebDAV-Abruf bestätigte den Ausfall. Die GUI meldete einen E/A-Fehler, es gab keinen Papierkorberfolg. Original und Kontrolle blieben erhalten. Nach Wiederverbindung ergab der unabhängige Abruf SHA-256 `40e2cefc936935cab9bb1167f2fac48f28907dfa3a8f903a80707d5593c960ba`.

**TRASH-10** · `trash10-readonly-ftps/acceptance.json`

Commit `d6e01c2ce08794965231d1485ccc3648023b35cb`

Paket-SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`

Beleg-SHA-256 `53b54d3f90b09a7120ead5dd22c6ce6bd697ede74b73adc4007f018a80094d93`

FTPS verweigerte den Wiederherstellungsordner mit 550. Die GUI meldete einen E/A-Fehler ohne Erfolgseintrag. Original, Kontrolle und Zielmanifest blieben unverändert. Der unabhängige Abruf ergab SHA-256 `551d182938d0117ffbf74b0f03a5005e5e3677dc8bffc0c3c32b327fa8a8a608`.

## TRASH-11 bei teilweiser Bestätigung

Lokaler Build-Commit `55e54a70ace5b90dfa39d1ff46c7009978d8abde`,
Linux x86_64, Paket-SHA-256
`692de5bd387776e9984f83a416a2bb715e1c248e2017dcce036d03d5bd5ccfea`.

Der erweiterte Qt-Test
`test_partial_provider_trash_updates_visible_rows_and_keeps_replacement`
simulierte eine bestätigte und eine fehlgeschlagene OneDrive-Anfrage.
Vor der Änderung fehlte über der ersten Datei die ausdrückliche
Bestätigung. Danach bestand der Test einschliesslich 1/2, getrennter
Namen, Erhalt des Ersatzobjekts und ausgeblendetem lokalem Rückgängig.

Im entpackten Paket zeigte Historie → Info bei 1440 × 900 im dunklen
Design den gespeicherten synthetischen Vorgang. Unter «Im Anbieter-Papierkorb»
steht first.txt, unter «Für diese Elemente fehlt die Bestätigung» second.txt.
Uhrzeit, OneDrive und Wiederherstellungshinweis waren sichtbar.
Der AT-SPI-Treiber fand die Info-Schaltfläche nicht über ihren Namen.
Die Sichtprüfung erfolgte nach direktem Klick im isolierten X11-Fenster.
Lokaler Dialogbeleg `details.png` mit SHA-256
`a957f9cf0b6e021e18e34781595ea0fb9330117e962330302d3d54b347edb689`.
Kein Live-Löschlauf und kein vollständiger Abschluss von TRASH-11.

## Netzpfade und Fortschritt bei SMB

[Belegindex](linux-netzpfade-2026-12-29.json) mit den Prüfsummen der früheren
Ubuntu-Paketberichte und Testtreiber. Das Archiv auf 18e36b65 stimmt mit
den fünf Berichten überein. Alle drei Navigationstests bestätigten jeweils
sieben unveränderte Dateien auf der lokalen Testfreigabe und im Testprofil.

**REG-NAV-02 und REG-NAV-03** — Über Strg+L wurde bei verzögertem Samba
ein neuer Pfad eingegeben. Rechts blieb Filtern möglich. Links war vor der
Freigabe der neue lokale Ordner sichtbar und blieb es nach Rückkehr.
Ein separater Lauf zeigte das Zeitlimit und den erfolgreichen Neuaufruf
desselben SMB-Ordners. ZIP, normale Datei und fehlender Pfad sind unter
NAV-05 dokumentiert. Ein Neustart ohne Argumente öffnete die gespeicherten
Orte. Rechts war der lokale Ordner bereits während der Wartezeit zugänglich.

Zwei neue Qt-Tests auf `98d39c8b15a0deff80daffa93e569c2ad992f95c`
ergänzen diese Ergebnisse. Die verzögerte erfolgreiche Pfadprüfung änderte
weder den im selben Tab gewählten lokalen Ordner noch den Filter rechts.
Der Neustarttest erzwang einen Lesefehler und öffnete danach aus demselben
Profil beide Orte korrekt. Explizite Startpfade hatten Vorrang vor zwei
abweichenden gespeicherten Pfaden. Ein zwischenzeitlicher lokaler Wechsel
blieb nach der späten Antwort erhalten. Die Verzögerung war im Qt-Test
kontrolliert. Der frühere Paketlauf verwendete Samba über GVFS.

**REG-NAS-11** — Die Ordnerauswahl im Baum behielt Umlaut und Prozentzeichen.
Die getrennten Zeiten stehen im [ergänzenden SMB2-Nachtest](#reg-nas-11-smb-wartezeit-und-lokale-bedienung).

**REG-NAS-12** — Nach Pause, App-Neustart und erneuter Einbindung stieg die
Zahl geprüfter Dateien in den Stichproben über 0, 1, 2, 3, 4 auf 7 von 12.
Die Prüfung der angefangenen Datei war sichtbar. Die zwölf bereits fertigen
Dateien behielten Inode, Änderungszeit und SHA-256. Alle 14 Zielprüfsummen
stimmten. Auftragskennung und einzelner Historieneintrag waren bestätigt.

**REG-NAS-07** — Die frühere SMB-Messung erfasste nur 85 Prozent. Die
unabhängige Zielprüfsumme stimmte. Im neuen Qt-Test zeigte die Karte bereits
während der Prüfung des Anbieterziels 100 Prozent. Nach Korrektur blieben die
Fortschrittswerte über drei Lesevorgänge monoton und bis zum Abschluss unter
100 Prozent. Die lokale Einzelprüfung behält ihre bisherige Phasenanzeige.

Linux 0.3.25rc15 x86_64 auf `2c68512975b1ceeaa7296bb6efe667f4afb1a738`,
GitHub `c499ea087119198a33243bb7f6feff5784b5866e`, identischer Dateibaum. Paket-SHA-256
`a13d876e2a3e14571bd7e8ce03cb58ed4a3b197004b9ee0c640b3519593734da`. Build-Prüfung bestanden. Ein zweiter Test mit
den eingebetteten Qt-Modulen und einer 4-MiB-Datei erfasste für ein
simuliertes Anbieterziel bei zwei echten Lesevorgängen acht Fortschrittswerte.
Das Maximum vor Abschluss betrug 99 Prozent, danach 100 Prozent.
Quelle und Ziel waren bytegleich. Der korrigierte Stand braucht noch eine
Messreihe mit einer echten SMB-Freigabe. Keine Veröffentlichung.

## Zwischenablage und Vorschaugrenze

[Belegindex](linux-pfad-und-oeffnen-2026-12-29.json) mit den ergänzenden
Nachweisen. Die historischen 179 Abschlüsse bleiben erhalten.

**FILE-05** — Auf Google Drive fiel die erste Abfrage des Auftrags zu früh
aus. Das unabhängige Protokoll derselben Sitzung bestätigt genau eine
abgeschlossene Verschiebung, den Historieneintrag, die entfernte Quelle und
die unveränderte Kontrolle. Die lokale SHA-256 stimmt mit den neu aus der
Testdefinition berechneten Bytes überein.

Auf OneDrive endete der kombinierte Lauf ohne Abschlussbericht. Die
Testreihenfolge im Treiber ist fest. Die vorliegenden Bilder zum ersten
und zweiten Austausch entstanden erst nach erfolgreicher Byteprüfung der
beiden normalen Vorgänge. Vor dem zweiten Austausch prüfte der Treiber
auch das unveränderte lokale Verzeichnis und die erhaltenen Anbieterobjekte
des ersten Austauschs. Die bereinigte Statuszeile stimmt mit der ersten
Aufnahme überein und zeigt den gestoppten Kopierauftrag mit null Bytes.
Der separate Nachtest bestätigte das abgewiesene Ausschneiden nach Austausch.
Der unabhängige Anbieterabgleich ergab genau sechs erwartete SHA-256-Werte
für Kontrolle, Kopierquelle, zwei Originale und zwei Ersatzdateien.
Die normale Ausschneidequelle fehlte wie erwartet. Diese Kombination ist
ein gleichwertiger Nachweis. Der abgebrochene Gesamtlauf bleibt dokumentiert.

**REG-NAS-19** — Auf 90ad1b34 belegten fünf Paketläufe eine verzögerte
lokale Samba-Freigabe über GVFS. Bei F5 blieben Navigation und Übersicht
vor Freigabe der Zielprüfung bedienbar. Danach bestätigte der Treiber genau
einen Auftrag und sechs SHA-256-Werte. Die vier Zwischenablagevarianten
umfassten Escape, Abbruchschaltfläche, mehrfaches Einfügen und einen
Wechsel der Auswahl. Kein neuer Lauf am physischen NAS.

**REG-OPEN-02** — Die Vorschau einer Textdatei über der Online-Grenze
forderte trotz Überschreitung den Textanfang an. Das trat bei der
Videovorschau nicht auf. Der Grenztest erfolgt jetzt vor jedem Inhaltsabruf.
Die zwei Qt-Tests verwendeten einen kontrollierten Anbieter mit einer auf
3 MiB gesenkten Grenze und jeweils einem Byte darüber. Vor der Korrektur
scheiterte der Textfall. Danach bestanden Text und Video. Bei der Vorschau
und beim Abbruch der Speicherwahl gab es keinen Download. Öffnen für Text
und Öffnen mit für Video übergaben dem Testempfänger je eine vollständige
Kopie mit übereinstimmenden Anfangs- und Endbytes. Die Videodaten waren
synthetisch. Es wurde kein Codec geprüft.

Ubuntu x86_64 0.3.25rc15, Build `30b6cad19b07fbddf100a527cf99719bc899c25c`,
GitHub `f6100b9231e915339965a86d0505729018688da3`, identischer Dateibaum.
Archiv-SHA-256 `91951639aca687517c82ee159409127e6e503f1ca1b0d179e5631ad6fef99e05`. Das Paket bestand die
Build-Prüfung. Die eingebetteten PyInstaller-Module erhielten nur Metadaten
für 2 GiB plus ein Byte. Für beide Dateitypen in allen 20 Sprachen wiesen
sie den Abruf vor der Downloadfunktion ab. Bei genau 2 GiB liessen sie
die begrenzte Textanforderung zu. Der Sprachkatalog bestand den Abgleich
mit dem Generator. Keine grosse Datei erzeugt, keine Veröffentlichung.

## Pfadeingabe und externes Öffnen

[Belegindex](linux-pfad-und-oeffnen-2026-12-29.json) mit neun nachgeprüften
Archivprüfsummen früherer Ubuntu-Versionen und einem neuen Testpaket.
Die historische Spalte und die 179 abgeschlossenen Fälle bleiben unverändert.

**NAV-05** — Absolute Unicode-Pfade, file-URLs und ein ZIP-Unterordner
öffneten im gewählten Bereich. Bei fehlendem Pfad, gewöhnlicher Datei,
relativem Pfad oder verweigertem Zugriff blieben Ort, Auswahl und Verlauf
erhalten. Der Pakethelfer endete bei Abbruch und Tabwechsel vor der Antwort.
Eine positive verspätete Rückgabe war mit getrennten Bereichen belegt.
Für die Rückgabe nach Tabwechsel gilt ergänzend der Qt-Quellnachweis
test_late_typed_path_check_cannot_replace_a_newer_tab_location.

**FILE-10** — Das lokale Testprogramm empfing den gewählten Text, Enter
öffnete JPEG im internen Viewer. Nach Fehler der Standardanwendung erhielt
die Alternative die richtige Datei. Der Abbruch der Auswahl entfernte die
temporäre Archivkopie. Mit echtem Dropbox-Testobjekt erreichten Enter,
Öffnen mit und die Textvorschau den Empfänger. Abbrüche bei Speicherwahl
und Download hinterliessen keine Ausgabe. Bei Abbruch der Programmauswahl
blieb die gespeicherte Kopie erhalten. Der JUnit-Bericht auf 22470df
bestätigt changed_source und late_collision mit kontrolliertem Anbieter.

**FILE-05** — Strg+C, Strg+X, Einfügen per Tastatur und Kontextmenü sowie
fehlende Quelle sind belegt. Den zuerst gescheiterten Treiberschritt zum
Schreibschutz deckt ein getrennter Lauf mit blockiertem Auftrag ab.
Zwei JUnit-Berichte enthalten alle 20 Kombinationen aus fünf kontrollierten
Anbietern, Kopieren oder Ausschneiden und ursprünglicher oder ersetzter
Quelle. Der Index führt pro Paketbericht nur die erfolgreichen Teilzeilen.
Für Dropbox, pCloud EU und iCloud liegen alle vier Varianten vor.
Die ergänzenden Anbieterberichte sowie die Grenzen der
Nachweise sind im Abschnitt zur Zwischenablage dokumentiert. Die bisherigen Nachweise werden dadurch nicht entwertet.

### iCloud-Version beim Lesen

Die dynamisch ermittelte Apple-Version blieb bisher beim Erstellen des
Leseauftrags unberücksichtigt. Linux gibt sie nun getrennt von den
rclone-Metadaten weiter und vergleicht sie vor und nach dem Download.
Vier neue Fälle in test_icloud_read_uses_revision_from_pane bestätigen
die unveränderte Version, den Wechsel vor oder während des Lesens und
eine fehlende Bestätigung. Beim Wechsel vor dem Lesen gab es keinen
Datenabruf, beim Wechsel währenddessen kein erfolgreiches Ergebnis.

Linux 0.3.25rc15 x86_64, Build `47be3ef561c65b761fad5e345739a7fd0108dc22`,
gleicher Quellbaum auf GitHub `edc4566122cc8737a1c920f3c9512cfb55ba0c7f`.
Archiv-SHA-256 `271bf22cdc69cc5b7c5c18ea102b2dac37e4c7673cc62f6439e4536123fc6794`.
Die eingebetteten PyInstaller-Module liefen in Qt mit einer bestehenden
iCloud-Sitzung. Enter öffnete eine eigene 32-Byte-Testdatei. Die lokale
Empfängerfunktion erhielt genau einmal den gewählten Unicode-Zielpfad und
den vollständigen Inhalt. SHA-256 und Bytes stimmten mit dem Testdatensatz
überein. Nur die lokale Kopie entstand. Mount-Erkennung, Dateiauswahl und
Programmstart waren simuliert. Kein neuer Nachweis für einen echten FUSE-Mount
oder einen externen Editor. Keine Veröffentlichung.

## Orte und Dienstsymbole

[Belegindex](linux-orte-2026-12-29.json) für fünf frühere Paketarchive,
15 Berichte und 14 zugehörige Bildschirmaufnahmen. Die SHA-256 stimmen.
Die folgenden Ergebnisse sind bestehende Ubuntu-Nachweise.

* PLACE-01 — Drei Favoriten und ein privater HTTPS-WebDAV-Ort öffneten
  die Dateiliste. Dazu kommen ein physisches NTFS-Testlaufwerk und
  die direkten Einträge von pCloud EU und Dropbox. Die Gegenseite blieb erhalten.
* PLACE-02 — Im isolierten Netzwerk mit ausschliesslich Loopback waren die
  Beschriftungen von OneDrive, Google Drive, Dropbox, iCloud, SFTP und FTP
  sichtbar. Alle zwölf Bildvergleiche trafen das passende SVG. Der erste
  Treiber fand nach der Dunkelaufnahme den Umschalter nicht. Die helle
  Aufnahme entstand mit einem getrennten Profil.
* PLACE-04 — Menüs am Anfang, in der Mitte und am Ende, beide Richtungen
  über Alt und Pfeiltaste, Auswahl und gesperrtes Umordnen bei aktivem Filter.
* PLACE-05 — Favoriten behielten nach Neustart in Leiste und Einstellungen
  dieselbe Reihenfolge. Eine getrennte Einbindung behielt ihren Platz während
  der Abwesenheit. Auf ec98937f meldete usb-monitor-d beim Wiedererscheinen
  des USB-Mediums eine andere Reihenfolge. Der längere Beobachtungszeitraum
  von usb-monitor-e bestätigte beim selben Medium die ursprüngliche Reihenfolge
  aller sechs Einträge und passende Einstellungen. Eine sofortige korrekte
  Reihenfolge im ersten Bildschirmbild ist damit nicht nachgewiesen.
* PLACE-09 — 16 Favoriten, Schieber, Plus und Öffnen bei 560 Pixeln Breite.
  Bei 770 Pixeln Höhe waren Name und Metadaten über die Dateileiste erreichbar.
  Die Trennlinie liess sich im älteren Paket bei Mindestbreite nicht bewegen.
  Der Nachtest auf 86bae2d bestätigte die Bewegung bei 560 und 900 Pixeln in
  heller und dunkler Darstellung.

### Ergänzende Paketprüfung für PLACE-02

pCloud teilte sich das Symbol mit iCloud. WebDAV und FTPS verwendeten das
FTP-Symbol. Die drei neuen lokalen SVGs zeigen eine Wolke mit P, einen
Ordner mit Globus und einen Server mit Schloss. Das Offline-Handbuch zeigt
pCloud auch in der Anbieterübersicht.

Linux 0.3.25rc15 x86_64, Build `7f59b061bd860f02265a53b69d0042be2c8314a1`,
gleicher Dateibaum auf GitHub `4247ab0bfaebf35bdefe1d3249d59fd8cbe2126a`.
Archiv-SHA-256 `f775b3a20aa0eef6fdb1b4f738997ccccfc17d25bf78d5f05379c6cee3898df8`.
Die drei SVGs und das pCloud-Bild im Handbuch entsprachen den Quelldateien.
Der neue Qt-Test test_place_icons_distinguish_cloud_and_server_profiles
bestätigte sechs verschiedene Rasterbilder bei 16 und 24 Pixeln je Design.
Die lokal registrierte Anwendung zeigte im isolierten X11-Desktop mit
synthetischen Profilen ohne Anmeldedaten alle sechs Schaltflächen vollständig.
Die Ausschnitte für Hell und Dunkel wurden visuell geprüft. Beide Prozesse
endeten regulär. Keine Veröffentlichung.

## Auftragskarten und Seitennavigation

[Belegindex](linux-auftragskarten-2026-12-29.json) mit sieben X11-Berichten.
Beide Archivprüfsummen und alle 16 referenzierten Screenshot-Prüfsummen stimmen.
Die Paketläufe auf 8a36b49 und d6e01c2 zählen als bestehende Nachweise.
Der damalige Modulvergleich meldete nur Änderungen an commander_tools und help_ui.
Fehlstarts durch fehlenden Testhelfer und falschen Hashvergleich sind ausgenommen.

* JOB-10 — Zwei unabhängige Kopien liefen während der Kartenwechsel. Nach dem
  Neustart waren die Detailzustände getrennt erhalten. 2200 Dateien verifiziert.
* JOB-11 — 19 fertige und eine pausierte Karte. Die erste und letzte Karte sowie
  die unteren Bedienelemente waren erreichbar. Das gemeinsame Einklappen erhielt
  die Aufträge. Nach dem Leeren blieben Pause, Historie und Prüfsumme erhalten.
* JOB-14 — Filter für insgesamt 58, aktiv 1, pausiert 1, Fehler 1 und fertig 55.
  Neueste zuerst, Tastaturwechsel 50 → 51 → 50. Keine Seitennavigation bei leerer
  oder einseitiger Ergebnismenge. Der zusätzliche Nachweis JOB-14 auf d6e01c2
  deckt Entf bei Pause, Einzel- und Sammelentfernung sowie Rückgängig ab.
  Das Bild bottom-card-opened-target.png aus JOB-11 zeigt den Zielordner
  Right im aktiven Dateibereich mit der erwarteten Kopie.
* JOB-15 — Erfolg und Abbruch überstanden den Neustart. Der ergänzende Bericht
  finished-job-timestamp weist 100 Prozent, Datum, Zeit und beide Pfade nach.
  Erst die Sammelaktion, dann das einzelne Entfernen der abgebrochenen Karte.
  Rückgängig nach erneutem Start erhielt die Quelle und entfernte die Kopie.

**REG-QUEUE-01** — Neuer Qt-Test auf `047c5c6369f5835c627d35f2405013825bf883f4` mit privatem
Profil und vier kleinen Dateien. Die Kopierfunktion eines Auftrags wartete
kontrolliert, während zwei Kopien fertig wurden und ein Auftrag pausiert war.
Das Leeren erhielt beide übrigen Karten und die Historieneinträge. Die aktive
Kopie lief danach zu Ende. Beide entfernten Kopien konnten einzeln rückgängig
gemacht werden. Beide Ansichten stimmten ohne manuelles Aktualisieren mit den
sichtbaren Dateien überein. Ein Test bestanden, keine neue Paketprüfung.

**Git-Abgleich** — Am 29. Dezember änderte sich unter den sechs Vergleichsrefs
nur codex/mac-linux-parity auf `cd469e6542744267ae30ca608a101d209bd5417e`.
Alle 217 Dateidifferenzen seit 1116739f und alle 318 seit 28cd1e40 liegen
unter release/video/. Keine Änderungen für die Linux-App.

## Warteschlange und Wiederaufnahme 29-12

Die folgenden acht Abschlüsse beruhen auf vorhandenen Paketläufen. JOB-12 wurde im folgenden Navigationsabgleich ergänzt. Die historischen Ubuntu-Wertungen bleiben erhalten. Die Paketstände sind je Nachweis getrennt aufgeführt.

**JOB-01** Ubuntu verifizierte die 80-MiB-Datei und 256 kleine Dateien. Bei der 64-MiB-Einzeldatei blieb die Anzeige vor Veröffentlichung bei 99 %, erst danach 100 %. Der WSL-Beleg ergänzt unbestimmte Planung sowie Bytes, Dateizahlen, Dauer, Rate und Restzeit für beide Kopierarten.

**JOB-03** Vier unabhängige Aufträge erreichten bei Limit 1, 2, 3 und 4 jeweils genau die Obergrenze. Je 2’048 Dateien und vier Abschlüsse geprüft. Limit und Abschlüsse blieben nach Neustart erhalten. Bei Limit 1 warteten drei sichtbare Aufträge und starteten automatisch.

**JOB-06** Während derselben gedrosselten 16-MiB-WebDAV-Kopie auf privatem Loopback reagierten Einstellungen, Werkzeugmenü, persönlicher Testort, lokaler Ordner und Fensterbewegung nach 239, 120, 107, 207 und 12 ms. Quelle unverändert und Kopie abgeschlossen.

**JOB-07** Pause nach 115 ms gespeichert. Die unabhängige Kopie lief weiter. Bei blockierter Ausgabe war die Anforderung sichtbar, die zweite Ansicht bedienbar. Keine neuen Zieldateien während wirksamer Pause, derselbe Auftrag nach Fortsetzen abgeschlossen.

**JOB-08** Aktiven und wartenden Auftrag getrennt abgebrochen, jeweils 800 unabhängige Dateien geprüft. Bei blockierter Ausgabe blieb die Anforderung ohne voreilige Abschlussmeldung sichtbar. Original erhalten und Zwischenstand bereinigt. Offline-Bereinigung siehe REC-11.

**JOB-09** Drei Aufträge mit unveränderten IDs pausiert. Keine weiteren Veröffentlichungen während Pause. Nach Alle fortsetzen maximal ein laufender Auftrag bei Limit 1 und genau ein Abschluss je ID.

**JOB-12** Private lokale Papierkorbaktion vor der WebDAV-Antwort bestätigt, Kopie weiter aktiv. Kontrolle unverändert und unabhängiger Rücklese-Hash identisch. Den Nachweis der automatischen Listenaktualisierung ergänzt der Qt-Test im Navigationsabgleich.

**JOB-13** Wiederholte Pause und Fortsetzung behielten einen Auftrag. Abbruch während des Wechsels erzeugte weder Duplikat noch veröffentlichte Zieldatei.

**REC-11** Abbruch bei getrenntem Testlaufwerk blieb mit Verbindungsaufforderung gespeichert. Nach Wiederanschluss entfernte erst der bestätigte Abbruch den eigenen Zwischenstand. WebDAV bestätigte zusätzlich den Erhalt des 2-MiB-Präfixes während des Ausfalls und die gezielte Bereinigung nach Rückkehr.

**JOB-01 im Detail.** Bei 22 % waren 11 von 48 MiB übertragen, nach 6 s bei 1,8 MiB/s mit 21 s Restzeit. Bei der Gruppe waren nach 16 s 128 von 256 Dateien und 2 von 4 MiB übertragen, bei 127 KiB/s mit 16 s Restzeit. Der WSL-Beleg ergänzt die nativen Abschlussprüfungen.

Commit `41a7a3f223b5baddf72b60dced1f617ec6a167d8` mit Paket-SHA-256 `1ec34dfef41ab73a7b47b2f24aed574593963f0f34c3ae1f73ea12561e141f73`.

Commit `5592f400bf75048d01f913088c9a7db46c14dc7c` mit Paket-SHA-256 `f45c5267946e85e5ae3eafa04a23d9ec0b9cc35b66d2b20939f7340405aed3d0`.

Commit `d6e01c2ce08794965231d1485ccc3648023b35cb` mit Paket-SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.

Die Prüfsummen beziehen sich pro Verzeichnis auf `acceptance.json`, bei Dateinamen auf die genannte Datei. Referenzierte Bildschirmbelege wurden anhand der gespeicherten Prüfsummen abgeglichen.

| Fall | Build | Lokaler Beleg | SHA-256 |
|---|---|---|---|
| JOB-01 | 41a7a3f2 | `job01-local-progress` | `019a23a4bd9fb1f876b6cf6adad2802a504b8e13c2d95875ad6624e574fa3690` |
| JOB-01 | 41a7a3f2 | `job01-local-progress/job01-native.json` | `d8a278b5bea193044d8c16d6723d4bd83c81b0ab2a65c2ee7ef8039084e28ced` |
| JOB-01 | 41a7a3f2 | `job01-single-publish` | `d23035acbbf875bd9c0b4e2eb555d0c6cf96086e1351b3be82c5a231c51f50bc` |
| JOB-01 | d6e01c2c | `linux-wsl-d6e01c2-job01-progress-publication.json` | `29194f131be68f045d35ddda10c480f4e6d9239f187e8c439ba13d4be059d19f` |
| JOB-03 | 41a7a3f2 | `job03-limit-1` | `1a02a8d5853379473fb6e828f1012482d894d2784318da7817133556fd953d18` |
| JOB-03 | 41a7a3f2 | `job03-limit-2` | `23dfd7b93e21669363768eb8cb0f0cac6f08aef065814017cf8536d8a244b59d` |
| JOB-03 | 41a7a3f2 | `job03-limit-3` | `2a116ed7a083199f7613a26937ad607db5327416ce1cdf2252704fba2198d818` |
| JOB-03 | 41a7a3f2 | `job03-limit-4` | `15f61f39d7b0c68fd43c6ff8271f9aa59a6e60f79d607aae8d4f3218e6a6c363` |
| JOB-03 | 41a7a3f2 | `job03-queue` | `0394bf5ba5cdc863638227904dd83e30ae27ccdb99944178a6ced30a266c35cd` |
| JOB-06 | 41a7a3f2 | `job06-webdav-responsive` | `bd2514ba9271f8cb2f68401628131c407bc84ed0fed6021a79944bb72106ac39` |
| JOB-07 | 41a7a3f2 | `job07-independent-copies` | `ca0dd30ee9e5fcb2d83965eda5f59521858694909f7c458860e1d1f860f41eeb` |
| JOB-07 | 41a7a3f2 | `job07-pause-held` | `f46520a6d8564e4c08537444cb3ed4f4bf84d05fd5ddbe21954283876c6c535a` |
| JOB-08 | 41a7a3f2 | `job08-active` | `1a578229601e5c1dfe531dbb3f1a180f7ed38192c8697ccb2f087a935526e99a` |
| JOB-08 | 41a7a3f2 | `job08-held` | `b3e1074d2bdbbca0e583b0036f353835a5b504bed075b00330b12d700189bc4e` |
| JOB-08 | 41a7a3f2 | `job08-queued` | `dbc8345d7bdd47799be8b2fb197e0046f533d0fa6d690a58a23a08fb1f4c4e1d` |
| JOB-09 | 41a7a3f2 | `job09-global-resume` | `4bd5fe815b66c152f487237c46ab61cc91b1afb80901f75fef6bb4f76c708376` |
| JOB-12 | 5592f400 | `job12-current-webdav-private-recovery` | `2ea1e86c7c72261820ab952c60be5b000b9a3bef2818c66d06f8c751c8e55337` |
| JOB-13 | 41a7a3f2 | `job13-rapid` | `1527b6176aa28d7621580314513065b603d2a3d3fa3d21c65f1cbdea85ab48ef` |
| REC-11 | 41a7a3f2 | `job08-offline-mount` | `a93705af813935c4762d5f6ddd3d071a764bc06bf996d86130b1b3455113faed` |
| REC-11 | d6e01c2c | `rec11-private-mount` | `04393041fa8ef8e00d0cf8adbaefc93a5b8e0939f4bb3f6ea6f8d16d53ae6dc3` |
| REC-11 | d6e01c2c | `rec11-webdav-network-cancel` | `6db6456605ecef6c488bdfccf707bb6ac834dbf73e360b5509e9a0ddaa4acea1` |

## REG-QUEUE-06 Alle fortsetzen

Der Qt-Test mit einem nicht mehr zugeordneten Cloud-Ziel zeigte vor der
Korrektur, dass der neue Fehler die frühere Meldung ersetzte. Bei fehlender
Bindung an Quelle oder Ziel erkennt Linux jetzt den Verbindungsfehler und
übernimmt auch ältere Meldungen aus dem Auftragsfeld in die Fehlerliste.
Der Benutzer kann die ursprüngliche Verbindung wiederherstellen.
Ein geänderter Ordner bleibt ein eigener Auswahlkonflikt.

**Qt mit temporärem Auftragsjournal.** Fünf Varianten von
`test_resume_all_preserves_cancelled_jobs_and_retries_only_saved_work`
bestanden. Die Schaltfläche war auch bei ausschliesslich fehlgeschlagenen
und abgebrochenen Aufträgen aktiv. Mit einem zusätzlich pausierten Auftrag
entstand pro erfolgreicher ID genau ein Historieneintrag. Der abgebrochene
Auftrag blieb gleich. Bei nachträglich geändertem Ersatzziel blieben die
fremden Bytes und der eigene Zwischenstand getrennt erhalten. Es gab
keinen Abschluss. Der erste Testentwurf hatte ohne bestätigten Ersetzungsauftrag
eine Namensausweichung ausgelöst. Die abschliessende Prüfung verwendet
die reguläre gespeicherte Zustimmung für die frühere Zielversion.

Die zwei weiteren Varianten `different_account` und `mixed_queue` von
`test_external_writeback_move_waits_for_provider_bytes` bestanden mit
simulierten Anbieterantworten. Eine gültige Drive-Übertragung mit erneuertem
Zugriff schloss unter der bisherigen ID ab. Der zweite Auftrag ohne
Verbindung blieb gesperrt, seine Datei unverändert. Nur der erste Auftrag
erschien in der Historie. Keine Live-Konten für diesen Test.

**Paketprüfung.** Lokaler Build `4c944bdb10192ec4caab851d74534cf50234f105`,
SHA-256 `fdafbaefa3b37926401f170b4ca065b4eb6705ed5f629302a77b7a8177d43f6b`.
Nach unterbrochener Komprimierung wurde das Archiv aus dem gleichen
Build-Verzeichnis neu erzeugt. Die Prüfung gegen die inzwischen ergänzte
Arbeitsmatrix meldete eine Abweichung. Gegen die Matrizen aus dem exakten
Build-Commit bestanden Paketprüfung und Starttest. Das abschliessende
Ausgeben des Build-Pfads im separat gestarteten Skriptteil scheiterte
wegen einer fehlenden Shell-Variable. Archiv, Prüfbericht und SHA-256
wurden anschliessend unabhängig geprüft.

Die entpackte App startete auf einem privaten X11-Desktop mit zwei
synthetischen Cloud-Aufträgen. Nach Klick auf «Alle fortsetzen» blieb
der abgebrochene Auftrag identisch. Der andere blieb unter derselben ID
gesperrt und bewahrte die frühere Meldung. Ziel und Historie blieben leer.
Die Statuszeile verwies auf die ursprüngliche Verbindung. Das Journal
blieb nach dem Schliessen erhalten. Der spätere zusätzliche Qt-Test
ändert keinen Produktcode.

Lokale Belege mit SHA-256

- `verified.json` – `bf2e3b3074e52b406d58cb9cbcea0847f315dd7b878ac94962b281585da03a26`
- `resume.png` – `6943f706478d2ce6d2616309a846393489941c31bc7d499ee931d72e8d17f2a5`

## Navigation und Dateilisten 29-12

Für die Paketbelege wurden die privaten Testordner und Protokolle früherer Läufe ausgewertet. Die vier neuen Qt-Prüfungen liefen isoliert auf dem Linux-Produktstand `2e2c4d17`. Der Produktcode blieb unverändert.

**NAV-09** Rechtsklick wählte die angeklickte Datei statt der vorherigen Auswahl. Kopieren, Ausschneiden und Einfügen über die Dateiliste und das SFTP-Menü Aktionen bestätigt. Neuer Ordner auf leerer Fläche im richtigen Bereich. Beide Kontrolldateien blieben unverändert.

**NAV-11** Die Pfadleiste zeigte QA Named WebDAV an der Wurzel und zusätzlich QA saved subfolder im Unterordner. Beim lokalen Wechsel verschwanden Verbindungsname und Online-Aktionen. Die rechte Seite blieb unverändert.

**NAV-12** Zwölf Tabs pro Seite und aktive Pfade nach Neustart erhalten. Ein dreizehnter Tab wurde verhindert. Beim verzögerten Einbinden von WebDAV und Dropbox blieb die lokale Ansicht aktiv. Der gespeicherte Online-Unterordner war danach wieder erreichbar. Qt ergänzt Tasten, Plus, getrennte Verläufe und letzten Tab.

**NAV-13** Direktes Google Drive mit eigenem Testordner. Verbindungsname, Aufklappen, Enter, Verlauf, versteckte Ordner und Abbruch beim Tabwechsel bestätigt. Baumkopie am markierten Ziel bytegleich. Nach Austausch des Zielordners erschien die Änderungsmeldung, beide Ordner blieben ohne Kopie und die Historie blieb unverändert.

**JOB-12** Private lokale Papierkorbaktion während aktiver WebDAV-Kopie bestätigt. Kontrolle unverändert und Rücklese-Hash identisch. Qt prüfte zusätzlich die sichtbare Liste vor und während der Kopie sowie nach Rückgängig ohne manuelle Aktualisierung.

**NAV-09.** Die nachträgliche Sichtprüfung der sechs lokalen und drei SFTP-Aufnahmen ergänzt den vorläufigen Status `visual_review_required`. Die Aufnahmen zeigen die Auswahlwechsel, das Einfügen in der leeren Zielfläche und das Online-Untermenü. Den Ordnernachweis liefern die Dateisystemprüfung und der Qt-Test. Zwei Varianten von `test_context_clipboard_uses_clicked_row_and_blank_space` prüften die tatsächlichen Bytes nach Einfügen auf einer ausgewählten Zeile. `test_online_actions_offer_selected_row_clipboard_commands` prüfte die drei Menübefehle für eine simulierte OneDrive-Auswahl im zuvor inaktiven Bereich.

**NAV-12.** Die je zwei Aufnahmen der Kapazitätsprüfung sowie je vier Bildreferenzen für den Wechsel während der WebDAV- und Dropbox-Einbindung stimmen per SHA-256. Der bestehende Qt-Fall `test_folder_tabs_keep_independent_history_and_restore_after_restart` ergänzt die Paketbelege. Er prüft Strg+T, Plus, beide Wechselrichtungen, Strg+W und das Offenbleiben des letzten Tabs.

**NAV-13.** Alle 14 referenzierten SHA-256 aus der abschliessenden Sichtprüfung stimmen. Der ältere Teilbericht zum direkten Google Drive deckt die ersten drei Schritte ab. Die unabhängige Rücklesung ergab `21315f6c98d3c36e3a52a21ba3d864ecc8b6c6b16f4b4a5864b4a078fc25a75e`. Der separate vierte Schritt belegt die Zurückweisung einer geänderten Anbieter-ID. Es gab keinen neuen Drag-Versuch.

**JOB-12.** Der erweiterte Test `test_independent_removal_runs_during_copy_and_preserves_worker_state` bestätigte zwei sichtbare Dateien vor dem Vorgang, genau die Kopierquelle während des angehaltenen Lesevorgangs und wieder beide Dateien nach Rückgängig. Der Worker war beim Entfernen weiterhin aktiv. Das Ziel war nach Abschluss bytegleich.

Commit `f905bc071f9f1b39130122896ccceb54418172d2` mit Paket-SHA-256 `3aa97634caf954ba43f890e9cc2658e3bfcef85c75f1811101352c0ed98090d1`.

Commit `d6e01c2ce08794965231d1485ccc3648023b35cb` mit Paket-SHA-256 `9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19`.

Commit `651eb761a50365475874e075badb840803797fb8` mit Paket-SHA-256 `c16c3ad7ba671e6e07d4c9101cb0cc958148202782c2125d7433d7490f124552`.

Commit `563333c97a0ea9469255897f0530c7025442cbc4` mit Paket-SHA-256 `e962169bd7c4bc6e04319fdca5b5dc9311efa03cb67a5bfce16e5a0504335d2d`.

Commit `ff3b4546fa6683203088d8d31f2e3705f8f8fb38` mit Paket-SHA-256 `9dcf6f024a8fac8e462002324703aa1b3172269c346865e18f4a001334675428`.

Commit `5592f400bf75048d01f913088c9a7db46c14dc7c` mit Paket-SHA-256 `f45c5267946e85e5ae3eafa04a23d9ec0b9cc35b66d2b20939f7340405aed3d0`.

| Build | Lokaler Beleg | SHA-256 |
|---|---|---|
| f905bc07 | `nav09-native-local-menus-verified/acceptance.json` | `ee79bc327ff53b64c07871ea00f70cfb89594c298a84b5e06d351ce59ba9b04f` |
| f905bc07 | `nav09-native-visible-online-sftp/acceptance.json` | `c55e904158e55214e9e15c24b22c30c35cadda091cb6835ed59bb68fdd3f6054` |
| f905bc07 | `nav11-native-named-webdav/acceptance.json` | `d8a84bd1215955e80bc474b3b4df32cbd8986c7c80e5fb9e16f73fc032885962` |
| d6e01c2c | `nav12-tab-capacity-restart/acceptance.json` | `fde233a3e8638f39aefdc815353bc903c9da45643149ecbcd0092ca7608e22b5` |
| f905bc07 | `nav12-native-visible-webdav-remount-verified/acceptance.json` | `02a6aad3bb61ab38b196bae839f3655f25a17709a2db120ab588e9167d215735` |
| 651eb761 | `NAV-12-live-dropbox-remount/acceptance.json` | `3169aabfa78038ffeef0ff9cdfd95da02fa8520a498e9e04812b1e86ca105e68` |
| 563333c9 | `NAV-13-live-drive-single/acceptance.json` | `2d039ac548919e1601d86ecd4b530ab1d00b4bba96457613c7793f869c466611` |
| ff3b4546 | `nav13-drive-message/review.json` | `f85efb40f7095637b84bccc0ecb2dfbe4925570c8fece3acda788e9d0a027d8d` |
| 5592f400 | `job12-current-webdav-private-recovery/acceptance.json` | `2ea1e86c7c72261820ab952c60be5b000b9a3bef2818c66d06f8c751c8e55337` |

## Cloud-Dateien und Konflikte 29-12

Das [Belegverzeichnis](linux-cloud-belege-2026-12-29.json) ordnet 53 lokale
Protokolle anhand von Fall-ID, Commit, Paket-SHA-256 und Beleg-SHA-256 zu.
Es handelt sich um frühere Ubuntu-Paketläufe. Die vier ergänzenden Qt-Tests
auf Produktstand `677e8452` nutzten simulierte Antworten für Google Drive
und iCloud. Bei einem bereits belegten Namen für eine Textdatei oder einen
Ordner gab es jeweils eine Meldung, keinen Auftrag und keinen Historieneintrag.

**FILE-07.** Alle sechs Protokolle aus der ursprünglichen Fallprüfung
stimmten mit den hinterlegten Prüfsummen überein. Auf HTTPS-WebDAV mit
ungleichen Ausgangsbytes bestätigte eine unabhängige Abfrage Überspringen,
Abbrechen, Beide behalten und Ersetzen. Die lokale Ansicht reagierte während
der verzögerten Prüfung. OneDrive bestätigte die Namensvarianten für Ordner
und abweichende Grossschreibung. Bei einer externen Änderung blieb der
geänderte Inhalt erhalten. Ein gleichnamiger Ersatzordner mit anderer ID
blockierte den Auftrag. Nach Rückkehr des Originalordners lief dieselbe ID
weiter. Nach einem separaten Verbindungsfehler blieb die Sicherung erhalten
und der ursprüngliche Auftrag schloss mit Anbieterbestätigung ab.
SHA-256 des lokalen Sammelberichts `FILE-07-complete-original-matrix-review.json`
ist `86eaaf7bf4e4c4b396e925655de307f7ea8589a81a2ea496cdd13d56b9c5d338`.

**FILE-15 und FILE-16.** Die App legte eine leere Datei und einen leeren
Ordner im jeweiligen Testort an. Die Anbieter-ID stimmte mit der Historie
überein. Rückgängig entfernte den öffentlichen Namen und erhielt die ID im
Wiederherstellungsbereich. Diese Prüfung betrifft die Rücknahme einer
Neuanlage. Die Wiederherstellung über den Anbieterpapierkorb gehört zu TRASH-11.

| Dienst | Anlegen und Rückgängig | Unterbrechung und Konflikte |
|---|---|---|
| OneDrive | Live auf `a0b4b919` | Live mit bestehendem Namen, spätem Konflikt, geänderter Datei und befülltem Ordner. Derselbe Auftrag bestätigte die ursprüngliche ID. Ein entfernter Ordner blieb entfernt. |
| Dropbox | Live auf `6aa02fba` | Live mit Namenskonflikten, Ersatzdatei, zusätzlichem Kind und Neustart. Am alten Ort entstand kein Duplikat. |
| Google Drive | Live auf `73c3ac86` | Live auf `4c5a47b1` mit gleichnamiger Ersatzdatei, geändertem Ordner und Neustart. Verzögerte Liste auf `113c79e7` und Token-Erneuerung auf `9d551c9a` bestätigt. |
| pCloud | Live auf `95f85af5` | Live mit früher und später Namenskollision. Neustart bestätigte dasselbe Objekt. Der verschobene Ordner blieb am neuen Ort. |
| iCloud | Live auf `2b06a30c`, Bereinigung des eigenen Testordners über Apple-Webansicht bestätigt | Reales FUSE und kontrollierte iCloud-Metadaten auf `2e745656` und `0339e508` für Neustart, entfernten Ordner, Konflikt, Ersetzung und hinzugefügtes Kind. Keine Live-Unterbrechung bei Apple. |

**REG-CLOUD-01.** Drei getrennte OneDrive-Ausgangszustände bestätigten
Abbrechen, Beide behalten und Ersetzen. Bei identischem Namen entstanden
zwei unterschiedliche IDs. Die beiden SHA-256 waren
`f61b4e14087d93225565d4897f4fce47f013db03e1f655c0069d6a6a1bce3798`
und `6db1d52e028f8873f7a85a29b220b7439ca88f02a5e7c64d635146fcd044815d`.
Die Historie verbuchte den Erfolg erst nach Bestätigung. Rückgängig
verschob nur die nummerierte Kopie in den Wiederherstellungsbereich.
Beim separaten Ersetzen kam die ursprüngliche ID zurück.

**REG-CLOUD-02.** Der nächste Kopierbefehl erfolgte 1,411 Sekunden nach
bestätigtem Upload. OneDrive vergab getrennte IDs. Die Kopie im zweiten
Ordner und der lokale Abruf stimmten mit der Quelle überein
(`0146fad945aac76d1289a6386ced59ffbb51d534d5b4afa19006235f285d67b7`).
Die Gegenprobe änderte den Inhalt beim Anbieter unter derselben ID.
OpenCommander meldete die Änderung und blockierte ohne Zieldatei.

## Serverdialog und Verbindungen 29-12

Die [42 lokalen Serverprotokolle](linux-server-belege-2026-12-29.json)
sind nach Fall, Commit, Paket-SHA-256 und Protokoll-SHA-256 aufgeschlüsselt.
Die Dateinamen stehen für das jeweilige Verzeichnis mit `acceptance.json`.
Die Kennzeichnung «source» steht für einen Quelltest am zugehörigen
Paketstand. Die früheren Ergebnisse gelten für die angegebenen Builds.

### WebDAV im aktuellen Paket

Vor der Korrektur leitete der Dialog nach dem Bearbeiten eines Zugangs
die Prüfung eines zweiten Profils mit bereits gespeicherter Adresse und
gleichem Benutzer ein. Dasselbe geschah bei zwei alten, gleichwertigen
Einträgen. Die beiden neuen Qt-Fälle scheiterten vor der Korrektur an
der unerwarteten Prüfanfrage. Die Verbindung zum selben Benutzer am
gleichen WebDAV-Pfad wird nun bei übereinstimmender TLS-Konfiguration
wiedererkannt. Bei genau einem Treffer wird dieser ausgewählt. Bei mehreren
Treffern entscheidet der Benutzer. Ein anderer Benutzer bleibt zulässig.

Ein zunächst unvollständiges Testprofil deckte zusätzlich einen ungefangenen
Fehler beim Zugriff auf einen fehlenden Konfigurationsabschnitt auf. Bearbeiten
und erneutes Anmelden zeigen nun einen Hinweis. Beide Aktionen funktionierten
wieder, sobald die Einstellungen verfügbar waren. Das Profil blieb erhalten.

Zehn gezielte Qt-Prüfungen bestanden. Vier Varianten betrafen WebDAV-Identität,
zwei die fehlende Konfiguration, zwei die bisherige Passwort- und Tokenprüfung
und zwei den Benutzerwechsel anderer Serverprotokolle. Die Meldung zum
gespeicherten WebDAV-Zugang liegt in allen 20 Sprachen vor. Der generierte
Sprachkatalog bestand die Konsistenzprüfung.

Der lokale Build `7e6f54325d50d72e7babd7ce3eb9582ebff04891` ergab das
x86_64-Archiv mit SHA-256
`b1e7db2686906ddf2cff4e858add76d7cc238cb8596f3df76fd57a1639f52016`.
Nach Paketprüfung und Starttest öffnete Strg+K im entpackten Paket den
Serverdialog auf einem isolierten X11-Desktop mit 1640 × 900 Pixeln.
Die Protokollauswahl stand zunächst auf SMB. Nach Auswahl von WebDAV
(HTTPS) und Enter erschien der vorausgefüllte Pfad ohne Schrägstrich
am Ende. Zwei gleichwertige Einträge waren mit Schrägstrich gespeichert.
Nach «Verbinden» erschien der Hinweis vollständig im deutschen Dialog.
Beide Einträge blieben auswählbar, ohne automatische Zuordnung. Dieser
Test verwendete synthetische Profile ohne Passwort oder Live-Anmeldung.
Nach regulärem Schliessen mit Exitcode 0 waren beide Profile unverändert
und die Konfigurationsdatei bytegleich.

| Lokaler Beleg | SHA-256 |
|---|---|
| Hinweis im Dialog | `452a83219554d9c2d90eb221ba016f6c733b36ddb2a119703692d793118396a1` |
| Geöffnete Auswahlliste | `13874b2f5c0828f40ca0befbc10272d4e375e9c3a733f27042d8562a9982fb51` |
| dav-verified.json | `bbea6e6235a9f4dc42212f56ef6699dbab357a4ecc401404034e112c1f77aa01` |

### Abgleich früherer Serverprüfungen

**SERVER-02 bis SERVER-05.** SFTP erlaubte den Download mit Testschlüssel
bei ausgeschalteter Passwortanmeldung. Nach Ablauf der Agent-Freigabe
scheiterte die Neuanmeldung zunächst. Nach erneutem Laden stimmte die
Prüfsumme des Downloads mit der ersten überein. Die spätere Sichtprüfung
bestätigte die Erklärung zur abgelaufenen Freigabe. Die Fälle für unbekannte
und geänderte Hostschlüssel blieben getrennt. Ungültige Formulareingaben
und die Korrektur des Testpassworts sind separat belegt.

**SERVER-06, SERVER-09 und SERVER-10.** Die FTPS-Prüfung der optionalen
Speicherung nutzte einen simulierten Mount und einen echten privaten
Schlüsselbund. Der HTTPS-WebDAV-Nachweis ergänzt echte Einbindungen
nach Neustart mit Passwort oder Token. Der gesperrte Schlüsselbund
gab kein Geheimnis frei. Ohne Dienst entstand keine lokale Ersatzdatei.
Beim FTPS-Profilwechsel bestätigte der zweite Server den neuen Benutzer.
Beide Serverbestände blieben gleich. WebDAV lehnte das nicht vertrauenswürdige
Zertifikat, den unpassenden Hostnamen und das falsche Passwort getrennt ab.
Der korrigierte Zugang mit eigener Test-CA funktionierte. Beide GVFS-Pfadvarianten
verwendeten dieselbe Einbindung ohne zusätzliche Serveranfrage.

**SERVER-08, SERVER-11 und SERVER-12.** Die SMB-Anmeldung zeigte den Fehler
und erlaubte die Korrektur im selben Dialog. Separate Tests bestätigten
beide Kopierrichtungen und eine echte Unterbrechung der privaten Netzwerkstrecke.
Während des Ausfalls blieb das lokale Fenster bedienbar. Nach Wiederkehr
erschien eine neue Datei auf derselben Einbindung. Die Freigabe mit Leerzeichen
war über IP, Rechnername und Direktadresse erreichbar. Zwei Testkonten
hatten getrennte Einbindungen. Ein früherer Test hatte den Verlust der
Kontozuordnung bei geänderter Grossschreibung gezeigt. Auf `e86253c5`
blieb die Zuordnung bei gleichwertiger Freigabe erhalten und wurde bei
einem tatsächlichen Freigabewechsel verworfen. Die privaten SMB-Testserver
liefern keinen aktuellen Erreichbarkeitsnachweis für das physische NAS.

**SERVER-13.** Beim alten Lauf `d6e01c2c` wurde eine zwischenzeitlich
neu angelegte Testdatei bei der Wiederherstellung überschrieben. Dieser
Lauf zählt als Fehler. Unter `090ec86f` bestätigte die Paket-GUI nach
Neustart und erneutem Einhängen die unveränderte Sicherung per SHA-256.
Der ergänzende Test der paketierten Dateioperationen auf echtem FUSE
mit HTTPS-WebDAV trennte drei Fälle. Das freie Ziel wurde wiederhergestellt,
ein belegtes Ziel ergab `undo_source_occupied`, eine geänderte Sicherung
`undo_target_changed`. Die unabhängige Kontrollprüfsumme blieb identisch.
pCloud-WebDAV verwies direkt und über GVFS auf den Online-Papierkorb.
Der überlappende Auftrag wartete. Im separaten Parallelfall bestätigte
pCloud den Papierkorb während der noch laufenden unabhängigen WebDAV-Kopie.

**SERVER-14.** AFP und NFS wurden über den Paketdialog und erneut über
Verbindungen geöffnet. Für beide Dienste entsprachen die Download-Bytes
der unabhängigen GIO-Abfrage. Bei deaktiviertem Backend blieben die
lokalen Ordner unverändert. Die FTPS-Prüfung kombiniert den vorhandenen
Paketnachweis aus SERVER-07 mit dem Qt-Test
`test_connections_routes_ftps_to_explicit_tls_setup` für Port, Startordner,
Zertifikatsprüfung und Ablehnung einer FTP-Adresse im FTPS-Modus.

## Geräte und Volumewechsel 29.12.

Vorhandene Ubuntu-Paketbelege, kein neuer Hardwarelauf. Bei REC-09 war das Original ein physisches NTFS-Laufwerk und der Ersatz ein separates NTFS-Abbild. Der Test mit zwei privaten Mounts belegt zusätzlich die gesperrte Verwerfung.

**DEVICE-05** Der native Einbindungsfehler war sichtbar. Eine unabhängige lokale Kopie gelang mit SHA-256. Der zweite Versuch meldete erneut den Systemfehler und das Medium blieb ausgehängt.

**REC-09** Fortsetzen und Verwerfen berührten das Ersatzvolume am gleichen Pfad nicht. Am Original mit identischer UUID lief derselbe Auftrag mit SHA-256 zu Ende. Geänderter Gerätename separat mit privaten NTFS-Abbildern belegt.

| Lokaler Beleg (acceptance.json) | Commit | Paket-SHA-256 | Beleg-SHA-256 |
|---|---|---|---|
| DEVICE-05-private-mount-refusal | 651eb761a50365475874e075badb840803797fb8 | c16c3ad7ba671e6e07d4c9101cb0cc958148202782c2125d7433d7490f124552 | 56c498e1997f8212d9d20fc16bad0e9559d37df3dcedda25ce83994670aeaebf |
| REC-09-elements-replacement-replay | 2f7ae39d16d3a76204d4ec3a37e40fc88d67f258 | 577f67056f8a4f879a5d845d5904196d80dfd0b9ce82b0647119a906083daf30 | 84eccda791ce587081d83803aa3291ba794dbcdffb71209af3a2a5a26b894adc |
| REC-09-private-kernel-new-device | 651eb761a50365475874e075badb840803797fb8 | c16c3ad7ba671e6e07d4c9101cb0cc958148202782c2125d7433d7490f124552 | 17c9c508096568aaa57db98242bee495a9e54bd40b2dffd58bb54b6495dc2302 |
| rec09-two-private-mounts | d6e01c2ce08794965231d1485ccc3648023b35cb | 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19 | e924bec7363951cfd346fb8635700d08d1c23cbc4c7ee79db149e7add35f2ce0 |

## Wechselmedien und SMB

Abgleich vom 29.12.2026 mit vorhandenen Ubuntu-Paketläufen. Die Commit- und Paketangaben gelten jeweils nur für den bezeichneten Lauf. Es gab keinen neuen Stecktest und keinen Zugriff auf das private NAS.

**REC-08** exFAT nach Neustart ohne Original sichtbar blockiert, leerer Mountpfad unverändert. Derselbe Auftrag am Original mit SHA-256 abgeschlossen. Ergänzend SMB-Ausfall und Wiederverbindung an privater Freigabe.

**DEVICE-01** Physisches exFAT-USB-Medium in laufender App nach 2,53 und 7,573 s mit passender Identität erkannt. Öffnen und Inhalt separat auf physischem NTFS und schreibgeschütztem exFAT-Abbild belegt.

**DEVICE-03** Privaten Zielmount während der F5-Kopie getrennt. Bei 99 % sichtbarer Fehler mit allgemeinem Hinweis auf fehlende Datei oder Ordner. Auftrag blockiert, Quelle und Zwischenstand erhalten, keine Veröffentlichung am leeren Mountpfad. Ergänzende simulierte NTFS-Trennung vor Veröffentlichung.

**DEVICE-07** Ein freigegebenes Testfoto am echten iPhone importiert und SHA-256 verglichen. Medienort nach AFC-Trennung entfernt. Vertrauenshinweis und vollständiges Verschwinden mit simuliertem Gerät geprüft. Kein physischer Kabelabzug belegt.

**REG-FS-03** Beim Fortsetzen nach Neustart verschiedene Meldungen für fehlendes und fremdes exFAT-Volume. Ersatz blieb unverändert. Am Original Abschluss mit gleicher ID, einem Historieneintrag, SHA-256 und Rückgängig. Separater Abbruch blieb bis zum Original gesperrt.

**REG-NAS-15** Manuelle Pause während SMB-Ausfall behielt den Hinweis. Nach Wiederverbindung und Fortschritt führte die nächste Pause zum normalen Pausenstatus. Gleiche ID, ein Historieneintrag, unabhängige SMB-Prüfsumme und separater NTFS-Hinweis belegt.

Beim ersten Stecklauf wich die Reihenfolge der Orte ab. Beim zweiten stimmte sie. Auf dem erneut eingesteckten Medium wurde kein Inhalt geöffnet. Das physische NTFS-Laufwerk erschien 2,506 s nach dem Einhängen und öffnete sich im aktiven Fenster. Das exFAT-Abbild erschien nach 2,279 s ab Mount. Das iPhone blieb nach dem Trennen der AFC-Verbindungen per USB angeschlossen. Die private Testkopie wurde entfernt.

**REG-FS-03 im Detail.** Unter `823a865c` erschien beim Fortsetzen zweimal derselbe Hinweis. Unter `153f162a` prüfte der Treiber 19’918’848 Byte Zwischenstand, eine bytegleiche Teildatei auf dem Ersatz und eine eigene Kontrolldatei. Beim Abbrechen forderte die App in beiden Zuständen zum Verbinden des Ziels auf. Die Unterscheidung der Meldungen ist nur für das Fortsetzen belegt. Nach Abbruch am Original waren Zwischen- und Zieldatei entfernt und die Historie leer.

**REG-NAS-15 im Detail.** Unter `9657d36c` blieb der alte Hinweis nach erneutem Fortschritt stehen. Unter `57ffc77f` blieb er bei Pause während des Ausfalls mit 11’530’240 Byte erhalten. Im getrennten Wiederverbindungslauf wuchs der Zwischenstand von 9’433’088 auf 14’680’064 Byte. Die manuelle Pause zeigte keinen aktiven Fehler mehr. Der getrennte NTFS-Quellhinweis stammt aus `a2f9aac7`.

| Lokaler Beleg (Standarddatei acceptance.json) | Commit | Paket-SHA-256 | Beleg-SHA-256 |
|---|---|---|---|
| usb-monitor-d | ec98937f70a5429632f09d36cd1b62fbce93accd | 5c6ff9344f7208ed7203cfc1604e118dd112e70103233fe5cc105671d33cdcfc | 37c3fe2af0d8499ddd3e7f7b9c2e6e4af4aab5c640337b9c3315335a313d6c2a |
| usb-monitor-e | ec98937f70a5429632f09d36cd1b62fbce93accd | 5c6ff9344f7208ed7203cfc1604e118dd112e70103233fe5cc105671d33cdcfc | 6576553e2c741dd2215a65f18633d725fdfff73f36569c78683d88c1ee1ce5b6 |
| DEVICE-01-elements-layer-diagnostic | bd9e693be103a21910ebd54d420091daccc79090 | dd92e22adf1bc7be7f5e7c01d5ad5d78da8e186ea2d559ee6761fc01dad9494c | 6f6233dc12d2f5580a754954f8d0c4b822b466e9ed34ca98d6736d8d5eccaaaa |
| xp095-open | 10f852eb767ee34af3a141b1fbf0e9690ca7bb08 | 0fc18e8e12d0a34eb7d8e61947c7f246a5556dc57e28e1ebd3a0f36f9ac4afa3 | e9051b48b2c77b1501a259a750b641aa03b01a0b60b92227263039ae7f917c6a |
| device03-live-f5-private-detach | d6e01c2ce08794965231d1485ccc3648023b35cb | 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19 | b45328b69087e6839614168d961133b873870622cd1d761be7f68b4756776275 |
| source-ntfs-disconnect | d6e01c2ce08794965231d1485ccc3648023b35cb | 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19 | 26165320a291aed09018e86b153f75e07c83f7b7a0f7d217a85992095d8ae0a9 |
| phone-import-a | ec98937f70a5429632f09d36cd1b62fbce93accd | 5c6ff9344f7208ed7203cfc1604e118dd112e70103233fe5cc105671d33cdcfc | 7fe6bdf61ab5e4182b346e9b7f53c66422389141a83e0d10282de38554d81610 |
| phone-import-a/disconnected.json | ec98937f70a5429632f09d36cd1b62fbce93accd | 5c6ff9344f7208ed7203cfc1604e118dd112e70103233fe5cc105671d33cdcfc | 79bb0ef7efce86ab0bae46c811e963400681a80201e8154e72dad0796be50b7e |
| device07-trust-click | ff5b31717975e1f2bf3d0f57dc44e96307b658fe | 86808be39f58c25d5c1fea81fa42b2ecc2ebc476d48af738ad57d25fc684d73b | 6010f79ec89334c89dc42dfb17342c0bf2c1798e4d814e2990ae76952d026ef6 |
| device07-afc | 857c378bfb6cdaffcd43f4350999b8de46a0caef | 5db1ffe9c338a1ae1a1fdce68e417944c1847d1c0eb9281c6c5f0865cdb5a69c | f4221be8b66925e5eb8b79d40dd1bc82524aae35f957ff117cc3d1375a45ed6b |
| fs03-baseline | 823a865cc44e9b3692891271e564a24e69cc0017 | 652eceaf771c022c7671b28f48063da2ddd82dd9eb4787db162e3b7db4f077c4 | 48357bc7ce3a913cb013cba431a555ee55c521908fa5a1bed6dccbebabeb14a2 |
| fs03-resume | 153f162a60b18f2224d6ccabdd2948252633804e | 6dc86bb47c17c6049e68bd46a605e11eab65101968ffbd79617d367b788275d5 | ef2a90b08be43be4e1ce08d4e68e8704cb744b54e3c1dbaad1510a308fc0fdc5 |
| fs03.py | 153f162a60b18f2224d6ccabdd2948252633804e | 6dc86bb47c17c6049e68bd46a605e11eab65101968ffbd79617d367b788275d5 | 94d3fc5f6ab3a52aa69406f1d33c5a4c0d79852d16553cac05666f89acc55dd3 |
| fs03-cancel | 153f162a60b18f2224d6ccabdd2948252633804e | 6dc86bb47c17c6049e68bd46a605e11eab65101968ffbd79617d367b788275d5 | 352f5eac33368bd56705d3cc1543058f3de425b106f2279a6bc63c41a838e6b9 |
| nas15-verified-progress | 9657d36c001b515ffbe5d12ae5f94d9f126d74a1 | f017018f46efbabfd629891cb8169dd0cdc488447d70544647518a6eac3b48b9 | 0cd504ddca564f4c931500e312cd4983b8c81bb004a2bd4413127327cb404678 |
| nas15-pause-outage-observed | 57ffc77fc1f381639237d909c00dff3814d21a9f | b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5 | 79d70e62240c3d097a096df626aae6b0ad451a7d1b3e5a6d92449669f17a90ea |
| nas15-verified | 57ffc77fc1f381639237d909c00dff3814d21a9f | b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5 | f125e159345429f042f63d8f90a58c4837193cc74a151ed7d24b2f5d0ac406fc |
| nas15.py | 57ffc77fc1f381639237d909c00dff3814d21a9f | b4e2b60b4900dbf7590f0d1e95b11f3edc621cc163b20db470116a94a5b73fc5 | 07b2f485170ef1ff3c6fcf46c27c3a59a3073e8a3f44cbbc2d61405fb4b0e881 |
| ntfs01-details-source | a2f9aac704cf2cfb2ca438c3b1b39c388ed218f3 | 285fa346435f036ddce7c3115c87bf0f66a52a1ebeb03baac7e2637309d535fb | 54a56cf7aa389e0003cc49efe71623cec6bc9ee96e2add73bc0a305e8527ec67 |

## Wiederaufnahme und Quellbereinigung am 29.12.2026

Auswertung vorhandener Ubuntu-Läufe. Jeder Beleg gilt für das angegebene Paket. Die vier GUI-Belege und zwei ergänzenden Prüfberichte zu REC-03 stimmen mit den im Metadatenbericht hinterlegten sechs SHA-256-Werten überein.

**REC-03** Nach Prozessabbruch 1’400 Dateien geprüft, genau ein Abschluss. Datei, Ordner und leerer Ordner nach Veröffentlichung ohne Duplikat abgeschlossen und rückgängig gemacht. Ersetzen mit beiden Versionen fortgesetzt bzw. abgebrochen. Zeitstempel, Zieländerungen und einzelne Unterbrechungsphasen ergänzend durch ext4-Quelltests belegt.

**REC-04** Die Paketkopie von 16 MiB verwendete laut Journal genau 2 MiB mit bestätigter Präfix-Prüfsumme weiter. Ziel und Quelle SHA-256-identisch. Zusätzliche Quellprüfungen zur Fortsetzung im neuen Prozess und zur erneuten Pause während der Präfixprüfung.

**REC-07** Quelle während der Pause bearbeitet. Der Auftrag meldete die Änderung sichtbar, erhielt die bearbeitete Quelle und veröffentlichte kein Ziel.

**REC-10** ext4 auf physisches NTFS nach Neustart erst mit Originalvolume abgeschlossen. Rückgängig stellte die Quelle SHA-256-identisch wieder her. Live-pCloud verweigerte bei geänderter Ziel-ID die Bereinigung trotz identischer Bytes, Grösse und Zeit. Nach Rückkehr der Original-ID schloss derselbe Auftrag ab.

Bei REC-03 wies der frühere Teilbericht noch offene Vergleiche aus. Die spätere Metadatenprüfung auf ext4 mit 84 übereinstimmenden Python-Dateien ergänzt geänderte Bytes bei gleicher Grösse und Zeit sowie den separat geänderten Ordnerzeitstempel. Die Prüfungen umfassten auch fehlende Ordner und Unterordner, die gesicherte alte Version und die vorbereitete Kopie. Konflikte blieben gespeichert. Bei REC-10 bestätigten zwei pCloud-Läufe die gesicherte Quelle nach dem Neustart, einmal mit neu eingebundenem und einmal mit durchgehend eingebundenem Ziel. Die Gegenprobe zur ursprünglichen ID erfolgte im zweiten Lauf. Das deckt keine anbieterübergreifende Verschiebung zwischen Dropbox und Drive ab. REG-QUEUE-08 bleibt teilweise offen.

| Lokaler Beleg (Standarddatei acceptance.json) | Commit | Paket-SHA-256 | Beleg-SHA-256 |
|---|---|---|---|
| ordinary-copy-recovery-verification.json | 22470dffccbff2d496150e367815dcf84d54ffc4 | 09b497d00331619ba66e4b6ea9683a62bde34ca4178f35425093a2009138a8d4 | 3638e2b5ba5b7778c9cd2b3b52b856e7892d354db9981746ec84a9d151239d4e |
| rec03-ordinary-recovery-verification.json | 22470dffccbff2d496150e367815dcf84d54ffc4 | 09b497d00331619ba66e4b6ea9683a62bde34ca4178f35425093a2009138a8d4 | b0b87ff1bce929b0f83b611e7a40765c11940f2b4d30283c9ae06087e71ff1ba |
| rec03-local-metadata-verification.json | 22470dffccbff2d496150e367815dcf84d54ffc4 | 09b497d00331619ba66e4b6ea9683a62bde34ca4178f35425093a2009138a8d4 | 5545b944657a92bacbc70f3c00e5e5ba3faccb39e5ec7611b425df08292cc865 |
| recovery-workflows.json | 8a36b49f55cac08f00e320ccfc83876806c60c9c | 9fd9dd1b589565077cf1fddea1ff6580ac9e56a83a5030bbc8ef307448277541 | eecf8f24ff396549a6dcf8f514c6e1addfaf75f03909182be7bb6d5de2667e3a |
| rec03-abrupt-copy | 8a36b49f55cac08f00e320ccfc83876806c60c9c | 9fd9dd1b589565077cf1fddea1ff6580ac9e56a83a5030bbc8ef307448277541 | d2b136ae01345f2959276607ca9b0568afdec66537e6d90c0bd769ffa172197c |
| rec03-post-publication | 8a36b49f55cac08f00e320ccfc83876806c60c9c | 9fd9dd1b589565077cf1fddea1ff6580ac9e56a83a5030bbc8ef307448277541 | 6d80439c926669fbd8ffcc92dbcba153a27f2727fa8500b02dcfb8f177918925 |
| rec07-edited-source | 8a36b49f55cac08f00e320ccfc83876806c60c9c | 9fd9dd1b589565077cf1fddea1ff6580ac9e56a83a5030bbc8ef307448277541 | e7eb9a2942572d95223804bfdbe1f1729dcb7670a8b178970109977de1ed7c85 |
| REC-10-current-pcloud-cleanup-target-id-verified | 0de1b2a70e6021c402f67122b7b09009ce1ee8f2 | 56af4cdcdb95b7c4441cee02fb88d066b087c4f3eb052d39fbd2bf71d5c34c22 | b56ee1dd4fd818ffff80488dc9d6c416baad25d7dbcc1ac88d50f9f3e6553bb7 |
| REC-10-pcloud-same-mount-target-reinstated | 0de1b2a70e6021c402f67122b7b09009ce1ee8f2 | 56af4cdcdb95b7c4441cee02fb88d066b087c4f3eb052d39fbd2bf71d5c34c22 | 9db5c35f9a014378707bbd29269a6a67211ff0a6bf2a9f50aadba6de4d2bbb01 |
| REC-10-fixed-physical-reconnect | 2f7ae39d16d3a76204d4ec3a37e40fc88d67f258 | 577f67056f8a4f879a5d845d5904196d80dfd0b9ce82b0647119a906083daf30 | 900fde7b86f0da59f78b6d511df64d05b8936099a7110e1ba30b1663efbffb73 |
| rec04-local-prefix | 41a7a3f223b5baddf72b60dced1f617ec6a167d8 | 1ec34dfef41ab73a7b47b2f24aed574593963f0f34c3ae1f73ea12561e141f73 | 3a2c31c02ea5eccf17bbf5eb3d2e0a3312518560777485edfe3ab885a29e16d7 |
| rec03-resume-replacement | d6e01c2ce08794965231d1485ccc3648023b35cb | 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19 | e2a49b1e43635ef3c7daa8e8255ebca8339862d8aeb6266862dadcc6a2898fe4 |
| rec03-cancel-replacement | d6e01c2ce08794965231d1485ccc3648023b35cb | 9714af5dcfcae9d41420d5627d7fdfcc0f56eea3d54757bfedd28740ebc2de19 | 93415d61a37dffdee3217d90a686349aad8ef0ecda65142c82e7aa4bab58fbad |

## Ersetzende Cloud-Verschiebung

REG-QUEUE-08 bleibt ein Teilnachweis. Paketstand `0340ad5fa1bd119cd8eb06a66da5bb1aae903d8c`,
Linux x86_64, SHA-256 `44f5aedfdb06599b44966a9142ffcf232ddce8e934b73b13fa6f67d39c4f4e79`.
Der Git-Baum entspricht dem Entwicklungscommit `71b3dd5409ec91a3b2f1c48b2b6c3f1a7325330a`.

**Fehler und Korrektur.** Vor der Änderung stoppte Abbrechen beim bereits
verschobenen Original in der Quellbereinigung. Eine reguläre Bereinigung
entfernte die gesicherte Quelle. Linux behält bei ersetzenden Dateiverschiebungen zwischen verwalteten Dropbox- und Drive-Orten beide Originale
für Rückgängig. Bei einem einzelnen solchen Auftrag prüft Abbrechen die
vorhandenen Belege, die Zieldatei und beide Sicherungen. Der erste Paketlauf
zeigte einen automatischen Fortsetzungsversuch. Die korrigierte Oberfläche
lässt diesen Zustand nach Neustart pausiert. Die Rücknahme speichert ihren
Fortschritt für jeden Umbenennungsschritt. Die veröffentlichte Kopie bleibt
im Wiederherstellungsordner.

**Automatisiert.** Zwölf gezielte Engine- und Anbieterprüfungen bestanden.
Nach der Anpassung beim Neustart bestanden sechs davon erneut und ein
zusätzlicher Qt-Test. Die sechs Varianten umfassen beide Richtungen,
Unterbrechungen während der Bereinigung und vor der Abschlusskarte sowie
den regulären Weg. Geänderte simulierte IDs an Ziel oder Sicherungen
stoppten den Abschluss. Eine unterbrochene Rücknahme führte nach Neustart
jeden der drei Schritte nur einmal aus.

**Paket auf privatem X11-Desktop.** Die Engine erzeugte für beide Richtungen
einen echten lokalen Zwischenstand vor dem Abschluss mit zuletzt 0/1.
Der Simulator lieferte nur Listenabfragen für synthetische Dateien, mit
Inodes als IDs. Ohne manuell gesetzte Pause startete das entpackte Paket
mit dem wartenden Auftrag. Nach Abbrechen blieben Identitäten, Änderungsdaten
und Bytes aller drei Objekte gleich. Die aufgeklappte Karte zeigte 8/8 B
und 1/1 Dateien. Ein Historieneintrag, Strg+Z, beide ursprünglichen
Dateien samt Inodes und Inhalten, erneuter App-Start, leere Historie und
gespeicherter Abschluss wurden geprüft. Der Paket-Selbsttest bestand.
Die Live-Verschiebungen mit echter FUSE-Einbindung, unabhängiger Abfrage
der Anbieter-IDs und SHA-256-Vergleich bleiben offen.

| Lokales Artefakt | SHA-256 |
|---|---|
| Dropbox nach Drive, dunkel | `6706276bd727510433ddb47d5fb1631a4ac2ced60130c42f5328be0777871b56` |
| Drive nach Dropbox, hell | `24c8412c29328bfb3f731d3dc9608a73ff070482520da21d961fc4f603692b76` |
| GUI-Treiber | `8077f375f13162231fa3c73dfaf81e8b951c374aa03eb73afc316ece2b00b449` |
| Lokaler Simulator | `ab54b99c7a62d0f0e4eeaee8dfae278654d0f91bcdb585124c98b752b38d484e` |

## Cloud-Listen und Wiederholung

Am 29.12.2026 wurden die [Einzelbelege mit Commit und SHA-256](linux-cloud-listen-2026-12-29.json)
den Sollschritten zugeordnet. Die bisherigen Live-Messungen stammen von
verschiedenen Ubuntu-Paketen. Der neue Qt-Lauf nutzte einen lokalen
HTTP-Testdienst. Die beiden Arten von Nachweisen sind im Index getrennt.

### Öffnen, Anhalten und erneutes Laden

CLOUD-01. Zeit in Sekunden ab Bedienung bis zur sichtbaren Liste einschliesslich
der Abtastung. Bei Drive und OneDrive erfolgte das erste erfolgreiche Öffnen
des Unterordners nach einem abgebrochenen Versuch. Für iCloud sind nur erster
und erneuter Aufruf getrennt erfasst.

| Dienst | Erster Aufruf | Unterordner | Erneutes Öffnen | Stopp bis Prozessende |
|---|---:|---:|---:|---:|
| Google Drive | 2,555 | 1,488 | 1,531 | 105 ms |
| OneDrive | 4,179 | 2,117 | 2,021 | 106 ms |
| Dropbox | 2,053 | 1,171 | 0,970 | 203 ms |
| pCloud EU | 0,942 | 0,618 | 0,565 | 203 ms |
| iCloud Drive | 5,300 | – | 1,478 | Stopp wirksam, Zeit offen |

CLOUD-02. Der verzögerte Drive-Aufruf belegt die Bedienbarkeit der lokalen
Seite. Der Treiber lief anschliessend beim Warten auf die Testdatei ins
Zeitlimit. Nur der separate erfolgreiche Lauf belegt das erneute Öffnen,
die sichtbare Wiederholung und den neuen, beim Anbieter kontrollierten Eintrag.

CLOUD-04. Während isolierter Ausfälle blieben die lokalen Bereiche bedienbar.
Die vier 1-MiB-Kopien von Dropbox, pCloud EU, OneDrive und Google Drive
blockierten ohne veröffentlichtes Ziel. Derselbe Auftrag erzeugte jeweils
eine Ausgabe mit passender SHA-256. Im iCloud-Lauf auf 0a6e49e2 blieben die
Quell-ID und Prüfsumme erhalten. Eine Ausgabe und ein Historieneintrag
wurden bestätigt. Die Web-Wiederherstellung für TRASH-11 ist davon getrennt.

### Zeitmessung und parallele Anfragen

CLOUD-06 und REG-XP-030. Der ältere Einzelbeleg auf dem externen Medium
war nicht erreichbar. Deshalb prüfte der neue Qt-Quelllauf auf dem Baum von
`71b3dd54` mit privatem Profil den pCloud-EU-Listenpfad. Der HTTP-Adapter
auf Loopback erfasste die Anfragen verschiedener Kindprozesse mit einer
gemeinsamen monotonen Uhr. Nach drei 503-Antworten mit Abständen von 2,188
und 4,160 Sekunden war die Erstansicht leer. Der sichtbare Fehler kündigte
eine Wiederholung in zehn Sekunden an. Nach dem Wechsel in den lokalen
Ordner erfolgte innerhalb von 10,6 Sekunden kein weiterer Aufruf. Beim
Wiederöffnen lieferte genau eine Anfrage HTTP 200 und die neue Testdatei.
Der Test dauerte 19,61 Sekunden. Für vier weitere Anbieter wurden die drei
verlinkten Komponentenbelege aus 22470dff per SHA-256 nachgeprüft.

CLOUD-07. Pro Live-Anbieter bediente eine Listenanfrage beide Ansichten.
Die Navigation in einer Ansicht liess die andere intakt. Bei OneDrive
bestätigte der Nachtest a07fbb75 den Fall, dass der erste Leser wechselt.

| Regression | Ergänzende Prüfung |
|---|---|
| REG-CLOUD-15 | OneDrive mit kontrolliertem Graph-Dienst. Pro Phase ein Elternabruf. Drei visuell geprüfte Paketaufnahmen zeigen den aufgeklappten Baum, bei HTTP 429 links die wartende Ansicht und rechts die mit Alter markierte Liste, danach wieder beide Listen ohne Warnung. |
| REG-CLOUD-37 | Paketsicht mit kontrollierter Sperre und zwei Quellläufe mit echten Drive- und Dropbox-Ordnern. Der letzte Leser konnte abbrechen, die Sperre blieb bestehen. Nach Zeitlimit und Freigabe je ein Abruf mit identischer ID und unveränderten Bytes. |
| REG-CLOUD-39 | Drive und Dropbox jeweils mit und ohne vorherige Liste. Zwei Zeitmeldungen bei einem zurückgehaltenen Abruf, nur im warmen Fall zwei datierte Listen. Kein Abruf während der Wartezeit, ein frischer danach. Späte Antwort verworfen. |
| REG-CLOUD-40 | Simulierte Zeitstempeluhr im Quelllauf und unverändertes Paket mit echter Uhr. Wartezeit bis zur frischen Liste 9,789 bzw. 9,589 Sekunden. Die alte Antwort kam erst danach. Unabhängiger ID- und Inhaltsvergleich am Testadapter. |
| REG-CLOUD-43 | Die blockierte Kontoprüfung endete für beide Bereiche vor bzw. nach dem Anbieterabruf nach 30,164 bzw. 30,459 Sekunden. Kein ungeprüftes Ergebnis. Der Quelltest test_account_check_timeout_never_publishes_unverified_rows prüft zusätzlich den Cache. |
| REG-CLOUD-44 | Wechsel vor und nach dem Abruf mit zwei Paketläufen. Der rechte zweite Leser ist zusätzlich durch test_new_configuration_retires_other_folder_requests abgedeckt. Beide Tests zu 43 und 44 gehören zum vollständigen Linux-Lauf 677e8452. |
| REG-CLOUD-45 | Der kontrollierte Transport zählte vor der Korrektur zwei gleichzeitige Erneuerungen und danach eine. Zwei datierte Listen, ein wiederholbarer Fehler ohne Cache, keine verspätete Listenanforderung. Paketfenster lokal bedienbar, anschliessend aktuelle Liste. |
| REG-XP-129 | Der Live-Test am eingegrenzten OneDrive-Stammordner zeigte zweimal sieben Sekunden Restzeit, keine weitere Anfrage vor Ablauf und danach einen neuen Abruf. Automatische Erholung zusätzlich im kontrollierten Paketlauf. |

## Anmeldung und Laufwerkswahl

Der [Belegindex vom 29.12.2026](linux-anmeldung-2026-12-29.json) nennt die früheren
Ubuntu-Läufe mit Paketstand, Methode und lokaler Belegprüfsumme. Für AUTH-01,
-03, -04 und -05 wurden zusätzlich alle 14 im Bericht zu 22470dff verlinkten
Prüfsummen kontrolliert. Die damaligen Anmeldungen belegen keinen heutigen
Anmeldestatus.

| Fall | Geprüfter Umfang |
|---|---|
| AUTH-01 | Drei frische Anmeldungen mit automatischem Start über einen privaten Browserhandler. Fortsetzung im Codex-Browser. Google mit eigenem QA-Client und drive.file. OneDrive und Dropbox über einen schreibgeschützten Adapter auf Testordner begrenzt. Keine Aussage zur öffentlichen Google-Registrierung. |
| AUTH-03 und REG-XP-137 | Vorher belegte der beendete Prozess den Port noch nach drei Sekunden. Nach der Korrektur war er nach 0,032 s frei. Sichtbarer Abbruch und erneuter Start bestätigt. Der äussere Testprozess meldete Code 1. Der getrennte Nachweis bestätigt freien Port, keine verbleibenden Mounts und entferntes Profil. Ablehnung und verkürzter Timeout mit kontrollierten Antworten. |
| AUTH-04 und REG-CLOUD-31 | Sechs Live-Optionen, zwei mit derselben ID und eine eindeutige persönliche Beschriftung. Nach Neustart dieselbe ausgewählte ID und Testdatei. Die zwei neuen Qt-Läufe im Entwicklungscommit ea8920b8 ergänzen technische und mehrdeutige Listen. Vor der Wahl wurde keine ID gesendet. Nach der Wahl öffnete ein neu erzeugtes Fenster anhand der gespeicherten ID die technische Bibliothek und zeigte deren Testdatei. Die Backend-Antworten und Mounts waren simuliert. |
| AUTH-05 und REG-XP-117 | Beide Einstiege in den deutschen Assistenten geprüft. In der Liste markiert ein Klick die Zeile, Doppelklick aktiviert sie. Nach Abbruch blieben damals nur Typabschnitte ohne Konto. Passwortmaskierung und SMS mit Testadapter. Separater Live-Beleg mit bestätigter Apple-Gerätesitzung, eigenem FUSE-Testobjekt, unabhängiger Rücklesung und Bereinigung. Der heutige Browser-Papierkorb bleibt separat offen. |
| AUTH-07 | Vier zuvor eingerichtete Orte nach regulärem App-Neustart ohne manuelles Aushängen mit bestätigten Anbieterinhalten geöffnet. Der neuere Schlüsselbundlauf belegt fünf aktive Statusanzeigen. Die iCloud-Dateiliste wurde [im späteren FUSE-Nachtest](#wiederhergestellte-icloud-dateien-nach-app-neustart) nach einem App-Neustart bestätigt. Ein Rechnerneustart bleibt offen. |
| AUTH-11 | pCloud EU über private native rclone-Einrichtung mit vorhandener Browserfreigabe. 81’920 Byte im Paket hoch- und heruntergeladen, SHA-256 geprüft und Ort nach Neustart erneut geöffnet. Der Treiber lief danach beim Wechsel zur Verwaltung ins Zeitlimit. Separater Paketlauf bestätigt, dass der Abbruch der erneuten Anmeldung Profil und Dateien unverändert liess. |
| CLOUD-05 | Nur Dropbox mit tatsächlichem Widerruf eines getrennten Testzugangs, HTTP 200 vor und 401 nach Widerruf. OneDrive und Drive mit echten abgelaufenen Zugangskopien, pCloud mit ungültigen Testdaten. Keine neue Abmeldung und kein neuer Widerruf veranlasst. |
| REG-XP-116 | Intaktes Profil verfügbar. Fehlerhaftes Profil ohne Zugriff auf die Kontowurzel beibehalten. Zusätzliche HTTPS-WebDAV-Verbindung mit unabhängiger Inhaltsprüfung. |

### Microsoft-Fehlermeldungen im Paket

Entwicklungscommit `a7af056fb2d6ccaadfc52c6dbb2d122aa597e8a2`, gleicher Baum
wie der lokale Build `33d10c8f26908e8fa83a2540e418a620d48f2496`.
Das entpackte Linux-x86_64-Archiv hat SHA-256
`359294a313b59dfea3bfc94a8ac5bdbcf32a53f2f429e472311841e973985fd8`.

Vorher meldeten zwei von fünf Qt-Fällen nur einen allgemeinen Fehler.
Nach der Korrektur bestanden beide gezielten Nachtests. Die übrigen drei
Fälle für Ablehnung, Ablauf und unbekannte Antwort hatten bereits bestanden.
Alle prüften das bestehende synthetische Profil und den Ausschluss eines
internen Testdetails aus Meldung und Historie.

In der privaten X11-Sitzung startete die Anwendung zunächst die automatische
Backend-Einrichtung, weil die Versionsantwort des Testadapters fehlte.
Dieser Vorlauf zählt nicht. Mit korrigiertem Adapter zeigte der deutsche
Paketdialog unterschiedliche Hinweise bei bad_verification_code und
invalid_client. Bei einer unbekannten Antwort blieb die Meldung allgemein.
Die Testmarkierung erschien weder in den Dialogbeschriftungen noch in
Einstellungen oder Historie. Der eingebaute Pakettest bestand ebenfalls.
REG-AUTH-05 bleibt teilweise offen, weil die kontrollierten Rückgaben den
rclone-Pfad und keinen vollständigen Microsoft-Gerätecode-Ablauf prüfen.

GUI-Treiber SHA-256 `28c56297503ca793bec0753be747ba050a61e3074aa8d125c921c7b80e14e394`,
lokaler Adapter `9073a53e5e15e30635bb2f05cdee1c6f7299ae2837138225623751a8d61f09e2`.

## Umbenennen und Rückgängig

Der [Belegindex](linux-umbenennen-2026-12-29.json) ordnet 83 verschiedene
Berichte ihren Fällen zu. Er enthält Commit, Paketprüfsumme soweit vorhanden
und den SHA-256 des privaten Berichts. Die neun Eingangsbelege der lokalen
Vergleiche wurden anhand ihrer Prüfsummen bestätigt. Die Pakete gehören
zum jeweiligen früheren Lauf. Die Zuordnung ist kein erneuter Live-Lauf.

* **TOOLS-05**. Unter 41a7a3f2 stimmen natürliche Reihenfolge, Zähler,
  Ersetzung und Vorschau. Der Dialog zeigte Fortschritt und Ergebnis.
  Nach Rückgängig waren alle 420 Dateien bytegleich. Die Anbieterbelege
  umfassen Ordner und Datei bei Dropbox und OneDrive sowie zusätzlich
  das native Dokument bei Drive. Aus dem unvollständigen pCloud-Lauf
  zählen nur Vorschau, Listenwechsel, beide Ordner samt Kindern, IDs,
  Inhalt und Rücknahme. Ein separater Gegenversuch belegt die Ablehnung
  des gemischten Stapels. Der iCloud-Teilbericht belegt die Unicode-Datei
  und den befüllten Ordner mit Typ, ID, Inhalt und gemeinsamer Rücknahme.
  Zwei reguläre Dateien über gespeichertes pCloud-WebDAV behielten IDs und
  Inhalt. Die Versions- und Konfliktprüfung ergänzen die HTTPS-Tests.
* **TOOLS-06**. Lokale Konflikte, zyklische Pläne, reine Schreibweisenänderung
  und Erhalt des zweiten Hardlinks sind im Vergleich 8a36b49f belegt.
  Nach Unterbrechung am Zwischennamen blieben die ursprünglichen Namen
  und Inhalte bei Dropbox, pCloud und iCloud wiederherstellbar.
  Unter f2700250c753a98b0628dc21d33318eb5bf98569 bestanden beide Varianten
  von `test_multi_rename_correct_invalid_volume_preview_and_undo` in Qt
  offscreen mit simulierten ntfs3- und exFAT-Volumeangaben. Nach gültiger
  Vorschau sperrten COM1, Fragezeichen und ein zu langer UTF-16-Name das
  Anwenden. Ein korrigierter Unicode-Name und Rückgängig erhielten die Bytes.
* **TOOLS-07** bleibt teilweise belegt. Regeln, belegte Ziele, geänderte
  Dateien und Ordnerinhalte sowie pausierte und unabhängige Aufträge
  sind abgedeckt. Bei laufender Berechnung sind die Eingabefelder gesperrt.
  Den Kontowechsel belegen nur kontrollierte Antworten. Zwei Live-Konten
  bleiben vereinbarungsgemäss ausgenommen.
* **TOOLS-08**. Lokale Rechtefehler wurden kontrolliert ausgelöst. Vier
  Abbrüche mit Exit 73 vor der Änderung, am Zwischennamen, nach Umbenennen
  und während der Rücknahme wurden mit 90ad1b34 im Paket aufgearbeitet.
  Kontrollobjekt und abschliessend leere Historie sind jeweils bestätigt.
  Belegte und extern veränderte Objekte blieben geschützt. Drive und
  OneDrive decken Teilabbruch und Antwortverlust ab, OneDrive zusätzlich
  späten Konflikt, Antwortverlust beim Rückgängigmachen und externe Änderung.
  Dropbox und pCloud belegen ausbleibende Bestätigung, erneutes Laden und
  Schutz geänderter Inhalte. Der späte pCloud-Konflikt ist separat belegt.
  Für iCloud stammen die sieben Fehler- und Wiederherstellungsvarianten
  aus dem kontrollierten Adapter.
* **FILE-17** bleibt teilweise belegt. Die direkte Einzelumbenennung und
  die zusätzlichen WebDAV-Schritte sind getrennt erfasst. Nach dem früheren
  Bestätigungsfehler unter 2b06a30c blieben unter ec98937f in live12
  Identität und Bytes nach Rückgängig erhalten. In live11 fehlte die
  erste Bestätigung. Die Auflösung nach 15 veralteten HEAD-Antworten mit
  insgesamt zwei MOVE für Hin- und Rückweg gelang am HTTPS-Testdienst.
  Ein solcher verzögerter Abschluss beim echten Anbieter ist weiter offen.

## Suche und Ordnervergleich

Der [Belegindex](linux-suche-vergleich-2026-12-29.json) bündelt 33 bestehende
Berichte. Neun verknüpfte Eingangsbelege sowie je drei GUI-Protokolle
und Screenshots der Suchgrenze stimmen mit den hinterlegten SHA-256 überein.

* **TOOLS-01**. Lokale Paketläufe und Qt-Tests belegen Pfad und file:-URL,
  Teilnamen, Wildcards, Schreibweise, versteckte Dateien, sichtbaren Pfad,
  Klick und Eingabetaste. Dateien werden im ursprünglichen Bereich markiert.
  Geänderte Suchpfade, verschachtelte Treffer, Ordner und veraltete Treffer
  sind für direkte Online-Orte belegt. Drive umfasst auch das native Dokument.
  Der JUnit-Beleg für f95c2eb bestätigt die Ablehnung des ersetzten lokalen
  Ordners.
* **TOOLS-02** bleibt teilweise belegt. Nach dem ersten Zeitlimit zeigte
  das Paket 22470dff bei 100 000 Einträgen genau den erwarteten Treffer,
  bei 100 001 die Grenzmeldung ohne Treffer. Der frühere Linktest ergab nur
  den physischen Treffer. Der lokale Abbruch mit 18 001 Einträgen, der
  unlesbare Ordner, Online-Abbruch und reduzierte Anbietergrenze sind
  separat belegt. Der Linktausch während der Suche bleibt ausgenommen.
* **TOOLS-04**. Die Paketläufe decken lokale und dienstübergreifende
  Vergleiche mit Dropbox, pCloud EU, OneDrive und Drive einschliesslich
  nativem Export gegen OneDrive ab. Gleich grosse abweichende Dateien,
  Abbruch beim Lesen und vor der Anzeige, Lesefehler und geänderte Einträge
  wurden unterschieden. Der pCloud-Nachtest bestätigt den Ordneraustausch
  anhand zweier verschiedener IDs. Ein lokaler Austausch verwarf die
  Ergebnisse. Im früheren WebDAV-Lauf war trotz ausgetauschtem Ordner
  «Gleich» erschienen. Der private FUSE-Nachtest 090ec86f meldete bei
  unverändertem Ordnerstempel «Incomplete», erklärte die Einschränkung
  und zeigte keinen Gleichheitsbefund. Die Prüfsummen blieben erhalten.

Die zusätzliche iCloud-Variante von TOOLS-01 und TOOLS-04 bleibt offen.
Die Matrix verlangt für die Suche einen direkten Ort und für den Vergleich
zwei Cloud-Ordner, jeweils mit zusätzlichem Drive-Dokument.

## Historie und Prozessabbruch

Der [Belegindex](linux-historie-2026-12-29.json) verbindet frühere Ubuntu-
Paketberichte mit den drei Hauptfällen. Die fünf Originalberichte für
TRASH-06, der Abbruchbericht für TRASH-07 und beide Nachweise für
TRASH-09 (Paket und Qt-Protokoll) stimmen mit ihren SHA-256 überein.

* **TRASH-06**. Geändertes Ziel und belegter Ursprung wurden geschützt.
  Nach erneutem Öffnen und Sprachwechsel blieb der Konflikt beim Vorgang.
  Die deutsche Meldung ist im früheren Kopielauf sichtbar. Das jüngste
  deutsche Bildschirmbild war unbrauchbar. Nach Konfliktbereinigung
  gelang die Rücknahme. Beim OneDrive-Kopieren und -Verschieben führten
  Ausfall und bytegleicher Ersatz nicht zur Löschung des fremden Objekts.
  Erst nach Rückkehr der ursprünglichen ID gelang Rückgängig. Ergänzende
  Belege betreffen Dropbox und pCloud. Das sind frühere Anbieterläufe.
* **TRASH-07**. Im X11-Paket blieb nach Abbruch der Verifikation dieselbe
  Rücknahme mit bytegleichem Ziel über den Neustart erhalten. Der zweite
  Versuch entfernte nur die Zielkopie.
* **TRASH-09**. Die Paketansicht hatte 20 Seiten mit je 50 Einträgen.
  Der älteste Eintrag blieb nach Aus- und Einblenden erreichbar. Nur er
  wurde zurückgenommen. Qt bestätigte die Freigabe unsichtbarer Karten.
  Im zusätzlichen Qt-Test blieb beim Wechsel zum privaten Papierkorb die
  unabhängige Kopie ausgeblendet. Nach Rücknahme des ältesten der 51
  Einträge verschwand die zweite Seite. 50 Sicherungen und die
  wiederhergestellte Datei stimmten per SHA-256. Zurück in der gesamten
  Historie waren wieder zwei Seiten verfügbar. Der erste Testaufbau
  endete bei der Qt-Initialisierung. Der Lauf mit offscreen bestand.

### Acht zusätzliche Prüfungen am Paketquellstand

Ubuntu, private Testverzeichnisse, Archiv-SHA-256
`359294a313b59dfea3bfc94a8ac5bdbcf32a53f2f429e472311841e973985fd8`,
Build `33d10c8f26908e8fa83a2540e418a620d48f2496`, identischer Git-Baum
`a7af056fb2d6ccaadfc52c6dbb2d122aa597e8a2`. Die Prüfungen importierten
die ausgelieferten Python-Module des entpackten Pakets. Sie zählen als
Komponenten- und Qt-Prüfungen. Der frühere installierte GUI-Lauf mit
Strg+X und Strg+V ist im Abschnitt zum lokalen Ersetzen dokumentiert.

[Sechs automatisierte Prüfungen](../linux/tests/test_linux_undo_exit.py)
in `2d06429b588f587f69029b15b13c518218f3a806` sowie zwei ergänzende
lokale Prüfungen für Ordner und Papierkorb liefen erfolgreich.

* **REG-HISTORY-04**. Linux prüft die Sicherung blockweise und benennt sie
  auf diesem Laufwerk atomar um. Der zusätzliche Kopierschritt der
  Mac-Variante entfällt. Während der Prüfung einer 8-MiB-Datei und im
  separaten Ordnerlauf nach 32 von 128 Dateien stoppte Rückgängig vor
  dem Austausch. Ziel, Quelle, Sicherung und Kontrolle blieben unverändert.
  Kein angefangener Wiederherstellungsordner blieb zurück. Nach erneutem
  Laden stand `undo_interrupted` beim selben Vorgang. Die Wiederholung
  stellte die Sicherung mit ursprünglichen IDs und SHA-256 wieder her.
* **REG-HISTORY-05**. Zwei echte Prozessenden unmittelbar nach dem
  Weglegen und nach Wiederherstellung des früheren Ziels. Ein unabhängiges
  Objekt mit identischem Inhalt stoppte die Fortsetzung. Nach Freigabe
  blieben dieses Objekt, die weggelegte Version, Quelle und Kontrolle
  erhalten. Die frühere Zielversion war wieder sichtbar. Die Historie
  war leer.
* **REG-HISTORY-06**. Die erste Testfassung verwendete direkt
  `move_to(replace=True)`. Diese Hilfsfunktion kopiert und entfernt die
  Quelle. Alle drei ID-Prüfungen scheiterten trotz identischer Bytes.
  Die App nutzt für Ersetzen den wiederaufnehmbaren Auftrag. Mit diesem
  Weg bestand die Gruppe aus zwei echten Verschiebungen. Das zweite
  Objekt geht atomar vom Ziel an den Ursprung zurück. Einen separaten
  Zwischenpfad gibt es dabei nicht. Die Prüfpunkte lagen nach gespeicherter
  Absicht vor diesem Schritt, nach Rückkehr der Quelle und nach Rückkehr
  des alten Ziels. Jedes Mal endete der Kindprozess ohne Aufräumen.
  Nur ein Eintrag blieb offen. Ein unabhängiges, bytegleiches Objekt am
  Ursprung löste `undo_source_occupied` aus. Nach Freigabe stimmten
  die vier ursprünglichen Datei-IDs und SHA-256. Der unabhängige Inhalt
  und die Kontrolle blieben erhalten. Die Gruppe verschwand vollständig.

| Prüfumfang | SHA-256 des lokalen JUnit-Berichts |
|---|---|
| Fünf Prozessenden | `0ce5910dff1d64083e099c7ea1180088bd273879b0eb525b7a4e7ec2f44ae767` |
| 8 MiB | `6ae3afc26b61304476fcf0e77f91f9881d992ff6a9d9cd806452591f82e2e0bd` |
| 128 Dateien | `18b4326a0fcbb2f5aea7d94767b8be4124b56f53bd10a563653470180947e396` |
| Qt-Papierkorb | `dc866666e9c0a7a375b3ca0d16c52f8ca764f8b7aba97adf4dd7dd631e95ff0c` |

## Drive und Dropbox Paper

Der [Index mit 50 Berichten](linux-drive-paper-2026-12-29.json) nennt für
jeden Paketlauf Commit, Paket-SHA-256 und Bericht-SHA-256. Die
JUnit-Dateien enthalten die ergänzenden Adaptertests. Die Live-Ergebnisse
stammen aus früheren Ubuntu-Läufen. Die pauschalen Blockierungen
CLOUD-13 bis CLOUD-23 sind damit aufgehoben. Das belegt die jeweiligen
Sollschritte, keinen neuen Live-Durchlauf aller Konten am letzten Commit.

| Fall | Geprüfter Umfang |
|---|---|
| CLOUD-13 | DOCX-Export vor Veröffentlichung pausiert. Nach Neustart gleicher Auftrag und gleiche Bytes ohne erneuten Download. Kollision erhalten, nur Export zurückgenommen. Gewählte GTK-Anwendung erhielt geprüfte Datei. Binäre DOCX bytegleich geöffnet. Zehn Adaptertests einschliesslich Typwechsel. |
| CLOUD-14 | Gemischter Baum samt leerem Ordner, nativem Export und Binärdatei nach Neustart vollständig. Originale nach Rücknahme unverändert. Doppelte Namen und geänderte ID verhinderten die Veröffentlichung im Adapter. |
| CLOUD-15 | F2, nummeriertes Konfliktziel, Verschieben und Rücknahme nach Neustart erhielten ID, Typ und Text. Acht Adaptertests ergänzen Revisionswechsel, Ordnerwechsel und Antwortverlust. |
| CLOUD-16 | TXT-Export ersetzte lokale Datei. Sicherungspfad und Anbieter-ID stimmten mit der Historie überein. Beide Originale nach Neustart wiederhergestellt. Einzeltransfer zu Dropbox separat über REG-GDOC-03. Sieben Adapterfälle prüfen auch spätere Änderungen und Antwortverlust. |
| CLOUD-17 | Nautilus öffnete den TXT-Export. Zurückziehen in OpenCommander kopierte das ausgewählte Dokument, Umschalt-Ziehen verschob es. Rücknahme stellte ID, Name und Elternordner wieder her. |
| CLOUD-18 | Nautilus und Einfügen nach Listenaktualisierung, Ausschneiden, Rücknahme und zwischenzeitlich neu kopierter Text bestätigt. TXT war im Live-Profil gewählt. Der damalige DOCX-Abruf meldete HTTP 403 exportSizeLimitExceeded. |
| CLOUD-19 | Einfügen in Nautilus, Text- und Binärprüfsummen sowie leerer Unterordner aus dem hierfür abgeschlossenen Teil des Zwischenablageberichts. Nativer Wayland-Drop ohne XWayland und Abbruch vor Übergabe belegt. Beim korrigierten X11-Paket bestätigten Zielinhalt und XdndFinished den Empfang. Die direkte URI-Property war dabei nicht bestätigt. |
| CLOUD-20 | F2, F6 und Ausschneiden im selben Drive. Rücknahme nach Neustart für beide Verschiebewege. Verschieben in den eigenen Unterordner abgelehnt. IDs und Inhalt erhalten. |
| CLOUD-21 | Lokaler Ersatz mit Rücknahme und separater Transfer nach OneDrive. Drive-IDs, Export, Binärdaten und leerer Ordner erhalten. Am späteren DOCX-Testdokument stimmten alle ZIP-Einträge und der Dokumenttext. Bei verzögertem Kindeintrag und veränderten OneDrive-Ordnergrössen prüfte der Nachtest den vollständigen Baum. Die Verzögerung wurde kontrolliert erzeugt. Die Ursache des früheren Live-Fehlers bleibt unbestätigt. |
| CLOUD-22 | Alle acht verknüpften Nachweise per SHA-256 geprüft. Vorschau, F5 mit Ersatz und Rücknahme, Pause mit unverändertem und geändertem Paper-Export, Nautilus-Drop und Zwischenablage, Ordner-ZIP sowie Kopierhinweis bei Dokument und Ordner. |
| CLOUD-23 | ID, HTML und Markdown nach F2, Zweierstapel und Schreibweisenwechsel geprüft. Namenskonflikt und externe Bearbeitung geschützt. Verzögerte Liste und verlorene Bestätigung mit geändertem und unverändertem Export über Adapter belegt. |

### Google-Regressionen

* **REG-GDOC-02 und -03**. Die privaten Prüfpunkt- und
  Veröffentlichungsberichte zu Kopieren und Verschieben stimmen jeweils
  in Auftrags-ID und SHA-256 überein. Die Sicherung nach Rücknahme
  hatte dieselben Bytes. Vor dem ersten Prozessende war Dropbox leer.
  Beim Kopieren blieb der extern geänderte Name des Originals erhalten.
  Nach einem Fehler des Testtreibers bei der Bereinigung bestätigt ein
  separater Bericht die Entfernung des Testordners. Beim Verschieben
  belegt der zweite Prüfpunkt das gesicherte Google-Original mit derselben
  ID und demselben Text. Je ein Historieneintrag. Wiederholte Rücknahme
  beim Verschieben änderte die Google-Version nicht.
* **REG-GDOC-07**. Gleicher sichtbarer Name bei Binärdatei und nativem
  Dokument. Nach Abbruch der beiden GTK-Auswahldialoge blieben die
  geprüften Kopien erhalten. Die kontrollierte Auswechslung verhinderte
  Ziel und Erfolgseintrag.
* **REG-GDOC-08**. Der instrumentierte Quellstart beendete den ersten
  Prozess nach der echten Google-Bestätigung. Die unabhängige Abfrage
  zeigte eine Versionsänderung. Das Paket vervollständigte denselben
  gespeicherten Historieneintrag ohne zweite Änderung. Die dritte
  Sitzung stellte die ursprüngliche Schreibweise wieder her. Der separate
  Live-Versuch mit bearbeitetem Kind blockierte die Rücknahme. Die
  Linux-App verwendet dafür den gespeicherten Umbenennungseintrag.
* **REG-GDOC-01, -04, -05 und -06** bleiben teilweise offen. Es fehlen
  getrennte Neustartnachweise für Umbenennen und Papierkorb, das
  vollständige Schreibprotokoll und das vorherige Umbenennen und
  Zurückbenennen beim Abbruch, der doppelt unterbrochene Live-Ersatz
  sowie eine Live-Bearbeitung am gesicherten Original.

Für REG-GDOC-06 bestanden zwei neue [Prozessprüfungen](../linux/tests/test_google_relocation.py)
in `b3385a06ef6dc41f8868ca6a626a11f7a9ad8437` mit simuliertem Drive
und einem lokalen Dropbox-Testziel. Ein Kindprozess endete unmittelbar
nach der Bestätigung und vor der Speicherung der Antwort. Bei gleichem
Dokumentinhalt trotz abweichender DOCX-Verpackung gelangen Fortsetzung
und Rücknahme ohne zweite Quellsicherung. Bei geändertem Dokumenttext
und gleichen Metadaten blieb der Auftrag gesperrt. Veröffentlichter Export
und vorherige Zielbytes blieben erhalten.

Die zwei Varianten bestanden auch gegen die Python-Module aus dem
entpackten Linux-Paket `a7af056f`, Archiv-SHA-256
`359294a313b59dfea3bfc94a8ac5bdbcf32a53f2f429e472311841e973985fd8`,
JUnit-SHA-256 `32be64c3a074ef15f9279eeca0a4325af1cb0d9eeef36165bd83ea85054f1956`.

## Fortgeführte Ubuntu-Abnahme

**179 von 191 Hauptfällen waren abgeschlossen. Zwölf waren ausgenommen.**
Diese Einteilung vom 24. Dezember bleibt erhalten. Die Versionsspalte
«Linux-Stand» dokumentiert, welche Belege separat zugeordnet wurden.
Ein dort fehlender Nachtest macht einen abgeschlossenen Ubuntu-Fall nicht
wieder offen. FILE-09 hat zusätzlich einen Debian-Beleg und bleibt in der
historischen Ubuntu-Spalte ausgenommen. Für weitere Arbeiten zählen
konkrete Änderungen, Fehler und bislang unbelegte Anforderungen.

Der [Index der 99 Nachweise](linux-zuordnung-2026-12-29.json) führt die
privaten Originalberichte über ihre SHA-256 auf. Für diesen Abgleich wurden
keine früher bestandenen Live-Hauptfälle wiederholt.

* **PLACE-06 und FILE-18**. Physisches Einstecken während des Ziehens
  in Leiste und Einstellungen, unveränderter Ziehvorgang und gespeicherte
  Reihenfolge. Bei OneDrive blieben Nummerierung, Dateiendung, kompletter
  Ordnername, Unterordner und Auftrags-ID beim Sprachwechsel erhalten.
  Die beiden Originalberichte stimmen mit ihren hinterlegten Hashes überein.
* **AUTH-02 und CLOUD-11**. Das minimierte private WebKit-Fenster wurde
  in X11 mit unveränderter Loopback-Adresse aktiviert. Die Aktivierung
  unter anderen Fenstermanagern ist davon abhängig, ob sie diese zulassen.
  Die iCloud-Ansicht liess die Linkfreigabe deaktiviert und übergab die
  offizielle Adresse an den Desktop. Der Online-Pfad war bytegenau.
  REG-XP-006 ergänzt den Unicode-Vergleich über GIO und Nautilus.
* **CLOUD-03**. Fünf Anbieter, getrennte D1-Rücklesungen, F2, Ordner,
  Löschen und Wiederherstellung. Der iCloud-Beobachter meldete nach dem
  Abschluss ein Zeitlimit. Der separate Abschlussbeleg, das unabhängige
  Manifest und der Wiederaufnahmebeleg sind unter derselben Prüfung
  erfasst. Geänderte Quelldatei und ersetztes Uploadziel verhinderten
  die Veröffentlichung. Die Anbieterprüfsummen für Kopieren und Verschieben
  sind getrennt für OneDrive, Drive und Dropbox zugeordnet.
  REG-XP-120 bestätigt nach zunächst fehlendem Nachweis genau eine
  OneDrive-Ordneranlage. REG-XP-125 bestätigt beim Fortsetzen des
  Drive-Uploads eine Baumabfrage ohne weitere Inhaltsabrufe durch App-Befehle.
  Einzelne HTTPS-Anfragen wurden nicht gezählt. REG-XP-149 trennt die
  geänderte OneDrive-Ordnergrösse von einer geänderten Kindrevision.
* **CLOUD-08 und CLOUD-09**. Externe FUSE-Mounts mit Dropbox-Symbol und
  Dateimenü sowie zwei Bandbreitenvarianten mit Drive-Erkennung
  (REG-XP-143). Unsichere Zuordnung blieb lokal. Anonymes Herunterladen
  und Freigabeentzug bei OneDrive, Dropbox und Drive sind belegt.
  Die Richtlinienablehnung wurde kontrolliert ausgelöst.
* **MEDIA-02 und MEDIA-04**. Fünf Dienste mit Bildwechsel, Miniatur,
  sichtbarem Fehler oder neu geladener Vorschau und unabhängiger
  Kontrolle. Die früheren SMB-, FTP-, FTPS- und Drive-Belege ergänzen
  REG-THUMB-02 und -06. Der H.264-Lauf über privates WebDAV-FUSE zeigte
  32 Prozent beim Laden, Wiedergabe, Pause und Sprung auf Sekunde eins.
  Die temporäre Kopie wurde entfernt. Die Bildnachweise sind hashgeprüft.
* **SAFE-06**. Die vereinbarte Grenze von 600 Sekunden ist mit 2431,8
  stabilen Sekunden erfüllt. Netzunterbrechung, Pause, Fortsetzen und
  Bytegleichheit stammen aus eigenen Funktionsläufen. Der frühere
  unklare E/A-Hinweis ist im korrigierten Paket durch einen gezielten
  Fehlerdialog und den WebDAV-Ausfalltest ergänzt. REG-XP-045 prüft
  Fenster-PID und die physische Programmdatei. Kein neuer Dauerlauf.
* **AUTH-06, CLOUD-10, CLOUD-12 und DEVICE-02** bleiben ausgenommen.
  Keine Apple-Kontoeingriffe, kein Wechsel zwischen echten Konten,
  kein F6-Wiederanlauf und kein Zweipartitionstest. Die vorhandenen
  Teilbelege für Freigaben, Writeback und USB bleiben bestehen.
  REG-XP-128 ist separat durch die beiden privaten SMB-Freigaben und
  das erfolgreiche Trennen nach Schliessen der geöffneten Datei belegt.

### Gezielte Korrekturen am 29. Dezember

[Code 7ecde7e0](https://github.com/Niclas85/OpenCommander/commit/7ecde7e0a20af01876cb8314c722a09cdc85d0fe)
entspricht dem privaten Build `cfb289c0ac7fc16bf98b95394b1e780a4fd117c0`.
Linux x86_64, Archiv-SHA-256
`fec18b26f0bde3d83269a5f26cb1d72ea44969653507edd76f93190ff3d2e071`.
Paketaudit und Startprüfung bestanden. Keine Veröffentlichung.

Vor der Korrektur blieb der ungesendete synthetische Code beim Klick
auf «Neue Anmeldung beginnen» im ausgeblendeten Editor erhalten.
Die App leert nun auch den Editor und die Vorgabe der verworfenen Frage.
Die gespeicherten Konten bleiben unangetastet. Der Qt-Test des Neustarts,
vier asynchrone Fehlervarianten, fünf auf Deutsch festgelegte Dialogfälle
und der Katalogvergleich für zehn Fehlermeldungen in 20 Sprachen bestanden.
Im entpackten Paket unter isoliertem X11 zeigte die zweite Anmeldung
die deutsche Ablaufmeldung ohne Rohantwort. Der lokale Adapter erhielt
zwei neue Anfragen und keine Codeübermittlung. Kein Kontakt mit Apple.
SHA-256 des GUI-Treibers
`7f7aacffa53e220d3e351daf1a430cd40f9e852a2ec4f1f5b476915bb55f7d29`,
des Adapters `236f95882e085fa4223a569c4aa2b95c116c41a9a811f137aafbe13213e27330`.

Der [frühere OneDrive-Vorschautest](https://github.com/Niclas85/OpenCommander/actions/runs/52480981850/job/162355187717)
scheiterte mit IndexError bei 2007 weiteren bestandenen Tests. Er las
die Aufrufliste schon beim ersten Historieneintrag aus. Er wartet nun
auf den Abschluss der Operation und prüft genau einen Anbieteraufruf.
Der gezielte OneDrive-Nachtest mit Adapter bestand. Die Korrektur betrifft
die Teststeuerung. Auf dem neuen Build wurde keine Vollsuite gestartet.

### FAT32-Kopierfall aus macOS Build 725

Die [Mac-Referenz c6627c54](https://github.com/Niclas85/OpenCommander/blob/c6627c54c7c114661068d5af680e0cacd9558a14/ios/tests/FAT32CopyTests/main.swift)
ergänzt einen FAT32-Test für unterbrochene Kopien, Fortsetzen,
Namenskonflikte und Ordnerkopien. Der Linux-Vorversuch nutzte ein neu
erzeugtes 96-MiB-FAT32-Abbild und `fusefat 0.1a-3build2` in einem
privaten Mount-Namespace. Schreiben und Lesen einer synthetischen Datei
funktionierten. Der Treiber `fuse.fusefat` wies
`renameat2(RENAME_NOREPLACE)` bei freiem Ziel mit `EINVAL` ab.
Quelle und Ziel blieben im erwarteten Ausgangszustand. Das verwendete
Debian-Paket hatte SHA-256
`71d90592700581963d56f259ea2a9eccf44d9f43ffe001d87b2d75a04da137bc`.

Im anschliessenden Paketlauf band UDisks dasselbe Testabbild ohne
Anmeldedialog als Loop-Volume mit Linux-`vfat` ein. Die eingebetteten
Qt-Module aus Paket `d9de9d5a` liefen in einer privaten X11-Sitzung.
Der Prüftreiber hielt den Worker am ersten 1-MiB-Block an, damit die
reguläre Pausieren-Aktion reproduzierbar griff. Die Zieldatei war beim
Pausieren noch nicht sichtbar. Derselbe Auftrag setzte bei 1 MiB fort
und schloss mit 2'097'169 Bytes und identischer SHA-256 ab. Ein
verschachtelter Ordner wurde vollständig kopiert. Bei erneutem Kopieren
zeigte die App den Namenskonflikt. «Überspringen» erhielt die frühere
Zieldatei. Nach erneutem schreibgeschütztem Einhängen des Abbilds
stimmten beide SHA-256-Werte und die vollständige Ordnerstruktur.
[Messdaten](linux-nachweise-2026-12-28/fat32-parity.json).

### Kopierstart während der NTFS-Bestandsaufnahme

Der in macOS Build 725 ergänzte frühe Schreibbeginn auf NTFS ist unter
Linux noch offen. Ein eigenes 96-MiB-Abbild wurde mit Linux-`ntfs3`
eingehängt. Die eingebettete Kopierlogik aus Paket `d9de9d5a` kopierte
20 Dateien zu je 8192 Byte mit 20 übereinstimmenden SHA-256-Werten.
Während der gesamten Bestandsaufnahme meldete sie 0 vorbereitete
Zielbytes. Der reguläre Kopierfortschritt begann erst danach.

`ntfs3` ist vom bestehenden Pfad für anonyme Vorabkopien ausgenommen.
Ein separater Aufruf mit `O_TMPFILE` auf demselben Volume lieferte
`ENOTSUP`. Ein blosses Freischalten der Dateisystemkennung würde den
frühen Schreibbeginn daher nicht herstellen. Die Pause- und
Wiederaufnahmelogik der normalen Kopie war nicht Gegenstand dieses
Durchlaufs. [Paketdaten](linux-nachweise-2026-12-28/ntfs-inventory.json).

Die Korrektur erweitert einfache lokale Kopien auf `ntfs3` um einen
privaten Ordner auf dem Zielvolume. Der Auftrag speichert dessen
Identität vor dem ersten Schreibvorgang im Journal. Vorschaudaten werden
mit exklusiver Umbenennung an den normalen Kopierpfad übergeben und wie
andere Teilkopien gegen die Quelle geprüft. Auf ein während der Inventur
pausiertes Vorbereiten folgt beim Fortsetzen eine neue Inventur. Die
normale Wiederaufnahme bereits bestätigter Daten erfolgt über die
bestehenden Prüfpunkte.

Der Nachtest lief mit den eingebetteten Qt-Modulen desselben
amd64-Archivs in einer privaten X11-Sitzung und einem neuen
96-MiB-NTFS-Abbild. Die Teststeuerung hielt den Durchlauf am beobachteten
Schreibvorgang an, um die reguläre Pause auszulösen. Zu diesem Zeitpunkt
lag 1 MiB auf `ntfs3`, während erst 20 von 21 Dateien erfasst waren.
Das Ziel war während der Pause nicht veröffentlicht. Der Auftrag lief
unter derselben ID zu Ende. Die Inode-Nummer der beim zweiten
Inventurdurchlauf geschriebenen Teilkopie entsprach derjenigen der
veröffentlichten Datei. Alle 21 Prüfsummen stimmten und der private
Ordner war bereinigt. Paketaudit, Startprüfung und acht gezielte
Quelltests bestanden. Der neue frühe Pfad ist für `ntfs3` geprüft.
[Nachweis des korrigierten Pakets](linux-nachweise-2026-12-28/ntfs-inventory-fixed.json).

### NTFS-Mehrfachumbenennung aus macOS Build 725

Auf einem eigenen 96-MiB-NTFS-Abbild mit `ntfs3` benannte die
ausgeführte Linux-App aus Paket `721c875f` eine Datei und einen
befüllten Ordner gemeinsam um. Die Historie enthielt genau zwei
Schritte in einem Eintrag. Nach einem regulären App-Neustart stellte
einmal Strg+Z beide Pfade wieder her. Struktur und beide Inhalte
stimmten per SHA-256. Ein nach der Vorschau belegter Zielname führte
beim Anwenden zur Meldung über die veraltete Vorschau. Der gesamte
Stapel sowie die neue Kontrolldatei blieben erhalten.

Eine separate Prüfung der eingebetteten Paketlogik belegte den
zweiten Zielnamen unmittelbar nach der ersten Umbenennung. Der Stapel
meldete den Konflikt und nahm die erste Änderung zurück. Beide
ursprünglichen Inhalte und die unabhängige Datei blieben erhalten,
und die Historie enthielt keinen verwaisten Eintrag. Der Vergleich
ergänzt den vorhandenen NTFS-Einzelfall um den gemischten Stapel.
[Nachweis](linux-nachweise-2026-12-28/ntfs-batch-rename.json).

### Online-Anleitung zu den fünf Linux-Cloud-Diensten

Startseite, Cloud-Anleitung, Linux-Seite und Dokumentationsportal
nennen Google Drive, OneDrive, Dropbox, iCloud Drive und pCloud.
Die Anleitung beschreibt getrennte Konten, die Eigenschaften eines
Online-Orts, den Schlüsselbund und die Wiederherstellung über den
Anbieter-Papierkorb. Im Dokumentationsportal sind das deutsche und
das englische Offline-Handbuch verlinkt.

Die statische Vorschau bestand die Link- und Ankerprüfung auf vier
Seiten. Beide Handbuchsprachen waren im lokalen Build erreichbar.
Firefox zeigte die Cloud-Anleitung bei 1280 und 390 Pixel Breite
mit allen fünf Anbietersymbolen. Zusätzlich lieferten die bereits
veröffentlichten Hilfe-Einstiege für alle 20 App-Sprachen HTTP 200,
die passende Seitensprache und den Anker `handbuch`. Dieses
Live-Ergebnis bezieht sich auf die vorhandenen Hilfe-Einstiege.
Die aktualisierte Anleitung wurde nur lokal geprüft und im
Entwicklungsbranch gespeichert.
[Prüfdaten](linux-nachweise-2026-12-28/website-cloud-guide.json).

### Früher Kopierstart von NTFS nach ext4

Der frühe Kopierstart funktioniert auch beim Lesen eines lokalen
NTFS-Quellvolumes. Für die Quelle genügt die während der Inventur
geprüfte Identität der gelesenen Datei. Der Zielpfad verwendet weiterhin
die reguläre Prüfung vor der Veröffentlichung. Ein `fuseblk`-Volume
wird nur dann als NTFS-Quelle erkannt, wenn udev den Dateisystemtyp
NTFS meldet.

Im Nachtest des amd64-Pakets `37efb426` wurde dasselbe private
NTFS-Abbild getrennt mit `ntfs3` und über NTFS-FUSE (`fuseblk`)
schreibgeschützt eingehängt. Die Qt-App kopierte je zwei ausgewählte
Ordner nach ext4. In beiden Läufen war 1 MiB auf dem Zielvolume
vorbereitet, bevor die App den zweiten Ordner zählte. Bis zur
Veröffentlichung gab es keinen sichtbaren Zielordner. Die fertig
kopierte Datei behielt die Inode-Nummer der Vorabkopie. Die Prüfsummen
von Quelle und Ziel stimmten für beide Dateien. Zwölf gezielte
Quelltests, Paketaudit und Startprüfung bestanden.
[Nachweis für beide Treiber](linux-nachweise-2026-12-28/ntfs-source-inventory.json).

### Früher Kopierstart auf NTFS-3G

Das Ubuntu-Paket `0a6e3d8d` nutzt frühe Vorabkopien auch auf einem
lokalen NTFS-3G-Ziel, wenn der Arbeitsordner ausschliesslich für
den aktuellen Benutzer zugänglich ist. NTFS-3G lehnte im Test die
exklusive Umbenennung der Teilkopie ab. Die App übernahm diese
Datei mit einem exklusiven Hardlink und prüfte die Bytes
anschliessend gegen die Quelle.

Zwei Paketläufe kopierten von ext4 in dasselbe synthetische
`fuseblk`-Abbild. Mit privaten Verzeichnisrechten (0700) war 1 MiB
geschrieben, bevor die App den zweiten Ordner zählte. Die Inode-Nummer
der vorbereiteten Datei blieb bis zur Veröffentlichung erhalten.
Mit den offenen Standardrechten (0777) begann die reguläre Kopie
erst nach der Inventur. Beide Läufe schlossen mit gleicher
SHA-256 für beide Dateien und ohne Arbeitsordner ab.
Dreizehn gezielte Quelltests, Paketaudit und Startprüfung bestanden.
[Nachweis für beide Einbindungen](linux-nachweise-2026-12-28/ntfs-fuse-target.json).

### Bestätigter Kontowechsel an einem gespeicherten SMB-Ort

Eine erneut gespeicherte SMB-Verknüpfung behielt früher den ersten
Benutzernamen, auch wenn sich ein anderer Benutzer erfolgreich
angemeldet hatte. Nach einer bestätigten Anmeldung aktualisiert
OpenCommander den Namen des Kontos in der vorhandenen Verknüpfung.
Titel, Reihenfolge und Freigabe bleiben erhalten. Verwendet GVFS
eine vorhandene Anmeldung oder lehnt es die neue Anmeldung ab,
bleibt die eingetragene Zuordnung erhalten.

Fünf gezielte Qt-Tests bestanden. Im Paket `ef2e2a46` bestätigte
ein lokaler SMB2-Testserver zwei synthetische Konten. Der Paketdialog
speicherte den ersten Benutzer. In einer zweiten privaten
Desktop-Sitzung mit demselben App-Profil authentifizierte der Server
den zweiten Benutzer. Die gespeicherte Verknüpfung blieb einmalig
und behielt ihren frei gewählten Titel. Beim erneuten Öffnen
verwendete sie das zweite Konto. Die Testdatei stimmte per SHA-256
und die Verknüpfungsdatei enthielt kein Passwort. Ein gezielter Nachtest mit demselben Paket bestätigte den Wechsel
auch innerhalb derselben App- und Desktop-Sitzung. OpenCommander
trennte die erste Einbindung. Der Test öffnete «Verbindungen» erneut,
meldete den zweiten Benutzer an und öffnete die einzige gespeicherte
Verknüpfung wieder. Der Server bestätigte beide Anmeldungen. Der
erste Testtreiber hatte den nach erfolgreicher Anmeldung ausgeblendeten
Dialog nicht wieder geöffnet. Die Wiederverwendung einer vorhandenen
GVFS-Anmeldung wurde kontrolliert im Qt-Test geprüft.
[Live-Paketnachweis](linux-nachweise-2026-12-28/smb-saved-account.json).

### Teilantworten bei iCloud-Speichereigenschaften

Der Dialog behält gültige Speicherwerte, wenn eine zweite Abfrage
nur einzelne Felder liefert. Stimmen überlappende Werte nicht
überein, werden zwei unvollständige Antworten nicht vermischt.
Die Abfrage nach dem Kontonamen hat ein festes Zeitlimit.
Eine vorübergehende Störung dieser Abfrage lässt bestätigte
Speicherwerte sichtbar. Eine ausdrückliche Ablehnung der Sitzung
zeigt «Anmeldung erforderlich». Fehlende Felder bleiben
«Nicht verfügbar». Die Auslassung nicht gelieferter Kontingentfelder
ist auch in [rclones about-Dokumentation](https://rclone.org/commands/rclone_about/)
beschrieben.

37 gezielte Quell- und Qt-Tests sowie Paketaudit und Startprüfung
bestanden. Das Ubuntu-Paket `b4dc4f73` zeigte auf kontrollierten
Apple- und rclone-Antworten bestätigte Speicherwerte trotz
vorübergehend fehlendem Kontonamen. Eine erfolgreiche Abfrage ohne
Kontingent zeigte fehlende Werte. Bei ausdrücklich abgelehnter
Sitzung zeigte der Dialog den Anmeldehinweis. Der Paketlauf
öffnete die Eigenschaften über das Kontextmenü des Online-Orts.
Alle Anfragen betrafen Kontometadaten. Das synthetische Profil
blieb unverändert.
[Nachweis](linux-nachweise-2026-12-28/icloud-properties-partial.json).

### SCP-Dateikopie über einen bekannten Pfad

Die Linux-App bietet unter «Verbindungen» das Protokoll «SCP» für
eine Datei mit bekanntem Pfad. Der lokale OpenSSH-Client verwendet
seinen bestehenden Schlüsselzugang und verlangt einen bereits
vertrauenswürdigen Hostschlüssel. Der Download wird zunächst in
einem privaten Arbeitsordner empfangen. Anschliessend verwendet
OpenCommander die lokale Kopierlogik mit Konfliktschutz und
Historie. Der [SCP-Upload-Nachtest](#scp-upload-mit-rückleseprüfung)
ergänzt die Gegenrichtung. Für Dateilisten und fortsetzbare
Serverübertragungen verwendet OpenCommander SFTP.
Zum Unterschied zwischen SFTP und dem klassischen SCP-Protokoll
siehe das [OpenSSH-Handbuch](https://man.openbsd.org/scp.1).

Sieben gezielte Tests, Paketaudit und Startprüfung bestanden.
Im Ubuntu-Paket `cccc5993` verwies der Verbindungsdialog zunächst
bei unbekanntem Host auf eine fehlgeschlagene Verbindung.
Es entstand keine Zieldatei. Nach Bereitstellung des vorab
geprüften synthetischen Hostschlüssels lud das Paket eine Datei
mit Leerzeichen im Namen per SCP über Loopback herunter.
Der Testserver bot kein SFTP-Subsystem an. Die vorhandene
gleichnamige Datei blieb bytegleich. Die SHA-256 der neuen
Kopie stimmte. Einmal Rückgängig nahm sie wieder aus dem
Zielordner, und der Download-Arbeitsordner war bereinigt.
[Nachweis](linux-nachweise-2026-12-28/scp-download.json).

### SCP-Upload mit Rückleseprüfung

Der Linux-Verbindungsdialog kann eine einzeln gewählte lokale Datei
per SCP an einen bekannten Zielpfad übertragen. Vor dem Senden weist
die App auf die mögliche Ersetzung hin und verlangt eine ausdrückliche
Bestätigung. Anschliessend liest sie die Zieldatei zurück und bestätigt
den Vorgang erst nach erfolgreichem SHA-256-Vergleich. Die Historie
enthält den bestätigten Upload mit Quell- und Zielangabe. Eine
Rücknahme des entfernten Originals wird nicht angeboten.

Das Ubuntu-Paket `5871c154` wurde gegen einen lokalen synthetischen
SSH-Server ohne SFTP-Subsystem geprüft. «Nein» liess den bestehenden
Testinhalt unverändert und löste keinen SCP-Befehl aus. Nach
«Ja» ersetzte der Upload die vorgesehene Datei und die
Rückleseprüfung bestätigte ihre Prüfsumme. Die lokale Quelle blieb
bytegleich. Der Eintrag in der Historie bot kein Rückgängig an,
und der Arbeitsordner wurde bereinigt. Zehn gezielte Prüfungen,
Paketaudit und Startprüfung bestanden. Die Bestätigungsfrage ist
in allen 20 App-Sprachen vorhanden.
[Paketnachweis](linux-nachweise-2026-12-28/scp-upload.json).

### Gleichzeitige FUSE-Anfragen für einen gespeicherten Ort

Die eingebettete Einbindelogik aus dem SHA-256-geprüften Ubuntu-Paket
`5871c154` führte zwei gleichzeitige Anfragen für dasselbe gespeicherte
Profil auf eine einzige echte FUSE-Einbindung zusammen. Während der
erste Start kontrolliert angehalten war, liess sich eine weitere
Anfrage für dasselbe Profil einzeln abbrechen. Ein anderes Profil
wurde bereits eingebunden und lieferte eine eigene Einbindung.
Beide Orte enthielten unterschiedliche synthetische Dateien mit
bestätigten SHA-256-Werten. Pro Profil wurde genau ein rclone-Daemon
gestartet. Die Einbindungen wurden abschliessend entfernt.

Der Nachweis verwendet lokale rclone-Aliase in einem privaten
Mount-Namespace. Er prüft die Einbindelogik eines bestehenden
Profils. Die Erkennung desselben Anbieterkontos über separat
gespeicherte Anmeldungen bleibt separat zu beurteilen.
[Messdaten](linux-nachweise-2026-12-28/parallel-fuse-mounts.json).

### Gespeicherte SFTP-, FTP- und FTPS-Verbindungen

Ein erneut eingegebener SFTP-, FTP- oder FTPS-Zugang konnte zuvor
einen zweiten gespeicherten Ort erzeugen. Der Verbindungsdialog
erkennt jetzt übereinstimmende Protokolle, Hosts, Ports, Benutzer,
Anmeldearten, Startordner und konfigurierte Schlüssel oder
Zertifikate. Bei einem einzigen Treffer wählt er den vorhandenen
Eintrag. Bereits vorhandene Mehrfacheinträge werden nicht automatisch
zusammengeführt. Andere Benutzer und Startordner bleiben separate
Verbindungen. Der Hinweis ist in allen 20 App-Sprachen verfügbar.

21 gezielte Quelltests und dieselben 21 Dialogtests mit den aus
Ubuntu-Paket `a79857bc` geladenen Modulen unter privatem X11
bestanden. Der Dialogtest fing den Speicherauftrag ab. Bei
Duplikaten startete er keinen Auftrag und änderte die Konfiguration
nicht. Bei einem anderen Benutzer oder Startordner liess er das
Speichern zu. Die eigenständige Startprüfung des entpackten
Programms bestand separat.
[Paketnachweis](linux-nachweise-2026-12-28/server-duplicate.json).

### Doppelte Cloud-Anmeldungen für denselben Online-Ort

Linux vergleicht eine neue Anmeldung mit vorhandenen Sitzungen
desselben Anbieters und Startordners. Zusätzlich müssen die
Konfiguration des Laufwerks und die bestätigte Anbieteridentität
übereinstimmen. Erst dann verwirft OpenCommander den neuen
Anmeldeversuch vor der Schlüsselbundspeicherung und wählt den
vorhandenen Ort. Kontonamen und E-Mail-Adressen allein reichen
für den Vergleich nicht aus. Bei einer nicht mehr prüfbaren alten
Sitzung kann die neue Anmeldung normal gespeichert werden.
Ältere Einträge und daran gebundene Aufträge bleiben erhalten.

Die Verbindungsprüfung verwendet Anbieter-Metadaten. Bei Google
Drive ist das die Berechtigungs-ID, bei OneDrive der bestätigte
Benutzer und das ausgewählte Laufwerk, bei Dropbox Konto und
Namensräume, bei pCloud Benutzer-ID und Region und bei iCloud die
bestätigte Apple-Sitzung mit Drive-Host. Die Prüfung durchsucht
keine Ordner.
[Google Drive](https://developers.google.com/workspace/drive/api/guides/user-info) ·
[Microsoft Graph](https://learn.microsoft.com/en-us/graph/api/drive-get?view=graph-rest-1.0) ·
[Dropbox](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/users/get-current-account) ·
[pCloud](https://docs.pcloud.com/methods/general/userinfo.html).

51 gezielte Quelltests und 51 gezielte Prüfungen der Module
aus Ubuntu-Paket `4936b693` bestanden. Der Paketdialog lief in
einer privaten X11-Sitzung mit kontrollierten Anbieterantworten.
Beim identischen pCloud-Ort blieb die ursprüngliche Verbindung
erhalten. Ein anderes Konto, ein anderer Startordner und eine
nicht prüfbare alte Sitzung führten jeweils zu einer getrennten
speicherbaren Verbindung. Die Abfrage nutzte vorhandene
Laufzeitsitzungen. Eine alte, nur im Schlüsselbund vorhandene
Sitzung wurde dafür nicht geöffnet. Die eigenständige Startprüfung
des entpackten Programms bestand separat.
[Paketnachweis](linux-nachweise-2026-12-28/cloud-duplicate.json).

Der ergänzende Live-Nachtest mit demselben Paket verwendete für
pCloud EU zwei private Einträge, die dieselbe vorhandene und
auf einen QA-Ordner begrenzte Sitzung nutzten. Die beiden
echten Metadatenabfragen bestätigten den Treffer. Der Dialog
wählte den bestehenden Ort und entfernte die temporäre Sitzung.
Die Ausgangskonfiguration blieb unverändert. Der erste Lauf
erreichte dieselben Dialogprüfungen, beendete den Desktop aber
nicht innerhalb der zu kurzen Wartezeit des Testtreibers. Der
Wiederholungslauf bestätigte zusätzlich das reguläre Schliessen.

Die vorhandenen QA-Zugriffstokens für Google Drive und OneDrive
wurden bei der ersten Metadatenabfrage jeweils mit HTTP 401
abgewiesen. Für diese zwei Dienste fehlt der Live-Nachweis
weiterhin. Der Lauf prüfte keine Token-Erneuerung und keine zwei
unabhängigen Browser-Anmeldungen. Dropbox und iCloud waren nicht
Teil dieses Nachtests.
[Live-Nachweis](linux-nachweise-2026-12-28/cloud-duplicate-live.json).

### Token-Erneuerung beim Abgleich gespeicherter Cloud-Orte

Ist das Zugriffstoken einer vergleichbaren gespeicherten
Google-Drive-, OneDrive- oder Dropbox-Verbindung abgelaufen,
kann Linux es über die vorhandene rclone-Sitzung erneuern.
Die begrenzte Speicherabfrage verwendet dieselbe Sperre wie
andere Metadatenabfragen für dieses Profil. Anschliessend
müssen die Einstellungen und die vom Anbieter bestätigte
Identität weiterhin übereinstimmen. Ein fehlgeschlagener
Auffrischungsversuch löst keine Browser-Anmeldung aus.

Der erste Live-Nachtest bestätigte Google Drive. Bei persönlichem
OneDrive lieferte Microsoft die richtige Laufwerks-ID, aber keine
ID im Feld `owner.user`. Der Nachtest der Korrektur bestätigte den
Treffer über das von `/me/drive` ausgewiesene persönliche Laufwerk.
Dabei müssen Typ und ID des gespeicherten Laufwerks mit der
Anbieterantwort übereinstimmen.
[rclone-Metadatenabfrage](https://rclone.org/commands/rclone_about/) ·
[Microsoft Graph](https://learn.microsoft.com/en-us/graph/api/drive-get?view=graph-rest-1.0).

Beide Live-Läufe verwendeten vorhandene, auf QA-Ordner
begrenzte Zugangsdaten in zwei privaten Kopien. Der gespeicherte
QA-Zugriff wurde erneuert, beide Identitätsabfragen lieferten
HTTP 200 und der Dialog wählte den bestehenden Ort.
Die Ausgangskonfiguration blieb unverändert. Die Läufe führten
keine zwei unabhängigen Browser-Anmeldungen durch. Der
Dropbox-Nachweis für diese Korrektur verwendet kontrollierte
Antworten.

66 gezielte Tests mit den eingebetteten Modulen des ersten
Pakets und 69 mit dem korrigierten OneDrive-Paket bestanden.
Der Nachweis enthält beide Commit- und Paket-Prüfsummen.
[Paketnachweis](linux-nachweise-2026-12-28/cloud-duplicate-renewal.json).

### Live-Nachtest der Duplikaterkennung für Dropbox und iCloud Drive

Ubuntu-Paket `64bfe7e8` erkannte in einer privaten X11-Sitzung
je zwei Einträge mit derselben vorhandenen Testanmeldung.
Bei Dropbox wurde das abgelaufene Zugriffstoken der gespeicherten
QA-Kopie erneuert. Zwei echte Kontoabfragen lieferten HTTP 200.
Bei iCloud Drive bestätigte Apple beide Sitzungsabfragen.
Beide Dialoge wählten den vorhandenen Ort und entfernten die
temporäre Sitzung. Es wurden ausschliesslich Kontometadaten
abgerufen. Die Läufe prüften weder eine neue Browser-Anmeldung
noch einen Wechsel auf ein anderes echtes Konto.

Damit ist die Duplikaterkennung mit echten Metadaten für alle
fünf Anbieter belegt. Die Nachweise stammen aus getrennten
Linux-Paketen. Die Fälle mit unterschiedlichen Konten und
Startordnern sind durch kontrollierte Pakettests abgedeckt.
[Live-Nachweis](linux-nachweise-2026-12-28/cloud-duplicate-dropbox-icloud.json).

### REG-QUEUE-08 mit echten Drive- und Dropbox-Dateien

Paket `ead3f611` ersetzte in beiden Richtungen eine gleichnamige
synthetische Datei. Drive und Dropbox waren über echte private
rclone-FUSE-Einbindungen verbunden. Die Transferengine aus
dem Paket wurde nach dem Speichern der beiden Originale und
vor der Abschlusskarte kontrolliert unterbrochen. Nach dem
erneuten Laden der Warteschlange bestätigte Abbrechen in
beiden Richtungen jeweils eine einzige abgeschlossene Karte
mit 1 von 1 Dateien.

Einmal Rückgängig stellte in beiden Richtungen die ursprünglichen
Objekte auf beiden Anbietern wieder her. Eine unabhängige Abfrage
bestätigte ihre Anbieter-IDs und den Dateiinhalt per SHA-256.
Die unmarkierten Kontrolldateien behielten ebenfalls IDs und
Inhalte. Danach war die Historie leer. Beide FUSE-Einbindungen
und die neu erstellten Testordner wurden bereinigt.

Der Live-Nachtest prüfte die Transferengine und das erneute
Laden der Warteschlange. Der frühere Paketlauf mit simulierten
Anbietern prüfte die Abschlusskarte und die Tastaturbedienung
nach dem Neustart der App. Zusammen decken die Nachweise den
bisher offenen Punkt in REG-QUEUE-08 ab.
[Live-Nachweis](linux-nachweise-2026-12-28/reg-queue-08-live.json).

### REG-GDOC-01 mit nativem Dokument und App-Neustart

Das Ubuntu-Paket `ead3f611` benannte ein eigenes natives
Google-Dokument per F2 um. Die Oberfläche zeigte die virtuelle
DOCX-Endung. Anschliessend wurde der Prozess regulär beendet und
die App mit demselben privaten Profil neu gestartet. Derselbe
gespeicherte Historieneintrag war vorhanden.

Einmal Strg+Z stellte den ursprünglichen Titel wieder her. Die
unabhängige Abfrage bestätigte dieselbe Google-ID, denselben
Dokumenttyp und Elternordner. Der erneut exportierte Text stimmte
per SHA-256. Der Historieneintrag verschwand, die lokale
Kontrolldatei blieb erhalten und der eigene QA-Ordner wurde
bereinigt. Der Testtreiber wurde für einen verlässlichen
Prozessnachweis und den sichtbaren DOCX-Namen korrigiert.

Der Papierkorb-Teil von REG-GDOC-01 bleibt offen. Die Linux-Historie
bietet für Anbieter-Papierkorboperationen derzeit einen Link zur
Wiederherstellung beim Anbieter an. Strg+Z stellt ein dort
gelöschtes natives Google-Dokument in der App nicht wieder her.
[Live-Nachweis](linux-nachweise-2026-12-28/reg-gdoc-01-rename-restart.json).

### REG-GDOC-01 mit direkter Rücknahme aus dem Google-Papierkorb

Das Ubuntu-Paket `3b0d229b` verschob ein natives Testdokument
über seine Google-ID in den Anbieter-Papierkorb. Die Historie
sicherte die bestätigte Version, den ursprünglichen Ordner und
die Anbieteridentität. Nach regulärem App-Neustart sperrte
Strg+Z die Rücknahme, solange ein zweites Testdokument den
ursprünglichen Namen belegte. Der Testtreiber gab den Namen
wieder frei. Danach stellte Strg+Z das ursprüngliche Google-Objekt
in der App wieder her. Google-ID, Typ, Elternordner und Text
stimmten. Das zweite Dokument blieb nach Freigabe des Namens
unverändert, und die eigenen Testobjekte wurden bereinigt.

56 gezielte Quelltests und 32 Tests der eingebetteten Paketmodule
bestanden. Die kontrollierten Varianten prüften geänderte
Version, ersetzten Ordner, Kontowechsel und eine verlorene
Wiederherstellungsantwort. Drei iCloud-GUI-Varianten im breiteren
Quelllauf scheiterten an einem vorhandenen Testaufbau, der
den alten rclone-Papierkorb simuliert. Dieselben Varianten
scheiterten auch mit dem vorherigen Paketcode. Der Live-Treiber
wurde bei der Dialogauswahl und beim Vergleich der
Kontrollmetadaten angepasst.

Zusammen mit den bisherigen Export-, Umbenennungs- und
Verschiebenachweisen schliesst dieser Nachtest REG-GDOC-01 ab.
[Live-Nachweis](linux-nachweise-2026-12-28/reg-gdoc-01-trash-restart.json).
[Google Drive API](https://developers.google.com/workspace/drive/api/guides/delete).

### iCloud-Papierkorb über drei Bedienwege

Der frühere GUI-Test erwartete für iCloud einen rclone-Aufruf.
Die App verwendet für iCloud inzwischen Apples Endpunkt mit
Objekt-ID und ETag. Der korrigierte Test simuliert Antworten
am Übergang zum Apple-Dienst und prüft die vollständige
Anbieterausführung, die beiden Dateilisten, die unmarkierte
Kontrolldatei und die Historie. Eine fehlgeschlagene
Anbieteroperation führt jetzt ausdrücklich zu einem Testfehler.

Alle 15 gezielten Quelltests für Werkzeugleiste, Kontextmenü
und Entf bei den fünf Anbietern bestanden. Die drei korrigierten
iCloud-Fälle bestanden zusätzlich unter privatem X11 mit den
Modulen des verifizierten Ubuntu-Pakets `3b0d229b`.
Für die echten Anbieteraktionen gelten die separaten
FUSE-Nachweise. Der iCloud-Browserweg und echte Sync-Clients
bleiben offen.
[Paketnachweis](linux-nachweise-2026-12-28/icloud-trash-routes.json).

### REG-GDOC-04 beim Abbruch nach der Veröffentlichung

Der archivierte Live-Treiber benannte die native Google-Quelle
nach der Veröffentlichung des Dropbox-Exports um und setzte sie
auf den früheren Namen zurück. Er prüfte den unveränderten
Dokumenttext sowie Anbieter-IDs, Versionen und Byte-Inhalte vor
und nach dem Abbruch. Der alte Dropbox-Inhalt kam durch einmal
Rückgängig mit seiner ursprünglichen ID zurück. Der separate
Live-Lauf mit geändertem Google-Text stoppte vor der ersten
Dropbox-Veröffentlichung. Beide Originalberichte und das
frühere Paket stimmen mit den aufgezeichneten Prüfsummen überein.

Der zusätzliche Test mit den Modulen des Ubuntu-Pakets `3b0d229b`
unterbrach auf dem gespeicherten Prüfpunkt nach der Veröffentlichung
und öffnete dieselbe Warteschlange erneut. Beim Abbrechen
registrierte der kontrollierte Drive-Adapter keinen weiteren
PATCH. Die lokale Dropbox-Nachbildung erfasste im Ziel- und
Sicherungsordner keine Schreib-, Umbenennungs- oder Löschereignisse.
Ein rücknehmbarer Kopiereintrag blieb. Rückgängig stellte den
vorherigen Zielinhalt wieder her. Damit ergänzen sich Live-Lauf
und Schreibprüfung, ohne den früheren Live-Fall zu wiederholen.
[Nachweis](linux-nachweise-2026-12-28/reg-gdoc-04-cancel-audit.json).

### REG-GDOC-05 mit zwei Prozessabbrüchen und Original-IDs

Die Module des Ubuntu-Pakets `3b0d229b` verschoben ein natives
Google-Testdokument mit Ersetzen zu Dropbox. Beide Orte waren
über getrennte, echte FUSE-Mounts eingebunden. Der erste
Testprozess endete nach dem Speichern des privaten DOCX-Exports.
Dropbox zeigte zu diesem Zeitpunkt noch die bisherige Datei
mit ihrer ursprünglichen ID und ihren früheren Bytes.

Ein zweiter Export des unveränderten Dokuments hatte andere
ZIP-Rohbytes. Die neun Archiveinträge und ihre unkomprimierten
SHA-256-Werte stimmten. Google meldete zwischen den Abfragen
eine andere Versionsnummer. Der zweite Testprozess endete nach
der Veröffentlichung der vorbereiteten Bytes und der
bestätigten Sicherung des Google-Originals.

Ein dritter Prozess setzte denselben gespeicherten Auftrag fort.
Er verbuchte genau einen Verschiebeeintrag. Ein vierter Prozess
stellte den ursprünglichen Google-Namen und beide ursprünglichen
Anbieter-IDs samt Inhalten wieder her. Die unmarkierte
Dropbox-Kontrolle blieb gleich. Ein erneutes Rückgängig änderte
die Anbieterobjekte nicht. Testordner und Mounts wurden bereinigt.

Bei der separaten Gegenprobe REG-GDOC-06 wurde der Prüfpunkt
nach der bestätigten Quellsicherung ebenfalls erreicht. Der
Drive-Multipart-Aufruf änderte den exportierten Text nicht
nachweisbar. Die Google Docs API war für die verwendete
QA-Anwendung deaktiviert und meldete HTTP 403 mit
`SERVICE_DISABLED`. Der folgende Browser-Nachtest deckt die Live-Konfliktprüfung ab. Der unveränderte Kontrolllauf ist belegt.
[Live-Nachweis](linux-nachweise-2026-12-28/reg-gdoc-05-live.json) ·
[Google Docs API](https://developers.google.com/workspace/docs/api/reference/rest/v1/documents/batchUpdate).

### REG-GDOC-06 mit einer echten Änderung am gesicherten Original

Nach Veröffentlichung des DOCX-Exports in Dropbox und Bestätigung
der Quellsicherung endete der Testprozess. Der Google-Docs-Editor im
Browser speicherte einen Zusatz am gesicherten Testdokument. Ein
unabhängiger Textexport bestätigte den Zusatz an derselben Google-ID.

Beim erneuten Start blockierte das Ubuntu-Paket denselben Auftrag vor
dem Abschluss. Die Google-ID blieb erhalten. Dropbox behielt sowohl
den veröffentlichten DOCX-Export als auch die frühere Zieldatei mit
ihrer jeweiligen ID und unveränderten Bytes. Testobjekte und private
FUSE-Mounts wurden bereinigt. Der unveränderte Kontrolllauf ist in
REG-GDOC-05 belegt. [Live-Nachweis](linux-nachweise-2026-12-28/reg-gdoc-06-live.json).

### REG-PROP-01 mit Volumewechsel und symbolischer Verknüpfung

Der Eigenschaften-Dialog aus den Ubuntu-Paketmodulen `3b0d229b`
lief unter privatem X11 bei 1366 × 768 und 100 Prozent. Der
mitgelieferte Pfadhelfer arbeitete auf zwei getrennten
Dateisystemen in einem privaten Mount-Namespace.

Ein zweites Volume wurde über den Ordner des offenen Dialogs
eingehängt. Beim manuellen Berechnen meldete der Dialog den Austausch
ohne Grössenangabe. Ein frisch geöffneter Dialog zeigte nach Klick
71 B und eine Datei. Nach Aushängen zeigte ein neuer Dialog 17 B.
Beim separaten Austausch durch eine symbolische Verknüpfung meldete
der alte Dialog ebenfalls den Austausch ohne Grössenangabe. Nach
Wiederherstellung desselben Ordners ergab die neue Berechnung 17 B.
3 SHA-256-Werte bestätigten die unveränderten Inhalte von Original,
Ersatz und Kontrolle. Beide Testmounts wurden ausgehängt.

Die früheren Nachweise decken den Ersatz vor und während der
Berechnung ab. [Paketnachweis](linux-nachweise-2026-12-28/reg-prop-01-volume-link.json).

### REG-XP-074 bei erneuter Berechnung der Ordnergrösse

Der Ubuntu-Paketdialog zeigte für zwei eigene Dateien zunächst 555 B.
Während die zweite Berechnung auf die künstlich verzögerte OneDrive-Liste
wartete, ersetzte die Fortschrittsmeldung den alten Wert. Die tatsächliche
Zeitgrenze des Paketdialogs erschien nach 9,236 Sekunden mit 17 B
bestätigten Daten. Nach Freigabe der Liste und Änderung einer Testdatei
zeigte die dritte Berechnung 811 B und zwei Dateien. Auswahl und
SHA-256 der übrigen Dateien blieben unverändert. Die Verzögerung kam
von einem lokalen HTTP-Testanbieter.
[Paketnachweis](linux-nachweise-2026-12-28/reg-xp-074-size-refresh.json).

Die iCloud-Drive-Seite verlangte bei der erneuten Prüfung im Codex-Browser
eine Anmeldung. Die frühere Wiederherstellung über Apples Schnittstelle
ist belegt. Die Wiederherstellung über die Website bleibt offen.

### REG-NAV-04 mit ausstehender WebDAV-Antwort

Die laufende Instanz des Ubuntu-Pakets `3b0d229b` bestätigte den
Ordnerauftrag einer zweiten Instanz, während ein lokaler Proxy
die Antwort auf die WebDAV-Auflistung über FUSE noch zurückhielt.
Links erschienen keine Einträge des Netzordners. Rechts liess sich
die bestehende Dateiliste filtern. Links erschien danach der neuere
lokale Ordner mit seiner Testdatei. Die verzögerte HTTP-207-Antwort
verdrängte den neuen Ordner weder vor noch nach dem nächsten
Aufruf. Die Unicode-Datei-URL öffnete den zugehörigen lokalen
Ordner im selben Prozess.

Der Gegenlauf mit gewöhnlicher Datei und fehlendem Ordner zeigte
links eine leere Liste und jeweils die passende Fehlermeldung mit
«Retry». Der erste Durchlauf traf bei der Erfassung dieser
Fehlermeldungen auf die Zeitgrenze des AT-SPI-Testtreibers. Der
getrennte Gegenlauf bestätigte beide Meldungen im Fenster und die
unveränderte Profilsperre. [Paketnachweis](linux-nachweise-2026-12-28/reg-nav-04-webdav-handoff.json).

### REG-XP-021 mit unabhängiger Anfrage ohne Verzeichniscache

Zwei getrennte FUSE-Mounts banden denselben schreibgeschützten
WebDAV-Testexport ein. Ihre Dateisystemkennungen waren verschieden
und der Verzeichniscache war ausgeschaltet. Der lokale Proxy sah
zuerst die ungecachte Auflistung des Kontrollprozesses und hielt
sie zurück. Ein Klick im Eigenschaftendialog der Ubuntu-Paketmodule
`3b0d229b` löste eine separate Auflistung aus, die der Proxy
ebenfalls zurückhielt.

Der Dialog meldete die Zeitgrenze nach 10,303 Sekunden ohne
Grössenwert. Zu diesem Zeitpunkt wartete der Kontrollprozess
immer noch. Nach Freigabe bestätigte der Proxy beide Antworten
mit HTTP 207 und der Kontrollprozess listete den Unterordner
und die Datei. Der nächste Klick zeigte 8’017 B, drei Dateien
und zwei Unterordner. Die SHA-256 der Quelldateien und der
lokalen Kontrolle stimmten vorher und nachher überein. Linux
verwendete hier WebDAV über FUSE für die blockierte
Dateisystemabfrage aus der NFS-Referenz.
[Paketnachweis](linux-nachweise-2026-12-28/reg-xp-021-uncached-folder-size.json).

### REG-NAS-11 SMB-Wartezeit und lokale Bedienung

Das Ubuntu-Paket `3b0d229b` öffnete einen privaten SMB2-Testexport
über GVFS/FUSE. Nur der Loopback-Testserver wurde angehalten. Eine
eigenständige Kontrollabfrage wartete bis zu seiner Freigabe.
Im anderen Dateibereich liessen sich in dieser Zeit ein lokaler
Ordner öffnen und zwei Dateien auf eine sichtbare Zeile filtern.

| Zustand | Lokaler Ordner bis sichtbare Zeile | Filter bis sichtbare Trefferzahl | SMB-Abfrage wartete bis zur Freigabe |
| --- | ---: | ---: | ---: |
| Laufendes Fenster | 0,639 s | 1,048 s | 14,452 s |
| Erneut geöffnetes Profil | 0,677 s | 1,055 s | 5,839 s |

Die lokalen Zeiten enthalten Eingabe und Beobachtung über AT-SPI.
Im offenen Fenster blieb der neuere lokale Pfad auch nach der
SMB-Antwort erhalten. Nach App-Neustart erschien der gespeicherte
Netzordner, sobald der Testserver wieder antwortete. Alle sieben
Testdateien blieben bytegleich. Die früheren Belege decken den
SMB-Baum mit Umlaut und Prozentzeichen ab.
[Paketnachweis](linux-nachweise-2026-12-28/reg-nas-11-smb-startup.json).

### REG-NAS-07 mit Pause, Wiederaufnahme und SMB-Integritätsprüfung

Das Ubuntu-Paket `3b0d229b` kopierte 32 MiB an eine eigene Samba-
Freigabe über rclone-FUSE. Nach Pause und Neustart prüfte es den
gespeicherten Zwischenstand und setzte dieselbe Auftrags-ID fort.
Ein getrennter SMB-Lesezugriff bestätigte den SHA-256 des Ziels.
Die Kontrolldatei blieb gleich. Die Historie enthielt genau einen
Eintrag nach erfolgreichem Abschluss.

Im instrumentierten Wiederanlauf zeichnete ein Beobachter die
gerenderten Fortschrittswerte der eingebetteten Paketmodule auf.
Der Detailzähler stieg über eine volle Dateilänge hinweg von 18 auf
41 MiB. Die beiden sichtbaren Werte innerhalb der Prüfphase waren
56 und 99 Prozent. Beim letzten laufenden Zustand zeigte der Balken
weiter 99 Prozent bei 64 MiB kumulierten Prüfdaten. Er wechselte
erst als abgeschlossener Auftrag auf 100 Prozent.

Die Beobachtung erfasste zwei Zwischenwerte in derselben Prüfphase.
Der frühere Qt-Test deckt mit drei kontrollierten Lesevorgängen
zusätzliche Zwischenwerte ab. Die beiden Läufe mit dem alternativen
SMB2-Testserver erreichten die Prüfung nach der Wiederaufnahme
innerhalb des Testlimits nicht. Der Samba-Gegenlauf bestätigte die
Kopie und den Abschluss.
[Paketnachweis](linux-nachweise-2026-12-28/reg-nas-07-smb-verification.json).

### REG-DROP-03 und FILE-13 mit Thunar unter X11

Mit Ubuntu-Paket `3b0d229b` kopierte und verschob Thunar einen
Ordner und eine gemischte Auswahl nach OpenCommander. Umgekehrt
gelang das Kopieren. Bei gedrückter Umschalttaste blieb die Quelle
jedoch ebenfalls bestehen, weil OpenCommander nur Kopieren anbot.

Der erste Korrekturstand bot Verschieben unabhängig von der
Umschalttaste an. Der Gegencheck zeigte, dass Thunar dadurch auch
mit Strg verschieben konnte. Die geprüfte Änderung auf dem
Entwicklungsbranch bietet die native Verschiebeaktion für lokale
X11-Dateien nur an, wenn Umschalt beim Verlassen des Fensters
gedrückt ist. Der empfangende Dateimanager führt das Verschieben
durch. Cloud- und Archivexporte behalten ihren bestehenden Ablauf.

Am neu gebauten Ubuntu-Paket `fc9cfec0` bestanden vier ausgehende
Gesten. Umschalt verschob einen Ordner und eine gemischte Auswahl.
Strg kopierte dieselben Auswahltypen in getrennten Testordnern
und erhielt die Quelle. Die Zielbytes, leeren Unterordner sowie
die unveränderte Kontroll-Datei wurden geprüft. 23 gezielte
Quelltests und der Paketstart bestanden ebenfalls. Die übrigen
Dateimanager- und Wayland-Kombinationen bleiben im Register offen.
[Paketnachweis](linux-nachweise-2026-12-28/file13-thunar-outward-move.json).

### FILE-13 mit Nautilus unter X11 und Wayland

Nautilus 46.4 erhielt aus Paket `fc9cfec0` in einer privaten
GNOME-Wayland-Sitzung eine lokale Datei bytegleich. Beide
Anwendungen nutzten native Wayland-Oberflächen. XWayland war
deaktiviert. Der Mitschnitt bestätigte den Start des Drags,
die Ablage und den Abruf der Dateiliste durch Nautilus.

Beim getrennten Versuch, dieselbe Funktion mit Umschalt zum
Verschieben zu verwenden, blieb die Quelle unter Wayland erhalten.
Unter X11 trat derselbe Unterschied in zwei isolierten Testprofilen
auf. Nautilus legte in beiden Sitzungen eine bytegleiche Kopie an.
Qt mit Verschieben als Vorgabe, einem reinen Verschiebeangebot und
einem URI-Angebot ohne den optionalen Portaltyp wurde separat
untersucht. Nautilus kopierte auch bei diesen Diagnosevarianten.
Der bestehende Nachweis für Umschalt-Verschieben nach Thunar gilt
für Thunar unter X11. Verschieben nach Nautilus bleibt offen.
[Paketnachweis](linux-nachweise-2026-12-28/file13-nautilus-native-actions.json).

### FILE-13 mit nativem Weg von OpenCommander nach Nautilus

Die Gegenprobe zwischen zwei nativen Nautilus-Fenstern bestätigte
die Umschaltgeste als Verschieben. Im bisherigen Wayland-Mitschnitt
meldete OpenCommander ausschliesslich die Kopieraktion. Die
Korrektur bietet bei einer lokalen Ziehaktion auch Verschieben an,
wenn Umschalt vor dem Start gehalten wird. Nautilus führt den
eigentlichen Dateivorgang aus.

Am Ubuntu-Paket `bcbc28d8` wählte Nautilus unter Wayland bei
Umschalt Verschieben und bei Strg Kopieren. Im ersten Fall war
die Quelle entfernt, im zweiten blieb sie bytegleich vorhanden.
Nautilus las in beiden Fällen die native Dateiliste, und die
Zielbytes stimmten. Beide Apps liefen mit Wayland-Oberflächen
bei deaktiviertem XWayland. Der Paketstart und 23 gezielte
Quelltests bestanden.

Unter X11 zeigte der getrennte XDND-Mitschnitt desselben Pakets
einen Verschiebevorschlag von OpenCommander. Nautilus meldete
Kopieren im Status und in der Abschlussmeldung. Die Datei lag
anschliessend bytegleich an Quelle und Ziel. Dieser Fall sowie
Ordner- und Mehrfachauswahlen unter Wayland bleiben im Register offen.
[Paketnachweis](linux-nachweise-2026-12-28/file13-nautilus-wayland-move.json).

### FILE-13 mit Ordnern und Prozessgrenzen in Nautilus

Paket `bcbc28d8` bestand in einer privaten nativen Wayland-Sitzung
vier zusätzliche Gesten nach Nautilus. Ein Ordner und eine gemischte
Auswahl aus Ordner und Datei liessen sich jeweils kopieren und
verschieben. Leere Unterordner, Struktur und SHA-256 stimmten. Beim
Kopieren blieben die Quellen erhalten. Beim Verschieben verschwanden
die tatsächlich übernommenen Quellen.

Beim ersten gemischten Versuch wurde Umschalt erst nach dem Klick
auf die erste Zeile gehalten. Nautilus erhielt nur den Ordner.
Im erfolgreichen Gegenlauf blieben beide Zeilen markiert, während
auf der zweiten Zeile mit bereits gedrückter Umschalttaste gezogen
wurde. Das ursprüngliche Verhalten dieses anderen Bedienwegs ist
weiter dokumentiert.

Unter X11 verschob die Nautilus-Gegenprobe die Datei zwischen
zwei Fenstern desselben Prozesses. Zwischen zwei getrennten
Nautilus-Prozessen blieb die Quelle bestehen, obwohl der
XDND-Mitschnitt Verschieben als Vorschlag, Status und
Abschlussaktion zeigte. Die Zielkopie war bytegleich. Damit
ist ein bereitstehender Zielfile allein kein Nachweis dafür,
dass ein externer X11-Dateimanager tatsächlich verschoben hat.
Der OpenCommander-X11-Fall bleibt offen.
[Paketnachweis](linux-nachweise-2026-12-28/file13-nautilus-folders-and-x11-control.json).

### REG-CLOUD-19 OneDrive-Download und Abbruch

Beim echten OneDrive-Download über einen privaten FUSE-Mount
zeigte die Karte während der abschliessenden Prüfung schon
100 Prozent. Paket `ebe3dcbe` zeigt 100 Prozent erst, wenn der
Auftrag abgeschlossen ist. Beim Kopieren einer einzelnen Datei
zeigt die Karte bis zur Prüfung 0 von 1.

Bei der 4-MiB-Datei zeigte das Paket unter anderem 2 und 3 MiB.
Beim Ordner mit zwei Dateien zu je 3 MiB zeigte es bei 1 MiB
noch 0 von 2 Dateien. Bei 4 und 5 MiB war die erste Datei
gezählt. Ein separat abgebrochener Download hinterliess keine
Zieldatei. Der nächste Auftrag lief mit korrekter Prüfsumme
durch. Die Quell-IDs und Anbieter-Prüfwerte blieben gleich.
Die erzeugten Testordner wurden entfernt.

Der Test erfasste die Anzeige der Qt-Module aus dem verifizierten
Paket mit einem gedrosselten, echten OneDrive-Download. Fünf
gezielte Quelltests und der Start aus dem extrahierten Paket
bestanden ebenfalls.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-19-onedrive-download.json).

### REG-CLOUD-22 Pausierter OneDrive-Ordnerdownload

Paket `ebe3dcbe` zeigte beim Fortsetzen kurz 100 Prozent, obwohl
die Warteschlange noch den gespeicherten Zwischenstand prüfte.
Paket `df61778d` zeigt den Fortschritt des gesamten Auftrags im
Balken und den Abschluss der Zwischenprüfung separat in den Details.
Fünf gezielte UI-Tests und die Paket-Startprüfung bestanden.

Am lokalen Ziel zeigte ein echter OneDrive-Download beim Pausieren
1 von 2 Dateien, 2’228’224 von 6’422’528 Bytes und 34 Prozent.
Die Historie enthielt zu diesem Zeitpunkt keinen Eintrag.
Nach Fortsetzen hatte derselbe Auftrag 2 von 2 Dateien, 100 Prozent
und genau einen Historieneintrag. Beide SHA-256-Werte am Ziel,
die Anbieter-IDs und die Anbieter-Prüfwerte stimmten.
An einer privaten lokalen SMB2-Testfreigabe zeigte der pausierte
Auftrag 1 von 2 Dateien, 3’276’800 von 6’422’528 Bytes und 50 Prozent.
Derselbe Auftrag schloss mit genau einem Historieneintrag ab.
Die SHA-256-Prüfsummen stimmten auch direkt auf dem SMB-Server.

Beim Fortsetzen las der Kopierauftrag die bereits geprüfte erste
Datei nicht erneut. Für die zweite Datei las er den bereits
geschriebenen 2-MiB-Anfang nochmals über FUSE. Beim SMB2-Ziel
las er den 3-MiB-Anfang zur Prüfung und begann das Schreiben der
zweiten Datei danach nochmals am Dateianfang. Die Messung erfasste
Leseaufrufe am Mount. Die Zahl der HTTP-Anfragen bleibt offen.
[Fehlerbeleg](linux-nachweise-2026-12-28/reg-cloud-22-onedrive-resume-baseline.json) ·
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-22-onedrive-resume.json).

Paket `b13196dd` behält die fertig eingelesene Quelldatei während
des Schreibens in einem privaten temporären Auftragsverzeichnis.
Beim Fortsetzen prüft es die schon geschriebenen Zielbytes gegen
diese Datei. Der vollständige Inhalt muss zum gespeicherten
SHA-256-Wert passen. Nach Abschluss wird die Zwischenkopie entfernt.

Der Nachtest auf das lokale Ziel und die private SMB2-Freigabe
bestätigte jeweils 1 von 2 Dateien bei 34 Prozent während der
Pause, keinen Historieneintrag in der Pause und danach 2 von 2
Dateien bei 100 Prozent mit genau einem Eintrag. Beide
Zielprüfsummen und die Anbieter-IDs stimmten. Beim Fortsetzen
las der Kopierauftrag keine der beiden Dateien über FUSE erneut
und startete keinen zusätzlichen Anbieter-Download per rclone.
21 gezielte Quelltests und die Prüfung des gebauten Pakets bestanden.
REG-CLOUD-22 ist abgeschlossen.
[Nachtest](linux-nachweise-2026-12-28/reg-cloud-22-onedrive-resume.json).

### REG-CLOUD-23 Fortschritt beim Schreiben und Prüfen

Paket `d16f5353` zeigt die empfangenen Anbieterdaten und die
geschriebenen Zieldaten separat. Die Rate erscheint erst nach
einem neuen Zielschreibvorgang und verwendet dessen Bytes und
Schreibzeit. Während der Zwischenprüfung zeigt die Karte die
kopierten und geprüften Bytes getrennt. Die Metadatenprüfung
zählt die geprüften Einträge.

Ein OneDrive-Ordner mit 128 KiB und 6 MiB wurde in einer isolierten
Ubuntu-Sitzung auf ein lokales Ziel und eine private SMB2-Freigabe
kopiert. Download und Zielschreiben wurden unabhängig verzögert.
Nach Pause und Fortsetzen waren 2 MiB Zwischenstand geprüft.
Die Abschlussprüfung zeigte 6’422’528 Bytes und 3 von 3 Einträgen.
Beim Übernehmen des Zielordners standen beide Aufträge auf
99 Prozent und hatten noch keinen Erfolgseintrag. Nach Abschluss
zeigten sie 100 Prozent und jeweils genau einen Erfolgseintrag.
Beide SHA-256-Prüfsummen stimmten auf beiden Zielen, bei SMB
auch direkt auf dem Server. 22 gezielte Tests und die
Paket-Startprüfung bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-23-onedrive-phases.json).

### REG-CLOUD-21 Fortschritt nach einem Prozessabbruch

Paket `3600443a` öffnet durch einen Prozessabbruch unterbrochene
Cloud-Downloads pausiert. Die Auftragskarte bezieht ihre Werte
beim Start aus dem lokalen Journal. Die Verbindung zum Anbieter
wird für den Auftrag erst beim Fortsetzen benötigt.

Beim OneDrive-Ordner war die erste Datei mit 128 KiB bestätigt.
Der erste Prozess endete, während die Karte 2 MiB empfangene
Daten für die zweite Datei zeigte und deren Inhaltsnachweis noch
fehlte. Im zweiten Prozess zeigte die Karte 128 KiB, 1 von 2
Dateien und 3 Prozent. Beim Fortsetzen las die App nur die
zweite Datei erneut. Beide Zielprüfsummen stimmten.

Bei der Einzeldatei endete der erste Prozess nach dem
gespeicherten Inhaltsnachweis und vor dem Schreiben am Ziel.
Der zweite Prozess zeigte 3 MiB, 0 von 1 Dateien und 99 Prozent.
Der Auftrag verwendete beim Fortsetzen die vorhandenen Bytes.
Beide Varianten zeigten nach dem Neustart vor dem Fortsetzen
keinen Anbieteraufruf und hatten nach Abschluss je genau einen
Historieneintrag. Rückgängig entfernte die erzeugten Zielobjekte.
Quell-IDs, Anbieter-Prüfwerte und die lokale Kontrolldatei
blieben erhalten. 15 gezielte Tests und die Paket-Startprüfung
bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-21-onedrive-crash.json).

### REG-CLOUD-24 Dateizähler nach zwei Prozessabbrüchen

Paket `3600443a` bestand mit einem echten OneDrive-Ordner
aus zwei Dateien mit 5 und 7 Bytes. Der erste Testprozess
endete, nachdem der Download der zweiten Datei geprüft war
und die erste Datei am Ziel bestätigt war. Der Neustart zeigte
5 von 12 Bytes und 1 von 2 Dateien im pausierten Auftrag.

Der zweite Testprozess endete nach Bestätigung beider
Zwischenkopien vor der Veröffentlichung. Der nächste Start
zeigte 12 von 12 Bytes, 2 von 2 Dateien und 99 Prozent.
Beide Fortsetzungen verwendeten die vorhandenen Daten. Nach
Veröffentlichung zeigte die Karte 100 Prozent. Je ein
Historieneintrag und Rückgängig waren am lokalen Ziel und an
einer privaten SMB2-Freigabe bestätigt. Die Zielprüfsummen
stimmten, bei SMB auch direkt auf dem Server. Die OneDrive-
Quellen und die unbeteiligten Kontrolldateien blieben erhalten.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-24-onedrive-two-stops.json).

### REG-CLOUD-08 Dropbox-Ordnerdownload mit Neustart und Rückgängig

Paket `3600443a` kopierte einen eigenen Dropbox-Ordner mit
`Unterordner/Grüße.txt`, `Unterordner/Leer` und der leeren
`Empty.txt`. Die beiden Dateinamen, der leere Ordner und beide
SHA-256-Prüfsummen stimmten. Der normale Auftrag zeigte zwei
abgeschlossene Dateien und genau einen Historieneintrag.

Im zweiten Lauf endete der App-Prozess nach dem gespeicherten
Kopierbeleg und vor dem Warteschlangenabschluss. Der Neustart
zeigte denselben Auftrag pausiert. Fortsetzen bestätigte den
vorhandenen Ordner ohne erneuten Inhaltsabruf, zweite Kopie oder
zweiten Historieneintrag. Rückgängig in einem weiteren Prozess
entfernte in beiden Läufen den sichtbaren Zielordner. Die
versteckte lokale Wiederherstellungskopie enthielt dieselben
Bytes und den leeren Unterordner. Dropbox-IDs, Anbieter-Prüfwerte
und lokale Kontrolldateien blieben erhalten.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-08-dropbox-folder-restart.json).

### REG-CLOUD-20 Geprüfter Download und geänderte Zwischenkopie

Der Einzelfall aus REG-CLOUD-21 belegt die Veröffentlichung
nach einem Prozessabbruch ohne erneuten Inhaltsabruf. Zwei
weitere Live-Läufe am selben Paket prüften getrennt eine lokal
geänderte Zwischenkopie und einen ausgetauschten Startordner
derselben gespeicherten OneDrive-Verbindung. Beide Aufträge
meldeten den jeweiligen Konflikt. Das sichtbare Ziel blieb
leer. Die Quelle und die unabhängige lokale Kontrolldatei
blieben erhalten. Der Lauf deckte ein OneDrive-Konto ab.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-20-onedrive-saved-proof.json).

### REG-CLOUD-10 Lokales Ziel, SMB2 und externer Schreibcache

Paket `3600443a` kopierte dieselben Testbytes aus OneDrive auf
ein lokales Laufwerk, eine private SMB2-Freigabe und einen
externen Dropbox-Schreibcache. Die drei Zielprüfsummen stimmten.
Beim lokalen Lauf erschien kein Synchronisierungshinweis.
Beim SMB2-Lauf ersetzte OpenCommander eine vorhandene Datei.
Nach App-Neustart stellte Rückgängig deren ursprüngliche
SHA-256-Prüfsumme wieder her. Beide Prüfungen erfolgten auch
direkt auf dem Samba-Server.

Beim externen Dropbox-Ziel blieb «Synchronisierung unbestätigt»
nach dem Neustart am selben Auftrag sichtbar. Ein unabhängiger
Dropbox-Abruf bestätigte den Inhalt. OpenCommander lehnte das
Verschieben einer separaten Datei über die unbestätigte
Einbindung ab und erhielt ihre OneDrive-ID und ihren Inhalt.
Die Kontrollobjekte blieben erhalten.

Im aktuellen Lauf war die Datei beim Kartenabschluss bereits
am Dropbox-Backend sichtbar. Der frühere Live-Lauf auf
`6a9b2c17` belegt zusätzlich den Kartenabschluss mit Hinweis,
während die Anbieterdatei noch nicht gelistet war, und die
spätere unabhängige Prüfsummenbestätigung.
Sieben gezielte Quelltests bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-10-external-sync.json).

### REG-CLOUD-05 Abbruch bei getrenntem SMB2-Ziel

Paket `1c096a57` speichert den Abbruchwunsch in der Warteschlange.
Wenn das ursprüngliche Ziel fehlt, bleibt der Abbruch ausstehend.
Beim nächsten Fortsetzen prüft OpenCommander das Ziel für die
Bereinigung und startet den Kopiervorgang nicht erneut.

Im Live-Lauf lag ein 2-MiB-Zwischenstand einer OneDrive-Datei
auf einer privaten SMB2-Freigabe. Nach dem Trennen des Ziels
zeigte der Abbruch die Aufforderung, das Ziel wieder zu verbinden.
Nach App-Neustart bestätigte ein Offline-Versuch die unveränderte
Prüfsumme der Teildatei und den ausstehenden Abbruch. Nach
Wiederverbinden desselben Ziels entfernte der Auftrag
ausschliesslich seinen Zwischenstand. Das bestätigte auch die
direkte Prüfung am Samba-Server.

Die OneDrive-ID, ihre Anbieterprüfsumme und die unabhängige
Kontrolldatei am Ziel blieben erhalten. Es erschien weder eine
Endkopie noch ein Historieneintrag. Acht gezielte Tests und
die Paket-Startprüfung bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-05-offline-cancel.json).

### REG-CLOUD-12 Wiederverbindung nach einem Prozessabbruch

Paket `a9cdcd8b` bestand vier Live-Läufe von OneDrive auf
private SMB2-Freigaben. In den Einzeldatei-Läufen endete
der Prozess nach der Veröffentlichung und vor dem
Historieneintrag. Bei getrennter Freigabe blieben
«Fortsetzen» und «Abbrechen» pausiert. Die kompakte Karte
forderte zum Wiederverbinden auf. Der Einhängepfad blieb leer
und die Historie enthielt keinen Erfolgseintrag.

Nach Wiederverbinden bestätigten beide Aktionen die bereits
vorhandene Einzeldatei ohne erneuten Inhaltsabruf. In der
Ordnerprüfung mit «Fortsetzen» blieb beim Start nur die erste
Datei mit 29 Bytes bestätigt. Später wurde nur die zweite Datei
erneut gelesen. Beim Abbruchlauf blieb der bereits veröffentlichte
Ordner vollständig erhalten und wurde ohne erneuten Inhaltsabruf
bestätigt. Der Unicode-Dateiname und der leere Unterordner
stimmten in beiden Ordnerläufen.

Dieselbe Auftrags-ID erhielt in jedem Lauf genau einen
Kopiereintrag. Die Prüfsummen wurden direkt auf dem Samba-Server
bestätigt. Rückgängig in einer weiteren App-Instanz entfernte nur
die lokale SMB-Kopie. OneDrive-Quellen und unabhängige
Kontrolldateien blieben erhalten. Acht gezielte Tests und die
Paket-Startprüfung bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-12-smb-reconnect.json).

### REG-CLOUD-06 Rückgängig bei veraltetem Dropbox-Schreibcache

Paket `a9cdcd8b` kopierte eine eigene Testdatei in einen
externen Dropbox-rclone-Mount mit Schreibcache. Der Auftrag
speicherte den Anbieterbeleg. Ein unabhängiger Dropbox-Client
änderte danach den Inhalt bei unveränderter Objekt-ID.
Der Mount lieferte weiterhin den alten SHA-256-Wert.

Nach dem App-Neustart stoppte Rückgängig mit der Meldung, dass
sich die Zieldatei geändert hatte oder sich nicht prüfen liess.
Ein unabhängiger Abruf bestätigte danach weiterhin den
SHA-256-Wert der neueren Dropbox-Version. Der Historieneintrag,
die lokale Quelle und die Kontrolldatei blieben erhalten.
20 gezielte Tests der Anbieterprüfung für Rückgängig bestanden.
[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-06-stale-dropbox-undo.json).

### REG-CLOUD-07 OneDrive-Namenskonflikt mit identischem Inhalt

Paket `5a68f1d0` verlangt bei einer neuen OneDrive-Kopie den
freien Namen, der beim Einplanen angezeigt wurde. Belegt ihn
ein zweiter Client, meldet die Warteschlange den Konflikt.
Nach dem Veröffentlichen prüft OpenCommander zusätzlich die
Anbieter-ID des eigenen vorbereiteten Objekts. Identische
Dateibytes allein reichen dafür nicht.

Im Live-Lauf legte ein zweiter Client die gleichnamige
Testdatei nach dem Einplanen an. Der Auftrag stoppt vor dem
ersten Schreibzugriff und beim erneuten Versuch. Im zweiten
Lauf simulierte der Adapter einen Namenskonflikt an der
Dateisystemgrenze während der Veröffentlichung. Beide Läufe
erhielten die Anbieter-ID und die SHA-256-Prüfsumme der Datei
des zweiten Clients. Für sie entstanden weder Erfolgseinträge
noch eine Rückgängig-Aktion. Der konfliktfreie Kontroll-Upload
bestätigte seine eigene Anbieter-ID und den Historieneintrag.
21 gezielte Tests und die Paket-Startprüfung bestanden.

Der ergänzende Live-Nachtest bestätigte «Beide behalten» im
Paketdialog. OneDrive führte genau eine zusätzliche Datei mit
Endung (2) und eigener Anbieter-ID. Die Prüfsumme stimmte,
Original und Kontroll-Datei blieben erhalten. Ein erfolgreicher
Historieneintrag dokumentierte die Kopie. Für den Test war ein
privater Mount-Namespace nötig, da der laufende Prozess FUSE
ausserhalb davon nicht einhängen durfte.

Der spätere Live-Lauf am Paket `5a68f1d0` bestätigte eine
Lücke: Beim gewöhnlichen Rename am FUSE-Mount konnte ein
zweiter Client den Namen erst nach der letzten lokalen Prüfung
belegen. Die App ersetzte das Testobjekt und meldete Erfolg.

Paket `6d0554c5` veröffentlicht eine frische Kopie per Graph
anhand der ID und Version des vorbereiteten Objekts. Im Live-Lauf
erzeugte der zweite Client die bytegleiche Datei direkt vor dem
Graph-Aufruf. HTTP 409 und die Wiederholung liessen ID, Bytes
und Kontrolldatei unverändert. Die Warteschlange meldete den
Konflikt ohne Erfolgseintrag oder Rückgängig. Der Lauf mit freiem
Namen bestätigte die veröffentlichte ID, SHA-256, einen
Historieneintrag und den direkt beim Anbieter aufgeräumten
Zwischenstand. Der private FUSE-Mount erhielt eine Cache-
Aktualisierung für die sichtbare Zieldatei.

[Paketnachweis](linux-nachweise-2026-12-28/reg-cloud-07-onedrive-name-conflict.json).
