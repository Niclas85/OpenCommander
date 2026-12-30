# OpenCommander Linux – Cloud-Fortschritt

## 30. Dezember 2026

### [Linux-Abgleich mit macOS Build 732](docs/linux-build732.md)

39 gezielte Prüfungen bestanden, darunter sieben Szenarien in der installierten
App. Zwei Live-Prüfungen sind mangels passender Testmedien blockiert.
Der HTTPS-WebDAV-Dateirestore über FUSE gelang nach Neuladen des Profils.
Anbieteraktionen wurden in Qt simuliert. Die früheren Live-Belege und
der Stand von 179 abgeschlossenen Hauptfällen bleiben getrennt erhalten.

### Linux-Abgleich mit macOS Build 730

Referenz `60d6b076dbd0d9179779c48d7794183bdd106804`. 19 gezielte
Quelltests bestanden, davon 13 Qt-Tests im isolierten Offscreen-Profil,
fünf Kopiertests und ein Test der Speicheranzeige. Keine Änderung am
Abnahmezähler. Kein Paketbau oder Store-Update.

- Qt prüfte das Ablegen im offenen Zielbereich über Zeile, Baum, Pfadleiste
  und Titel, die native Qt-Übergabe an die Pfadleiste, Alt für Listen- und
  Baumordner, Aufklappen, Mehrfachauswahl mit Rückgängig, simulierte
  Cloud-Übergabe mit Rückgängig und geänderte Cloud-Ordneridentität.
  Weitere Qt-Prüfungen betrafen den NTFS-Schalter und die Google-Warnung
  mit abgefangenem Browseraufruf. Beide Texte liegen in 20 Sprachen vor.
- Die Speicheranzeige übernimmt `remaining`, wenn `free` fehlt oder ungültig ist.
  Ein gemeldeter Wert von null bleibt erhalten.
- Lokale Testdateien mit simulierter Laufwerkserkennung belegten den frühen
  Start bei kleinen Dateien von exFAT, die Wiederaufnahme ohne Neuinventur,
  die Ablehnung einer gleich grossen Quelländerung bei identischem Zeitstempel
  sowie die zusätzliche NTFS-Ziellesung mit ein- und ausgeschalteter Option.
- Kein physischer exFAT-/NTFS-Lauf, kein Wayland-Compositor-Test und keine
  Live-Anmeldung. Apple-Notarisierung, Gatekeeper, APFS-Kennzeichnungen und
  der macOS-NTFS-Hilfsdienst sind plattformspezifisch.


OpenCommander `0.3.25rc15` ist als
[GitHub-Vorabversion für Ubuntu 24.04 x86-64](https://github.com/Niclas85/OpenCommander/releases/tag/linux-v0.3.25rc15)
verfügbar. Veröffentlicht wurde das bereits geprüfte Archiv
`OpenCommander-linux-x86_64.tar.gz`. Der auf GitHub angezeigte SHA-256-Wert
`695337c78fb2d7b9c4b3b82026662e576a4e7ca0bd4b400dc40eaee54b8f5d7f`
stimmt mit dem lokalen Archiv überein. Paketquellstand
`a11a700d38ae79444a621c2ceb27ee7bd2edd795`. Der Release-Tag zeigt auf den
späteren Dokumentationsstand `8fa9bfecfb42c615239d866cea5b99f94754e9de`.

Der Google-Livetest mit der OpenCommander-Herausgeberanwendung folgt
nach Googles Freigabe. Geprüft werden die Anmeldung und ihre
Speicherung über einen regulären Neustart der App.

## 29. Dezember 2026

**Ubuntu-Abnahme — 179 abgeschlossene Hauptfälle, 12 Ausnahmen.**
Die 191 Entscheidungen bleiben erhalten. Die Spalte «Ubuntu-Stand 2026-12-24»
ist der Ausgangsstand. Nachtests decken geänderte Funktionen und direkt
betroffene Abläufe ab. Vorhandene gleichwertige Nachweise werden übernommen.
Die separate Regressionsliste mit 300 Einträgen dient dem Abgleich. Der
Google-Drive-Upload mit 37 Dateien erreichte die Veröffentlichungsphase ohne
bestätigten Abschluss. Dieser Lauf wird im aktuellen Prüfumfang nicht wiederholt.

### Stand des Linux-Abgleichs

| Ziel | Vorhandener Nachweis | Offener Punkt |
| --- | --- | --- |
| GitHub-Abgleich | Alle sechs Referenzbranches und acht benannten Commits abgeglichen. Die späteren macOS-Commits bis `cd469e65` ändern nur Release-Videos. | Stand der sechs Referenzbranches entspricht weiterhin dem dokumentierten Abgleich. |
| Cloud-Anmeldung | Direkte Online-Orte, gespeicherte Profile, erneuerte Live-Zugänge bei Google und OneDrive. Getrennte Konten sowie Rückkehr des Schlüsselbunds mit Testprofilen belegt. [Anmeldungsnachweise](docs/linux-paritaet-2026-12-28.md#zwei-konten-nach-neustart-des-schlüsselbunds) | Google prüft den erweiterten Datenzugriff. Ein echter Widerruf am neuen Stand und der vollständige Rechnerneustart sind separat offen. |
| Cloud-Eigenschaften | Alle fünf Anbieter live mit Kontozuordnung und Speicherwerten geprüft. Kontrollierte Teilantworten zeigen fehlende Werte und erhalten bestätigte Werte. [iCloud-Paketnachweis](docs/linux-nachweise-2026-12-28/icloud-properties-partial.json) | pCloud USA wurde mit einer kontrollierten Anbieterantwort geprüft. Der Live-Zugang war pCloud EU. |
| Anbieter-Papierkorb | Alle fünf direkten Online-Orte mit Testdatei, Ordner und Wiederherstellung geprüft. Der iCloud-Browsernachtest stellte beide Testobjekte mit denselben IDs und Prüfsummen wieder her. [Paket- und Browsernachweis](docs/linux-nachweise-2026-12-28/trash-11-icloud-fuse.json) | Native Online-Platzhalter sind für diese Anbieter unter Linux nicht verfügbar. Der separate Dropbox-Uploadtest im synchronisierten Unterordner setzt einen eingerichteten Desktop-Client voraus. |
| Verbindungen und FUSE | SMB/NAS, SFTP, FTP/FTPS und WebDAV mit Paketbelegen. SCP unterstützt einzelne Dateien mit bekanntem Pfad. Native FUSE-Einbindungen sind im privaten Mount-Namespace belegt. Das private Snap bestand den Schlüsselbundtest unter AppArmor über zwei lokale Revisionen. [Verbindungen](docs/linux-paritaet-2026-12-28.md#gespeicherte-sftp--ftp--und-ftps-verbindungen), [Snap-Nachweis](release/linux/snap.md#snap-unter-apparmor-am-29-dezember-2026) | Neue unprivilegierte FUSE-Mounts im strikten Snap und Anmeldung über dessen App-Dialog bleiben offen. SCP-Verzeichnisnavigation und fortsetzbare Transfers laufen über SFTP. |
| Übertragungen und Datenträger | Gemeinsames Limit 1–4 im Paket mit kontrolliertem Cloud-Ziel. Wiederaufnahme live bei OneDrive und SMB. NTFS/exFAT/ext4, USB sowie Drag-and-drop mit Nautilus und Thunar haben getrennte Nachweise. [Transferlimit](docs/linux-paritaet-2026-12-28.md#gemeinsames-limit-für-lokale-und-cloud-übertragungen), [Nautilus](docs/linux-paritaet-2026-12-28.md#file-13-mit-nautilus-unter-x11-und-wayland) | Das ausdrücklich ausgenommene Auswerfen eines Mediums mit zwei Partitionen bleibt ausserhalb des Prüfumfangs. |
| Oberfläche und Hilfe | Deutsche und englische Offline-Hilfe, 20 App-Sprachen und bestehende Online-Hilfe-Einstiege belegt. Die Cloud-Anleitung und die neue OneDrive-Hilfe sind im Entwicklungsbranch gebaut und geprüft. [Online-Hilfe](docs/linux-paritaet-2026-12-28.md#online-anleitung-zu-den-fünf-linux-cloud-diensten) | Der aktualisierte Website-Stand ist noch nicht veröffentlicht. |
| Abnahme und Paket | 179 Hauptfälle abgeschlossen, zwölf ausgenommen. Paket `6d0554c5` startete über den privat installierten Menüeintrag. Die direkt betroffenen OneDrive-Fälle haben Live-Nachweise. [Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-07-onedrive-name-conflict.json) | Die Einzelbelege in beiden Matrizen bleiben an ihren jeweiligen Build gebunden. Veröffentlichung nur nach Freigabe. |

[Lokalisierte Hinweise im Google-Anmeldedialog](docs/linux-paritaet-2026-12-28.md#lokalisierte-hinweise-im-google-anmeldedialog) – Die Standard- und Expertenhinweise sind in allen 20 Oberflächensprachen verfügbar. Der Paketnachtest bestätigte die Bedienbarkeit bei 150 Prozent.

[Thunar und SFTP in Ubuntu-CI](docs/linux-paritaet-2026-12-28.md#thunar-und-sftp-in-ubuntu-ci) – Vorhandene Paketbelege für Thunar und echte SFTP-Übertragungen über FUSE zugeordnet.

[SMB-Wiederanlauf ohne Schreibcache](docs/linux-paritaet-2026-12-28.md#smb-wiederanlauf-ohne-schreibcache) – REG-NAS-25 bestanden. Echter FUSE-Mount in privatem Linux-Namespace, App-Neustart und derselbe abgeschlossene Auftrag mit identischer SHA-256.

[WebDAV-Fehlerhistorie und iCloud-Freigabe](docs/linux-paritaet-2026-12-28.md#webdav-fehlerhistorie-und-icloud-freigabe) – Sechs vorhandene Paketnachweise zu Fehlerhistorie und Apple-Freigabe zugeordnet. Einzelne Dateien von SCP-Servern können über einen bekannten Pfad kopiert werden.

[IPv6 mit Freigabepfad](docs/linux-paritaet-2026-12-28.md#ipv6-mit-freigabepfad) – Im Paket sind Freigabensuche, Einbindung, Dateikopie und Wiederverbinden über echtes SMB auf IPv6-Loopback belegt.

[OneDrive-Kopie nach verlorener Antwort](docs/linux-nachweise-2026-12-28/reg-cloud-07-onedrive-name-conflict.json) – Der gezielte Nachtest mit kontrollierten Anbieterantworten bestand im Quellstand und mit den Qt-Modulen aus Paket `631822ce`. Beim Fortsetzen erkannte die App die bereits veröffentlichte Kopie anhand ihrer Anbieter-ID. Beide vorhandenen Dateien blieben erhalten. Die App räumte den temporären Ordner auf und schrieb genau einen Historieneintrag.

[Cloud-Archivvorschau MEDIA-11](docs/linux-nachweise-2026-12-28/media11-live-cloud-archive.json) – OneDrive, Google Drive, Dropbox, iCloud Drive und pCloud EU im Ubuntu-Paket über echte FUSE-Mounts geprüft. Bildpixel, Schreibschutz, Aufräumen der Vorschaukopien, Einzelextraktion und unveränderte Archivprüfsummen waren bei allen fünf Anbietern bestätigt. Der lokale Test wurde übernommen.

[Cloud-Miniaturen MEDIA-12](docs/linux-nachweise-2026-12-28/media12-dropbox-thumbnail-revision.json) – Dropbox, OneDrive und pCloud EU im aktuellen Ubuntu-Paket über echte FUSE-Mounts geprüft. Beim Scrollen und Ordnerwechsel wurden je zwei Vorschauaufträge abgebrochen. Bei gleichem Namen, gleicher Grösse und gleichem Änderungsdatum erschien die neue Miniatur. Die unveränderte Kontrolldatei blieb im Cache. Im Dropbox-Lauf lud die Historie ihre lokale Miniatur bei belegten Online-Ladeplätzen. Vorhandene Live-Paketbelege decken die Anbieterpfade für iCloud und Google Drive ab. Fehlt bei iCloud eine verlässliche Versionskennung, lädt die App die Miniatur nach einem Listenwechsel erneut.

[Vorschau-Bedienung und Zeitformate](docs/linux-paritaet-2026-12-28.md#vorschau-bedienung-und-zeitformate) – Lokalen Paketnachweis für MEDIA-05 ergänzt. JOB-02 aus vorhandenen Paketbelegen und gezielten aktuellen Prüfungen vollständig zugeordnet.

[START-09 ohne optionale Desktop-Komponenten](docs/linux-paritaet-2026-12-28.md#start-09-ohne-optionale-desktop-komponenten) – Drei vorhandene Paketbelege verifiziert und mit gezielten Nachweisen am neueren Paket abgeglichen.

[Online-Dokumentation und Linux-Paketwege](docs/linux-paritaet-2026-12-28.md#online-dokumentation-und-linux-paketwege) – Die Linux-Seiten im Quellstand verlinken APT und Snap. Das Handbuch erklärt IPv6-Freigaben und den Schlüsselbund für Cloud-Anmeldungen.

[Englisches Offline-Handbuch](docs/linux-paritaet-2026-12-28.md#englisches-offline-handbuch) – Die englische Fassung deckt dieselben 18 Kapitel ab. Sprachwechsel, Suche und Druckausgabe im Ubuntu-Paket bestätigt.

[TRASH-11 mit unabhängiger Übertragung](docs/linux-paritaet-2026-12-28.md#trash-11-mit-unabhängiger-übertragung) – Die Papierkorbaktion mit kontrollierter pCloud-Antwort lief während einer echten lokalen Kopie. Derselbe Kopierauftrag schloss anschliessend mit identischer Prüfsumme ab.

[iCloud-Papierkorb im installierten Linux-Paket](docs/linux-paritaet-2026-12-28.md#icloud-papierkorb-im-installierten-linux-paket) – Zwei Testobjekte per Entf über den echten Online-Ort verschoben und über Apples Schnittstelle wiederhergestellt. Struktur, Prüfsummen und Kontrolle bestätigt.

[Fünf OneDrive-Ordner im installierten Linux-Paket](docs/linux-paritaet-2026-12-28.md#fünf-onedrive-ordner-im-installierten-linux-paket) – Gemeinsame Auswahl in den Anbieter-Papierkorb verschoben und über Microsoft Graph am ursprünglichen Ort wiederhergestellt. IDs und sechs Prüfsummen stimmen.

[Google-Drive-Papierkorb im installierten Linux-Paket](docs/linux-paritaet-2026-12-28.md#google-drive-papierkorb-im-installierten-linux-paket) – Datei und Ordner über echten FUSE-Mount in den Anbieter-Papierkorb verschoben und am ursprünglichen Ort wiederhergestellt. Unveränderte Kontrolle, IDs und drei Inhaltsprüfsummen bestätigt.

[pCloud-EU-Papierkorb im installierten Linux-Paket](docs/linux-paritaet-2026-12-28.md#pcloud-eu-papierkorb-im-installierten-linux-paket) – Datei und Ordner über echten FUSE-Mount in den Anbieter-Papierkorb verschoben. Beide exakten IDs im Browser nachgewiesen und wiederhergestellt. Struktur, IDs und drei Prüfsummen stimmen.

[Dropbox-Papierkorb im installierten Linux-Paket](docs/linux-paritaet-2026-12-28.md#dropbox-papierkorb-im-installierten-linux-paket) – Datei und befüllter Ordner über echtes FUSE verschoben und im Browser wiederhergestellt. Damit sind direkte Papierkorb-Aktion und Rückkehr für alle fünf Anbieter am selben Paket belegt.

[Wiederhergestellte iCloud-Dateien nach App-Neustart](docs/linux-paritaet-2026-12-28.md#wiederhergestellte-icloud-dateien-nach-app-neustart) – Der gespeicherte Tab wurde aus dem flüchtigen Testprofil automatisch erneut eingebunden. Aktualisieren und Neustart bestätigten dieselben drei Prüfsummen.

[Nicht unterstütztes Ziehen](docs/linux-paritaet-2026-12-28.md#rückmeldung-bei-nicht-unterstütztem-ziehen) – Der Dateibereich erklärt abgewiesene Text- und Weblink-Angebote in der gewählten App-Sprache.

[REG-DROP-03](docs/linux-paritaet-2026-12-28.md#ordner-und-datei-gemeinsam-ziehen) – Gemischte Auswahl intern kopiert, verschoben und zurückgenommen. Die vollständigen externen Varianten bleiben offen.

[Gemischte Auswahl mit Nautilus](docs/linux-paritaet-2026-12-28.md#gemischte-auswahl-mit-nautilus) – Unter Ubuntu X11 in beide Richtungen kopiert und nach OpenCommander verschoben. Leerer Unterordner und SHA-256 im Paket geprüft.

[pCloud-Datei und Ordner nach Nautilus](docs/linux-paritaet-2026-12-28.md#pcloud-datei-und-ordner-nach-nautilus) – Live-Export mit echtem FUSE-Mount, leerem Unterordner und unveränderten Quell-IDs bestätigt. Der getrennte Escape-Abbruch liess das Ziel unverändert.

[Trefferpfade bei gleichen Dateinamen](docs/linux-paritaet-2026-12-28.md#trefferpfade-bei-gleichen-dateinamen) – Suchtreffer zeigen den unterscheidenden Ordner in einer eigenen Zeile. Öffnen des gewählten Treffers bei 200 Prozent geprüft.

[REG-NAV-01 bei 200 Prozent](docs/linux-paritaet-2026-12-28.md#ordnerverknüpfung-bei-hoher-skalierung) – Lokaler Unicode-Ordneralias und zweiter Dateibereich im Paket geprüft. Die sichtbare Orte-Scrollleiste war mit der Maus bedienbar.

[pCloud-Konten in zwei Regionen](docs/linux-paritaet-2026-12-28.md#pcloud-konten-in-zwei-regionen) – EU und USA blieben nach dem Öffnen eines neuen App-Fensters getrennt. Eine simulierte Störung des EU-Schlüsselbundzugriffs betraf nur dieses Konto.

[Rückmeldung beim Auswerfen](docs/linux-paritaet-2026-12-28.md#rückmeldung-beim-auswerfen) – Die App nennt nach einer teilweise bestätigten Trennung die weiter eingebundenen Volumes. Qt- und Paketprüfungen mit simuliertem Gerät.

[Cloud-Verbindungsfehler und Vorschau](docs/linux-paritaet-2026-12-28.md#cloud-verbindungsfehler-und-vorschau) – Acht Linux-Fälle anhand vorhandener Paketprotokolle zu Kontoablehnung, Vorschau und Wiederaufnahme bestätigt.

[Cloud-Ordnerbaum und Kontobindung](docs/linux-paritaet-2026-12-28.md#cloud-ordnerbaum-und-kontobindung) – Abgelehnte Anmeldung räumt veraltete Ordner und laufende Anfragen auf. REG-XP-121 ist durch den vorhandenen Paketbeleg bestätigt.

[Gemeinsames Übertragungslimit](docs/linux-paritaet-2026-12-28.md#gemeinsames-limit-für-lokale-und-cloud-übertragungen) – Vier lokale und eine simulierte Cloud-Kopie teilten sich die Einstellungen 1 bis 4. Bytevergleich und Historie im Paket bestätigt.

[Freigabemenü und Abbruch](docs/linux-paritaet-2026-12-28.md#freigabemenü-und-abbruch) – Fünf vorhandene Linux-Nachweise zu Mehrfachauswahl, Freigabeabbruch, Bereinigung und Identitätsprüfung zugeordnet. REG-XP-049 bleibt teilweise offen.

[Externe Datenträger und iCloud](docs/linux-paritaet-2026-12-28.md#externe-datenträger-und-icloud-auf-linux) – Der NTFS-Rundweg mit zweifachem Rückgängig und die Trennung von iCloud-Fotos und iCloud Drive sind belegt. Drei ältere Einträge bleiben aufgrund fehlender Einzelprotokolle teilweise offen.

[REG-XP-157](docs/linux-paritaet-2026-12-28.md#alternativer-browser-bei-der-anmeldung) – Linux bietet registrierte Browser an, wenn der Standardbrowser den laufenden Anmeldelink nicht öffnet.

[REG-XP-156](docs/linux-paritaet-2026-12-28.md#gespeicherte-icloud-sitzung) – Der Verbindungsdialog erkennt eine eindeutig abgelehnte iCloud-Sitzung. Bei einer vorübergehenden Störung kann die Prüfung wiederholt werden.

[Dateisysteme und Vorschauen](docs/linux-paritaet-2026-12-28.md#dateisysteme-und-vorschauen) – Neun vorhandene Ubuntu-Nachweise für exFAT, alternative Anwendungen, Textvorschau und Miniaturen zugeordnet.

[REG-NAS-25](docs/linux-paritaet-2026-12-28.md#geschlossener-schreibzugriff) – Bei einem unerwartet geschlossenen Schreibzugriff prüft Linux die Teilkopie vor einem neuen Versuch erneut. Kontrollierter Pakettest bestanden. Der echte SMB-Nachtest ohne Schreibcache bleibt offen.

[SMB und Abschlussprüfung](docs/linux-paritaet-2026-12-28.md#smb-und-abschlussprüfung) – Fünf Linux-Nachweise für SMB und Übertragungen. Der [spätere Nachtest ohne Schreibcache](docs/linux-paritaet-2026-12-28.md#smb-wiederanlauf-ohne-schreibcache) schloss REG-NAS-25 ab.

[Ordnergrössen und Cloud-Abschlüsse](docs/linux-paritaet-2026-12-28.md#ordnergrössen-und-cloud-abschlüsse) – Sieben frühere Linux-Nachweise für Verknüpfungen, OneDrive-Abschlüsse, iCloud-Miniaturen und Speicherfehler zugeordnet. Für REG-XP-085 sind die beiden NTFS-Paketprotokolle mit je 201 Einträgen wieder verifiziert. Die separate Namensliste ohne Metadaten bleibt offen.

[Ablauf nach dem letzten Versuch](docs/linux-paritaet-2026-12-28.md#ablauf-nach-dem-letzten-versuch) – Veraltete Cloud-Listen verschwinden auch nach Ende der Wiederholungen. [REG-XP-087](docs/linux-paritaet-2026-12-28.md#reg-xp-087) führt vorhandene Dropbox- und FUSE-Belege zusammen.

[Cloud-Freigaben und Dateilisten](docs/linux-paritaet-2026-12-28.md#cloud-freigaben-und-dateilisten) – Sieben vorhandene Ubuntu-Nachweise zugeordnet. Zwei davon enthalten Live-Zugriffe auf Dropbox bzw. Google Drive.

[Profilstart und Warteschlange](docs/linux-paritaet-2026-12-28.md#profilstart-und-warteschlange) – Scheitert das Anlegen der
Sitzungssperre an fehlendem Schreibzugriff, lässt sich der Start im selben
Prozess fortsetzen. [Historiennachweise](docs/linux-paritaet-2026-12-28.md#zeit-und-konflikte-in-der-historie) für Sprache, Uhrzeit und
exFAT-Konflikte aus der Ubuntu-Abnahme übernommen.

[Google Drive vor dem Speichern](docs/linux-paritaet-2026-12-28.md#google-drive-vor-dem-speichern) – Erst die erfolgreiche Dateiliste
bestätigt den neuen Ort. Beim Anfragelimit bleibt die Browserfreigabe im Entwurf.
Kontrollierte Antworten, kein neuer Live-Login.

[Sieben bestehende Regressionsnachweise](docs/linux-paritaet-2026-12-28.md#ftp-onedrive-smb-und-freigaben) aus früheren Ubuntu-Läufen
mit den Sollschritten abgeglichen. Keine neue Anmeldung und kein neuer Live-Lauf.

[PROP-08](docs/linux-paritaet-2026-12-28.md#prop-08) – Fehler in den Eigenschaften nennen den betroffenen Eintrag.
Speicherlimit und allgemeiner Lesehinweis sind in 20 Sprachen verfügbar.
[PROP-01 und REG-XP-027](docs/linux-paritaet-2026-12-28.md#prop-01-und-reg-xp-027) übernehmen vorhandene Dropbox-, SMB- und lokale Belege.
Die historische Abnahme bleibt bei 179 Abschlüssen und 12 Ausnahmen.

[REG-DROP-06](docs/linux-paritaet-2026-12-28.md#reg-drop-06) – Eine langsame Prüfung des lokalen Zielordners
lässt sich bei einem Cloud-Drop abbrechen. Nach der Wiederholung bleibt genau
eine Kopie, die auch nach einem Neustart rückgängig gemacht werden kann.

[Ortssuche beim Aktualisieren](docs/linux-paritaet-2026-12-28.md#ortssuche-beim-aktualisieren) – PROP-07 behält den Filter bei einem Namenswechsel.
Für REG-NAS-20 wurde der bestehende Ubuntu-Nachweis übernommen.

[Papierkorb auf kleinen Bildschirmen](docs/linux-paritaet-2026-12-28.md#papierkorb-auf-kleinen-bildschirmen) – Die Bestätigung
mit langen Namen lässt sich scrollen. Beide Aktionen blieben bei sechs
Anzeigeprofilen sichtbar. PROP-06 mit den vorhandenen Paketbelegen
ergänzt. Die ausstehenden Live-Kriterien von TRASH-11 bleiben offen.

[Tastaturfokus und aktive Dateiliste](docs/linux-paritaet-2026-12-28.md#tastaturfokus-und-aktive-dateiliste) – PROP-05 ergänzt.
Entf in Text, Dateiliste, Orten und abgeschlossener Karte geprüft.
F5 und Kopieren im Kontextmenü lieferten je eine bytegleiche Kopie.
Frühere SMB- und Cloud-Prüfungen sind getrennt aufgeführt.

[Eigenschaften nach einem Dateiwechsel](docs/linux-paritaet-2026-12-28.md#eigenschaften-nach-einem-dateiwechsel) – REG-XP-098
im lokalen Ersatzweg ohne GIO korrigiert. PROP-02 mit früheren SMB-Belegen
und aktuellen Dialogprüfungen abgedeckt. REG-NAS-06, REG-XP-056 und
REG-XP-057 in der Zusatzliste eingeordnet.

[Verspätete Antwort und Ordnerwechsel](docs/linux-paritaet-2026-12-28.md#verspätete-antwort-und-ordnerwechsel) – REG-CLOUD-38
mit sichtbarer Dateiliste ergänzt. PROP-03 im Versionsvergleich mit
gleichwertigen Nachweisen abgeschlossen. Der historische Stand bleibt
179 von 191. Der Paketnachtest mit Volume und Verknüpfung schliesst REG-PROP-01 ab.

[Ordnergrösse in der gewählten Sprache](docs/linux-paritaet-2026-12-28.md#ordnergrösse-in-der-gewählten-sprache) – 18 weitere
Sprachen für Berechnung und Ergebnisse. Frühere Dropbox-, SMB- und
Bildschirmbelege für PROP-03 übernommen. Der historische Stand bleibt gleich.

[Erneuerung vor der Anmeldeaufforderung](docs/linux-paritaet-2026-12-28.md#erneuerung-vor-der-anmeldeaufforderung) – Dropbox,
Google Drive und OneDrive im Statusdialog mit kontrollierten Antworten
geprüft. Beim Widerruf verwirft die App die gespeicherten Ordnerlisten
der betroffenen Sitzung. Der Live-Widerruf am neuen Stand bleibt offen.

[Unterbrochene Sitzungsspeicherung](docs/linux-paritaet-2026-12-28.md#unterbrochene-sitzungsspeicherung) – Der Timer und die
Abschlussprüfung speichern unabhängige Profile parallel. Drei Prozesse
bestätigten die Wiederherstellung zweier Testzugänge im selben Linux-Login.
Die Kontobestätigung in REG-AUTH-04 bleibt offen.

[Gleichzeitiger Schlüsselbundzugriff](docs/linux-paritaet-2026-12-28.md#gleichzeitiger-schlüsselbundzugriff) – Eine blockierte
Schlüsselbundanfrage hielt die Statusprüfung anderer Konten auf. Die App
sperrt jetzt nur den betroffenen Sitzungspfad. Zwei neue automatisierte
Tests und die Prüfung der eingebetteten Module mit privatem
GNOME-Schlüsselbund bestanden.

[Netzpfade und Fortschritt bei SMB](docs/linux-paritaet-2026-12-28.md#netzpfade-und-fortschritt-bei-smb) – Verspätete Antworten,
gespeicherte Pfade und Wiederaufnahme mit 14 geprüften Dateien belegt.
Bei der Prüfung eines Anbieterziels zeigt die Karte erst nach Abschluss
100 Prozent. Der Nachtest am echten SMB-Ziel bleibt separat offen.

[Zwischenablage und Vorschaugrenze](docs/linux-paritaet-2026-12-28.md#zwischenablage-und-vorschaugrenze) – FILE-05 durch unabhängige
Anbieterprotokolle ergänzt. REG-NAS-19 durch fünf Ubuntu-Paketläufe belegt.
REG-OPEN-02 korrigiert und mit Text und Video geprüft. Die Grössenmeldung
ist in allen 20 Sprachen vorhanden.

[Pfadeingabe und externes Öffnen](docs/linux-paritaet-2026-12-28.md#pfadeingabe-und-externes-öffnen)
– Die angezeigte iCloud-Version wird auch beim Lesen geprüft. Vier neue
Tests und ein Live-Abruf über Enter mit eingebetteten Paketmodulen bestanden.
NAV-05 und FILE-10 sind belegt. Ergänzende Nachweise für FILE-05 siehe oben.

[Orte und Dienstsymbole](docs/linux-paritaet-2026-12-28.md#orte-und-dienstsymbole)
– pCloud, WebDAV und FTPS sind jetzt optisch unterscheidbar. Die installierte
Linux-App zeigte alle sechs geprüften Beschriftungen in Hell und Dunkel.
Fünf Orte-Fälle sind über bestehende Nachweise zugeordnet.

[Auftragskarten und Seitennavigation](docs/linux-paritaet-2026-12-28.md#auftragskarten-und-seitennavigation) – JOB-10, JOB-11,
JOB-14 und JOB-15 aus sieben vorhandenen Berichten übernommen. REG-QUEUE-01
ist durch einen neuen gemischten Qt-Test belegt. Der historische Zähler bleibt gleich.
Von sechs abgeglichenen Branches änderte sich nur mac-linux-parity. Weitere
217 Videodateien bis `cd469e65` betreffen keine Programmfunktion.

[iCloud-Dateiliste](docs/linux-paritaet-2026-12-28.md#trash-11-icloud-dateiliste) – Fünf neue Prüfungen zur Versionsbindung bestanden. Historische Abnahme unverändert. [Paketprüfung](docs/linux-paritaet-2026-12-28.md#trash-11-paket-be63d3ab) mit drei echten iCloud-Objekten bis zur Bestätigung erfolgreich. Die Mount-Erkennung war simuliert.

[iCloud-Versionsprüfung](docs/linux-paritaet-2026-12-28.md#trash-11-versionsprüfung-bei-icloud)
– Der Papierkorbauftrag verwendet die geprüfte Apple-Version. Sieben gezielte
Tests bestanden. Im neuen Live-Lauf wurden Datei und befüllter Ordner
bestätigt. Nach der Wiederherstellung stimmten alle vier Identitäten und
drei Dateiinhalte.

[TRASH-11 iCloud](docs/linux-paritaet-2026-12-28.md#trash-11-icloud-wiederherstellung-über-apple)
– Im neuen Live-Lauf bestätigte Apple die Wiederherstellung beider Objekte.
Alle vier Objekt-IDs und drei Dateiinhalte stimmten. Damit liegen für alle
fünf Anbieter Live-Belege für die Rückkehr der Testdaten vor. Bei iCloud
erfolgte die Rückkehr über einen Prüfhelfer mit bestehender Sitzung. Der
Browserweg und die ältere iCloud-Auswahl bleiben offen.

[iCloud-Speicher](docs/linux-paritaet-2026-12-28.md#icloud-speicher-im-installierten-linux-paket)
– Gesamt, belegt und frei im installierten Paket live mit der Apple-Antwort
abgeglichen. Alle drei Werte stimmten. Bei den anderen vier Anbietern
lagen diese Belege bereits vor. Kein neuer Hauptfall.

[FUSE-Diagnose](docs/linux-paritaet-2026-12-28.md#fuse-sperre-beim-öffnen-eines-gespeicherten-ftp-orts)
– Beim Öffnen eines gespeicherten FTP-Orts erkannte das korrigierte Paket
die lokale Mount-Sperre auch bei fehlender Detailmeldung von rclone.
Der Zugriff über FUSE auf Live-Anbieter bleibt separat offen.

[TRASH-11](docs/linux-paritaet-2026-12-28.md#trash-11-kontenauswahl-aus-dem-sync-ordner)
– Beim Wechsel aus dem Sync-Ordner zeigt „Verbindungen öffnen“ die zum
Anbieter passenden Konten. Die installierte App wurde mit einem eigenen
Testordner und zwei synthetischen Dropbox-Profilen geprüft.

[Speichern nach einer Unterbrechung](docs/linux-paritaet-2026-12-28.md#anmeldung-nach-rückkehr-des-schlüsselbunds-speichern)
– Der Assistent unterscheidet die bestätigte Anmeldung vom noch ausstehenden
Speichern. Neuer Hinweis und Schaltfläche wechseln mit der Sprache.

[AUTH-07 und AUTH-12](docs/linux-paritaet-2026-12-28.md#zwei-konten-nach-neustart-des-schlüsselbunds)
– Das installierte Paket ordnete zwei synthetische Konten nach einem Neustart
des privaten GNOME-Schlüsselbunds korrekt zu. Die Reparatur prüfte nur das
vorübergehend nicht verfügbare Konto. Der Rechner blieb eingeschaltet.

[Anbietersuche und Schlüsselbund](docs/linux-paritaet-2026-12-28.md#29-dezember--anbietersuche-und-ungespeicherte-anmeldungen)
– Fünf Anbieter im Einrichtungsbereich, gespeicherte Konten darunter.
Der Pakettest mit simuliertem Dropbox-Backend ist separat ausgewiesen.

[Fortgeführte Ubuntu-Abnahme](docs/linux-paritaet-2026-12-28.md#fortgeführte-ubuntu-abnahme)
ordnet 14 frühere Blockierungen den bereits vorhandenen Belegen und
Ausnahmen zu. Gezielte neue Prüfung des iCloud-Anmeldedialogs und
Korrektur der Synchronisierung im OneDrive-Vorschautest.

[Drive und Dropbox Paper](docs/linux-paritaet-2026-12-28.md#drive-und-dropbox-paper)
belegt CLOUD-13 bis CLOUD-23 sowie REG-GDOC-02, -03, -07 und -08.
Für REG-GDOC-06 bestanden zwei neue Prozessprüfungen mit Adapter.

[Historie und Prozessabbruch](docs/linux-paritaet-2026-12-28.md#historie-und-prozessabbruch)
ergänzt TRASH-06, -07 und -09 sowie REG-HISTORY-04 bis -06. Die neuen
lokalen Tests liefen am Paketquellstand. Die Cloud-Identitätsprüfungen
stammen aus früheren Ubuntu-Paketläufen.

[Suche und Ordnervergleich](docs/linux-paritaet-2026-12-28.md#suche-und-ordnervergleich)
belegt TOOLS-01 und TOOLS-04 einschliesslich Google-Dokument und
WebDAV-FUSE-Nachprüfung. TOOLS-02 bleibt teilweise belegt.

[Umbenennen und Rückgängig](docs/linux-paritaet-2026-12-28.md#umbenennen-und-rückgängig)
belegt TOOLS-05, TOOLS-06 und TOOLS-08. TOOLS-07 und FILE-17 bleiben
teilweise offen. Der historische Ubuntu-Stand bleibt separat erhalten.

[Anmeldung und Laufwerkswahl](docs/linux-paritaet-2026-12-28.md#anmeldung-und-laufwerkswahl)
ergänzt die früheren Browser-, Geräte- und Neustartnachweise. Die
OneDrive-Auswahl bleibt auch bei technischen Bibliotheken erhalten.
Microsoft-Anmeldecode und abgelehnte App-Registrierung haben jetzt
getrennte Hinweise. Die Prüfung im Paket nutzte einen lokalen Adapter.
AUTH-07 und CLOUD-05 sind teilweise belegt.

[Listen und Wiederholung](docs/linux-paritaet-2026-12-28.md#cloud-listen-und-wiederholung)
deckt CLOUD-01, -02, -04, -06 und -07 ab. Die Paketbelege für fünf Anbieter
stammen aus früheren Ubuntu-Läufen. Neu ist der pCloud-EU-Quelltest mit
lokalen HTTP-503-Antworten, gemeinsam gemessenen Abständen und Navigation.
Das aktuelle System hat keine eingebundenen rclone-Orte für den getrennten
Live-Verschiebetest REG-QUEUE-08.

[REG-QUEUE-08](docs/linux-paritaet-2026-12-28.md#ersetzende-cloud-verschiebung)
bleibt ein Teilnachweis. Bei einer ersetzenden Verschiebung zwischen Drive und
Dropbox behält Linux beide Originale für Rückgängig. Die Paketprüfung nutzt
simulierte Anbieter. Die echten Anbieter-IDs sind in beiden Richtungen offen.

[Serverdialog und Verbindungen](docs/linux-paritaet-2026-12-28.md#serverdialog-und-verbindungen-29-12)
umfasst zwölf neu abgeglichene Fälle mit früheren Paketbelegen.
WebDAV verhindert jetzt doppelte Zugänge auch beim Bearbeiten und bei
mehreren gleichwertigen Einträgen. Fehlende Servereinstellungen lassen
die gespeicherten Profile erhalten. Die Korrektur ist durch zehn Qt-Fälle
und einen isolierten Paketdialog mit synthetischen Einträgen geprüft.

[FILE-07, FILE-15, FILE-16 und zwei OneDrive-Regressionen](docs/linux-paritaet-2026-12-28.md#cloud-dateien-und-konflikte-29-12)
sind anhand von Paketbelegen und vier ergänzenden Qt-Fällen abgeglichen.
Alle fünf Dienste bestätigten leere Dateien und Ordner sowie Rückgängig.
Die iCloud-Unterbrechungen sind mit kontrollierten Anbieterantworten
abgedeckt. Die Apple-Webwiederherstellung für TRASH-11 bleibt separat offen.

Beim erneuten Abruf aller sechs Branches änderte sich nur
`codex/mac-linux-parity`. Auf `d35b7f20` mit fünf Werbevideos folgte
`1116739ff87d189e373a938438d19559a04a46d5` mit 96 Änderungen für
macOS-Videos, Untertitel und Webplayer. Alle 101 geänderten Dateien seit
`28cd1e40` liegen unter `release/video/`. Der Linux-Abgleich bleibt gültig.
Keine Übernahme von Werbematerial, keine Änderung der öffentlichen Website.

[REG-QUEUE-06](docs/linux-paritaet-2026-12-28.md#reg-queue-06-alle-fortsetzen)
ist korrigiert. «Alle fortsetzen» bewahrt frühere Fehler, wenn die
Cloud-Verbindung fehlt. Der Pakettest verwendete ein privates Journal.
Der gemischte Qt-Test bestätigte den Abschluss der gültigen Übertragung.
Acht weitere Hauptfälle sind durch [bestehende Übertragungsbelege](docs/linux-paritaet-2026-12-28.md#warteschlange-und-wiederaufnahme-29-12)
abgedeckt. Der [Navigationsabgleich](docs/linux-paritaet-2026-12-28.md#navigation-und-dateilisten-29-12)
ergänzt JOB-12 und deckt NAV-09, NAV-11, NAV-12 und NAV-13 ab.
Die Belege umfassen direktes Google Drive und Dropbox sowie private
WebDAV- und SFTP-Testorte.

[TRASH-02, TRASH-03 und TRASH-10](docs/linux-paritaet-2026-12-28.md#papierkorb-abgleich-29-12)
sind mit gleichwertigen Belegen abgedeckt. Die Paketprotokolle belegen
Dropbox-Aktualisierung und Wiederherstellung, den Umgang mit alten Listen
und den Erhalt der Originale bei WebDAV-Ausfall und FTPS-Schreibsperre.
Der historische Zähler bleibt unverändert.

[FILE-12 und DEVICE-06](docs/linux-paritaet-2026-12-28.md#file-12-und-device-06-mit-samba)
sind mit kombinierten Nachweisen abgedeckt. Die D1-Manifeste der vier
Cloud-Kopien über Samba/GVFS stimmen überein. Vier neue lokale Tests prüfen
die Warnung bei fehlendem fsync und den blockierten Auftrag bei echten
Schreibfehlern nach erneutem Öffnen. Das physische NAS war bei der aktuellen
Prüfung nicht erreichbar.

[Snap unter AppArmor](release/linux/snap.md#snap-unter-apparmor-am-29-dezember-2026)
bestand auf Ubuntu 24.04 den Start und die GUI-Kopie in zwei lokalen Revisionen.
Die Paketbrücke las nach dem Wechsel beide synthetischen Schlüsselbundeinträge
für Cloud und Server wieder aus. Die Store-Version blieb unverändert.

[SERVER-07](docs/linux-paritaet-2026-12-28.md#server-07-und-die-ftp-warnung)
ist mit FTP und [explizitem FTPS](docs/linux-paritaet-2026-12-28.md#explizites-ftps-über-fuse)
über FUSE belegt. Beide Paketläufe bestätigten Upload und Download per SHA-256.
Der ergänzende Linux-Test prüfte die Ablehnung von falscher CA, Servername,
Anmeldung und geänderter CA-Datei.
Der neue Warnhinweis erklärt in 20 Sprachen, welche Daten FTP ohne
Verschlüsselung überträgt. Die [historischen Ergebnisse](docs/linux-paritaet-2026-12-28.md#abgleich-der-register-am-29-dezember)
sind in beiden Falllisten getrennt vom laufenden Nachtest sichtbar.

[AUTH-10 mit echtem FUSE-Mount](docs/linux-paritaet-2026-12-28.md#auth-10-mit-echter-sftp-freigabe-über-fuse)
bestand nach Korrektur der Gerätekennung auf 831faf13. Das Ubuntu-Paket
verweigerte die Trennung bei geöffneter Datei, trennte im Leerlauf und
öffnete den SFTP-Startordner ohne erneute Anmeldung. Der pausierte Auftrag
ist durch den ergänzenden Qt-Test belegt. Die getrennten Statusmeldungen
mehrerer Konten sind im selben Bericht unter «Unabhängige Verbindungszustände»
dokumentiert.

[TRASH-11 im Browser](docs/linux-paritaet-2026-12-28.md#live-wiederherstellung-am-29-dezember-2026)
ist für Dropbox, Google Drive, OneDrive und pCloud EU mit wiederhergestellter
Datei, Ordnerinhalt und unveränderter Kontrolle belegt. Beide OneDrive-Serien
mit je fünf Ordnern sind wieder vorhanden. iCloud verlangt im Browser eine
Anmeldung. Die App-Verbindung konnte die Kontrolle weiterhin lesen.

**Schlüsselbund** – Die bestätigte Anmeldung bleibt bei Speicherproblemen
bis zum erneuten Speichern oder bewussten Verwerfen im Dialog erhalten.
[Vier neue Varianten und isolierter Paketnachweis](docs/linux-paritaet-2026-12-28.md).
Keine neue Anbieter-Liveprüfung.


## Linux-Abgleich vom 28. Dezember 2026

[TRASH-11 nach der Wiederherstellung](docs/linux-paritaet-2026-12-28.md#trash-11-nach-wiederherstellung-mit-unveränderter-anbieter-id)
auf 1ace7aae. Nach bestätigtem Verschwinden zeigt die nächste Aktualisierung
auch wiederhergestellte Objekte mit unveränderter ID. 15 X11-Prüfungen mit
simulierten Anbieterantworten bestanden. Der Browsernachweis folgt separat im Nachtrag vom 29. Dezember.

[NAV-10](docs/linux-paritaet-2026-12-28.md#nav-10-und-reg-nav-04-bei-ausgeblendeten-schaltflächen) auf b3fc31ca. Nach Abbruch oder Wiederholung bleibt die aktive Seite erhalten. Der installierte französische Dialog öffnete den nächsten Ordner auf der richtigen Seite. Die verzögerte Antwort wurde im Qt-Test geprüft.

[48 Paketbeobachtungen auf e1910b1b](docs/linux-nachweise-2026-12-28/e1910b1b.json)
aus vier anhand ihrer Prüfsummen bestätigten Ubuntu-Artefakten. Die Einzelprüfungen
überschneiden sich mit bestehenden Nachweisen. Der historische Zähler bleibt erhalten.
START-03 und START-04 bestanden anschliessend mit Thunar und gezielter
Schliessanforderung auf [4a29dcf3](https://github.com/Niclas85/OpenCommander/actions/runs/52364374688/artifacts/18078639973).

[Kontowechsel im Dialog](docs/linux-paritaet-2026-12-28.md#auth-08-beim-wechsel-zwischen-zwei-konten)
auf f56d0844 mit je zwei synthetischen Drive- und WebDAV-Einträgen im
installierten Paket bestanden. Auf 4a29dcf3 blieb nach Entfernen der
Verknüpfung eine erneuerte Testsitzung im privaten GNOME-Schlüsselbund
erhalten. [AUTH-08 mit OneDrive](docs/linux-paritaet-2026-12-28.md#auth-08-mit-onedrive-am-29-dezember)
ist zusammen mit den früheren Teilprüfungen bestanden. Das Entfernen der
privaten Verknüpfung erhielt Datei-ID, SHA-256 und ursprüngliche Konfiguration.

[AUTH-08](docs/linux-paritaet-2026-12-28.md#auth-08-mit-zwei-gespeicherten-verknüpfungen)
mit zwei synthetischen Einträgen im installierten Paket geprüft. Die
Konfiguration blieb beim Entfernen einer Verknüpfung bytegleich. Der
[START-03-Nachtest](docs/linux-nachweise-2026-12-28/start-03.json) bestand
im privaten Ubuntu-Profil mit Nautilus als vorheriger Zuordnung.
Der Linux-Job zu 66bed35b bestand mit 1926 automatisierten Tests.

[SAFE-09 im Paket e0a2019e](docs/linux-paritaet-2026-12-28.md#safe-09-im-installierten-paket)
bestanden. Die Online-Hilfe berücksichtigt alle 20 Sprachen. Druckvorschau,
lokales Kapitel im Browser und Dateiarbeit bei offenem Handbuch sind belegt.
Der historische Zähler bleibt unverändert.

[AUTH-09 im installierten Paket](docs/linux-paritaet-2026-12-28.md#auth-09-und-reg-auth-03-im-google-dialog)
erhält beim Wechsel der Google-Anwendung die bestehende Beschränkung
drive.file. Das Paket wurde mit synthetischen Paaren und lokalem Testadapter
geprüft. Der Live-Wechsel mit zwei eigenen Registrierungen bleibt offen.

[Google Drive und OneDrive](docs/linux-paritaet-2026-12-28.md#live-erneuerung-für-google-drive-und-onedrive)
erneuerten im installierten Paket zu 98a31a2e tatsächlich abgelaufene
Zugänge. Nach Entfernen der Sitzungskopien waren beide QA-Ordner mit
den erneuerten Anmeldungen aus dem GNOME-Schlüsselbund wieder aktiv.

[Speichern beim Beenden](docs/linux-paritaet-2026-12-28.md#auth-07-und-auth-12-beim-beenden)
ist im privaten Paket zu 98a31a2e mit GNOME-Schlüsselbund belegt.
Eine vorübergehend leere Sitzungsdatei liess sich vor dem Beenden erneut
speichern. Der Test nutzte synthetische Daten. Der Rechnerneustart bleibt offen.

[TRASH-11 bei mehreren Online-Orten](docs/linux-paritaet-2026-12-28.md#trash-11-mit-mehreren-online-orten)
zeigt den Ort der Löschung auch nach einer Umbenennung. Der Paketnachweis
enthält zwei synthetische iCloud-Orte und zwei Bildschirmaufnahmen. Die
Anmeldung im Browser und die Live-Wiederherstellung sind separat offen.

[AUTH-07 und FUSE-Einrichtung](docs/linux-paritaet-2026-12-28.md#fuse-einrichtung-und-erneuter-verbindungsversuch)
haben neue Teilnachweise im Paket und mit simulierter Anmeldung. Die
Paketverwaltung öffnet sich nur auf ausdrücklichen Wunsch. START-03 mit
Thunar und SERVER-01 auf dem Ubuntu-Runner sind für e4e38486 belegt.

[TRASH-11 im Paket zu baa5e051](docs/linux-paritaet-2026-12-28.md#ausstehende-bestätigungen-und-ordnerstandard)
zeigt ausstehende Bestätigungen in der Historie. Die pCloud-Adresse erreichte
den lokalen Testempfänger. Die Live-Wiederherstellung bleibt offen.

Der [Paketnachtest mit individuellen Sync-Ordnern](docs/linux-paritaet-2026-12-28.md#lokales-ersetzen-und-sync-ordner)
bestätigt im Build `3dc000e4` die Zuordnung anhand synthetischer Konfigurationen
von Dropbox und OneDrive. Beide Dialoge boten die Website des Dienstes und
die Verbindungsverwaltung an. Keine echte Sync-Löschung oder Freigabe.

[AUTH-07 und AUTH-12](docs/linux-paritaet-2026-12-28.md#auth-07-und-auth-12-im-installierten-linux-paket)
haben neue Live-Teilnachweise. Das installierte Paket zu `33153c26` stellte
nach dem Beenden und Entfernen der temporären Sitzungsdateien beim nächsten
Start alle fünf QA-Anmeldungen aus dem separaten GNOME-Schlüsselbund wieder
her. Der Dialog meldete alle fünf Startordner als aktiv.

Das private Debian-Testpaket auf amd64 speicherte bei zwei regulären
Programmenden die jeweils aktuellen Sitzungen zweier synthetischer
Google-Konten getrennt im GNOME-Schlüsselbund. Den Testaufbau und seine
Grenzen beschreibt der [Paketnachweis](docs/linux-paritaet-2026-12-28.md#debian-paket-und-schlüsselbund).

**Nachtrag:** Der [aktuelle Prüfbericht](docs/linux-paritaet-2026-12-28.md)
enthält die Live-Aktionen aller fünf Anbieter, den OneDrive-Fünfernachtest,
den erfolgreichen FILE-11-Nachtest und die NTFS- und exFAT-Abbilder.
Die bestätigten Kontoabfragen stammen aus den bestehenden QA-Profilen.
Das Standardprofil blieb unverändert. TRASH-11 bleibt bis zum Nachweis
von Anbieter-Papierkorb und Wiederherstellung offen.

Der [direkte Anbieternachweis](docs/linux-paritaet-2026-12-28.md#direkte-anbieternachweise-für-trash-11)
bestätigt für Google Drive die Papierkorbmarkierung samt Unterdatei und
SHA-256 sowie für Dropbox die zwei gelöschten QA-Pfade. Die Wiederherstellung
und der Browsernachweis folgten am nächsten Tag.

Im privaten amd64-Paket zum Quellstand `e11d77c4` zeigten alle fünf
Online-Orte über das Kontextmenü den Kontonamen und den aktiven Status.
Vier Anbieter meldeten Gesamt-, Frei- und Belegtspeicher. Bei iCloud zeigte
die App für alle drei Felder die fehlende Anbieterangabe an.

Grundlage ist der Linux-Entwicklungsstand `4419b34f`. Der historische
[Abnahmestand](docs/linux-abnahme-2026-12-24.md) umfasst 179 Fälle im
vereinbarten Umfang mit zwölf Ausnahmen. Die folgenden Nachweise ergänzen
die Register mit 191 Fällen und 300 Regressionen.

| Bereich | Ergebnis | Beleg |
| --- | --- | --- |
| FUSE auf Ubuntu | Drei Quelltests bestanden | [Wiederaufnahme ohne Append und ausstehender Cache-Upload](https://github.com/Niclas85/OpenCommander/actions/runs/52332138419/job/161853670824). Der Vorschautest scheiterte zunächst an fehlendem libpulse0. [Einzelnachtest mit Vorschau, Kopie und Papierkorb](https://github.com/Niclas85/OpenCommander/actions/runs/52332359702/job/161854417102) bestanden. |
| FUSE auf dem lokalen Rechner | Blockiert | /dev/fuse lässt sich öffnen. fusermount3 meldet beim Einhängen eines temporären lokalen Alias „Operation not permitted“. |
| Installiertes amd64-Paket | Kurztest bestanden | Ubuntu APT 0.3.25~rc15-1~ubuntu24.04.1, Xvfb mit xcb, isoliertes Profil, Kopie, Umbenennen, SHA-256, JPEG, Archive, Wiederaufnahme und Handbuch. Dieses Paket stammt aus dem bisherigen Stand. |
| Online-Orte | GUI-Teilnachweis | Fünf simulierte Anbieter, Verwerfen einer verspäteten Antwort nach Profilentfernung, kompakte Anmeldeformulare und lokalisierte Aktionen im isolierten X11-Desktop. |
| Live-Konten | Fünf Anbieter mit eigenen Testdaten geprüft | Für alle fünf sind Kontozuordnung, Speicherwerte und die Papierkorbaktion im Prüfbericht belegt. Der iCloud-Nachtest ergab Gesamt, Belegt und Frei. Wiederherstellung im Browser für Dropbox, Google Drive, OneDrive und pCloud EU. iCloud über Apples Schnittstelle bestätigt. Der Browser verlangt weiterhin Anmeldung. |

Beim erneuten Vergleich der sechs GitHub-Branches rückte nur
`codex/mac-linux-parity` auf `cd469e65` vor. Die drei zusätzlichen Commits
`d35b7f20`, `1116739f` und `cd469e65` ändern ausschliesslich
`release/video/`. Sie enthalten keinen neuen Linux-, macOS- oder
Windows-Anwendungscode zum Übernehmen.

Vorherige Vergleichsstände sind linux-macos-parity `8c6e8636`,
linux-desktop `b70467e2`, macos-google-drive-trash `c6627c54`,
mac-linux-parity `28cd1e40`, windows-cloud-connection-ux `1f01180e`
und windows-cloud-ux-mac-handoff `d37937f7`. Die weiteren Bezugspunkte
`b69d3b72`, `204780ba`, `a3977b11` und `95c069ae` betreffen
Sync-Papierkorb, Anmeldung, WebDAV und Transferkoordination.

### Nachtest von Kopie und Verbindungen

* REG-QUEUE-08, [Abschlusskarte nach Neustart](docs/linux-paritaet-2026-12-28.md#abschlusskarte-nach-neustart). Nach bestätigter Historie und abgeschlossener Bereinigung bleiben die endgültigen Zähler separat gespeichert. Bei spätem Abbruch zeigte das Paket mit simuliertem Drive-Ziel 1/1. Der Live-Verschiebefall bleibt offen.

* Zehn lokale SFTP- und FUSE-Fehlerprüfungen bestanden. Die App unterscheidet fehlende Hilfsprogramme, ein fehlendes Gerät und verweigerte lokale Rechte. Die drei Hinweise stehen in 20 Sprachen zur Verfügung.
* Vier lokale Kopiervarianten mit je 40 Dateien und je 2 KiB bestanden. Vor Abschluss der Inventur wurde eine anonyme Zieldatei mit Daten nachgewiesen. Ihre Inode-Nummer blieb bis zur Veröffentlichung erhalten. Abbruch, geänderte Quelle und fehlende Unterstützung für anonyme Dateien wurden getrennt geprüft. Der zusätzliche Test mit simuliertem Schreibfehler und Wiederaufnahme bestand nach Eingrenzung der Vorabkopie auf grössere Ordner.
* Bei der ersten Inventur eines oder mehrerer lokaler Ordner auf geeigneten Linux-Dateisystemen kann die Vorabkopie mit der ersten mindestens 1 MiB grossen Datei oder ab der 16. regulären Datei beginnen. Alle Ordner teilen sich höchstens 16 MiB in bis zu 16 anonymen Dateien auf dem Zielmedium. Seit `66bed35b` gilt höchstens 1 MiB je Datei, damit der erste Pausenpunkt erhalten bleibt. Vor der Übernahme wird jedes Byte gegen die Quelle geprüft. Verschieben, Cloud und Wiederaufnahme nutzen ihre bisherigen Abläufe.
* [REG-NTFS-01](docs/linux-paritaet-2026-12-28.md#reg-ntfs-01-in-beiden-richtungen) bestanden. NTFS und exFAT als Quelle und Ziel mit jeweils 6 MiB, Fortsetzung nach Unterbrechung und erneutem Einhängen, SHA-256 und Rücknahme im Paket d3f5ec59. Die separaten Nachweise zum Ersatzmedium und zu geänderten Zieldaten sind im Bericht zugeordnet.
* [REG-NTFS-02](docs/linux-paritaet-2026-12-28.md#ntfs-und-schreibschutz) im installierten Ubuntu-Paket bestanden. Linux meldet Dateirechte und Schreibschutz des Datenträgers getrennt. Das schreibgeschützte Testabbild behielt seine SHA-256.
* [REG-NTFS-03 und REG-NTFS-04](docs/linux-paritaet-2026-12-28.md#ntfs-dateiaktionen-im-installierten-paket) im Paket `9f56db28` bestanden. Die kompakte Karte nennt bei Kopien und beim privaten Papierkorb den Schreibschutz. Die blockierte Papierkorbaktion blieb nach Neustart sichtbar und konnte ohne Änderung des Abbilds abgebrochen werden.
* Die Auftragskarte trennt gezählte Dateien und Bytes von vorab geschriebenen Daten. Die Restzeit bei mehreren Dateien erscheint erst nach einer Sekunde und zwei neu abgeschlossenen Dateien, wenn sich Byte- und Dateihochrechnung höchstens um Faktor zwei unterscheiden. Nach drei Sekunden ohne Schreibfortschritt verschwindet sie. Nachweise zu JOB-01, PROP-07 und REG-QUEUE-07 stehen im [Linux-Abgleich](docs/linux-paritaet-2026-12-28.md#kopieren-und-tastaturstart).
* SERVER-01 am [Paket cc9e61f9](https://github.com/Niclas85/OpenCommander/actions/runs/52333291957), SHA-256 `25df20884ac14351430848bc2de3484c5071c37d03e2388d4332a26d0f371c9f`, scheiterte nach Bestätigung des SSH-Fingerabdrucks am Zeitlimit. Der Testbenutzer ohne Schlüsselbund wählt nun ausdrücklich die Sitzung ohne Speicherung. Der spätere [SFTP-Nachtest](docs/linux-paritaet-2026-12-28.md#nachtest-der-ordnerzuordnung-und-sftp) bestand.

### Linux-Schlüsselbund und erneute Verbindung

* [SERVER-01 am Paket 068f21ed](https://github.com/Niclas85/OpenCommander/actions/runs/52334649394/artifacts/18065088977) bestanden. Der Test benutzte einen isolierten Ubuntu-Runner mit OpenSSH und FUSE. Die SHA-256-Werte für Upload und Download waren auf beiden Seiten identisch. Paket-SHA-256 `088837b6077c4f4b903d13afc710903cf6c0432616ccd871b923b159d6fb179c`.
* FILE-11 am Paket cc9e61f9 zeigte bei Platzmangel die konkrete Meldung zum vollen Ziel. Der [Testtreiber](https://github.com/Niclas85/OpenCommander/actions/runs/52333291957/artifacts/18066218196) wartete auf den allgemeinen Fehlertext. Erwartung korrigiert. Die [Nachtests auf b28cc64b](https://github.com/Niclas85/OpenCommander/actions/runs/52336010209/artifacts/18066349807) und [e1910b1b](https://github.com/Niclas85/OpenCommander/actions/runs/52362534462/artifacts/18080270692) bestätigen die Wiederaufnahme nach Freigabe des Platzes und die identischen Zielprüfsummen.
* Neue Linux-Cloud-Anmeldungen nutzen Secret Service mit einer getrennten privaten Arbeitsdatei je Konto im flüchtigen Sitzungsspeicher. Änderungen durch den Anbieterprozess werden alle fünf Sekunden und beim regulären Beenden geprüft. Bestehende Profile verbleiben an ihrem bisherigen Speicherort. Bei einem gesperrten Schlüsselbund kann die Speicherung nach dem Entsperren erneut versucht werden.
* Lokale Quellprüfungen bestanden. Fünf simulierte Anbieter mit zwei getrennten Konten je Anbieter, Konfigurationswechsel und Wiederherstellung, sechs GUI-Prüfungen für Anmeldeabschluss und Schlüsselbundfehler, zwölf GUI-Prüfungen für erneute Anmeldung sowie ein GUI-Test für eine vorübergehende Störung mit gezielter Wiederholung. Separat liessen sich zwei aufeinanderfolgende synthetische Sitzungsstände im isolierten GNOME-Schlüsselbund speichern und jeweils nach Entfernen der Arbeitsdatei wieder laden.
* Der [Paketnachweis mit fünf echten Anbietern](docs/linux-paritaet-2026-12-28.md#auth-07-und-auth-12-im-installierten-linux-paket) bestätigt die Statusabfrage nach App-Neustart mit eigenem Schlüsselbund. Der Rechnerneustart bleibt offen. Der [spätere Test unter Snap-Isolation](release/linux/snap.md#snap-unter-apparmor-am-29-dezember-2026) bestätigt den Zugriff der mitgelieferten Brücke auf Secret Service über zwei private Snap-Revisionen. Die Anmeldung über den Snap-Dialog bleibt separat offen.

## Historischer Stand vom 13. Dezember

Stand 13. Dezember 2026. Arbeitsbranch `codex/linux-macos-parity`. Veröffentlichter Ausgangscommit `4b57f23ce3c2e7bfd4b28ab968368ceea682ac08`. Der zuletzt in Ubuntu und Debian paketierte Quellstand ist `a3b8876ff98f115511a87ae8b9654d8ff82c218b`. Das lokale Debian-x86_64-Paket hat die SHA-256 `f474b4243851890ba15c6c02f69ab0c29141447c9abf100ba909960968aa05b4`.

## Register

| Register | Gesamt | Bestanden oder nachgestellt ohne Fehler | Fehlgeschlagen | Offen | Blockiert |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux-Abnahme | 191 | 41 | 0 | 93 | 57 |
| Mac-Regressionsbefunde unter Linux | 300 | 3 | 0 | 172 | 125 |

Die Zahlen enthalten bestätigte frühere Ergebnisse. Für jeden Fall steht der tatsächlich geprüfte Build im [Abnahmeregister](docs/linux-abnahmefaelle.csv). Die [Regressionsliste](docs/linux-mac-regressions-nachtest.csv) übernimmt eine Blockade nur, wenn alle zugeordneten Linux-Fälle blockiert sind. Teilnachweise lassen die volle Abnahme offen.

## Wiederanlauf und Korrekturen

- Die wiederhergestellte Debian-13-Umgebung hat Python 3.12.14, Qt/PySide6 6.11.2, rclone 1.75.2 und den separaten AT-SPI-Treiber geladen. Paket-Neubau und Start unter X11 mit realer GUI-Kopie liefen erfolgreich.
- **SERVER-01**. `238871e` korrigierte den relativen Import beim direkten Start des GIO-Helfers. Der später heruntergeladene Ubuntu-Beleg von `cf2bee1` zeigt eine erfolgreiche Anmeldung mit erwartetem Fingerabdruck und Startordner `/data`. Während der F5-Upload noch lief, brach der Testtreiber bei `error=null` mit `AttributeError` ab. `a3b8876` erhält das leere Fehlerfeld und entfernt das Testpasswort aus vorhandenen Fehlertexten. Der Ubuntu-Nachtest bestand mit je einem abgeschlossenen F5-Auftrag in beide Richtungen, identischen SHA-256-Manifesten und ohne Klartext-Passwort im Profil. Der separate Online-Namenskonflikt FILE-07 bleibt offen.
- **Medien und Instanzweiterleitung**. In `61df823` wurden Linux-Instanz-Sockets vom tiefen temporären Verzeichnis entkoppelt. Sieben Desktop-Quelltests bestanden. MEDIA-03, MEDIA-08 und MEDIA-11 bestanden im lokalen X11-Paketlauf. Die Cloud-Varianten bleiben offen. START-05 bestand am selben Paket nach.
- **X11-Nachtests**. NAV-02, PLACE-07 und ARCH-09 bestanden am neuen Paket. Der Testtreiber misst bei NAV-02 die sichtbare horizontale Scrollbewegung. Bei PLACE-07 belegen zwei Screenshots das Verschwinden der nativen Vorschau nach Escape vor dem Loslassen. ARCH-09 ermittelt das Baumziel anhand des tatsächlichen Tree-Viewports nach Auswahl im Archiv. Die beiden lokalen Thunar-Hoverfälle aus FILE-13 bestanden ebenfalls; die Provider-Fälle bleiben offen.
- **Verbindungsdialog**. Ein verspäteter, älterer Hintergrundscan konnte die frisch geladene Liste der Einhängepunkte überschreiben. `a17c92b` verwirft das ältere Ergebnis. Der neu ergänzte Test scheiterte reproduzierbar vor der Korrektur. Danach bestanden 22 Verbindungs- und Aushängetests. Der vollständige Nachlauf meldet 1.219 bestanden, 0 fehlgeschlagen und 3 wegen fehlendem FUSE übersprungen. Vor der Korrektur meldete derselbe Cloud-Nachlauf 1.217 bestanden, 1 Fehler beim simulierten Aushängen und 3 FUSE-Ausnahmen.
- **Automatisierte Regression**. Am Paketquellstand `a3b8876` meldete die vollständige Debian-Suite 1.220 bestanden und 3 wegen fehlendem FUSE übersprungen. Der frühere Wiederholungslauf mit der vorgesehenen Locale meldete 1.217 bestanden und 3 wegen fehlendem FUSE übersprungen. Der erste Baseline-Lauf erbte `LC_ALL=C.UTF-8` und meldete 1.160 bestanden, 56 fehlgeschlagen und 3 übersprungen. Die Locale-Korrektur erfolgte durch `env -u LC_ALL -u LC_MESSAGES` im Testaufruf. Die korrigierte Instanzweiterleitung wurde zusätzlich separat mit langem TMPDIR und im X11-Paket getestet.

- **FILE-06**. Die vier gruppierten Entscheidungen und der Unicode-Name am 255-Byte-Limit bestanden bereits. Im Paket `a3b8876` bestanden zwei gleichnamige Quellen sowie der spät belegte Zielname mit und ohne Neustart. Im Neustarttest verwendete derselbe Auftrag 89.128.960 vorbereitete Bytes. Der Ergebnis-Hash entsprach der Quelle. Rückgängig erhielt die beiden unabhängig angelegten Dateien bytegleich.

- **REC-02**. `9cc2065` speichert die ausdrückliche Pause getrennt vom automatisch fortsetzbaren Shutdown-Zwischenstand. Fünf gezielte Quelltests bestanden. Im Paket blieb der Job über Neustart pausiert und schloss nach «Fortsetzen» genau einmal ab. SHA-256 für 2.000 Testdateien mit insgesamt 32.768.000 Bytes stimmten überein. Der Gesamtlauf am korrigierten Quellstand meldet 1.217 bestanden, 1 fehlgeschlagen und 3 wegen fehlendem FUSE übersprungen. Der einmalige Timeout im Verbindungsdialog trat in drei isolierten Nachtests nicht auf.

- **REC-01 und JOB-05**. Automatische Fortsetzung eines beendeten Kopierauftrags mit Prüfung des gespeicherten Präfixes und zwei Aufträgen mit unabhängigen Reservierungen am finalen Paket nachgewiesen. FILE-05 hat einen lokalen Tastatur-Teilnachweis.

- **SAFE-02**. Isolierte Installation von rclone 1.75.2 und Abbruch bei falscher Prüfsumme oder fehlerhaftem Download geprüft. Die vorhandene geprüfte Laufzeit blieb bytegleich.

- **TOOLS-03 und TOOLS-09**. Am entpackten Paket bestanden der lokale Verzeichnisvergleich inklusive Rechtefehler und verworfenem Ergebnis nach Ordneraustausch sowie die Umbenennungsgrenze mit 10.001 Dateien und die Sperre im geöffneten ZIP.

- **START-08**. Ein mit Paket `9cc2065` erzeugtes Profil mit erledigter Kopie und ausdrücklich pausiertem Auftrag im Paket `a17c92b` geöffnet. History blieb bytegleich. Auftrags-ID und Pause blieben erhalten. Der zweite Prozess leitete an das einzige sichtbare Fenster weiter.

## Belege und CI

Die Belege früherer Durchgänge stehen im Register unter `/workspace/shared/downloads/opencommander-abnahme-2026-12-13` und `/workspace/shared/downloads/opencommander-fortsetzung`. Frühere Ubuntu-Belege stammen vom [Ausgangscommit](https://github.com/Niclas85/OpenCommander/actions/runs/49121247739/job/151102832809), vom [ergänzenden Paketlauf](https://github.com/Niclas85/OpenCommander/actions/runs/49124443066/job/151112891211) und vom [ersten bestandenen SFTP-Lauf](https://github.com/Niclas85/OpenCommander/actions/runs/49125557834/job/151116381224). Der [Ubuntu-Job zu `cf2bee1`](https://github.com/Niclas85/OpenCommander/actions/runs/49129443976/job/151128824453) bestätigt Paketbau, X11-Start, lokale Dateioperationen, Archiv-Drags, Orte-Drag, Medien, Desktop-Integration, volles Testvolume und die automatisierte Linux-Suite.

Die Belege dieses Durchgangs liegen unter `/workspace/shared/downloads/opencommander-sftp`. Der SFTP-Fehlerbeleg und der zugehörige Job-Log wurden aus dem Ubuntu-Job zu `cf2bee1` geladen. Der [Ubuntu-Nachtest am Korrektur-Commit](https://github.com/Niclas85/OpenCommander/actions/runs/49131519283/job/151135468053) meldet den SFTP-Schritt erfolgreich. Das erfolgreiche Artefakt verweist auf einen anderen, in der aktuellen Cloud nicht freigegebenen Blob-Host. Der P0-Nachtest zu FILE-06 ist in `FILE-06-acceptance.json` mit SHA-256 und X11-Screenshots im ZIP belegt. Paketprüfsummen und Quellstand liegen unter `package`, der Debian-Testbericht in `pytest.xml`.

## FUSE-Einzelabgleich und Cloud-Start am 13. Dezember 2026

Am Paketquellstand `a3b8876ff98f115511a87ae8b9654d8ff82c218b` haben diese drei Tests eine ausdrückliche FUSE-Skip-Bedingung (aus den Testquellen ermittelt):

- `linux/tests/test_online.py::test_rclone_mount_transfer_trash_and_recovery`
- `linux/tests/test_online.py::test_rclone_cache_off_partial_resume`
- `linux/tests/test_vfs_cache_recovery.py::test_pending_full_cache_upload_survives_runtime_upgrade`

Der [Ubuntu-Job](https://github.com/Niclas85/OpenCommander/actions/runs/49131519283/job/151135468053) führte pytest über das gesamte Verzeichnis linux/tests aus und meldete 1223 bestandene Tests. Das Upload-Protokoll führt linux/build/pytest.xml im [Paketartefakt](https://github.com/Niclas85/OpenCommander/actions/runs/49131519283/artifacts/16684111420) auf. Die drei XML-Einträge sind noch einzeln zu prüfen. Dafür ist kein neuer CI-Lauf erforderlich.

Beim Wiederanlauf von Remote-HEAD `badc89bbc99903049753e341c7be0f09ba612885` scheiterte die Snapshot-Validierung mit `repository_snapshot_invalid`. Der spätere reguläre Workspace-Zugriff war ebenfalls nicht verfügbar. Lokaler HEAD, Paketprüfsumme und P0-Paketeffekte wurden in diesem Durchgang nicht verifiziert. Der sporadische Tastaturtimeout im Verbindungsdialog bleibt unabhängig vom korrigierten Scan-Race offen.

## Nächster Arbeitsschritt

Die offenen P0-Fälle zu Warteschlange, Wiederaufnahme und geschützten Zielordnern am entpackten Paket prüfen. Dedizierte Testkonten und physische Geräte bleiben Voraussetzung für die ausdrücklich blockierten Fälle.

### FAT32 aus macOS Build 725

Der gezielte Mac-FAT32-Nachtest ist mit den eingebetteten Qt-Modulen aus
Paket `d9de9d5a` auf Kernel-`vfat` bestanden. Kopie, Pause nach 1 MiB,
Fortsetzen ab dem gesicherten Stand, verschachtelte Ordner und
Namenskonflikt mit «Überspringen» sind belegt. Die Prüfsummen und der
Verzeichnisbaum stimmten nach erneutem Einhängen.
[Paketnachweis](docs/linux-paritaet-2026-12-28.md#fat32-kopierfall-aus-macos-build-725).

### Frühe NTFS-Ordnerkopie aus macOS Build 725

Einfache lokale Ordnerkopien auf `ntfs3` schreiben die ersten Daten
bereits während der Bestandsaufnahme. Der Paketnachtest belegt auf
einem NTFS-Abbild 1 MiB vor Abschluss der Inventur, Pause ohne sichtbares
Ziel, Abschluss unter derselben Auftrags-ID und 21 übereinstimmende
SHA-256-Werte. [Gezielter Nachweis](docs/linux-paritaet-2026-12-28.md#kopierstart-während-der-ntfs-bestandsaufnahme).

### Gemischte NTFS-Mehrfachumbenennung aus macOS Build 725

Unter `ntfs3` hat das Linux-Paket eine Datei und einen befüllten Ordner
in einem Stapel umbenannt. Einmal Rückgängig nach Neustart stellte
beide Pfade und Inhalte wieder her. Ein während des Stapels belegter
zweiter Zielname erhielt die unabhängige Datei und nahm den ersten
Schritt zurück. [Nachweis](docs/linux-paritaet-2026-12-28.md#ntfs-mehrfachumbenennung-aus-macos-build-725).

### FUSE-Hinweis in der Snap-Ausgabe

Der Snap-Dialog verweist bei einem lokalen FUSE-Fehler auf die
Linux-Pakete. Beim Wiederholen versucht er dieselbe gespeicherte
Verbindung erneut. Sechs gezielte Tests und der Dialoglauf aus dem
privaten Snap bestanden. Der kontrollierte Dialoglauf weist keine
Einbindung unter strikter Snap-Isolation nach.
[Paketprüfung und Grenze](release/linux/snap.md#hinweis-bei-blockierter-fuse-einbindung).

### Cloud-Funktionen in der Online-Anleitung

Die Website-Quellen führen alle fünf Linux-Anbieter auf und erklären
Kontostatus, Speicherbelegung und Anbieter-Papierkorb. Die lokale
Vorschau und die öffentlichen Hilfe-Einstiege in 20 Sprachen wurden
geprüft. Die aktualisierte Website wurde nicht veröffentlicht.
[Nachweis](docs/linux-paritaet-2026-12-28.md#online-anleitung-zu-den-fünf-linux-cloud-diensten).

### Frühe Ordnerkopie von NTFS nach ext4

Der gezielte Paketnachtest bestätigt Vorabkopien von schreibgeschütztem
NTFS sowohl mit `ntfs3` als auch mit NTFS-FUSE. Je 1 MiB lagen vor
Abschluss der Inventur auf ext4. Quelle und Ziel stimmten in beiden
Läufen per SHA-256 überein.
[Nachweis für beide Treiber](docs/linux-paritaet-2026-12-28.md#früher-kopierstart-von-ntfs-nach-ext4).

### Vorabkopie auf NTFS-3G

Auf NTFS-3G kann die lokale Ordnerkopie während der Inventur
beginnen, wenn der private Arbeitsordner geschützt ist. Auf dem
Testabbild waren vor dem zweiten Ordner 1 MiB geschrieben.
Bei offenen Standardrechten wurden beide Dateien über den
regulären Kopierweg übertragen. Beide Läufe bestätigten die
SHA-256-Werte von Quelle und Ziel.
[Nachweis](docs/linux-paritaet-2026-12-28.md#früher-kopierstart-auf-ntfs-3g).

### Kontowechsel für gespeicherte SMB-Orte

Nach bestätigter Anmeldung mit einem anderen SMB-Konto verwendet
die bestehende Verknüpfung dieses Konto. Der Paketnachtest mit
zwei synthetischen Benutzern bestätigte eine einzige Verknüpfung,
den unveränderten Titel und das Wiederöffnen mit dem zweiten Konto.
Das gilt auch beim Trennen und erneuten Verbinden in derselben
App- und Desktop-Sitzung.
[Nachweis](docs/linux-paritaet-2026-12-28.md#bestätigter-kontowechsel-an-einem-gespeicherten-smb-ort).

### Unvollständige Cloud-Eigenschaften

Die iCloud-Eigenschaften behalten bestätigte Speicherwerte bei
Teilantworten und vorübergehend nicht verfügbarem Kontonamen.
Ein fehlender Wert wird einzeln gekennzeichnet. Bei einer
ausdrücklich abgelehnten Sitzung erscheint «Anmeldung erforderlich».
Der Paketnachtest nutzte kontrollierte Antworten ohne Dateiscan.
[Nachweis](docs/linux-paritaet-2026-12-28.md#teilantworten-bei-icloud-speichereigenschaften).

### Klassische SCP-Dateikopie unter Linux

Der Verbindungsdialog kann eine einzelne Datei von einem
SCP-Server über ihren bekannten Pfad herunterladen. Im Paket
waren Hostschlüsselprüfung, Leerzeichen im Dateinamen,
Namenskonflikt und Rückgängig erfolgreich. Der nachfolgende
Upload-Nachtest ergänzt die Gegenrichtung. Wiederaufnahme
über SCP bleibt offen.
[Nachweis](docs/linux-paritaet-2026-12-28.md#scp-dateikopie-über-einen-bekannten-pfad).

### Klassischer SCP-Upload unter Linux

Einzeldateien lassen sich an einen bekannten SCP-Zielpfad senden.
Eine mögliche Ersetzung erfordert eine Bestätigung. Der Pakettest
prüfte Ablehnen, Senden, Rücklesen per SHA-256 und den
Historieneintrag. Für fortsetzbare Serverübertragungen bleibt
SFTP der unterstützte Weg.
[Nachweis](docs/linux-paritaet-2026-12-28.md#scp-upload-mit-rückleseprüfung).

### Gleichzeitiges Öffnen eines gespeicherten Online-Orts

Der FUSE-Nachtest am Ubuntu-Paket bestätigt eine Einbindung pro
Profil auch bei gleichzeitigen Anfragen. Ein wartender Aufruf
blieb einzeln abbrechbar, und ein zweites Profil wurde unabhängig
eingebunden. Der Lauf nutzte synthetische rclone-Aliase.
[Nachweis](docs/linux-paritaet-2026-12-28.md#gleichzeitige-fuse-anfragen-für-einen-gespeicherten-ort).

### Doppelte gespeicherte Serververbindungen

SFTP, FTP und FTPS verweisen bei gleicher Verbindung auf den
gespeicherten Eintrag. Abweichende Benutzer und Startordner
können weiterhin separat eingerichtet werden. Der gezielte
Ubuntu-Paketnachtest ergänzt SERVER-09.
[Nachweis](docs/linux-paritaet-2026-12-28.md#gespeicherte-sftp--ftp--und-ftps-verbindungen).

### Protokollhinweise für SFTP und FTPS

SFTP erklärt Passwort, SSH-Schlüssel und SSH-Agent. FTPS nennt Benutzername,
Passwort und die Prüfung des TLS-Zertifikats. Die beiden Hinweise werden
beim Sprachwechsel aktualisiert. Bereits eingegebene Felder bleiben
erhalten. SCP bleibt über die separate Dateipfad-Funktion erreichbar.

Die zwei Dialogtests durchliefen je alle 20 Oberflächensprachen im
Quellstand und als Qt-Test mit den geladenen Modulen und dem Sprachkatalog
aus dem Ubuntu-Paket. Die Paketausführung lief in einer privaten
X11-Sitzung mit 150 Prozent Skalierung. Der reguläre Paketbau bestätigte
den Start im extrahierten Archiv. Es wurde kein Server kontaktiert.

Quellstand `0db5089aa892692c841c043111ea1901095d8697`, identischer
Programmbaum auf GitHub in `663dae5b0524741107c8ef426f3b207484d8bf6a`.
Ubuntu-x86_64-Archiv SHA-256 `7e540a834af19205f1dcd1873b36251b58883a8acaa7071e0dd38bc1aed47f6e`.

### Doppelte Anmeldungen für denselben Cloud-Ort

Der Linux-Verbindungsdialog erkennt denselben Anbieterzugang
erst nach bestätigter Identität und mit denselben
Verbindungseinstellungen. Andere Konten und Startordner
bleiben separat speicherbar.
[Nachweis](docs/linux-paritaet-2026-12-28.md#doppelte-cloud-anmeldungen-für-denselben-online-ort).

pCloud EU hat den Vergleich zusätzlich mit zwei echten
Metadatenabrufen bestätigt. Google Drive und OneDrive wiesen die
vorhandenen QA-Zugriffstokens mit HTTP 401 ab.
[Live-Nachweis](docs/linux-nachweise-2026-12-28/cloud-duplicate-live.json).

### Abgelaufene Sitzungen beim Vergleich von Cloud-Orten

Google Drive und persönliches OneDrive bestätigten den
Kontovergleich nach automatischer Token-Erneuerung im
isolierten Ubuntu-Paket. Für Dropbox decken kontrollierte
Prüfungen dieselbe Erneuerungslogik ab.
[Nachweis](docs/linux-paritaet-2026-12-28.md#token-erneuerung-beim-abgleich-gespeicherter-cloud-orte).

Der anschliessende Live-Nachtest bestätigte Dropbox nach
automatischer Token-Erneuerung und iCloud Drive mit einer
bestehenden Apple-Sitzung. In beiden Fällen blieb ein
gespeicherter Ort.
[Nachweis](docs/linux-paritaet-2026-12-28.md#live-nachtest-der-duplikaterkennung-für-dropbox-und-icloud-drive).

### FUSE-Vorprüfung im strikten Snap

Der Paketdialog erkennt beim Öffnen eines gespeicherten Ortes,
dass der Snap keine neue unprivilegierte FUSE-Einbindung starten
kann. Er zeigt den Pakethinweis direkt. Der isolierte Dialoglauf
aus dem privat entpackten Snap bestätigte den vorhandenen
Anmeldestand und zwei kurze Öffnungsversuche.
[Nachweis und Grenze](release/linux/snap.md#direkter-hinweis-vor-dem-backend-start).

Beim Einrichten eines neuen Cloud-Orts erscheint der Hinweis
bereits vor der Anmeldung. Der gezielte X11-Nachtest mit den
Modulen aus dem privaten Snap deckt alle fünf Anbieter ab.
[Nachweis](release/linux/snap.md#neue-cloud-orte).

### Ersetzen und Rückgängig zwischen Drive und Dropbox

REG-QUEUE-08 ist in beiden Richtungen mit echten FUSE-Einbindungen
nachgeprüft. Nach kontrollierter Unterbrechung bestätigte die
Warteschlange genau einen Abschluss mit 1 von 1 Dateien. Einmal
Rückgängig stellte beide Originale mit ihren Anbieter-IDs und
übereinstimmenden SHA-256-Werten wieder her.
[Nachweis](docs/linux-paritaet-2026-12-28.md#reg-queue-08-mit-echten-drive--und-dropbox-dateien).

### Native Google-Dokumente nach App-Neustart

Das Ubuntu-Paket bestätigte live F2, regulären App-Neustart und
einmal Strg+Z mit derselben Google-ID, demselben Typ,
Elternordner und Text. REG-GDOC-01 bleibt für die Wiederherstellung
eines nativen Papierkorbobjekts innerhalb der App teilweise offen.
[Live-Nachweis](docs/linux-paritaet-2026-12-28.md#reg-gdoc-01-mit-nativem-dokument-und-app-neustart).

### Google-Papierkorb mit direktem Rückgängig

REG-GDOC-01 ist vollständig nachgeprüft. Das Ubuntu-Paket
stellte ein natives Testdokument nach App-Neustart mit
Strg+Z wieder her. Bei belegtem Namen blieb das Dokument im
Anbieter-Papierkorb. Die bestätigte Wiederherstellung erhielt
Google-ID, Originalordner, Dokumenttyp und Text.
[Live-Nachweis](docs/linux-paritaet-2026-12-28.md#reg-gdoc-01-mit-direkter-rücknahme-aus-dem-google-papierkorb).

### iCloud-Papierkorb über Werkzeugleiste, Kontextmenü und Entf

Der GUI-Test prüft jetzt Apples tatsächlichen Papierkorbpfad
anhand kontrollierter Antworten. Alle drei iCloud-Bedienwege
bestanden im Ubuntu-Paket, die 15 Quelltests für alle fünf
Anbieter ebenfalls.
[Nachweis](docs/linux-paritaet-2026-12-28.md#icloud-papierkorb-über-drei-bedienwege).

### Abbrechen nach Veröffentlichung eines Google-Exports

REG-GDOC-04 ist abgeschlossen. Die vorhandenen Live-Belege
bestätigen das Umbenennen und Zurückbenennen vor Abbrechen
sowie die Rücknahme des Dropbox-Ersatzes. Eine gezielte Prüfung
mit den Paketmodulen wies während des Abbruchs keine Schreibaktion
an den kontrollierten Drive- und Dropbox-Schnittstellen nach.
[Nachweis](docs/linux-paritaet-2026-12-28.md#reg-gdoc-04-beim-abbruch-nach-der-veröffentlichung).

### Zwei Prozessabbrüche beim Ersetzen zwischen Drive und Dropbox

REG-GDOC-05 ist mit echten Anbieter-Mounts abgeschlossen.
Die DOCX-Rohbytes zweier Exporte unterschieden sich bei
identischen neun Archiveinträgen. Nach zwei Prozessabbrüchen
schloss derselbe Auftrag ab. Rückgängig stellte beide
ursprünglichen IDs und Inhalte wieder her. REG-GDOC-06 ist im folgenden Nachtest belegt.
[Live-Nachweis](docs/linux-paritaet-2026-12-28.md#reg-gdoc-05-mit-zwei-prozessabbrüchen-und-original-ids).

### Wiederaufnahme nach Bearbeitung des gesicherten Google-Dokuments

REG-GDOC-06 ist abgeschlossen. Ein Browser-Edit am gesicherten
Testdokument wurde per unabhängigem Export bestätigt. Nach Neustart
blockierte derselbe Auftrag und erhielt die Google-ID sowie die beiden
Dropbox-Versionen mit ihren ursprünglichen IDs und Bytes.
[Live-Nachweis](docs/linux-nachweise-2026-12-28/reg-gdoc-06-live.json).

### Ordnergrösse nach Wechsel von Volume oder Verknüpfung

REG-PROP-01 ist abgeschlossen. Der offene Paketdialog meldete bei
beiden Varianten den Austausch. Neu geöffnet zeigte er 71 B am
Ersatz-Volume und jeweils 17 B nach Wiederherstellung des Originals.
[Nachweis](docs/linux-nachweise-2026-12-28/reg-prop-01-volume-link.json).

### OneDrive-Ordner beim Schreiben pausieren und fortsetzen

REG-CLOUD-22 ist abgeschlossen. Die korrigierte Auftragskarte
zählte beim Pausieren 1 von 2 Dateien und nach Abschluss 2 von 2.
Die Live-Läufe am lokalen und am SMB2-Ziel bestätigten beide
Zielprüfsummen und je einen Historieneintrag. Beim Fortsetzen
verwendete der Auftrag den gespeicherten Download. Die App las
keine der beiden Dateien erneut am OneDrive-Mount.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-22-onedrive-resume.json).

### Fortschritt beim Schreiben von OneDrive-Downloads

REG-CLOUD-23 ist abgeschlossen. Die Auftragskarte trennt
Anbieter-Download, Zielschreiben und Prüfung. OneDrive-Live-Läufe
auf ein lokales Ziel und eine private SMB2-Freigabe bestätigten
die Zielschreibrate, die getrennten Bytezähler, drei geprüfte
Einträge und 100 Prozent erst nach bestätigter Veröffentlichung.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-23-onedrive-phases.json).

### OneDrive-Fortschritt nach einem Prozessabbruch

REG-CLOUD-21 ist abgeschlossen. In getrennten Anwendungsprozessen
blieben der Ordnerauftrag mit 1 von 2 Dateien und der Auftrag
mit einer geprüften Einzeldatei bei 0 von 1 pausiert. Die
Auftragskarte löste beim Start keinen Anbieteraufruf aus.
Fortsetzen las beim Ordner nur die unbestätigte zweite Datei
erneut. Die geprüfte Einzeldatei kam aus dem lokalen
Auftragsverzeichnis. Prüfsummen, Historie und Rückgängig stimmten.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-21-onedrive-crash.json).

### OneDrive-Dateizähler nach zwei Prozessabbrüchen

REG-CLOUD-24 bestand live mit lokalem und SMB2-Ziel. Nach
dem ersten Abbruch zeigte der pausierte Auftrag 1 von 2
Dateien und 5 Bytes. Nach dem zweiten zeigte er 2 von 2
Dateien und 12 Bytes bei 99 Prozent. Fortsetzen verwendete
die vorhandenen Daten. Prüfsummen, Historie und Rückgängig
stimmten an beiden Zielen.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-24-onedrive-two-stops.json).

### Dropbox-Ordnerdownload nach gespeichertem Kopierbeleg

REG-CLOUD-08 bestand live. Der normale Download und der
Neustart nach Prozessabbruch erhielten den Unicode-Dateinamen,
die leere Datei und den leeren Unterordner. Fortsetzen bestätigte
die vorhandene Kopie mit genau einem Historieneintrag.
Rückgängig entfernte den sichtbaren lokalen Zielordner.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-08-dropbox-folder-restart.json).

### Geänderter OneDrive-Download nach Prozessabbruch

REG-CLOUD-20 ist teilweise belegt. Eine geänderte Zwischenkopie
und ein ausgetauschter Startordner innerhalb derselben
OneDrive-Verbindung stoppten den ursprünglichen Auftrag.
Das sichtbare Ziel blieb leer. Der positive Lauf aus REG-CLOUD-21
belegt die Wiederverwendung des unveränderten Downloads.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-20-onedrive-saved-proof.json).

### Cloud-Download auf SMB2 und externen Schreibcache

REG-CLOUD-10 ist belegt. Beim externen Dropbox-Ziel blieb der
Synchronisierungshinweis nach Neustart erhalten. Ein unabhängiger
Anbieterabruf bestätigte die Zielprüfsumme. Die App blockierte
Verschieben über dieselbe unbestätigte Einbindung und behielt
die OneDrive-Quelle. Beim SMB2-Ersetzen stellte Rückgängig nach
dem Neustart die ursprünglichen Bytes direkt auf dem Server
wieder her. Der Zeitversatz zwischen Kartenabschluss und dem
ersten sichtbaren Anbieterinhalt ist im älteren Live-Lauf belegt.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-10-external-sync.json).

### Ausstehender Cloud-Abbruch bei getrenntem SMB2-Ziel

REG-CLOUD-05 ist abgeschlossen. Beim OneDrive-Download blieb
der Abbruch nach Trennen der privaten SMB2-Freigabe und nach
App-Neustart ausstehend. Nach Wiederverbinden entfernte derselbe
Auftrag seine Teildaten. Die Quelle und die Kontroll-Datei
blieben erhalten. Es entstand kein Kopiereintrag.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-05-offline-cancel.json).

### SMB2-Wiederverbindung nach Prozessabbruch

REG-CLOUD-12 ist abgeschlossen. Vier Live-Läufe mit OneDrive
bestätigten bei getrennter SMB2-Freigabe den pausierten Auftrag
mit Wiederverbindungshinweis. Nach Wiederverbinden erschienen
die bereits veröffentlichten Kopien mit je einem Historieneintrag.
Beim unterbrochenen Ordnerdownload wurde nur die zweite Datei
erneut gelesen. Prüfsummen, leerer Unterordner und Rückgängig
waren direkt auf dem SMB-Server bestätigt.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-12-smb-reconnect.json).

### Rückgängig mit veraltetem Dropbox-Schreibcache

REG-CLOUD-06 bestand live. Der externe Mount zeigte noch die
älteren Bytes, nachdem dieselbe Datei bei Dropbox bearbeitet
worden war. Die App stoppte Rückgängig. Die neuere Version
blieb per unabhängigem Dropbox-Abruf bestätigt. Quelle,
Kontrolldatei und Historieneintrag blieben erhalten.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-06-stale-dropbox-undo.json).

### OneDrive-Namenskonflikt nach dem Einplanen

REG-CLOUD-07 bestand im Paket `6d0554c5`. Ein zweiter Client
legte die gleichnamige Testdatei direkt vor der Veröffentlichung
an. Microsoft Graph antwortete mit HTTP 409. Auch «Erneut
versuchen» stoppte mit Namenskonflikt. Anbieter-ID und SHA-256
der zweiten Datei blieben erhalten. Es gab keinen Erfolgseintrag
und kein Rückgängig. Die Kopie auf einen freien Namen bestand
mit bestätigter Anbieter-ID, SHA-256, einem Historieneintrag
und entferntem Zwischenstand. «Beide behalten» ist separat
im vorherigen Paket live belegt. Nach einem Prozessabbruch direkt
nach der Graph-Bestätigung setzte eine neue App-Instanz denselben
Auftrag fort. Anbieter-ID und SHA-256 blieben erhalten. Der
Auftrag schloss mit einem Historieneintrag und ohne zweiten
Graph-Verschiebeaufruf ab. Eine separate Ordnerkopie bestätigte
außerdem die Anbieter-ID, die SHA-256 der Testdatei und die
Ordnerstruktur mit leerem Unterordner. Paket `631822ce`
schützt auch «Beide behalten», wenn ein zweiter Client den
Ausweichnamen (2) belegt. Nach HTTP 409 veröffentlicht die App
unter (3). Beide vorhandenen Dateien und die Kontrolldatei
blieben erhalten. Die Kopie hatte die erwartete SHA-256 und
genau einen Historieneintrag.
[Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-07-onedrive-name-conflict.json).

### Lokal synchronisierte Ordner unter Ubuntu

Der Rechner hat keinen laufenden OneDrive- oder Dropbox-Sync-Client.
Microsoft bietet seinen OneDrive-Desktop-Sync-Client für Windows und
macOS an. Dropbox bietet einen Linux-Desktop-Client für synchronisierte
Ordner an. Online-only-Platzhalter unterstützt dieser Linux-Client nicht.
Ein ausstehender Upload in einem echten synchronisierten Dropbox-Unterordner
bleibt separat zu prüfen, sobald ein Client mit einem freigegebenen
Testordner eingerichtet ist. Die direkte Löschung und Wiederherstellung
über die Online-Orte sind belegt.

[OneDrive-Systemanforderungen](https://support.microsoft.com/en-gb/onedrive/onedrive-system-requirements) ·
[Dropbox-Synchronisierung unter Linux](https://help.dropbox.com/sync/sync-icons-linux)

### Desktop-Start und Google-Herausgeberprofil am aktuellen Paketstand

Paket `6d0554c5` wurde mit dem mitgelieferten `install-local.sh`
im isolierten XDG-Profil registriert. Der Menüeintrag startete über GIO
ein sichtbares X11-Fenster. Der laufende Programmcode stimmte mit
dem Archiv überein. [Paketnachweis](docs/linux-nachweise-2026-12-28/reg-cloud-07-onedrive-name-conflict.json).

Der Funktionsbuild enthält keine Google-Herausgeberidentität. Die
private Variante zum selben Quellstand enthält die bereits eingerichtete
Desktop-Identität und besteht `--require-publisher-google`. Die
eingebettete Laufzeit wählte den Herausgeber-Client für ein neues Profil
und behielt eine ausdrücklich angegebene Client-Konfiguration bei.

- SHA-256 der privaten Variante `66041b4703bb42473fd5f9c564da47d41d03c1c8a05ee2d688e8b54b6d7b53d3`
- Aktuelle private Variante zu `631822ce` enthält
  zusätzlich den Schutz für den OneDrive-Ausweichnamen. Archiv-SHA-256
  `d40097dafeee2884ba881797287ea3a208dc1043e6592cdf4ddd95fccaf510d9`. Die Publisher-Paketprüfung bestand.
  Der ausführbare Programmcode entspricht bytegenau dem OneDrive-Prüfpaket.
  Die eingebettete Google-Auswahl verwendet den hinterlegten Herausgeber-Client
  für neue Profile und behält eigene Client-Angaben bei. Der mitgelieferte
  Installer registrierte auch diese Variante in einem privaten XDG-Profil.
  Der Menüeintrag startete über GIO ein sichtbares X11-Fenster mit dem
  ausführbaren Programm aus dem geprüften Archiv.
- Die für den Anmeldetest vorbereitete private Herausgebervariante
  verwendet den neueren Quellstand `bca0da3254d48decc1625222db3336447d22fa07`
  (GitHub `a11a700d38ae79444a621c2ceb27ee7bd2edd795`).
  Das Archiv hat SHA-256
  `e93a6a153f9879842712107a3e93d47ddcf68a19bc10a391ab5ed588ab16fd65`.
  Quellmanifest, Paketprüfung und Herausgeberprüfung bestanden.
  Der normal registrierte Desktop-Menüeintrag startete ein sichtbares
  X11-Fenster im privaten Profil. Die eingebettete Laufzeit wählte
  die Herausgeberanwendung und respektierte eine ausdrücklich
  angegebene eigene Client-Konfiguration. Der Google-Anmeldevorgang
  wurde nicht gestartet. Der Live-Nachtest nach Freigabe prüft
  Browser-Rückkehr, den neuen Ort in der Verbindungsliste und die
  gespeicherte Anmeldung nach einem App-Neustart.
- Das Google-Überprüfungscenter bestätigte am 29. Dezember den Eingang
  des Prüfantrags. Startseite und Branding sind abgeschlossen.
  Datenschutzerklärung, App-Funktionen, Umfang und Mindestumfang des
  Datenzugriffs sowie zusätzliche Anforderungen sind in Bearbeitung.
  Google nennt für die Prüfung insgesamt vier bis sechs Wochen.
  Der zuletzt genehmigte Zustimmungsbildschirm bleibt aktiv.
  Für die private Variante wurde keine erneute interaktive Anmeldung gestartet
  und die Variante wurde nicht veröffentlicht.
