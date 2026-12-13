# Linux-Abgleich mit dem Mac-Paritätsbranch

## Referenz für den Abgleich mit macOS Build 709

- Regulärer macOS-Build 709. Quellstand von `origin/codex/mac-linux-parity`:
  `0842dfc56d75f5acac60c99a8aecfd84a7b0affa`.
- Linux-Ausgangspunkt von `origin/codex/linux-desktop`:
  `b70467e20fdfddc418b8e3770df5753ec56e21d7`.
- Prüflisten: [158 Basisfälle und 33 neue Abnahmefälle](../docs/linux-abnahmefaelle.csv) und
  [300 Regressionsbefunde](../docs/linux-mac-regressions-nachtest.csv).
  Die App-Screenshots unter `docs/macos-ui-reference` auf
  `origin/codex/windows-macos-ui-reference` stammen von früheren Builds.

Der isolierte Linux-Lauf vom 10. November 2026 am Commit `3931668` enthält
425 bestandene automatisierte Tests. Zwischen diesem Snapshot und `b70467e`
änderten sich unter `linux/` 28 Dateien. Betroffen sind unter anderem
Einzelinstanz und Ordnerübergabe, Cloud-Listen, die Kopier-Wiederaufnahme und
die Übertragungsansicht. [Linux-Snapshot vom 10. November](https://github.com/Niclas85/OpenCommander/actions/runs/42812344316)

Für `b70467e` meldet GitHub Actions 433 bestandene Linux-Tests und ein
Linux-Paket. Der Windows-Job meldet 486 bestandene und 40 übersprungene
Tests. Der Android-Job desselben Laufs scheiterte bei der Einrichtung der
Android-Umgebung. Beide Desktop-Läufe gelten für den Ausgangscommit. Das
Linux-Paket des Paritätsbranches und die sichtbare Prüfung in einer
Linux-Desktop-Sitzung stehen aus.
[CI-Lauf vom 11. Dezember](https://github.com/Niclas85/OpenCommander/actions/runs/48740887461)

Der erste Linux-CI-Lauf des Paritätsbranches für `76966dd` führte 1.217
automatisierte Tests auf Ubuntu aus. 1.216 bestanden. Im Test zum Umbenennen
einer über WebDAV verbundenen pCloud-Datei lief die Wartezeit für die
simulierte Dateiliste ab. Der Nachtest stabilisiert das Testgerät, indem er
die laufende Gerätesuche abschliesst, bevor er die Testfreigabe einträgt.
Die fehlgeschlagene Suite stoppte in diesem Lauf die Paketierung.
[Erster nativer CI-Lauf des Paritätsbranches](https://github.com/Niclas85/OpenCommander/actions/runs/49098456397)

Für `6c6ec11` bestanden 1.218 von 1.218 Quelltests auf Ubuntu. Das erzeugte
Archiv enthielt die 93 zum Commit passenden Quelldateien. Beim Start unter
X11 fehlten dem Qt-Plug-in vier Hilfsbibliotheken. Das Buildskript nimmt
diese Bibliotheken und die XCB-Helfer für Cursor und Bilder ausdrücklich
mit ihren Lizenzhinweisen auf. Der Paketstart unter X11 wird danach erneut
geprüft.
[Nativer Quelllauf und X11-Startfehler](https://github.com/Niclas85/OpenCommander/actions/runs/49099689869/job/151034718619) · [Qt-Laufzeitbibliotheken für Linux](https://doc.qt.io/qt-6/linux-requirements.html)

Für `a81f155` bestanden der Start des entpackten x86_64-Pakets unter X11 und
alle 1.218 Ubuntu-Quelltests. Das Paket protokolliert den Quellcommit und den
SHA-256-Wert `b73d4469576179517a43560637daf37aad46c51d60f16934e8e86dc34fcc8e76`.
[Linux-Prüflauf](https://github.com/Niclas85/OpenCommander/actions/runs/49101627055/job/151040832068)

Für `e37e1fb` kopierte die Paket-App zwei mit Strg gezogene Dateien aus
Thunar in den rechten Dateibereich. Die SHA-256-Werte von Quelle und Ziel
stimmten überein. Beim Umschalt-Versuch begann Thunar keine Ziehgeste.
In der Gegenrichtung bestätigte Thunar die X11-Übergabe, im Ziel erschien
aber keine Datei. OpenCommander überlässt das Freigeben der angebotenen
Datei-URLs nun Qt, damit der Empfänger sie nach dem Loslassen abrufen kann.
Im Paket-Nachtest für `2cbeb22` bestanden beide Kopierrichtungen. Beide
Quellen blieben unverändert. Beim Umschalt-Ziehen bot Thunar via GTK/X11
ausschliesslich die native Verschiebeaktion an. Seit `7831aa0` darf Qt in
diesem Fall im Hauptfenster eine Kopierbestätigung aushandeln, wie es XDND
vorsieht. Für den gehaltenen Umschalter führt OpenCommander anschliessend
selbst die geprüfte Verschiebung aus. Im Linux-Paket bestanden damit beide
Kopierrichtungen und das Verschieben zweier Dateien. FILE-13 bleibt für
Hover, Scrollen, weitere Zielanwendungen und Online-Exporte offen.
[Thunar-Prüflauf](https://github.com/Niclas85/OpenCommander/actions/runs/49104613470/job/151050250214) · [Qt-Dokumentation zu QDrag](https://doc.qt.io/qt-6/qdrag.html)
[Paket-Nachtest in beiden Richtungen](https://github.com/Niclas85/OpenCommander/actions/runs/49105391577/job/151052727390) · [GTK 3-Aktionswahl](https://github.com/GNOME/gtk/blob/3.24.43/gtk/gtkdnd.c#L711-L735)
[Paket-Nachtest für Copy und Move](https://github.com/Niclas85/OpenCommander/actions/runs/49106422006/job/151055971498) · [XDND-Spezifikation](https://www.freedesktop.org/specifications/xdnd/)

Derselbe X11-Paketlauf bestätigte die sichtbare Rückkehr zum gerade
verlassenen Ordner per Alt+↑ und Schaltfläche (NAV-03), den Verlauf samt
verworfenem Vorwärtszweig (NAV-04) und die Aktualisierung versteckter und
extern angelegter Dateien (NAV-08). F5 kopierte und F6 verschob Datei und
Ordner bei entgegengesetzt eingestelltem Ziehmodus (FILE-04). Beide
Aufträge enthielten im gespeicherten Verlauf die richtigen Quell- und
Zielpfade. Ein zu strenger Textselektor des sichtbaren Verlaufs meldete
danach einen Testfehler. Der Fensterausschnitt zeigt die beiden Karten.
[X11-Nachweise und App-Aufnahmen](https://github.com/Niclas85/OpenCommander/actions/runs/49106422006)

Im Paketlauf für `0fb0d5f` öffnete die bestehende Instanz einen Ordner
mit Umlauten, Leerzeichen und Shell-Sonderzeichen als absoluten Pfad,
als kodierte `file:`-URL und über `file://localhost/`. Eine URL mit
fremdem Host wurde abgelehnt. Der geöffnete Ordner blieb erhalten
(START-06). Der Lauf wiederholte ausserdem beide Kopierrichtungen und
Umschalt-Ziehen zwischen OpenCommander und Thunar erfolgreich.
[Paketlauf und Startargumente](https://github.com/Niclas85/OpenCommander/actions/runs/49106817105/job/151057258527)

Im Paket `c9742d5` scrollte die Dateiliste während eines Thunar-Drags
automatisch bis zu einem zuvor unsichtbaren Eintrag. Nach Escape blieben
Quell- und Zielmanifest identisch. Für `cf66a6a` bestanden die unabhängigen
Dateibereiche samt gegenseitigem Kopieren (NAV-01), Einzel- und
Mehrfachauswahl mit gefilterter Übertragung (NAV-07) und Unicode-Namen bei
Umbenennen und Neuanlage (FILE-08). Derselbe Namenslauf bestätigte die
Ablehnung belegter Ziele und ungültiger Namen. Der Baum-Hover erreichte
den Zielknoten, aber die Testgeste löste noch keinen X11-Drag aus.
[Randscrollen und Abbruch](https://github.com/Niclas85/OpenCommander/actions/runs/49107462797) · [Auswahl- und Namenstests](https://github.com/Niclas85/OpenCommander/actions/runs/49108150179)

Für `e90fe7c` bestätigte der Paketlauf den lokalen Papierkorb (TRASH-01).
Nach Abbruch blieben beide Originale erhalten. Nach Bestätigung enthielten
die beiden Wiederherstellungspfade die Originalbytes. Rückgängig stellte
beide Dateien wieder her. Drei JPEG-Dateien wurden in beiden Richtungen
durchgeblättert (MEDIA-01). Die Prüfung erfasste die sichtbaren Bildinhalte
im Vorschaufenster und bestätigte die Rückkehr zum Hauptfenster.
[Papierkorb und JPG im Linux-Paket](https://github.com/Niclas85/OpenCommander/actions/runs/49108753711)

Vom Paketlauf `769dec7` an wird die X11-Aktionsübersetzung nur auf
Client-Meldungen für das Hauptfenster mit XCB angewandt. Nach dieser
Eingrenzung bestanden auf Ubuntu alle 1.218 automatisierten Tests für
`769dec7` und `e90fe7c`, darunter der zuvor fehlgeschlagene
Ordnergrössen-Test.
[Vollständige Ubuntu-Suite](https://github.com/Niclas85/OpenCommander/actions/runs/49108753711/job/151063402097)

Im Paketlauf für `71c8050` wurde ein vorhandener Testfavorit im selben
Fenster geöffnet, umbenannt, aus- und eingeblendet und entfernt. Der
Ordner und seine Datei blieben bytegleich erhalten. Die
Verbindungsverwaltung war über die Einstellungen erreichbar (PLACE-08).
[Paket-Nachweis für Favoriten](https://github.com/Niclas85/OpenCommander/actions/runs/49110270811)

Für `3ce7726` gingen Dateien per echtem X11-Drag in beide Richtungen
zwischen OpenCommander und Thunar. Die Umschalt-Geste verschob beide
Dateien mit übereinstimmenden Prüfsummen. In einem
separaten Lauf öffnete die Baumansicht einen vorher zugeklappten Ordner
beim Darüberziehen. Die Dateiliste scrollte am Rand; Escape liess Quelle
und Ziel in beiden Fällen bytegleich. FILE-13 bleibt für Fremdprogramme,
Archiv und Online-Orte offen.
[X11-Paketlauf für Übertragungen, Hover und Abbruch](https://github.com/Niclas85/OpenCommander/actions/runs/49110943662)

Bis zum Paket `b845ea0` sind 20 von 191 Abnahmefällen mit ihrer
geprüften Fassung in der [Linux-Abnahmeliste](../docs/linux-abnahmefaelle.csv)
belegt. Am Paket `b845ea0` bestanden 17 lokale App-Prüfungen und je fünf
ZIP- und TAR-Gesten. Sortieren und Filtern (NAV-06), das Entpacken bei
Namenskonflikten mit Rückgängig (ARCH-04) und das Ziehen aus einem Archiv
(ARCH-09) sind darunter. Beide Archivformate wurden in der zweiten
Dateiliste, im Zielordner des Baums und in Thunar geprüft. Das Loslassen
während der Vorbereitung räumte die Testausgabe auf. Ein zwischen Auswahl
und Ablage ausgetauschtes Archiv änderte das Ziel nicht. Die weitere
Ziel-App sowie die direkten Cloud- und Server-Exporte stehen für FILE-13 aus.
Das x86_64-Archiv des geprüften Laufs hat den SHA-256-Wert
`3ea2e395177bb66cc9c8a4275c9fdf1d7b6ad6de9f28be1d65fbbbbe04641f94`.
[Linux-Paket und Prüfbelege](https://github.com/Niclas85/OpenCommander/actions/runs/49113856203)

`cba9246` belegt zwei weitere Fälle. Die Zustimmung beim ersten Start
setzte OpenCommander für `inode/directory`. Nach dem App-Neustart öffnete
GIO den Testordner in der bestehenden Instanz (START-03). In den
Einstellungen liess sich Thunar wiederherstellen. Eine anschliessend
extern gesetzte Zuordnung zu PCManFM blieb erhalten und die App meldete
die Änderung (START-10). Die Zuordnung wurde im privaten XDG-Profil des
Ubuntu-Laufs gesetzt. Der Qt-Nachtest zu REG-XP-075 bestätigte zusätzlich
die Fehlermeldung, wenn der Systembefehl Erfolg meldet und die effektive
Ordnerzuordnung unverändert bleibt.
[Installations- und App-Nachweise](https://github.com/Niclas85/OpenCommander/actions/runs/49114445070)

Im Paket `3f24629` startete der im Benutzerprofil installierte
Xfce-Menüeintrag OpenCommander ohne Root (START-02). Beim Ablehnen der
Erststartfrage blieb Thunar auch nach dem App-Neustart die Zuordnung.
Der Desktop-Aufruf öffnete dort den Testordner mit der Testdatei (START-04).
Der separate Archivlauf mit `171899b` erhielt führende Leerzeichen,
Unicode, ein Prozentzeichen und den Punkt im Ordnernamen bei der Ablage
aus ZIP wie TAR im App-Ordner und in Thunar (REG-DROP-02).
[Installation und Ablehnung](https://github.com/Niclas85/OpenCommander/actions/runs/49115365289) ·
[Archiv-Namensbelege](https://github.com/Niclas85/OpenCommander/actions/runs/49114946240)

Im Paket `b85c00b` bestanden fünf Mausgesten für FILE-03. Der Schalter
steuerte Kopieren und Verschieben. Strg erzwang die Kopie und Umschalt
verschob einen Ordner mit einer Unicode-Datei. Strg und Umschalt zusammen
sperrten die Ablage. Die App-Aufnahmen zeigen die jeweilige Vorschau und
die Markierung des tatsächlichen Zielordners. Der gesperrte Fall hatte
keine Zielmarkierung und änderte weder Dateien noch Historie.
[Paketlauf mit fünf App-Aufnahmen](https://github.com/Niclas85/OpenCommander/actions/runs/49115609496)

`c696caa` bestand die Ordnerübergabe in der Startphase und in der
laufenden Instanz. Beim Schliessen übernahm der nächste Prozess den
Ordneraufruf. Ein unabhängiges Profil öffnete ein eigenes Fenster mit
seinem Ordner (START-05).
[Ordnerübergabe im Linux-Paket](https://github.com/Niclas85/OpenCommander/actions/runs/49116039890)

`cd605e0` bestand den Bildexport aus OpenCommander direkt in
Ristretto über X11. Der Bildbetrachter zeigte den übertragenen PNG-Inhalt.
Der Test verglich die gerenderte Bildfarbe und prüfte, dass beide Ordner
ihre ursprünglichen Dateien unverändert behielten. Derselbe Paketlauf
wiederholte Thunar, die Mausmodifikatoren im eigenen Fenster sowie
alle ZIP- und TAR-Gesten erfolgreich. Die Cloud- und Servervarianten von
FILE-13 bleiben offen.
[Native Desktop-Prüfung](https://github.com/Niclas85/OpenCommander/actions/runs/49117079110)

Für `bbc68f8` bestand FILE-11 am Linux-Paket. Fehlende Schreibrechte
stoppten die Kopie und die App zeigte den Fehler zum betroffenen Auftrag.
Auf einem 4-MiB-Testvolume stoppte die zweite Datei wegen Platzmangels.
Beide Aufträge liessen sich nach dem Beheben der Ursache fortsetzen.
Die Zieldateien hatten dieselben SHA-256-Werte wie die Quellen. Auf dem
Testvolume behielt die bereits vollständige erste Zieldatei ihren Inode.
[App-Prüfung mit echtem Platzmangel](https://github.com/Niclas85/OpenCommander/actions/runs/49117349023)

Mit `0448b94` bestand START-07 im Linux-Paket. Die App stellte nach dem
geordneten Neustart Deutsch, das helle Erscheinungsbild, beide Ordnerpfade,
ein Fenster von 1448 × 810 Pixeln und die verbreiterte Baumansicht wieder
her. Als ein zuvor gewählter Testordner beim nächsten Start fehlte, blieb
der zweite Dateibereich nutzbar und der erste nahm einen anderen Pfad an.
[App-Aufnahme und Neustart-Prüfung](https://github.com/Niclas85/OpenCommander/actions/runs/49117683376)

Im Lauf für `1116a63` blockierte die App die Kopie in den eigenen
Unterordner. Die Aufnahme zeigt die Historie aus dem vorangegangenen Fall
über der Fehlerkarte. Der Treiber konnte den Wortlaut daher nicht abnehmen.
Der Nachtest für FILE-09 bestand in einem eigenen Profil mit `6f110d6`.
F5 und F6 in den Unterordner sowie F5 über den Symlink wurden mit sichtbarer
Begründung gestoppt. Gleiche Quelle und Ziel änderten weder den Ordnerbaum
noch die Historie. Die Dateiprüfsummen stimmen vor und nach dem Nachtest.
[Paketlauf mit der verdeckten Fehlerkarte](https://github.com/Niclas85/OpenCommander/actions/runs/49119171691) ·
[Isolierter Nachtest](https://github.com/Niclas85/OpenCommander/actions/runs/49120161664)

Für SERVER-01 zeigte `1143850` den erwarteten SSH-Fingerabdruck in der App.
OpenSSH bestätigte die Passwortanmeldung und die App öffnete `/data` im
gewählten Dateibereich. Das Profil enthielt das Passwort nicht. Der
Treiber beobachtete keinen abgeschlossenen Upload. Der Nachtest erfasst
Status und Fehler aus der Warteschlange sowie den Dateiinhalt am Testserver.
[SFTP-Anmeldung und erster Transferlauf](https://github.com/Niclas85/OpenCommander/actions/runs/49119496307) ·
[SFTP-Nachtest](https://github.com/Niclas85/OpenCommander/actions/runs/49120583258)

Der Windows-ZIP-Rundlauf scheiterte im Folgelauf erneut am Zeitstempel der
unveränderten Quelle. CPython kann unter Windows je nach Abfrage den
Erstellungs- oder Änderungszeitpunkt als `st_ctime` liefern. Der Abgleich von
Pfad und Dateideskriptor verwendet dort den Erstellungszeitpunkt, zusammen
mit Geräte-ID, Datei-ID, Dateityp, Grösse und Schreibzeit. Beim Lesen aus
dem geöffneten Deskriptor wird dessen `st_ctime` weiter geprüft. Das betrifft
ZIP, Text- und Bildvorschau. Der gezielte native Windows-Nachtest ist grün.
[Windows-Folgelauf](https://github.com/Niclas85/OpenCommander/actions/runs/49105126906/job/151051877359) · [CPython-Implementierung von `lstat`](https://github.com/python/cpython/blob/v3.12.10/Modules/posixmodule.c#L2141-L2149)
[Windows-Nachtest mit der Korrektur](https://github.com/Niclas85/OpenCommander/actions/runs/49105798898/job/151054004048)

Der erste umfangreiche Windows-Lauf für `76966dd` meldete 1.176 bestandene,
80 fehlgeschlagene und 81 übersprungene Tests. Die Zahl umfasst auch
Testannahmen über Windows-Pfadschreibweisen. Die Korrektur für lokale
Suche, ZIP und Ordnergrösse erfasst die Datei-ID beim Auflisten mit demselben
nicht folgenden Windows-Dateizugriff wie bei der späteren Verifikation.
Die Windows-Nachtests und die weiteren Fehlergruppen werden getrennt geprüft.
[Windows-Prüflauf](https://github.com/Niclas85/OpenCommander/actions/runs/49098456397/job/151030829795) · [Python-Dateiidentität unter Windows](https://docs.python.org/3.12/library/os.html#os.DirEntry.stat)

Die Linux-Paketierung verwendet denselben gesicherten Quellstand für
OAuth-Vorbereitung, PyInstaller und das Quellarchiv. Zuvor ersetzte eine
Build-Schleife diesen Pfad beim Prüfen der optionalen OAuth-Dateien. Der
Fehler trat in fünf Testvarianten mit und ohne bereitgestellte OAuth-Dateien
auf. Nach der Korrektur bestanden 32 Prüfungen aus der Linux- und der
gemeinsamen Windows-Quellsammlung auf dem Mac. Die Paketierungsfälle
prüften das Archiv, den Commit, die enthaltenen Dateien und SHA-256.
PyInstaller und der Programmstart verwendeten Testadapter. Der native
Build und der Start des entpackten Linux-Pakets bleiben offen.

Für Cloud-Sitzung und Neuanmeldung bestanden im Qt-Offscreen-Modus auf dem Mac
51 gezielte Prüfungen der Linux-Testsammlung und dieselben 51 der gemeinsamen
Windows-Testsammlung. Die Tests verwenden Testprofile und simulierte
Anbieterantworten. Sie prüfen unter anderem HTTP 401, abgelehnte
Token-Erneuerung, eine Konfigurationsänderung beim Laden und die
Verbindungsverwaltung im wiederhergestellten Tab. Je zwölf erneute Prüfungen
deckten danach auch ab, dass die öffentliche Microsoft-Client-ID beim
Kontowechsel übernommen wird und das ursprüngliche Profil erhalten bleibt.

| Bereich | Stand dieses Abgleichs |
| --- | --- |
| Hilfe | Der gemeinsame Qt-Hilfedialog zeigt das Offline-Handbuch im App-Fenster. Kapitel, Suche mit Trefferwechsel und Druckvorschau stehen während der Dateiarbeit zur Verfügung. Das Offline-Handbuch ist auf Deutsch. Online-Hilfe und haenggi.vip sind auch bei fehlendem Handbuch erreichbar. |
| Ordner aus dem Desktop öffnen | Der Linux-Starter registriert den Ordner-Dateityp im Benutzerkonto. Die App übernimmt lokale Ordner-URLs in der vorhandenen Instanz und wartet bei Start- und Schliessübergängen auf eine erreichbare Instanz. Die Einstellungen zeigen die aktuelle Zuordnung und können den vorherigen Ordnerstandard wiederherstellen. Die Linux-Paketabnahme für START-02 bis START-06 und START-10 bleibt offen. |
| Serveradresse | Der Qt-Dialog nimmt eine IP-Adresse, Domain oder URI entgegen. Bei einer reinen SMB-Serveradresse zeigt die App die gefundenen Freigaben im selben Dialog. Vollständige Adressen wie SMB-Freigaben und HTTPS-WebDAV öffnen nach dem Einbinden direkt im Dateibereich. Die Linux-Abnahme für die Freigabensuche, Anmeldung und Dateioperationen (SERVER-08, SERVER-10 und SERVER-11) steht aus. |
| Gespeicherte SMB-Orte | Server und Freigaben können unter Orte gespeichert, umbenannt, ausgeblendet und entfernt werden. Die App verbindet gespeicherte Adressen beim Öffnen erneut und fasst eine eindeutig zugeordnete Einbindung und ihre Verknüpfung zusammen. Die Linux-Paketprüfung für SERVER-12 bleibt offen. |
| Direkte SMB-Anmeldung | Der Verbindungsdialog nimmt optional Benutzername, Domäne und Passwort entgegen. Nach einem abgelehnten Versuch ist die erneute Eingabe im selben Dialog möglich. Die Auswahl einer Freigabe nutzt denselben Anmeldekontext. Neue SMB-Verknüpfungen können das Konto ohne Passwort speichern. GVFS kann das Passwort bei gewählter Option im Desktop-Schlüsselbund speichern. Die Linux-Live-Abnahme für SERVER-08, SERVER-11 und SERVER-12 ist offen. |
| Aufbau von Verbindungen | Wie Build 709 zeigt Qt getrennte Gruppen für Online-Konten, synchronisierte Ordner, Geräte, Laufwerke und Server. OneDrive und iCloud sind im neuen Profil direkt anwählbar. Das Serverformular öffnet über den Dialog oder Strg+K im selben Fenster. Die Verbindungsschaltfläche bleibt beim Scrollen verfügbar. |
| Weitere Serverprotokolle | NFS und AFP verwenden GVFS. SFTP, FTP und FTPS übernehmen Server, Port, Benutzer und Startordner aus der Adresse in das Anmeldeformular. FTPS unterstützt eine eigene PEM-CA und prüft die Verbindung vor dem Speichern. Die Linux-Live-Abnahme für SERVER-07 und SERVER-14 ist offen. |
| Direkte WebDAV-Anmeldung | Nach Wahl von „WebDAV (HTTPS)“ übernimmt „Verbinden“ die Adresse in die direkte Anmeldung. Die App prüft Passwort oder Zugriffstoken vor dem Speichern. Der Eintrag erscheint unter Orte. Der Schlüsselbund kann die Anmeldung übernehmen. Eine neue Token-Anmeldung erhält einen eigenen Ort und übernimmt keine bestehenden Aufträge. „Über den Desktop einbinden“ steht für GVFS bereit und verwendet eindeutig passende Einbindungen wieder. |
| WebDAV und pCloud | Auf gewöhnlichen WebDAV-Freigaben verwendet Entfernen die Wiederherstellung auf der Freigabe. Bei erkannten pCloud-WebDAV-Orten führt die App zum Online-Ort mit Anbieter-Papierkorb. Das gilt für direkt eingerichtete und über GVFS verbundene pCloud-Freigaben. Die Linux-Live-Abnahme für SERVER-10 und SERVER-13 bleibt offen. |
| Verbindungsstatus | Gespeicherte Cloud- und Serverprofile erscheinen bei den Geräten und Freigaben. Eine Cloud-Leseprüfung unterscheidet aktive, vorübergehend nicht erreichbare und neu anzumeldende Konten. Serverprofile und native Freigaben zeigen ihren Einbindungsstatus. Gruppen, Status und die Hauptaktionen folgen der gewählten Sprache. „Neue Verbindung“ und „Erneut anmelden“ öffnen die Einrichtung für den ausgewählten Dienst. Die Linux-Paketprüfung für AUTH-12 bleibt offen. |
| Aktionen im verbundenen Dateibereich | Der Pfad bietet wie in Build 709 ein Menü für Verbindung, Anbieter-Website, Ordner und Upload. Die Linux-Dateiauswahl hat eigene Einträge für Dateien und Ordner. Der Upload bleibt an den gewählten Tab und die geprüfte Ordner-ID gebunden. Die Befehle der Zwischenablage sind auch im Kontextmenü der Auswahl erreichbar. |
| Cloud-Verbindungen nach Neustart | Bei vorübergehend abgelehntem Zugriff kann die Dateiliste mit der gespeicherten Anmeldung erneut geladen werden. Wenn der Anbieter die Erneuerung der Anmeldung ablehnt, bietet der wiederhergestellte Tab die Verbindungsverwaltung an. Erneuert rclone das Zugriffstoken beim Laden, erstellt OpenCommander eine frische Liste mit der neuen Konfiguration, bevor Dateiaktionen freigegeben werden. Die Linux-Paketprüfung für AUTH-07 und AUTH-12 bleibt offen. |
| Neuanmeldung bei Cloud-Diensten | Eine erfolgreiche Neuanmeldung erhält einen eigenen Ort, damit alte Pfade, Aufträge und Rückgängig-Einträge an der ursprünglichen Verbindung bleiben. Qt-Quelltests prüfen den Abschluss und den Abbruch bei OneDrive, Google Drive, Dropbox, iCloud und pCloud. |
| pCloud | „pCloud online“ startet die Browser-Anmeldung. rclone übernimmt die Datenregion des Kontos. Der Live-Dateitest mit einem EU-Konto steht aus. |
| Google-Dokumente | Die Dateiliste unterscheidet native Google-Dokumente von gewöhnlichen Dateien. F5 und „Öffnen mit“ exportieren das gewählte Dokument anhand seiner Google-ID. Die Ordnerkopie berücksichtigt native Dokumente, gewöhnliche Dateien und leere Verzeichnisse. Eine pausierte Kopie verwendet die geprüften Exportbytes wieder. Im selben vollständigen Drive-Ort arbeiten F2, F6 und Rückgängig an nativen Dokumenten und Ordnern. Bei F6 an einen anderen Ort prüft die Warteschlange die Zielkopie und behält das native Dokument oder den ganzen Ordner zur Rücknahme in Drive. Andere Anwendungen erhalten beim Ziehen oder Kopieren einzelner Google-Dokumente und ganzer Drive-Ordner eine Exportkopie. Die Linux-Live-Abnahme von CLOUD-13 bis CLOUD-21 bleibt offen. |
| Cloud-Papierkorb | Die Qt-Engine prüft jeden Eintrag vor dem Verschieben in den Papierkorb seines Anbieters. Die Dateiliste entfernt bei einem Teilfehler die bestätigten Einträge und behält gleichnamige Ersatzdateien. Die Historie führt zur Wiederherstellung beim Anbieter. Live-Abnahme für TRASH-11 am Linux-Paket steht aus. |
| Cloud-Freigabelinks | Bei Google Drive, OneDrive und Dropbox prüft die App nach der ausdrücklichen Bestätigung das Konto und den ausgewählten Eintrag anhand frischer Anbieter-Metadaten. Sie übernimmt HTTPS-Links des jeweiligen Dienstes. Bleibt nach dem Absenden unklar, ob die Freigabe erstellt wurde, bleibt der Hinweis im Dialog sichtbar. Die Linux-Live-Abnahme für CLOUD-08 bis CLOUD-10 bleibt offen. |
| Übertragungen | Die Qt-Ansicht bietet die vier Schaltflächen für das gemeinsame Limit, fünf Statusfilter und 50 Karten pro Seite mit den neuesten Aufträgen zuerst. Beim Entfernen fertiger Karten verschwinden leere Seiten sofort. Die App-Abnahme für JOB-03, JOB-11 und JOB-14 am Linux-Paket steht aus. |
| Namenskonflikte | Bei Konflikten am eingebundenen Online- oder Serverziel bietet die App wie Build 709 Ersetzen, Beide behalten, Überspringen und Abbrechen. Zielnamen werden im Hintergrund geprüft. Die Warteschlange bindet Ersetzen an das ausgewählte Ziel und prüft die Sicherung bei Rückgängig. Die Linux-Live-Abnahme für FILE-07 bleibt offen. |
| Später Konflikt bei «Beide behalten» | Belegt eine andere Anwendung kurz vor der letzten Umbenennung den vorbereiteten Namen, verwendet der Auftrag auf unterstützten lokalen Dateisystemen einen weiteren freien Namen aus derselben Namensfamilie. Nach wiederholten Konflikten bleibt der geprüfte Zwischenstand zum Fortsetzen erhalten. Beim Verschieben bleibt die Quelle bis zur verifizierten Zielveröffentlichung erhalten. Der sichtbare Qt-F5-Test auf dem Mac setzt den Konflikt im Moment des atomaren Umbenennens und prüft den Inhalt beider vorhandenen Dateien sowie Rückgängig. Die Linux-Paketabnahme für FILE-06 steht aus. |
| Lange Namen bei «Beide behalten» | Die Warteschlange berücksichtigt beim Nummerieren die Namensgrenze des lokalen Zielvolumes. Sie kürzt den Stamm an einer Zeichengrenze und behält die Endung. Kann eine gekürzte Kopie einen anderen Auftrag betreffen, reserviert die Warteschlange den Zielordner. Bereits gespeicherte Aufträge erhalten die Grenzangabe beim Fortsetzen. Auf macOS decken Quelltests die tatsächliche Namensgrenze, Unicode-Budgets, Rückgängig und konkurrierende Aufträge ab. Die Paketprüfung auf Linux mit ext4, exFAT und NTFS steht aus. [POSIX-Pfadgrenzen](https://docs.python.org/3/library/os.html#os.pathconf), [Windows-Volumegrenzen](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getvolumeinformationw), [Linux-exFAT](https://github.com/torvalds/linux/blob/master/fs/exfat/super.c#L51-L64) |
| Lokale Sammelkonflikte und Auswahlbindung | Eindeutige lokale Konflikte erscheinen gemeinsam wie in Build 709. Mehrere Quellen für denselben Zieleintrag werden einzeln abgefragt. F5/F6 übernehmen eine Auswahlbindung in die Warteschlange. Ein ausgetauschter Zielordner stoppt die Veröffentlichung. Eine geänderte Gerätenummer wird nur mit übereinstimmender gespeicherter Datenträgeridentität akzeptiert. Die native Abnahme für FILE-06 und FILE-14 bleibt offen. |
| Neue Dateien und Ordner online | Der Auftrag speichert den gewählten Namen und die Zielverbindung. Anbieter und Mount werden auf belegte Namen geprüft. Der Abschluss verlangt den Anbieterbeleg für die leere Datei oder den leeren Ordner. Nach einer Verbindungsunterbrechung lässt sich die Bestätigung fortsetzen. Ist der veröffentlichte Ordner inzwischen entfernt, bleibt der Auftrag angehalten. Rückgängig prüft die bestätigte Objekt-ID und bei Ordnern auch den Inhalt. Die Live-Abnahme für FILE-15 und FILE-16 bleibt offen. |
| Einzelne Online-Objekte umbenennen | F2 verwendet für Google Drive, OneDrive, iCloud, gewöhnliche Dropbox-Dateien und -Ordner sowie pCloud-Ordner dieselben Anbieterprüfungen wie Mehrfach-Umbenennen. Der Auftrag wartet bei überlappenden Transfers. Die Historie speichert die Anbieter-ID oder den WebDAV-Versionsbeleg. Für reguläre pCloud-Dateien steht der bedingte WebDAV-Weg zur Live-Abnahme bereit. |
| Dropbox Paper umbenennen | F2 bearbeitet den Titel. Die Exportendung bleibt in der Dateiliste erhalten. Einzel- und Mehrfach-Umbenennen verwenden die Dropbox-ID des Originals und prüfen die Revision und den zugehörigen Export. Nach einer unklaren Anbieterantwort bleibt der Vorgang in der Historie. Die Live-Abnahme für CLOUD-23 steht aus. |
| Externe Laufwerke und iPhone | Orte und Verbindungen zeigen AFC-Volumes sowie ein über USB erkanntes iPhone mit Einrichtungshinweis. Ein freigegebener AFC-Pfad öffnet sich im Dateibereich. Sicheres Auswerfen steht auch für ein ausgehängtes Volume zur Verfügung, wenn GIO das identifizierte Gerät sicher auswerfen oder abschalten kann. Ein pausierter Auftrag auf einer anderen betroffenen Partition schützt den ganzen Datenträger. Die Linux-Hardwareabnahme für DEVICE-02 und DEVICE-07 steht aus. |
| NTFS | Ein Klick unter Orte startet das Einbinden über den Linux-Desktop. Dateibereich, Orte und Verbindungen zeigen bei erkanntem NTFS den Modus der sichtbaren Einbindung. Die App behandelt blockbasierte FUSE-Mounts als lokale Dateisysteme. Ein vom Dateisystem gemeldeter Schreibschutz erscheint in der Statuszeile, in den Auftragsdetails und nach dem Fortsetzen in der Historie. DEVICE-04 und DEVICE-05 sind am Linux-Paket noch offen. |
| Datenträger nach Unterbrechung | Für neue Warteschlangenaufträge erfasst die App verfügbare Dateisystem- und Partitions-IDs aus den Linux-Gerätemetadaten. Das Originalmedium kann damit auch unter einem neuen Gerätenamen weiterverwendet werden. Die App kontrolliert die Einbindung vor der Veröffentlichung und vor der Quellbereinigung. Ältere Aufträge verwenden ihre gespeicherte Pfad- und Geräteprüfung. Die Hardwareabnahme für REC-09, REC-10 und DEVICE-03 ist offen. |
| Prozessabbruch nach der letzten Umbenennung | Eine lokale Kopie ohne Ersetzen lässt sich auf unterstützten Dateisystemen nach der Veröffentlichung abschliessen. Reguläre Dateien verwenden einen privaten Hardlink. Ordner verwenden Gerätenummer, Inode und Erstellungszeit. Die App verifiziert den Zielbaum und seine Dateiprüfsummen und legt genau einen Rückgängig-Eintrag an. Fehlende oder ausgetauschte Ziele und Inhaltsänderungen halten den Auftrag zur Prüfung an. Die sichtbare Paketabnahme für REC-03 steht aus. |
| Bereits veröffentlichter Ordner nach Neustart | Ist das Ziel im Journal bereits als veröffentlicht gespeichert, prüft Fortsetzen den Ordnerbaum und die Dateiprüfsummen lesend. Auf unterstützten lokalen Dateisystemen werden auch die IDs und Metadaten mit den Kopierprüfpunkten verglichen. Ein gelöschter Ordner wird nicht neu angelegt. Ein extern geänderter Zeitstempel bleibt erhalten und der Auftrag meldet den Konflikt. Die Quelltests für REC-03 und TRASH-05 prüfen auch den unveränderten Ordner bis zum Rückgängig. Die Linux-Paketabnahme steht aus. |
| Ordner-Tabs und Hauptfenster | Bis zu zwölf Tabs pro Bereich mit getrenntem Verlauf und Wiederherstellung der Ordner beim App-Start. Die Namensspalte hat eine Mindestbreite. Die Orte-Scrollleiste liegt unter den Schaltflächen. Aktiver Rahmen, Baum-/Dateiüberschriften und beide Scrollausrichtungen folgen dem Hell-/Dunkelmodus. Die Linux-Paketprüfung für NAV-12 und PLACE-09 bleibt offen. |
| Dateispalten und Trennlinien | Vergleich mit dem installierten macOS-Build 709 im getrennten Profil sowie mit der bisherigen Hauptfenster-Referenz aus dem Screenshot-Branch. Qt zeigt kompakte Dateizeilen mit horizontalen Trennlinien und eine greifbare Trennung der Bereiche. In einem 900-Pixel-Fenster bleiben Name, Grösse, Typ und Datum in beiden Listen erreichbar, auch mit einer vertikalen Scrollleiste. Bei wenig Platz bleibt die Datumssortierung verfügbar und der Tooltip zeigt die volle Zeitangabe. Manuell gewählte Spaltenbreiten bleiben beim Vergrössern erhalten. NAV-06 bestand im Linux-Paket. Die Prüfung manuell gewählter Spaltenbreiten bei kleiner Fenstergrösse bleibt in PROP-06 offen. |
| Pfadeingabe | Die App prüft absolute Ordnerpfade, `file:`-URLs und Archivpfade vor der Navigation wie Build 709. Die Prüfung läuft in einem abbrechbaren Hilfsprozess und endet bei Zeitüberschreitung. Ungültige oder unlesbare Pfade ändern Ordner, Auswahl und Verlauf nicht. Eine spätere Antwort kann einen neu gewählten Tab oder Ordner nicht ersetzen. Der Paket-Smoke-Test verwendet die Pfadeingabe vor einer GUI-Kopie. Die native Abnahme für NAV-05 bleibt offen. |
| Pfadleiste und Verlauf | Wie im Online-Bereich von macOS Build 709 zeigt die Pfadleiste den Namen der Verbindung mit dem Pfad innerhalb der Freigabe. An der Verbindungswurzel trägt auch der Tab diesen Namen. Oben endet die Navigation an deren Wurzel, auch beim Tastenkürzel. Bei langen lokalen Pfaden sind Anfang und Zielordner sichtbar. Im Eingabefokus lässt sich der vollständige Pfad auswählen, kopieren und bearbeiten. Rück- und Vorwärtsschaltflächen zeigen den Verlauf des aktiven Tabs. Nach erneutem Öffnen des aktuellen Ordners bleibt dessen Vorwärtsverlauf verfügbar. Die Qt-Tests auf macOS verwenden lokale Ordner und simulierte Verbindungen. NAV-03 und NAV-04 bestanden im Linux-Paket. Die Pfadeingabe und die Benennung aktiver Verbindungen bleiben in NAV-05 und NAV-11 offen. |
| Kopfzeile und kleine Fenster | Hilfe, Einstellungen, Übertragungen und Verbindungen sind wie im Mac-Referenzbuild direkt aus der Kopfzeile erreichbar. Die Dateibefehle folgen der Mac-Reihenfolge und den Farbgruppen. Bei wenig Platz werden Schaltflächen umgebrochen und der Fensterinhalt kann gescrollt werden. Die Server- und Werkzeugformulare haben eigene Scrollbereiche. Der Qt-Quelltest prüft 683 × 384 logische Pixel in Deutsch und Englisch mit beiden Farbschemata. Die Linux-Paketprüfung mit der tatsächlichen Desktop-Skalierung für PROP-06 steht aus. |
| Tastaturbedienung | Tab wechselt zwischen den Dateilisten. Escape leert die Auswahl oder kehrt aus der Warteschlange zur aktiven Dateiliste zurück. Strg+K fokussiert die Serveradresse, und Strg+Umschalt+T öffnet die Warteschlange. Strg+D dupliziert im selben Ordner über die Kopierwarteschlange mit Rückgängig. Zusätzliche Befehle navigieren zu Standardordnern, im Verlauf und zwischen Tabs. Strg+Umschalt+O bleibt die bisherige Ordnerauswahl, Dokumente öffnet Strg+Alt+O. Je 22 gezielte Qt-Tests aus der Linux- und der gemeinsamen Windows-Sammlung bestanden auf dem Mac mit Testadaptern für Linux-Mountdaten und exklusive Umbenennung. Die native Linux-Paketprüfung für PROP-05 und PROP-07 ist offen. |
| Tastatur in Verbindungen und Orte | Strg+F fokussiert den Filter. Enter wechselt zur Trefferliste. In Verbindungen öffnet Enter den gewählten Treffer und Strg+R aktualisiert die Liste bei aktivem Filter. In der Orte-Tabelle schaltet die Leertaste die Sichtbarkeit um und Entf entfernt die ausgewählte eigene Verknüpfung. Die Auswahl und der Zielordner mit Testinhalt wurden geprüft. Insgesamt bestanden je 28 ausgewählte Qt-Tests der Linux- und der gemeinsamen Windows-Sammlung auf dem Mac. Die Paketabnahme bleibt offen. |
| Reihenfolge in den Orte-Einstellungen | Wie in Build 709 lassen sich Zeilen per Ziehen oder mit Alt+↑ und Alt+↓ verschieben. Ausgeblendete Einträge lassen sich ebenfalls anordnen. Die Tabelle und die Orte-Leiste verwenden dieselbe gespeicherte Reihenfolge. Bei aktivem Filter ist das Umsortieren gesperrt. Der Qt-Test prüft den Neustart und eine Geräteaktualisierung während des Ziehens. Die native Abnahme für PLACE-03 bis PLACE-06 bleibt offen. |
| Sprachwahl | Das Dropdown enthält die 20 Sprachen aus Build 709 und die Systemsprache. Die Auswahl übersetzt Hauptfenster, Dateilisten, Ordnernavigation, Orte-Einstellungen, Übertragungen und Historie. Arabisch spiegelt die Hauptansicht. Die Eingabe von Dateipfaden und die Einrückung des Dateibaums behalten ihre technische Leserichtung. Teile der Spezialdialoge, anbieterspezifische Meldungen und Hilfe benötigen weitere Übersetzungen. Die native Linux-Paketabnahme für PROP-04 ist offen. |
| Auftragskarten per Tastatur | Strg+Umschalt+T fokussiert die Warteschlange. Pfeiltasten wählen die Karte auch über Seitengrenzen, Tab erreicht die Bedienelemente. Die Einzel- und Gruppenbefehle entsprechen den Aktionen in Build 709. Aus fertigen Karten lässt sich der Zielordner öffnen oder die Karte ausblenden. Entf in der Warteschlange wirkt nur auf die Kartenansicht. Die native Prüfung für JOB-14 und PROP-07 steht aus. |
| Suche, Vergleich und Umbenennen | Modale Werkzeuge mit der Feldanordnung aus der Mac-Referenz, lokalisierten Bedienelementen und einer Liste, die sichtbare Zeilen bei Bedarf abruft. Die Suche akzeptiert auch `file:`-URLs. Treffer werden im ursprünglichen Dateibereich markiert. Suche und Vergleich prüfen beobachtete lokale Ordner vor der Ergebnisanzeige erneut. Ein ersetzter Ordnertreffer wird bei der späteren Auswahl erkannt. Lesefehler beim Vergleich stehen am betroffenen Eintrag und in einem aufklappbaren Hinweisfeld. Prüfsummen für Online-Dateien werden in einem abbrechbaren Hilfsprozess berechnet. Die Linux-Paketprüfung der Werkzeugfälle bleibt offen. |
| Drag-and-drop | Strg und Umschalt übersteuern den eingestellten Ziehmodus. Dateiliste und Baum zeigen beim Ziehen aus anderen Anwendungen das Ziel und scrollen beim Verweilen am Rand. Ein gespeicherter Nachweis schützt lokale Quell- und Zielpfade vor einem Austausch vor Jobbeginn. FILE-03 bestand mit fünf Mausgesten. Die Prüfung mit Thunar und Ristretto belegt einen Teil von FILE-13. Weitere Zielanwendungen und Online-Orte sowie FILE-14 bleiben offen. |
| Ziehen aus Archiven | Dateien und Ordner lassen sich aus geöffneten Archiven herauskopieren. Innerhalb der App sind Namenskonflikte und Rückgängig in die Extraktion eingebunden. Andere Anwendungen erhalten vorübergehende Datei-URLs. ARCH-09 bestand mit ZIP und TAR im eigenen Dateibereich und in Thunar. |
| Archivordnerbaum | Beim Öffnen eines Archivs stehen seine Ordner im Baum des aktiven Dateibereichs. Klick, Enter, Pfadleiste und Verlauf wählen denselben Pfad. Dateiliste und Baum verwenden dieselben gelesenen Archivdaten und dieselbe Einstellung für versteckte Einträge. Bei einem Online-Archiv beziehen sich beide auf dieselbe verifizierte lokale Kopie. Beim Verlassen des Archivs erscheint der vorhandene Dateisystembaum wieder. Qt-Quelltests decken auch den Austausch eines Archivs und verspätete Ergebnisse ab. Die native Linux-Paketprüfung für ARCH-01 bleibt offen. |
| Archiveigenschaften und Vorschau | Das Eigenschaftenfenster zeigt für ZIP, TAR-Varianten, 7z und RAR den Pfad und die bekannten Metadaten des gewählten Eintrags. Bei Ordnern zeigt es den Inhalt unter dem gewählten Pfad, auch bei impliziten Ordnern. Vorschau, Eigenschaften und F5 prüfen den Archivstand aus der Dateiliste. Schreibaktionen sind im Archiv deaktiviert. Die App räumt eigene Vorschaukopien beim Wechsel oder Schliessen auf. Die Linux-Paketabnahme für ARCH-08 und MEDIA-11 ist offen. |
| ZIP-Erstellung und Entpacken | Der Speicherdialog schlägt einen Namen aus der Auswahl vor und erlaubt einen anderen Speicherort. Bestätigte Ersetzungen sind rückgängig zu machen. Die Eingabeliste entsteht vor dem Schreiben, auch beim Speichern im ausgewählten Ordner. Bei direktem Google Drive verwendet sie die verifizierten Originalobjekte und die Exportdateien nativer Dokumente. Online-Ziele aus OpenCommander verwenden gespeicherte Uploads für ZIP-Dateien und entpackte Ausgaben. Die App prüft gewählte Cloud-Archivversionen und berücksichtigt bei Namenskonflikten auch die Dateiliste des Anbieters. Die Historie zeigt Teilfehler und erlaubt die Rücknahme bereits ausgegebener Einträge. ARCH-04 bestand im Linux-Paket. Die Paketabnahme für ARCH-02 und ARCH-03 bleibt offen. |
| Eigenschaften und Ordnergrösse | Bei eindeutig zugeordneten Online-Orten stammen Pfad, Typ, Grösse und Zeitangaben vom Anbieter. Die Abfrage prüft die Objekt-ID aus der Auswahl. Auf Klick ermittelt die App die Ordnergrösse abbrechbar und prüft die Ordner-ID vor und nach dem Lesen. Links und private Wiederherstellungsordner werden ausgelassen. Teilresultate nennen Grenze oder Lesefehler. Die Paketprüfung mit NAS und Cloud für PROP-01 und PROP-03 bleibt offen. |
| Dateien öffnen | Normale Dokumente gehen an die Standardanwendung. Beim externen Öffnen einer direkten Online-Datei wählt der Nutzer zuerst den lokalen Speicherort der bearbeitbaren Kopie. Linux verwendet danach die asynchrone GIO-Übergabe aus dem Hosthelfer. Bei einer abgelehnten Übergabe bietet der Fehlerdialog die native Programmauswahl für dieselbe Datei an. Die Textvorschau begrenzt die gelesenen Bytes und erhält vollständige UTF-8-Zeichen bis zum Schnitt. Leertaste öffnet bei Ordnern und Archivcontainern die Eigenschaften. Die Linux-Paketabnahme für FILE-10 und MEDIA-10 steht aus. |
| PDF-Vorschau | Die Leertaste öffnet lokale, archivierte und online gespeicherte PDFs im gemeinsamen Qt-Betrachter mit Seitenauswahl und Zoom. Passwortgeschützte PDFs lassen sich im Vorschaufenster entsperren. Auf Online-Pfaden zeigt die App den laufenden Download an und beendet ihn beim Schliessen. Qt-Quelltests prüfen Seiten, Zoom, Dateiübergabe, Abbruch und temporäre Kopien. Die Paketabnahme für MEDIA-10 ist offen. |
| Medienvorschau | Audio und Video haben Wiedergabe-, Zeit- und Lautstärkeregler. Die App übernimmt Lautstärke und Stummschaltung beim nächsten Öffnen. Die Pfeiltasten auf einem Regler ändern dessen Wert, ausserhalb der Regler wechseln sie das Medium. Der Betrachter zeigt bereits geladene Bytes und räumt verspätete Downloads auf. Lokal gebundene Bildvorschauen prüfen den tatsächlich geöffneten Dateideskriptor und erkennen einen zwischenzeitlichen Austausch. Direkt verbundene Cloud-Orte prüfen die Anbieterversion. Online-Entfernen ist als Anbieter-Papierkorb beschriftet. Die Linux-Paketabnahme für MEDIA-04 bis MEDIA-07 steht aus. |
| Miniaturen in Dateiliste und Historie | Die Dateilisten nutzen zwei Ladeplätze für sichtbare Zeilen. Ausserhalb der Ansicht werden laufende Downloads und Videodecoder abgebrochen. Cache-Treffer berücksichtigen die lokale Dateiversion oder Anbieter-Metadaten. Ohne stabile Anbieter-Version gilt der Cache für die aktuelle Ordneranzeige. Historienkarten nutzen einen eigenen Ladeplatz mit lokalen Dateikandidaten. Die Paketabnahme für MEDIA-12 bleibt offen. |
| Textvorschau und Entfernen | Die begrenzte Textvorschau liest in einem abbrechbaren Hilfsprozess. Bei direkt verbundenen Cloud-Orten lädt sie nur den benötigten Anfang. Externes Öffnen langer Texte lädt die vollständige bestätigte Version. Entfernen aus Text-, PDF- und Medienvorschauen prüft vor dem Verschieben die Identität des bestätigten lokalen Eintrags oder die Anbieter-Metadaten. Der wartende Auftrag, ein Versionswechsel und die Wiederherstellung sind in der Vorschau beziehungsweise der Historie sichtbar. Die Paketabnahme für MEDIA-07 und MEDIA-10 steht aus. |
| Historie und OpenCommander-Papierkorb | Die Historie zeigt wie Build 709 vertikale Karten mit 50 Einträgen pro Seite. Der Orte-Eintrag „Papierkorb“ fokussiert die gefilterte Ansicht im Hauptfenster. Anbieter-Papierkörbe bleiben über ihren Link in der allgemeinen Historie erreichbar. Rückgängig bindet sich an die Vorgangs-ID. Bekannte Rücknahmekonflikte und neu erfasste Dateisystemfehler erscheinen in der gewählten Sprache. TRASH-04 und TRASH-08 bestanden im Linux-Paket. TRASH-06 und TRASH-09 bleiben offen. |
| Prüflisten im Paket | Der Linux-Build übernimmt die 191 Abnahmefälle und 300 Regressionsbefunde aus dem Checkout. Die Archivprüfung vergleicht den Inhalt beider CSV-Dateien mit den Quellen. Tests akzeptierten übereinstimmende Archivdateien und wiesen eine veraltete Fassung zurück. |

Beim Abgleich der Orte-Einstellungen bestanden auf dem Mac 216 Qt-Quelltests
und 164 Prüfungen für Orte, Desktop-Einbindung und Server aus den Linux- und
gemeinsamen Windows-Sammlungen. Beide Läufe übersprangen je sechs Fälle.
Nach dem Einbau der Systemsprache bestanden zunächst 26 gezielte Qt-Nachtests.
Die Qt-Mausgeste verwendet eine simulierte native Übergabe. Die
Dialogaufnahmen zeigen nur das App-Fenster. Hell- und Dunkelmodus wurden mit
720 × 520 Pixeln geprüft, die kompakte Ansicht mit 560 × 384 Pixeln. Die
sichtbare Bedienung im Linux-Paket bleibt zu prüfen.

Der Desktop-Katalog übernimmt gemeinsame Texte aus dem Mac-Referenzcommit.
Für die 18 zusätzlichen Sprachen enthält er je 308 Qt-Texte. Der
Quelltest schaltet die Sprachen in der geöffneten App um und kontrolliert
unter anderem Dateispalten, Werkzeugleiste, Ordner-Tabs, Reihenfolge bei
Arabisch und die gespeicherte Auswahl. Auf dem Mac bestanden 66 gezielte
Qt-Tests und 16 Paketprüfungen aus der Linux- und der gemeinsamen
Windows-Sammlung. Der App-Starttest prüfte auch die tatsächlich sichtbare
französische Kopierschaltfläche. Der Start aus dem nativen Paket bleibt offen.

Ein Folgetest prüft den Sprachwechsel bei sichtbarer Historie und auf der
zweiten Übertragungsseite. Beim simulierten vollen Datenträger bleibt eine
erfolgreiche Teilkopie erhalten. Die Historie zeigt die französische
Zusammenfassung und unter Info die technische Originalmeldung. Ein
Wiederaufnahmetest prüft die unveränderte erste Zieldatei, die fertige zweite
Datei und das gespeicherte Fehlerprotokoll des ersten Versuchs. Auf dem Mac
bestanden je 84 gezielte Läufe in der Linux- und der gemeinsamen
Windows-Sammlung sowie 77 zusätzliche Dateisystem-, Format- und Pakettests.

Für den Verbindungsdialog prüft der Quelltest den Sprachwechsel bei aktivem
Suchfilter mit erhaltener Auswahl. Arabisch spiegelt den Dialog. Die
Adresszeile bleibt von links nach rechts lesbar. Bei der WebDAV-Anmeldung
bleiben Eingabe, Authentifizierungsart und Schlüsselbundoption beim Wechsel
auf Französisch erhalten. Der lokale HTTPS-Test öffnet die direkte Anmeldung
mit Enter, unterscheidet abgelehnte Zugangsdaten und Zertifikatsfehler und
vergleicht die Bytes nach Upload, Umbenennen und Rückdownload. Abbrechen
schliesst den inaktiven Dialog und leert das eingegebene Passwort oder Token.
Ein separater Test prüft Abbrechen während einer laufenden Cloud-Anmeldung.
Die App-Aufnahmen für Hell und Dunkel zeigen die beiden WebDAV-Aktionen bei
660 × 580 und 560 × 384 Pixeln. Nach den Dialogkorrekturen bestanden auf dem
Mac 36 gezielte Linux-Quelltests, 35 Tests der gemeinsamen Windows-Sammlung
mit einem übersprungenen Fall und 19 Tests zur Abbruchbehandlung. Die native
Linux-Desktop-Einbindung ist separat zu prüfen.

Die Werkzeugdialoge übernehmen die gewählte Sprache für Feldbeschriftungen,
Suchoptionen, Vergleichszustände und die wichtigsten Aktionen. Die
Qt-Aufnahmen der Suche in Französisch und Arabisch zeigen das App-Fenster
mit einem Treffer und Pfad. Arabisch ordnet Beschriftungen und Pfeil von
rechts nach links an. Der direkte Vergleich mit den Bildern in
`780b6e6` berücksichtigt, dass diese Aufnahmen vor Build 709 entstanden.
Die Anordnung in Build 709 wurde zusätzlich im Controller geprüft.

Ein Suchtest tauscht einen noch nicht gelesenen Unterordner gegen einen
symbolischen Link aus. Ein weiterer Qt-Test ersetzt einen bereits gelisteten
Ordnertreffer und prüft, dass der Ersatz nicht markiert wird. Beim reinen
Dateisystemvergleich und beim Vergleich mit einem Cloud-Ort verwerfen die
Tests das Ergebnis, wenn ein lokaler Ordner nach dem Einlesen ersetzt wird.
Die kleinen Originaldateien bleiben lesbar und behalten ihren Inhalt. Auf
dem Mac bestanden je 140 ausgewählte Tests der Linux- und der gemeinsamen
Windows-Sammlung mit je einem übersprungenen Fall. Neun weitere Qt-Prüfungen
deckten unter anderem kompakte Fenster, Sprache und Cloud-Suche ab.

Abgeschlossene und abgebrochene Auftragskarten erscheinen wie in Build 709
auch nach dem App-Neustart. Die Details zeigen Erstellungszeit, den
Übertragungsweg und den letzten bekannten Fortschritt. Verbundene
Online-Pfade verwenden die Namen der Verbindungen. «Alle abgeschlossenen
entfernen» entfernt erfolgreiche Karten. Abgebrochene Karten lassen sich
einzeln entfernen. Beide Aktionen lassen Dateien und Historie verfügbar.
Ein fehlgeschlagener Journaleintrag lässt den Auftrag wiederaufnehmbar.
Der Quelltest injiziert einen SQLite-Schreibfehler nach der Veröffentlichung
und prüft nach Fortsetzung genau eine Zielkopie sowie Rückgängig.

Für REC-03 speichern Ordnerkopien auf unterstützten lokalen Dateisystemen
vor der letzten Umbenennung einen Beleg aus der Verzeichnisidentität und
den bereits berechneten Prüfsummen der Dateien. Ein neuer Prozess kann damit
auch einen leeren Ordner abschliessen und die fertige Kopie rückgängig machen.
Die App erkennt ein fehlendes oder ersetztes Ziel und einen anderen Inhalt
bei gleicher Grösse und gleichem Änderungszeitpunkt. Fehlt eine stabile
Erstellungszeit, zeigt die App den unterbrochenen Auftrag zur Prüfung an.
Die Tests beenden ausschliesslich einen isolierten Kopierprozess. Auf dem Mac
nutzen sie echte APFS-Testordner und einen Adapter für Linux-Mountdaten und
exklusive Umbenennung. Die Linux- und gemeinsamen Windows-Sammlungen
ergaben 247 bestandene Datei- und Wiederaufnahmetests bei 22 Überspringungen
sowie 134 bestandene Qt-Tests für Warteschlange, Drag-and-drop und Historie.
Die Abnahme der Linux-Variante von `statx` und der
sichtbaren Wiederaufnahme im Linux-Paket bleibt offen. [Linux statx(2)](https://man7.org/linux/man-pages/man2/statx.2.html)

Beim bestätigten lokalen Ersetzen speichert der Auftrag vor der ersten
Umbenennung die Prüfnachweise für die neue Kopie und die bisherige Version.
Fortsetzen funktioniert vor der Sicherung, zwischen Sicherung und
Veröffentlichung sowie nach der Veröffentlichung. Rückgängig
prüft beide Versionen. Explizites Abbrechen vor der Veröffentlichung stellt
eine bereits gesicherte bisherige Version wieder her. Nach Veröffentlichung
bleiben die Kopie und ihre Sicherung für Rückgängig erhalten. Bei einem
abgebrochenen Verschieben bleibt in diesem Fall auch die Quelle erhalten.
Ein belegter Zielpfad oder geänderte Bytes halten den Auftrag an. Die
Linux- und gemeinsamen Windows-Quelltests verwenden auf dem Mac isolierte
Kopierprozesse und kleine Dateien. Es bestanden 275 Datei- und
Wiederaufnahmetests bei 22 Überspringungen, 99 Cloud- und Archivtests sowie
234 Qt-Tests. Der Live-Nachtest im Linux-Paket bleibt offen.

Beim Abbruch zwischen Cloud-Veröffentlichung und Bestätigung meldet die
Karte «Ziel ungeprüft». Der Qt-Test prüft, dass Rückgängig den
unbestätigten Eintrag erhält. Ein zweiter Test bricht nach Bestätigung
des ersten Eintrags ab. Rückgängig nimmt diesen Eintrag zurück. Beide
Tests vergleichen die Testdatei und das unveränderte Quellarchiv. Die
Qt-Sammlungen für Linux und Windows bestanden auf dem Mac mit je 142 Fällen.
Die gemeinsame Quellsammlung zu Wiederaufnahme und Abbruch bestand mit
137 Fällen, vier plattformspezifische Varianten wurden übersprungen.
Die native Linux-Abnahme von JOB-15 und der Cloud-Abbruchfälle steht aus.

Der Ordnerbaum verbundener Cloud-Orte beginnt wie in Build 709 an der
Verbindungswurzel. Die Dateiliste liefert die Kinder des aktuellen Ordners.
Weitere Zweige werden beim Aufklappen über denselben Anbieter geladen. Klick,
Enter, Zurück und Vorwärts synchronisieren Baum und Dateiliste. Ein
Tabwechsel zu einem anderen Ort bricht offene Zweigabfragen ab.
Qt-Tests auf macOS prüften diese Abläufe, die Anzeige versteckter Ordner,
das Aufklappen beim Ziehen, die Dateibytes am Drop-Ziel und die Ablehnung
eines inzwischen ausgetauschten Zielordners. Die Anbieterantworten waren
simuliert. Der Qt-Screenshot zeigt einen Online-Ordnerbaum neben einer
lokalen Ansicht. Die native Abnahme für NAV-13 bleibt offen.
Auf dem macOS-Testhost bestanden 61 Qt-Fälle mit dem Linux-Einstieg und
61 mit dem gemeinsamen Windows-Einstieg. Zusätzlich bestanden 107
Quelltests zu Drive, Cloud-Rücklesen und Paketprüfung, ein
plattformspezifischer Test wurde übersprungen.

Wie in macOS Build 709 erzeugt Strg+D bei verbundenen Online-Orten eine Kopie
im selben Ordner mit «Kopie» oder «copy» im Namen. Für belegte Namen zählt die
App weiter. Die Qt-Prüfung hat die Tastenkombination, deutsche Dateinamen,
englische Ordnernamen mit Punkt, einen nur beim Anbieter sichtbaren
Namenskonflikt und Rückgängig mit kleinen Testdateien geprüft. Ein wartender
englischer Auftrag behielt beim Fortsetzen seine Sprache und Auftrags-ID.
Historienkarten und Details zeigen die verbundenen Orte mit Namen und
relativem Pfad. Rückgängig verwendet den gespeicherten Speicherpfad.
Auf macOS bestanden 232 Linux-Quelltests und 257 gemeinsame Windows-Tests
(12 übersprungen).
Die eigentliche Linux-Paketprüfung für FILE-18 bleibt offen.

Für PDF-Vorschau, Textvorschau, Archivöffnung und Hilfe bestanden 14 Linux-Quelltests
einschliesslich Paket-Audit und 12 Tests der gemeinsamen Windows-Sammlung auf
dem Mac mit Qt offscreen. Der Online-Pfad nutzte eine lokale Testdatei und den
echten Download-Helfer. Für den Abbruch erzeugte ein Testadapter eine Teilkopie.
Schon im Ausgangsstand instabile Kontextmenü- und Öffnen-Tests bestanden separat.

Für die Auftragskarten bestanden je 20 gezielte Prüfungen der Linux- und der
gemeinsamen Windows-Sammlung auf macOS mit Qt offscreen und Testadaptern für
Dateisystem und Mountdaten. Die Tastaturprüfung nutzt kleine lokale Dateien,
vergleicht den Inhalt am Ziel und nimmt nach dem Ausblenden der Karten eine
Kopie über Rückgängig zurück. Die markierte Karte bleibt auch über einen
Seitenwechsel in einer 683 × 384 Pixel grossen Testansicht sichtbar.

Bei bestätigten Cloud-Kopien, ZIP-Uploads und Cloud-Extraktionen speichert die
Historie die vom Anbieter gelesenen Objekt-IDs und Versionsmetadaten. Beim
Rückgängigmachen vergleicht sie diese mit einer frischen Abfrage, zusätzlich
zum Vergleich der lokalen Kopie und einer allfälligen Ersetzungssicherung.
Wird die Bestätigung nach der Veröffentlichung abgebrochen, bleiben die
Kopien und der Hinweis in der Historie erhalten. Die Qt-Prüfung verwendet
eine simulierte Anbieterantwort und gleichbleibende Bytes und Zeitstempel im
Mount. Sie prüft einen Austausch des Objekts, eine Verbindungsunterbrechung
und die spätere erfolgreiche Rücknahme. Auf macOS bestanden 170 Linux-Quelltests
und 195 Tests der gemeinsamen Windows-Sammlung (12 übersprungen). Die native
Abnahme für TRASH-06 bleibt offen.

Bei Cloud-Verschiebungen prüft die App den bestätigten Zielbeleg auch vor der
Bereinigung der Quellsicherung. Bei einer direkten Verschiebung innerhalb
derselben verbundenen Freigabe vergleicht sie die ursprünglichen Objekt-IDs am
Ziel. Bei Ordnern gilt das auch für die enthaltenen Einträge. Rückgängig prüft
den Beleg, bevor es Quelldaten zurückverschiebt, eine Ersetzungssicherung
einspielt oder das native Google-Dokument zurückholt.
Quell- und Qt-Tests auf macOS simulierten den Austausch am Ziel während der
Bereinigung sowie vor Rückgängig. Sie prüften auch, dass der Auftrag nach
erneutem Öffnen bei einer weiterhin anderen Objekt-ID angehalten bleibt und
die Quell- und Ersetzungssicherung ihren Inhalt behalten. Die native
Linux-Abnahme für REC-10 und TRASH-06 bleibt offen.
Auf dem Mac bestanden 203 Linux-Quelltests und 228 Tests aus der gemeinsamen
Windows-Sammlung (12 übersprungen).

Für Historie, Vorschau-Entfernung und Rücknahme bestanden je 24 gezielte
Prüfungen der Linux- und der gemeinsamen Windows-Sammlung auf macOS mit Qt
offscreen und Dateisystemadaptern. Abgedeckt sind unter anderem die lokale
Wiederherstellung, getrennte Anbieter-Einträge mit simuliertem Browseraufruf,
ein gespeicherter Rücknahmekonflikt mit Sprachwechsel und ein erfolgreicher
zweiter Versuch. Die Paginierung wurde mit 1.000 synthetischen Metadatensätzen
und die Bedienelemente mit einer kompakten Testansicht geprüft.

Für Pfadeingabe, Navigation, zugehörige Archivfälle und Paketprüfroutinen
bestanden je 22 gezielte Prüfungen der Linux- und der gemeinsamen
Windows-Sammlung auf macOS mit Qt offscreen. Der Quell-Smoke-Test öffnete
einen per `file:`-URL eingegebenen Testordner und kopierte daraus einen
Ordner mit geprüften Inhaltsbytes. Abbruch, Zeitlimit und ein zwischenzeitlich
gewechselter Tab wurden mit kleinen Testpfaden und Verzögerungsadaptern geprüft.

Für Sammelkonflikte, Zwischenablage, Auftragssteuerung und sichere
Wiederaufnahme bestanden je 31 gezielte Prüfungen der Linux- und der
gemeinsamen Windows-Sammlung auf macOS mit Qt offscreen. Wiederhergestellte
und unangetastete Dateien wurden byteweise mit den Testquellen verglichen.
Der NTFS-Fall verwendet eine simulierte Linux-Mounttabelle mit geänderter
Gerätenummer. Die Prüfung am physischen Laufwerk steht aus.
Die vollständige Suite zur Wiederaufnahme umfasste 49 erfolgreiche Fälle
mit Darwin-Dateisystemadapter, einschliesslich der Fortsetzung in einem
frischen Prozess mit erneut geöffnetem Journal.

Für Suche, Ordnervergleich, Mehrfach-Umbenennen, Pfadeingabe und Vorschauen
bestanden 40 gezielte Linux-Quelltests und 38 Tests der gemeinsamen
Windows-Sammlung auf macOS mit Qt offscreen und Dateisystemadaptern. Zwei
POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen. Geprüft
wurden 2’500 synthetische Suchtreffer, die sichtbare Kennzeichnung eines
Lesefehlers und der Abbruch eines blockierenden Hilfsprozesses. Der
Quell-Smoke-Test bestand ebenfalls. Die native Paketabnahme steht aus.

Für Freigabelinks, Anbieter-Papierkorb, Cloud-Listen und die zugehörigen
Profile bestanden auf dem Mac 95 gezielte Linux-Quelltests und 91 Tests der
gemeinsamen Windows-Sammlung. Vier Linux-spezifische Tests zur
Mount-Erkennung sind in der Windows-Sammlung ausgenommen. Die simulierten
Anbieter prüften Konto- und Versionswechsel, mehrdeutige Namen, falsche
Linkziele und den Abbruch nach dem Absenden. Die sichtbare Abnahme am
Linux-Paket und die Prüfung echter Links bleiben offen.

Für Eigenschaften, Ordnergrösse und angrenzende Pfad-, Cloud- und Archivfälle
bestanden auf dem Mac 72 gezielte Linux-Quelltests und 67 Tests der gemeinsamen
Windows-Sammlung. Fünf Linux-spezifische Mount-Tests wurden in der gemeinsamen
Sammlung übersprungen. Der Quell-Smoke-Test prüfte die Berechnung im separaten
Hilfsprozess. Kleine lokale Ordner und simulierte Cloud-Metadaten deckten
symbolische Links, Wiederherstellungsordner, Teilresultate, Abbruch und den
zwischenzeitlichen Austausch des ausgewählten Ordners ab. Die native Prüfung
des Linux-Pakets mit NAS und Online-Konten steht aus.

Für Medien, Vorschauen und angrenzende Cloud- und Pfadfälle bestanden auf
dem Mac 63 Linux-Quelltests und 61 Tests der gemeinsamen Windows-Sammlung.
Zwei POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen.
Getestet wurden eine kurze WAV, ein kleines MP4, verspätete Antworten,
Fortschritt vor Abschluss des Hilfsprozesses und der Anbieter-Papierkorb
mit simuliertem OneDrive und pCloud. Der erste Nachtest hing beim direkten
Qt-Audiostopp. Nach der Umstellung auf Qt-Ereignisse bestanden Wiedergabe,
Pause, Zeitleiste, Neustart der Wiedergabe und Schliessen in beiden Läufen.

Im Nachtest bedient die Tastatur am Lautstärkeregler den Ton der Vorschau.
Das erneute Öffnen übernimmt Lautstärke und Stummschaltung. Ein lokales
Bild wird durch eine kleine andersfarbige Datei ersetzt, einmal vor dem
Öffnen und einmal während des Ladens. Die App zeigt in beiden Fällen die
Versionsmeldung und sperrt Entfernen. Eine benannte Pipe mit Bildendung
wird beim Prüfen des Dateideskriptors abgelehnt. Die Mediennavigation
überspringt native Google-Dokumente mit Bildendung. Die simulierte
PDF-Vorschau auf einem Netzlaufwerk zeigt 12 von 60 Bytes und räumt beim
Schliessen die Teilkopie auf. Die App-Lautstärke steuert den eigenen
Audiokanal. Die kompakte Qt-Aufnahme in Französisch zeigt die Regler bei
560 × 384 Pixeln mit sichtbarem Stummschalt-Symbol im Dunkelmodus. Auf dem
Mac bestanden 62 Linux-Quelltests und 60 Tests der gemeinsamen
Windows-Sammlung mit zwei übersprungenen Fällen. Die native Paketprüfung
steht aus. [Qt-Audioausgabe](https://doc.qt.io/qt-6/qaudiooutput.html)

Für Vorschau, Entfernen, Historie und verwandte Dateioperationen bestanden
auf dem Mac 116 Linux-Quelltests und 105 Tests der gemeinsamen
Windows-Sammlung. Elf Fälle mit Linux-/POSIX-spezifischen Erwartungen lässt
die Windows-Sammlung aus. Die Laufzeitadapter verwendeten APFS für
exklusive Umbenennung und `F_GETPATH` für lokale Dateideskriptoren. Die Tests
belegten den Austausch einer Datei in der Warteschlange, die Wiederherstellung
der Originalbytes, Entfernen eines symbolischen Links und Abbruch eines
blockierten Text-Leseprozesses. Die native Linux-Paketprüfung steht aus.

Für Miniaturen, Historie, Vorschauen und Cloud-Listen bestanden auf dem Mac
102 Linux-Quelltests und 100 Tests der gemeinsamen Windows-Sammlung. Zwei
POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen. Zwei
kleine BMP-Dateien prüften den Versionswechsel bei identischer Grösse und
Zeit. Eine Liste mit 48 synthetischen Zeilen prüfte zwei gleichzeitige
Leseaufträge, Wechsel der sichtbaren Zeilen und den Abbruch. Die native
Linux-Paketprüfung der Anzeige mit echten Konten steht aus.

Für ZIP, Archivauswahl und Extraktion bestanden auf dem Mac 48
Linux-Quelltests und 44 Tests der gemeinsamen Windows-Sammlung. Vier Fälle
mit POSIX-spezifischen ZIP-Namensfixtures wurden in der Windows-Sammlung
übersprungen. Die Qt-Tests durchliefen Speicherauswahl, Beide behalten,
Ersetzen und Rückgängig. Kleine Archive prüften auch begrenzte Eingaben,
leere Ordner, geänderte Dateien sowie Abbruch vor der Veröffentlichung.
Der Quell-Smoke-Test erstellte ein ZIP und verglich den Inhalt beim Öffnen.
Die native Linux-Paketprüfung mit eingebundenen Online-Zielen steht aus.

Ergänzend bestanden 115 Linux-Quelltests und 111 Tests der gemeinsamen
Windows-Sammlung auf dem Mac mit Testadaptern. Vier POSIX-spezifische
ZIP-Namensfälle wurden in der Windows-Sammlung übersprungen. Mit
simulierten Google-Drive-Antworten prüften die Qt-Tests die Archivbytes von
nativen Dokumenten und Binärdateien, verschachtelte und leere Ordner,
Rückgängig nach Ersetzen und den Abbruch bei geänderter Objektidentität.
Der Starttest der Qt-App bestand ebenfalls auf dem Mac. ARCH-03 bleibt bis
zur Prüfung des Linux-Pakets mit einem echten Google-Konto offen.

Für ZIP-Uploads in der Qt-App wurden vier Neustartfälle mit simuliertem
OneDrive geprüft. Ein neuer Upload und ein bestätigtes Ersetzen verwendeten
nach dem Neustart das bereits gespeicherte Archiv mit identischem SHA-256.
Rückgängig stellte die vorige Zieldatei wieder her. Eine geänderte
Anbieter-ID und ein nur in den Anbieter-Metadaten sichtbarer Namenskonflikt
hielten den Auftrag an. Abbrechen entfernte die temporären Daten.
Auf dem Mac bestanden mit Testadaptern 100 Linux-Quelltests,
96 Tests der gemeinsamen Windows-Sammlung und 49 Tests zur Wiederaufnahme.
Vier POSIX-spezifische Archivtests wurden in der Windows-Sammlung übersprungen.
Die Prüfung mit echten Cloud-Konten im Linux-Paket bleibt offen.

Für die Extraktion aus Online-Orten prüfte die Qt-App sechs Fälle mit
simuliertem OneDrive. Der Stapel behielt Namenskonflikte getrennt und
übernahm nur verifizierte Archivversionen. Ein Versionswechsel, eine
abweichende Prüfsumme und ein beschädigtes Archiv liessen die übrigen
Archive weiterlaufen. Leere Archive erschienen als Fehler in der Historie.
Ein abgebrochener Download wurde beendet und seine lokale Teildatei
entfernt. Bereits ausgegebene Dateien liessen sich rückgängig machen.
Auf dem Mac bestanden 97 Tests der Linux-Sammlung und 92 Tests der
gemeinsamen Windows-Sammlung. Fünf POSIX-spezifische Tests wurden in der
Windows-Sammlung übersprungen. Der Qt-Starttest und ein rclone-Test gegen
einen lokalen HTTP-Server mit überprüfter Bytebegrenzung bestanden ebenfalls.
Die native Linux-Prüfung mit einem echten Cloud-Konto steht aus.

Für das Entpacken zu Online-Zielen prüfte die Qt-App den Neustart nach dem
ersten veröffentlichten Eintrag mit je einem lokalen und einem
simulierten Dropbox-Archiv. Die restliche Ausgabe wurde aus der
gespeicherten Kopie hochgeladen. Ein Konflikt, der nur in der Dateiliste
des Anbieters sichtbar war, erhielt einen eigenen Namen. Nach Abbruch
unmittelbar nach der Veröffentlichung war Rückgängig verfügbar. Ein Wechsel
der Zielordner-ID und veränderte Zwischenbytes stoppten den Auftrag.
Ein vollständig fehlgeschlagener Stapel erschien in der Historie.
Die Tests verwendeten ein simuliertes OneDrive-Ziel. Auf dem Mac bestanden
mit Testadaptern 125 Tests der Linux-Sammlung, 120 Tests der gemeinsamen
Windows-Sammlung und 49 Tests zur Wiederaufnahme. Fünf POSIX-spezifische
Fälle wurden in der Windows-Sammlung übersprungen. Der Qt-Starttest bestand.
Die native Paketabnahme mit echten Anbietern steht aus.

Für das Öffnen von Online-Archiven bestand der Qt-Test mit einem simulierten
OneDrive-Archiv. Nach einem Versionswechsel und einer simulierten Trennung
zeigte die Vorschau weiterhin die ursprünglichen Bytes. Beim Schliessen der
Archivansicht wurde ihre temporäre Kopie freigegeben. Vorwärts öffnete die
aktuelle Anbieterversion. Die App brach einen laufenden Download beim
Ordnerwechsel ab und behielt bei einem beschädigten Archiv die Dateiliste.
Eine bereits eingeplante Extraktion aus dem geöffneten Archiv arbeitete
nach dem App-Neustart mit der gesicherten Eingabe weiter.
Auf dem Mac bestanden mit Testadaptern 144 Tests der Linux-Sammlung,
136 Tests der gemeinsamen Windows-Sammlung und 49 Wiederaufnahmetests.
Fünf POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen.
Der Qt-Starttest bestand. Die Live-Abnahme im Linux-Paket steht aus.

Die Vorschau direkt verbundener Cloud-Dateien prüft die Anbieterkennung und
die Dateiversion vor und nach dem Lesen. Verfügbare Prüfsummen werden bei
vollständigen Downloads verglichen. Neun neue Qt-Fälle mit simuliertem
OneDrive prüften Miniatur- und Bildpixel, einen Versionswechsel, eine
abweichende Prüfsumme, eine entfernte Verbindung, das Grössenlimit,
PDF-Abbruch und lokale Audiowiedergabe. Ein UTF-8-Test an der 2-MiB-Grenze
belegte die begrenzte Textvorschau und die vollständige externe Übergabe.
Die vorhandenen Papierkorbtests für OneDrive und pCloud verwenden denselben
geprüften Download vor der Aktion. Auf dem Mac bestanden 114 Tests der
Linux-Sammlung und 102 Tests der gemeinsamen Windows-Sammlung. Der
Qt-Starttest bestand. Die Live-Abnahme im Linux-Paket bleibt offen.

Kopieren und Ausschneiden direkt verbundener Cloud-Dateien behalten die
Anbieterkennung und Version aus der ursprünglichen Auswahl. Eine aktualisierte
Ansicht kann die Auswahl aus der Zwischenablage nicht durch einen gleichnamigen
Eintrag ersetzen. Die Dateiliste eines Online-Ordners bleibt über die Pause
eines Auftrags hinweg gespeichert. Die Warteschlange prüft sie erneut vor dem
Ersetzen eines Ziels und vor dem Entfernen einer kopierten Quelle. Die
Datei-URLs in der Zwischenablage bleiben für andere Programme verfügbar.

Die Qt-Quelltests mit kleinen Testdateien prüften Kopieren und Verschieben für
alle fünf direkten Cloud-Dienste mit simulierten Anbieterantworten. Für
Ordner wurden leere Unterordner, identische Zieldaten sowie Austausch eines
Untereintrags während der Kopie und nach einer Pause geprüft. Die Prüfungen
sind unter FILE-05 und CLOUD-03 erfasst. Auf macOS bestanden im
Qt-Offscreen-Modus 250 Prüfungen der Linux-Sammlung und 248 Prüfungen der
gemeinsamen Windows-Sammlung. Zwei POSIX-spezifische Windows-Fälle wurden
übersprungen. Der Qt-Starttest und die Prüfung der Prüflisten im Paketarchiv
bestanden mit Testdaten. Die Live-Abnahme am Linux-Paket bleibt offen.

ZIP-Erstellung prüft bei OneDrive, Dropbox, iCloud und pCloud die gewählte
Anbieterversion und lädt die Dateien in einen temporären Arbeitsordner. Sie
übernimmt leere Unterordner und verfügbare Änderungszeiten. Ein geänderter
Untereintrag stoppt die Erstellung vor dem Ersetzen eines vorhandenen ZIPs.
Für ein Online-Ziel speichert die Warteschlange das fertige Archiv. Ein
fortgesetzter Upload verwendet dieselben geprüften Bytes auch dann, wenn
die Quelle inzwischen fehlt. Die Quelltests unter ARCH-03 prüfen die
Anbieterantworten mit Testdaten sowie Ersetzen und Rückgängig. Auf macOS
bestanden 297 gezielte Prüfungen der Linux-Sammlung und 240 Prüfungen der
gemeinsamen Windows-Sammlung, mit sechs übersprungenen Fällen. Die
Live-Abnahme am Linux-Paket steht aus.

Das Ziehen aus direkten Cloud-Orten an andere Anwendungen bietet geprüfte
Kopien mit ihren ursprünglichen Namen an. Dateien und ganze Ordner werden
in einem temporären Arbeitsordner vorbereitet. Abbruch oder eine Änderung
der gewählten Version verhindert die Übergabe. Wird die Ziehaktion innerhalb
von OpenCommander beendet, verwendet die Warteschlange die ursprüngliche
Cloud-Auswahl und prüft sie erneut. Beim Wechsel zu einer fremden Anwendung
bleibt die Maustaste während der Vorbereitung gedrückt. Die Qt-Übergabe
braucht die fertigen lokalen Datei-URLs, während die Mac-Version
Finder-Dateiversprechen verwendet. FILE-13 enthält die sichtbare
Nachprüfung am nativen Dateimanager. Die Qt-Quelltests simulieren die
Anbieterantworten und den nativen Empfänger. Auf macOS bestanden 304 Tests
der Linux-Sammlung und 247 Tests der gemeinsamen Windows-Sammlung. Sechs
Fälle wurden dort übersprungen. Der Qt-Starttest bestand ebenfalls.

Für Kopieren und Verschieben in direkt verbundene Cloud-Orte speichert die
Warteschlange die Kennung des Zielordners und die ausgewählte Version einer
zu ersetzenden Datei. Kurz vor der Veröffentlichung prüft sie beide
erneut. Bei „Beide behalten“ berücksichtigt sie die Anbieternamen und
die Namen der Einbindung. Solange ein vorhandener Eintrag nur beim
Anbieter sichtbar ist, ist „Ersetzen“ für diesen Eintrag gesperrt. Ein
vorübergehender Lesefehler bei der Freigabe der Ersetzung erlaubt einen
erneuten Versuch mit dem gespeicherten Zwischenstand. Die Quelltests
unter FILE-07 prüfen Wechsel der Zielkennung, Pause, Fortsetzen und
Rückgängig mit simulierten Cloud-Antworten. Auf macOS bestanden 326 gezielte
Tests der Linux-Sammlung und 269 Tests der gemeinsamen Windows-Sammlung.
Sechs Windows-Fälle wurden übersprungen. Qt-Starttest und Paketarchivprüfung
bestanden. Die native Paketabnahme bleibt offen.

Für vollständige Downloads und kopierte Cloud-Quellen erkennt die App
QuickXorHash, DropboxHash sowie die SHA- und MD5-Feldnamen aus rclone.
Die Prüfsummen werden über die Dateiblöcke berechnet. Bei einem
abweichenden Inhalt bleiben beim Verschieben Quelle und bisheriges Ziel
erhalten. Ältere Aufträge ergänzen den fehlenden Anbieterbeleg aus den
bereits gespeicherten Bytes, bevor die Warteschlange sie veröffentlicht.
Die Hash-Testwerte wurden mit rclone 1.75.2 gegengeprüft. Die Prüfung
in der App verwendet simulierte Cloud-Antworten. Auf macOS bestanden
369 gezielte Tests der Linux-Sammlung und 311 Tests der gemeinsamen
Windows-Sammlung. Sieben Windows-Fälle wurden übersprungen. Der Qt-
Starttest bestand. Die Paketabnahme für CLOUD-03 steht aus.
[Microsoft QuickXorHash](https://learn.microsoft.com/en-us/onedrive/developer/code-snippets/quickxorhash)
[Dropbox Content Hash](https://docs.dropboxapi.com/dropbox-api/docs/technical-reference/content-hash)
[rclone-Feldnamen](https://rclone.org/commands/rclone_lsjson/)

Nach dem Veröffentlichen an einem direkt verbundenen Cloud-Ziel prüft
die Warteschlange dessen Dateinamen, Ordner und Inhalte unabhängig von
der lokalen Einbindung. Sie vergleicht die Anbieterprüfsumme mit dem
gespeicherten Übertragungsbeleg. Wenn der Anbieter keine passende
Prüfsumme liefert, liest rclone das Online-Objekt für die SHA-256-Prüfung
zurück. Das gilt für Kopien, kopierbasierte Verschiebungen und
ZIP-/Entpack-Uploads. Bis zur Bestätigung bleiben die Quelle und eine
vorhandene Konfliktsicherung erhalten. Beim Fortsetzen werden schon
veröffentlichte Dateien geprüft und die Kopie bleibt am Ziel bestehen.
Die Tests für CLOUD-12 verwenden simulierte Anbieterantworten. Der
rclone-Aufruf wurde separat mit einer leeren und einer kleinen lokalen
Datei geprüft. Auf macOS bestanden 377 gezielte Tests der Linux-Sammlung
und 319 Tests der gemeinsamen Windows-Sammlung. Sieben Windows-Fälle
wurden übersprungen. Der Qt-Starttest bestand. Die Live-Prüfungen im
Linux-Paket und mit externem Writeback-Mount stehen aus.
[rclone hashsum](https://rclone.org/commands/rclone_hashsum/)

Für neu gestartete Kopier- und Verschiebeaufträge auf externen
rclone-Mounts prüft OpenCommander die Kontozuordnung und bestätigt die
Zieldaten direkt beim Anbieter. Solange eine Writeback-Einbindung die
Daten nur im Cache zeigt, bleibt die Quelle erhalten. Die App wartet
kurz auf ausstehende Dateien im Ziel. Bei längerer Wartezeit setzt
„Fortsetzen“ die Prüfung des veröffentlichten Ziels fort. Eine
Erneuerung des Zugriffstokens mit derselben Refresh-Berechtigung lässt
den Auftrag fortsetzen. Eine geänderte Kontobindung stoppt ihn.

Bei Optionen oder Umgebungsvariablen, die die Kontozuordnung der
externen Einbindung ändern können, zeigt die Kopierkarte den offenen
Uploadstatus. Ersetzen und Verschieben bleiben in diesem Fall gesperrt.
Der Quelltest für CLOUD-12 simuliert eine Writeback-Einbindung mit
späterer Anbieterbestätigung. Auf macOS bestanden 391 gezielte Tests der
Linux-Sammlung und 330 Tests der gemeinsamen Windows-Sammlung, darunter
zwei simulierte WinFsp-Erkennungsfälle. Zwölf Windows-Fälle wurden
übersprungen. Der Qt-Starttest bestand. Die Live-Abnahme am Linux-Paket
und auf einer echten WinFsp-Einbindung bleibt offen.

Die Suche in direkt verbundenen Cloud-Orten liest den Ordnerbaum beim
Anbieter. Sie lässt sich auch ausführen, wenn der Ablagepfad gerade
nicht eingebunden ist. Der editierbare Suchpfad und die Treffer zeigen
den Namen der Verbindung und den Cloud-Pfad. Lokale Pfade und
file:-URLs bleiben ebenfalls verwendbar. Ein Klick oder Enter öffnet einen
Treffer im ursprünglichen Dateibereich. Bei Dateien öffnet der Elternordner.
Die App prüft vor dem Markieren die Anbieterkennung und Version oder die
verfügbare lokale Dateiidentität. Ein direkt verbundener Online-Ordner
öffnet sich wie in Build 709 unmittelbar. Die App prüft die Identität
des Ordners vor und nach dem Laden. Bei Austausch, Abbruch oder Wechsel
des ursprünglichen Tabs bleibt der Dateibereich erhalten.

Die Qt-Tests für Linux und Windows bestanden mit je 63 ausgewählten
Fällen auf dem Mac. Sie umfassen einen Klick, Enter, den Wechsel des
ursprünglichen Dateibereichs und den Austausch vor oder während des
Ladens. Ein zusätzlicher Test ersetzt eine lokale Datei bei fehlenden
Datei-IDs aus `DirEntry.stat`, wie sie unter Windows auftreten.
74 Quelltests bestanden, ein plattformspezifischer Fall wurde übersprungen.
[Python-Referenz für DirEntry.stat](https://docs.python.org/3/library/os.html#os.DirEntry.stat)

Für TOOLS-01 und TOOLS-02 decken die Qt-Quelltests die Cloud-Suche in
einem geänderten Unterordner, native Google-Dokumente, versteckte
Unterordner, Abbruch, Treffergrenze und einen ausgetauschten Treffer
ab. Der Ordnervergleich für TOOLS-04 liest direkt verbundene Cloud-Orte
ebenfalls beim Anbieter. Er übernimmt verfügbare SHA-256-Prüfsummen,
liest bei Bedarf die Dateiinhalte in einem abbrechbaren Prozess und
vergleicht native Google-Dokumente anhand ihrer Exportbytes. Nach dem
Vergleich prüft er den Anbieterbestand erneut. Bei einer Änderung der
Ordnerkennung, gelisteter IDs oder Versionen verwirft er den Befund, auch
wenn der ausgetauschte Ordner leer ist. Lesefehler erscheinen
am betroffenen Eintrag. Die Qt-Quelltests simulieren die Anbieterantworten
für Cloud gegen lokal und Cloud gegen Cloud, einschliesslich Abbruch,
Lesefehler und geänderter Liste. Auf dem Mac bestanden je 30 gezielte
Qt-Tests der Linux- und der gemeinsamen Windows-Sammlung. Weitere 45
Prüfungen der Cloud-Übertragungen und Prüfsummen bestanden mit einem
Testadapter für exklusive Umbenennung auf macOS. Zwei Fälle wurden
übersprungen. Ein SHA-256-Readback mit rclone v1.75.2 prüfte einen lokalen
Dateinamen mit Umlaut und Leerzeichen. Der Qt-Starttest mit Kopieraktion,
Warteschlange, Vorschau, Archiven und Wiederaufnahme bestand auf dem Mac
mit Testadaptern für Linux-Mountdaten und exklusive Umbenennung. Die
Live-Abnahme am Linux-Paket steht aus.

Beim Öffnen der Eigenschaften innerhalb eines TAR-, 7z- oder RAR-Archivs
versuchte der Dialog zuvor, den Container als ZIP zu lesen. Nach der Korrektur
prüften echte Testarchive die Dateigrösse, die Ordnerinhalte, TAR-Zeitstempel
und die ZIP-Uhrzeit ohne Zeitzonenumrechnung. In der Qt-App wurden die
TAR-/7z-Textvorschau und der Wechsel zwischen zwei ZIP-Bildern geprüft.
Ein ausgetauschtes Archiv wurde bei Eigenschaften, Vorschau und F5
abgewiesen, ohne Zieldatei. Auf dem Mac bestanden 71 gezielte Tests der
Linux-Sammlung und 64 der gemeinsamen Windows-Sammlung. Sieben Fälle wurden
dort übersprungen. Die Dateisystem-Nachtests verwendeten eine Testanpassung
für exklusive Umbenennung und Mountidentität auf dem Mac.

Prüfung auf macOS mit Qt im Offscreen-Modus: 29 gezielte Prüfungen der
Linux-Suite bestanden. In der gemeinsamen Windows-Testsammlung bestanden 26,
drei Linux-spezifische Tests wurden übersprungen. Nach den Änderungen am
Serverdialog und an der Hilfe ergab die vollständige Linux-Suite auf demselben
Mac 331 bestandene, 106 fehlgeschlagene und 9 übersprungene
Tests. Alle 106 Fehlfälle traten auch am Linux-Ausgangscommit auf, unter anderem
wegen der auf macOS fehlenden Linux-Funktion `renameat2`. Linux/GVFS,
Windows-Systemintegration und das gebaute Linux-Paket brauchen die Abnahme
auf den jeweiligen Zielsystemen.

Für NTFS und externe Laufwerke bestanden neun gezielte Linux-Quelltests und
sieben der gemeinsamen Windows-Sammlung im Qt-Offscreen-Modus auf dem Mac.
Die Quelltests prüfen simulierte Linux-Mountdaten für NTFS im Schreib- und
Lesemodus, Einbinden über Orte, Anzeige in Verbindungen und Zeitüberschreitung.
Die breitere Auswahl ergab 65 bestandene Linux-Tests bei einem übersprungenen
Fall sowie 60 bestandene Tests der gemeinsamen Windows-Sammlung bei sechs
übersprungenen Fällen. Die macOS-Testadapter ersetzten dabei die Linux-
Mountidentität und die exklusive Linux-Umbenennung bei Testdateien.

Für die Datenträger-Wiederaufnahme bestanden 91 Tests aus den Linux-Suiten
für Kopierwarteschlange und Desktop-Integration sowie 87 aus der gemeinsamen
Windows-Sammlung bei vier übersprungenen Fällen. Auf dem Mac lief die
exklusive Umbenennung über einen Testadapter, auch im Prozess-Neustart-Test.
Die neuen Fälle verwenden simulierte Linux-Mount- und Gerätemetadaten und
Testdateien bis zwei MiB. Geprüft wurden ein Ersatzmedium mit gleichem Pfad
und Gerätenamen, das Originalmedium mit geändertem Gerätenamen, Unterbrechung
vor der Publikation, Wiederherstellung nach unterbrochener Quellbereinigung
und Rückgängig mit Inhaltsvergleich.
[Mount-Informationen unter Linux](https://www.man7.org/linux/man-pages/man5/proc_pid_mountinfo.5.html)

Für pCloud wurde der Browser-Rückkanal mit der SHA-256-geprüften offiziellen
rclone-Version 1.75.2 aufgebaut und vor dem Login abgebrochen. Die Qt-Tests
decken das Speichern eines vollständigen Profils, das Öffnen nach einem
App-Neustart sowie die separate Neuanmeldung mit Testdaten ab. 72 gezielte
Tests aus der Linux-Suite und dieselben 72 aus der gemeinsamen Windows-Sammlung
bestanden auf dem Mac.
[rclone-Dokumentation zu pCloud](https://rclone.org/pcloud/)

Je sieben Qt-Prüfungen der Linux- und der gemeinsamen Windows-Sammlung wurden
auf macOS für die Übertragungsansicht ausgeführt. Darunter waren die vier
Parallelitätsstufen, alle fünf Filter, das Blättern und das Entfernen von 52
fertigen Karten bei unverändertem pausiertem Auftrag. Der Scheduler lief dabei
mit simulierten Transfer-Workern. Die Qt-Oberfläche wurde im Hell- und
Dunkelmodus als App-Fenster gesichtet.

Die Qt- und Backend-Prüfungen zum Anbieter-Papierkorb verwenden künstliche
Dateilisten und abgefangene Anbieterantworten. Je 51 gezielte Prüfungen aus der
Linux- und der gemeinsamen Windows-Sammlung bestanden auf macOS. Sie decken einzelne Dateien,
Ordner, Mehrfachauswahl, eine geänderte Verbindung, Namensmehrdeutigkeit,
Teilabschluss und kurzzeitig veraltete Listen ab. Die echte rclone-Version
1.75.2 führte die Datei- und Ordnerbefehle auf einem separaten lokalen
Testverzeichnis aus. Für die Cloud-Auswahl werden Anbieter-ID und Metadaten,
bei Drive, OneDrive und Dropbox auch die angebotenen Hashes, erneut geprüft.
Das Prüflesen und der anschliessende rclone-Aufruf sind zwei Schritte.
Im vollständigen Qt-Lauf auf macOS traten ausschliesslich bereits am
Ausgangscommit beobachtete Fehlfälle auf. TRASH-11 bleibt bis zum Live-Test offen.

Im Nachtest für die Mehrfachauswahl bestanden 47 gezielte Linux-Quelltests
und dieselben 47 aus der gemeinsamen Windows-Sammlung im Qt-Offscreen-Modus
auf dem Mac. Die App liest die Metadaten jedes Eintrags unmittelbar vor
seinem Papierkorb-Aufruf neu. Wechselt nach der ersten bestätigten Aktion
die ID oder Version eines weiteren Eintrags, stoppt der Auftrag. Bei einem
Teilabschluss verschwindet die bestätigte alte Version auch bei
fehlgeschlagenem Neuladen. Ein gleichnamiger Ersatz bleibt sichtbar.
Die Historie nennt den Anbieter und führt bei pCloud direkt zum Papierkorb.
[pCloud-Hilfe zur Dateiwiederherstellung](https://help.pcloud.com/de/article/file-recovery-and-history)

Für Tabs und Hauptfenster wurden die ältere Mac-Fensteraufnahme und die
Tab- und Baumlogik aus Build 709 herangezogen. In der Qt-Vorschau auf macOS
wurden das helle Fenster bei 1440 und das dunkle Fenster bei 1000 Pixeln
gesichtet. Die Namensspalte war 230 beziehungsweise 126 Pixel breit. Beide
Aufnahmen zeigen ausschliesslich das App-Fenster mit Testdaten.
26 gezielte Linux-Quelltests und 25 der gemeinsamen Windows-Sammlung
bestanden auf macOS. Ein Linux-spezifischer Fall wurde in der Windows-Sammlung
übersprungen. Der vollständige Lauf auf macOS ergab 369 bestandene, 106 bereits
am Ausgangscommit beobachtete Fehlfälle und 10 übersprungene Tests.

Für die Verbindungsverwaltung bestanden auf macOS im Qt-Offscreen-Modus 74
gezielte Linux-Quelltests und 70 Tests der gemeinsamen Windows-Sammlung.
Zwei beziehungsweise sechs Fälle wurden übersprungen. Der neue Dialogtest
verwendet simulierte Antworten für ein erreichbares Konto, eine abgelaufene
Anmeldung, eine fehlende Konfiguration und einen nicht erreichbaren Dienst.
Die passenden Anmeldedialoge werden nur nach einer Aktion geöffnet.

Für die SMB-Freigabeauswahl und den direkten WebDAV-Einstieg bestanden im
Qt-Offscreen-Modus auf macOS 43 gezielte Quelltests sowie 41 Tests der
gemeinsamen Windows-Sammlung mit zwei übersprungenen Linux-Hilfsdienstfällen.
Die Tests decken die Auswahl einer Freigabe mit Sonderzeichen, zwischenzeitlich
geänderte Serveradressen, die anschliessende Navigation im Dateibereich und
die Meldung bei fehlendem GVFS-Dateipfad ab. Die Serverantworten waren simuliert.
[SMB-Freigaben im GVFS-Backend](https://github.com/GNOME/gvfs/blob/master/daemon/gvfsbackendsmbbrowse.c)

Für WebDAV und pCloud bestanden auf macOS im Qt-Offscreen-Modus je 58
ausgewählte Tests aus der Linux-Sammlung und der gemeinsamen Windows-Sammlung.
Eine simulierte GVFS-Mountliste prüft Wiederverwendung bei Standardport und
abschliessendem Schrägstrich sowie die Trennung von Pfaden und Konten. Die
Adressprüfung erlaubt unverschlüsseltes WebDAV nur auf Loopback. Im Qt-Test
wurde eine kleine Datei auf einer simulierten allgemeinen WebDAV-Freigabe
entfernt und mit identischen Bytes wiederhergestellt. Der pCloud-EU-Alias
mit abschliessendem Punkt blockiert die lokale Wiederherstellungsaktion.
Ein pausierter Auftrag auf diesem Alias hält den Online-Papierkorbvorgang
zurück. Ein unabhängiger Auftrag bleibt parallel möglich. Die echte
Serveranmeldung, TLS-Prüfung und Dateimutation über GVFS bleiben offen.

Der direkte WebDAV-Dialog unterstützt ein optionales PEM-CA-Zertifikat je
Verbindung. Ein Qt-Test auf macOS erreichte über rclone einen lokalen
HTTPS-WebDAV-Server. Er prüfte Zertifikatsvertrauen, abweichenden Hostnamen
und falsches Passwort vor dem Speichern. Mit gültiger CA und Anmeldung
wurden eine kleine Datei hochgeladen, umbenannt und bytegenau zurückgelesen.
Die erste Anmeldung zeigt nur die Einrichtungsfelder, bis ein Profil
gespeichert ist. Das Passwortfeld war bei 760 × 520 px vollständig sichtbar.
Auf macOS bestanden 141 gezielte Linux-Quelltests (2 übersprungen) und
27 Tests der gemeinsamen Windows-Sammlung.
Der Einhängepunkt der Qt-App war ein Testordner. Die Linux-Paketabnahme für
FUSE und GVFS sowie der Live-Test mit pCloud EU stehen aus.
[TLS-Zertifikate in rclone](https://rclone.org/docs/#ca-cert-stringarray)

Neue Wiederherstellungsbelege für direkt eingerichtete WebDAV-Verbindungen
prüfen das gespeicherte Profil und die laufende rclone-Einbindung. Geräte- und
Inode-Nummern können sich beim Neueinhängen ändern. Dateinamen, Dateiinhalt,
Typ, Modus und Änderungszeit bleiben Teil des Vergleichs. Die bisherigen
Belegformate lesen und prüfen ihre gespeicherten Daten wie zuvor.
Der Test mit Qt und einem echten lokalen rclone-WebDAV-Server hat den Fehler
zuerst reproduziert. Danach funktionierten Entfernen und Rückgängig in der
Historie auch nach App-Neustart und erneutem Einhängen. macOS stellte den
physischen Einhängepunkt bereit, ein Testadapter lieferte die Linux-Mount-ID.
Die SHA-256-Prüfung wurde direkt im Serververzeichnis durchgeführt.
Auf macOS bestanden 88 Linux-Quelltests und 78 gemeinsame Windows-Tests
(10 übersprungen). Dazu gehören kontrollierte Profil-, Mount- und
Dateiänderungen sowie ein Wechsel des Dateisystems unmittelbar vor Rückgängig.
Die native Linux-Paketprüfung bleibt offen. WebDAV-Wiederherstellungsordner
bleiben auf dem Server, da der Server eine Collection rekursiv entfernen kann,
wenn ein anderer Client sie zwischen Leerprüfung und Löschen befüllt.
[rclone-WebDAV-Implementierung](https://github.com/rclone/rclone/blob/v1.75.2/backend/webdav/webdav.go#L1103-L1148)

Für gespeicherte SMB-Orte liefen 55 gezielte Linux-Quelltests und 53 Tests
der gemeinsamen Windows-Sammlung unter macOS im Qt-Offscreen-Modus. Zwei
Linux-Hilfsdienstfälle wurden in der Windows-Sammlung übersprungen. Der neue
Qt-Test öffnet dasselbe Einstellungsprofil in einer neuen Hauptfensterinstanz.
Anschliessend prüft er Wiederverbinden, Anzeige ohne Doppelung und Entfernen
der Verknüpfung bei weiter vorhandener Testdatei. Die GVFS-Antworten sind
simuliert. Die Live-Abnahme bleibt offen.

Bei der direkten SMB-Anmeldung bestanden 60 gezielte Prüfungen der
Linux-Sammlung und 58 der gemeinsamen Windows-Sammlung. Zwei Fälle wurden
dort übersprungen. Die Läufe auf dem Mac prüften die direkte Eingabe, den
erneuten Versuch, den über die Standardeingabe abgegrenzten Passworttransport
und die Wiederöffnung einer gespeicherten Freigabe mit dem zugeordneten
Benutzerkonto. GIO und NAS-Antworten wurden simuliert.
[GIO-Mountoperationen](https://docs.gtk.org/gio/class.MountOperation.html)

Für die Werkzeuge bestanden unter macOS 19 ausgewählte Linux-Quelltests und
acht Tests der gemeinsamen Windows-Sammlung. Die Linux-Auswahl prüft
Suchpfad und Tastaturbedienung mit echten Testdateien, einen Grössenwechsel
zwischen Verzeichnislisting und Inhaltsvergleich sowie simulierte verspätete
Antworten in allen drei Dialogen. Zwei Linux-Mutationstests zum Ausführen und
Zurückrollen einer Mehrfach-Umbenennung wurden bei dieser Auswahl auf dem Mac
ausgelassen. Die Qt-Aufnahmen zeigen den Suchdialog mit Testdaten in Hell
und Dunkel.
[Mac-Suchdialog als Layoutreferenz](https://github.com/Niclas85/OpenCommander/blob/780b6e61579ac58a3834f11709d323872c071303/docs/macos-ui-reference/04-suche-dunkel-detail.png)

Beim Mehrfach-Umbenennen speichert OpenCommander den Dateinachweis vor der
Mutation und behält ihn bis zur geprüften Rücknahme. Reine Änderungen der
Gross-/Kleinschreibung verwenden auf case-insensitiven Dateisystemen einen
eindeutigen Zwischennamen. Die Historie zeigt unterbrochene Schritte an und
Rückgängig prüft Laufwerk, Namen und Dateiinhalt. Der Testlauf auf macOS
bestand in beiden Sammlungen mit je 27 Tests. Ein Hardlink-Fall mit zwei
unterschiedlich geschriebenen Namen wurde auf dem case-insensitiven
Testvolume übersprungen. Ein separater Qt-Lauf prüfte Vorschau, Anwenden,
erneutes Öffnen der Historie, Rückgängig und identische Dateibytes.
Die Mutationen verwendeten auf dem Mac den nativen No-replace-Aufruf
`renamex_np` als Testadapter. Die Tests mit Prozessabbruch belegen keine
Dauerhaftigkeit bei Stromausfall. Die native Linux- und Windows-Abnahme
für diese Änderung ist offen.

Wie in Build 709 bestimmt die natürliche Namensreihenfolge den Zähler in
der Vorschau, etwa Foto2 vor Foto10. Der Dialog bleibt beim Anwenden offen,
zeigt den Fortschritt und meldet Ergebnis oder Fehler. Ein laufender oder
gespeicherter Auftrag sperrt betroffene Quell- und Zielpfade. Die Vorschau
bleibt beim abgewiesenen Start verfügbar. Unabhängige Kopien können
weiterlaufen, auch wenn das Umbenennen abgebrochen wird. Bleibt nach einem
Teilfehler ein Schritt in der Historie, meldet ihn der Dialog. Qt-Tests
prüfen die Bytes vor und nach der Rücknahme, einen nach der Vorschau
ausgetauschten Eintrag, reservierte Pfade sowie einen Abbruch mit und
ohne verbleibenden Historienschritt. Auf dem Mac bestanden je 65
Qt-Prüfungen mit Linux- und Windows-Einstieg sowie 96 Quelltests,
zwei plattformspezifische Fälle wurden übersprungen. Cloud-Anfragen
verwendeten simulierte Anbieterantworten. Die native Paketabnahme
für TOOLS-05 bis TOOLS-08 bleibt offen.

Bei direkt verbundenem Google Drive funktioniert Mehrfach-Umbenennen für
Ordner, gewöhnliche Dateien und native Dokumente im selben Stapel. Die
Vorschau zeigt den Cloud-Pfad und bindet jede Änderung an die Objekt-ID,
die Revision und das Konto. Auch eingebundene Teilordner werden anhand ihrer
Anbieterpfade geprüft. Änderungen an der Quelle, ein belegtes Ziel oder ein
Kontowechsel seit der Vorschau stoppen den Stapel vor der ersten Änderung.
Jede ausgeführte Umbenennung bleibt nach einem Abbruch in derselben Historie
rückgängig machbar. Bei verlorener Anbieterantwort bleibt der gespeicherte
Nachweis für die Prüfung durch Rückgängig erhalten. Die Dateiliste wird nach
Anwenden und Rückgängig aktualisiert.

Für TOOLS-05, TOOLS-07 und TOOLS-08 bestanden auf dem Mac je 13 ausgewählte
Qt-Tests der Linux- und der gemeinsamen Windows-Sammlung mit simuliertem
Google Drive. Weitere 94 Prüfungen der Werkzeuge und Drive-Aktionen bestanden
mit dem macOS-Testadapter für exklusive Umbenennung. Je ein Test pro Sammlung
wurde auf dem case-insensitiven Testvolume übersprungen. Die Live-Abnahme im
Linux-Paket steht aus.

Mehrfach-Umbenennen für OneDrive mit Microsoft Graph prüft vor Beginn alle
ausgewählten Datei- und Ordnerrevisionen, den Zielordner, die Namen und das
Konto. Die Namensänderung verwendet die Objekt-ID und einen bedingten
`If-Match`-Aufruf. Danach wird der neue Name am selben Objekt abgefragt.
Ein Konflikt während des Stapels stoppt die restlichen Änderungen. Bereits
bestätigte Änderungen und unklare Anbieterantworten bleiben über die
Historie prüfbar. Rückgängig schützt nachträglich geänderte Objekte und
setzt einen unterbrochenen Rücknahmeversuch fort. Die Tests simulieren einen
Unterordner in einer OneDrive-Bibliothek, einen Konto- oder Versionswechsel,
Namenskonflikte, Abbruch, eine fehlende Bestätigung und die Dateiliste nach
Umbenennen und Rückgängig. Auf dem Mac bestanden je 18 ausgewählte Qt-Tests
der Linux- und der gemeinsamen Windows-Sammlung sowie insgesamt 144 Tests
für Cloud-Aktionen, HTTP-Transport und Anbieterlisten. Die Live-Abnahme steht
aus.
[Microsoft Graph für die bedingte Aktualisierung eines DriveItem](https://learn.microsoft.com/en-us/graph/api/driveitem-update?view=graph-rest-1.0)

Dropbox unterstützt das Mehrfach-Umbenennen gewöhnlicher Dateien und Ordner
direkt im Konto. OpenCommander verwendet die Objekt-ID und den geprüften
Zielordner. Datei-Hashes und der Inhalt ausgewählter Ordner werden anhand
von Dropbox-Metadaten geprüft. Bei einer reinen Änderung der Gross- oder
Kleinschreibung verwendet die App einen eindeutigen Zwischennamen. Die
Historie behält den Nachweis für Rückgängig bei Abbruch oder Antwortverlust.
Der Qt-Quelltest lädt nach einer verlorenen Antwort die Historie von der
Festplatte und stellt den ursprünglichen Namen wieder her. Ein noch nicht
bestätigter Schritt bleibt zur Prüfung in der Historie. Auf dem Mac
bestanden je 31 ausgewählte Qt-Tests der Linux- und der gemeinsamen
Windows-Sammlung sowie insgesamt 154 Tests für Cloud-Aktionen,
HTTP-Transport und Anbieterlisten. Die Live-Abnahme steht aus.
[Dropbox Move v2](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/move-v-2)

Für CLOUD-22 nutzt Build 709 den rclone-Downloadweg. Die Qt-App exportiert
Dropbox Paper als HTML oder Markdown entsprechend dem angezeigten Dateinamen.
Der Export verwendet die Dropbox-ID und prüft Revision und Dateigrösse
sowie den Inhaltshash, wenn Dropbox einen mitsendet. Vorschau, Zwischenablage,
Drag-and-drop, ZIP und F5 erhalten die Exportdatei. F5 speichert den geprüften
Export vor dem Kopieren, sodass derselbe Auftrag nach einer Pause weiterläuft.
Rückgängig entfernt die Kopie und stellt eine ersetzte Zielfassung wieder her.
Verschieben von Paper oder eines Ordners, der ein solches Dokument enthält,
verweist auf den Kopierweg. Das Anbieter-Original bleibt erhalten. Erfasst
werden von Dropbox im Dateibaum angebotene exportierbare Dokumente. Die
Tests mit simuliertem Anbieter bestanden auf macOS in je 16 Fällen der
Linux- und der gemeinsamen Windows-Sammlung. Dazu kamen 84 bestehende
Qt-Prüfungen für Vorschau, Kopieren, Ziehen und ZIP sowie 237 bestandene
und zwei übersprungene Cloud- und Paketprüfungen.
Die Live-Abnahme im Linux-Paket mit Dropbox-Konto und Desktop-Dateimanager steht aus.
[Dropbox-Export](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/export), [rclone-Exportformate](https://rclone.org/dropbox/#exporting-files)

Mehrfach-Umbenennen von pCloud-Ordnern nutzt die Ordner-ID, den geprüften
Zielordner und eine Inhaltsprüfung vor dem Anwenden und vor Rückgängig.
Belegte Zielnamen werden vom Ordner-Endpunkt zurückgewiesen. Auch in pCloud
bleibt ein Zwischenschritt bei reinen Gross-/Kleinschreibungsänderungen nach
einem Antwortverlust über die gespeicherte Historie wiederherstellbar.
Die Qt-Tests simulieren pCloud EU mit verschachtelten Ordnern, Kontowechsel,
spätem Namenskonflikt, Antwortverlust und später geänderten Ordnerinhalten.
Auf dem Mac bestanden je 38 ausgewählte Qt-Tests der Linux- und der
gemeinsamen Windows-Sammlung sowie insgesamt 162 Tests für Cloud-Aktionen,
HTTP-Transport und Anbieterlisten. Der direkte Datei-Endpunkt kann bei einem
inzwischen belegten Ziel die bestehende Datei ersetzen und die beiden
Versionsverläufe zusammenführen. Der Dialog meldet diese Einschränkung vor
einer Änderung im Stapel. Die Unterstützung für pCloud-Dateien und die
Live-Abnahme am Linux-Paket bleiben offen.
[pCloud-API für Ordner](https://docs.pcloud.com/methods/folder/renamefolder.html), [pCloud-API für Dateien](https://docs.pcloud.com/methods/file/renamefile.html)

Mehrfach-Umbenennen gewöhnlicher Dateien und Ordner in iCloud Drive verwendet
die gespeicherte iCloud-Sitzung und prüft vor dem Stapel Konto, Ordner,
Objektversion und Inhalt. Die Umbenennung sendet die geprüfte Objekt-ID und
den zugehörigen ETag. Bei einer unklaren Antwort bleibt der Schritt in der
Historie. Rückgängig prüft das Objekt erneut und stellt bei unverändertem
Inhalt seinen ursprünglichen Namen wieder her. Die Inhaltsprüfung streamt
Dateien für SHA-256 ohne lokale Kopien und vergleicht auch Unterordner.
Die Qt-Quelltests simulieren unter anderem Unicode-Namen, einen Kontowechsel,
geänderte Unterordner und einen Antwortverlust während des Zwischenschritts.
Auf dem Mac bestanden je 46 ausgewählte Qt-Tests der Linux- und der
gemeinsamen Windows-Sammlung. Die Cloud-Prüfungen ergaben mit einem
Darwin-Dateisystemadapter 233 bestandene und zwei übersprungene Tests.
Der Qt-Starttest mit Kopie, Wiederaufnahme und Archivprüfung bestand mit
dem Dateisystemadapter und simulierten Linux-Mountdaten.
Die Live-Abnahme mit einer angemeldeten iCloud-Verbindung im Linux-Paket steht aus.
[iCloud-Umbenennung in rclone 1.75.2](https://github.com/rclone/rclone/blob/v1.75.2/backend/iclouddrive/api/drive.go#L344), [Sitzungsprüfung in rclone 1.75.2](https://github.com/rclone/rclone/blob/v1.75.2/backend/iclouddrive/api/session.go#L794)

Die Drag-and-drop-Auswahl umfasste auf macOS 31 Linux-Quelltests und 29 Tests
der gemeinsamen Windows-Sammlung. Die Testadapter nutzten die lokale
APFS-Identität und Darwin-No-replace-Rename. Echte temporäre Testdateien
wurden über Qt-Gesten kopiert und verschoben. Native Drag-Ereignisse und
Rückkehr nach dem Export wurden im Test simuliert. Geprüft wurden auch
Abbruch, Baum-Hover, Scrollen sowie ausgetauschte lokale Dateien und Ordner.
Drag-and-drop nach aussen bietet wie die Mac-Referenz Kopieren an. Eingehende
Datei-URLs werden gegenüber der Quelle als Kopie quittiert. Bei gewünschtem
Verschieben übernimmt OpenCommander die Quellbereinigung nach dem Transfer.
Für Netzwerkpfade gelten weiterhin die Mount- und Providerprüfungen.

Lokale Quellen werden schon beim Beginn der Ziehaktion an die gewählte Datei
oder den gewählten Ordner gebunden. Die App prüft diesen Nachweis vor der
externen Übergabe und bei der Auftragsausführung. Für einen Cloud-Drop
übernehmen Dateiliste und Baum die Anbieter-ID des Ziels, auch beim Ablegen
auf der leeren Dateifläche. Ein ausgetauschter Ordner wird nach einer
Aktualisierung der Ansicht abgewiesen. Beim Export von Cloud- und
Archivdateien zeigt die Statuszeile die Vorbereitung und die verarbeiteten
Bytes an. Escape oder vorzeitiges Loslassen bricht ab und räumt die
temporären Kopien auf. Die Qt-Ziehgesten wurden auf macOS mit kleinen
Testdateien, simulierten Providerantworten und simulierter externer
Qt-Übergabe geprüft. Insgesamt bestanden 116 gezielte Qt-Tests aus den
Linux- und gemeinsamen Windows-Sammlungen. Die ergänzenden Prüfungen zu
Archiven, Wiederaufnahme, Cloud-Export und Paketquellen ergaben 151
bestandene und zwei übersprungene Tests. Die Gegenprobe am
Linux-Dateimanager bleibt offen.

Für das Ziehen aus Archiven bestanden auf macOS im Qt-Offscreen-Modus 31
Archiv- und Extraktionstests der Linux-Sammlung. In der gemeinsamen Windows-
Sammlung bestanden 27. Vier Fälle für Backslashes in künstlichen ZIP-Einträgen
wurden dort übersprungen. Die neuen Fälle prüfen per Qt-Geste und kleinen
ZIP-Dateien die kopierten Inhalte, einen Namenskonflikt, Rückgängig, den Austausch
des Archivs und die Bereinigung nach Abbruch. Die Übergabe von Datei-URLs und
die Rückkehr in die App wurden mit simuliertem Qt-Drag geprüft. Die Mutationen
nutzten Darwin-No-replace-Rename als Testadapter. Qt legt für externe Empfänger
temporäre Kopien an und hält sie nach erfolgreicher Übergabe bis zu 15 Minuten
bereit. Die sichtbare Übergabe an einen Linux-Dateimanager bleibt offen.

Für Google-Dokumente bestanden auf macOS im Qt-Offscreen-Modus 77 ausgewählte
Tests der Linux-Sammlung und 74 der gemeinsamen Windows-Sammlung. Drei
POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen. Die
Anbieterantworten und die App-Auswahl wurden simuliert. Die Testdatei wurde
in einem zweiten Prozess mit unveränderten Exportbytes fortgesetzt und in
einem frischen Historienobjekt rückgängig gemacht. Geprüft wurden auch
Namenskonflikte, Abbruch und Änderungen am Anbieterobjekt während des Exports.
Die Testadapter nutzten Darwin-No-replace-Rename und die APFS-Identität.
[rclone-Exportverhalten](https://rclone.org/drive/#limitations-of-google-docs)

REG-GDOC-07 ist im Quelltest nachgestellt. Für direkt ausgewählte gewöhnliche
Drive-Dateien prüft die Warteschlange Anbieter-ID und Dateityp vor dem Lesen
und vor der Veröffentlichung. Die übertragene Größe und, sofern vorhanden,
die vom Anbieter gelieferte Prüfsumme müssen übereinstimmen. „Öffnen mit“
lädt die gewählte Datei anhand ihrer ID. Beim binären Abruf ist der native
Export für Workspace-Dateien deaktiviert. Auf macOS bestanden 84 gezielte
Tests der Linux-Sammlung und 81 der gemeinsamen Windows-Sammlung. Drei
POSIX-spezifische Fälle wurden in der Windows-Sammlung übersprungen. Die
simulierten Drive-Antworten deckten einen gleichnamigen Austausch vor und
während der Kopie ab. Der Live-Nachtest für CLOUD-13 steht noch aus.

Für CLOUD-14 speichert die Warteschlange eine feste Anbieterstruktur pro
Ordner und prüft sie vor der Veröffentlichung erneut. Der gemischte Testordner
enthielt ein simuliertes Google-Dokument, eine gewöhnliche Datei und einen
leeren Unterordner. Nach einem Prozessneustart lagen die zuvor geprüften
Exportbytes und die Binärdatei mit identischem Inhalt am Ziel. Rückgängig
entfernte die Kopie. Ein doppelter Exportname und eine vor Veröffentlichung
geänderte Anbieter-ID blockierten den jeweiligen Testauftrag. Das neue
SQLite-Schema 2 übernimmt vorhandene Aufträge und Datei-Checkpoints aus
Schema 1. Für die migrierte Warteschlange ist eine Version mit Schema 2 nötig.
Auf macOS bestanden 90 gezielte Tests der Linux-Sammlung und 87 der
gemeinsamen Windows-Sammlung. Drei POSIX-spezifische Fälle wurden in der
Windows-Sammlung übersprungen. Die Drive-Antworten wurden simuliert.
Die Linux-Paketabnahme für CLOUD-14 steht aus.

Für CLOUD-15 senden F2 und F6 eine bedingte Drive-Metadatenänderung mit der
ursprünglichen Google-ID und der geprüften Version. Ein persistenter
Historieneintrag bindet Rückgängig an Konto, Quell- und Zielordner und Revision.
Die Tests decken einen Namenskonflikt, die Rücknahme nach Neustart und
Tokenwechsel, geänderte Revisionen und verlorene Antworten in beiden
Richtungen ab. Auf macOS bestanden 97 gezielte Tests der Linux-Sammlung und
95 der gemeinsamen Windows-Sammlung. Zwei POSIX-Fälle wurden dort übersprungen.
Die Google-Antworten waren simuliert. Der Linux-Live-Nachtest am vollständigen
Drive-Ort bleibt offen.
[Drive-API für Metadatenänderungen](https://developers.google.com/workspace/drive/api/reference/rest/v2/files/patch)

Bei CLOUD-16 bleiben nativer Quellbeleg, nachgewiesener Export am Ziel und
gegebenenfalls die ersetzte Datei gemeinsam in der Historie. Der Quelltest
beendete den Auftrag nach verlorener Google-Antwort in einem zweiten Prozess
ohne weitere Google-Änderung. Er prüfte auch das Rückgängig mit Wiederherstellung
der ersetzten Datei, Abbruch vor der Quellsicherung sowie Änderungen an den
Zielbytes, der Zielkonfiguration und der gesicherten Google-Revision. Beim
Vergleich von Office-Exporten zählen die Inhalte der Archiveinträge. Geänderte
ZIP-Zeitstempel allein führen zu keinem Konflikt. Ein geändertes Zielprofil,
einschliesslich geänderter Zugangsdaten, hält Fortsetzen oder Rückgängig an.
Auf macOS bestanden 105 Tests der Linux-Sammlung und 103 der gemeinsamen
Windows-Sammlung. Zwei POSIX-Fälle wurden dort übersprungen. Die Drive-Antworten
waren simuliert und das Ziel lag auf dem lokalen Testvolume. Der Linux-Live-Test
mit einem zweiten Cloud-Dienst steht aus.

Für CLOUD-17 bietet die App beim Ziehen ausgewählter nativer Workspace-Dateien
nach aussen vorübergehende, lokal lesbare Exportdateien an. Kehrt der
Ziehvorgang in die App zurück, bindet die Warteschlange den Auftrag an die
ursprünglichen Drive-Einträge, auch nach einer Aktualisierung der Dateiliste.
Geprüft wurden die angebotenen Bytes, Kopieren, Umschalt-Ziehen zum
Verschieben, Rückgängig sowie das Entfernen des temporären Exports nach
internem Ablegen. Auf macOS bestanden je 86 gezielte Tests der Linux- und
der gemeinsamen Windows-Sammlung. Der Qt-Empfänger und die Google-Antworten
wurden simuliert. Der echte Desktop-Dateimanager-Test am Linux-Paket steht aus.

Für CLOUD-18 gibt Strg+C die geprüfte Exportkopie an die Zwischenablage.
Strg+X und Strg+V innerhalb von OpenCommander verschieben den ursprünglichen
Drive-Eintrag mit der bestehenden Rückgängig-Funktion. Die Qt-Prüfung deckt
eine aktualisierte Dateiliste, die Exportbytes und die Unterbrechung durch
neuere Zwischenablageinhalte ab. Auf macOS bestanden je 91 gezielte Tests der
Linux- und der gemeinsamen Windows-Sammlung. Der Starttest der Qt-App bestand
im Offscreen-Modus mit Testadaptern für den exklusiven Rename und die
Laufwerksidentität. Der Linux-Live-Test steht aus.

CLOUD-19 deckt Drag-and-drop und die Zwischenablage für ganze Drive-Ordner
ab. Die App veröffentlicht das lokale Dateiangebot erst nach einer erneuten
Prüfung des Anbieterbestands. Normale Dateien, Workspace-Exporte und leere
Unterordner bleiben in der Ordnerstruktur erhalten. In den Tests wurden ein
geänderter Anbieterbestand, ein Abbruch und ein vor dem Download erkanntes
Grössenlimit geprüft. Auf macOS bestanden je 97 gezielte Tests der Linux- und
der gemeinsamen Windows-Sammlung. Die Provider- und Desktop-Dateimanagerantworten
wurden simuliert. Für den temporären Desktop-Export gilt ein GiB pro Auswahl.
OpenCommander kann grössere Ordner über die Warteschlange kopieren.

CLOUD-20 prüft die bedingte Metadatenänderung von Ordnern im selben
vollständig verbundenen Drive-Ort. Beim Umbenennen und Verschieben bleiben
die IDs des Ordners und seiner Kinder erhalten. Der Test prüft auch die
Rücknahme nach Neustart und Tokenwechsel sowie den Schutz vor einem Ziel
im eigenen Unterordner. Auf macOS bestanden je 100 gezielte Tests der
Linux- und der gemeinsamen Windows-Sammlung mit simuliertem Drive-Anbieter.

Bei CLOUD-21 vergleicht die Warteschlange beim Verschieben eines ganzen
Drive-Ordners die vollständige Zielstruktur und die gespeicherten
Dateiprüfsummen. Erst danach sichert sie den Quellordner anhand seiner
Drive-ID. Für die Rücknahme werden auch die native Exportkopie und alle
Einträge des gesicherten Ordners geprüft. Im Quelltest setzte ein zweiter
Prozess denselben Auftrag nach verlorener Google-Antwort und aktualisiertem
Token fort. Rückgängig stellte den zuvor ersetzten Zielordner wieder her.
Zusätzliche Tests decken den Abbruch, abweichende Zielbytes und einen
geänderten nativen Inhalt bei unveränderten Listendaten ab. In der
Qt-Prüfung wurde der Vorgang mit F6 in ein lokales Ziel ausgelöst. Auf macOS
bestanden 148 gezielte Tests der Linux-Sammlung und 146 der gemeinsamen
Windows-Sammlung. Zwei POSIX-Fälle wurden dort übersprungen. Die
Paketabnahme mit echtem Linux-Desktop und zweitem Cloud-Dienst steht aus.

Für FILE-07 wurden alle vier Entscheidungen im echten Qt-Dialog mit kleinen
Dateien und simuliertem Online-Ziel geprüft. Ein blockierter Prüfaufruf
liess die Oberfläche bedienbar. Die Worker-Tests ersetzten die Zielidentität
vor Veröffentlichung und unmittelbar beim Sichern. In beiden Fällen blieb
der neuere Zielinhalt erhalten. Eine geänderte Sicherungsdatei stoppte
„Rückgängig“ vor dem Entfernen der neuen Datei. Der Linux-Hosthelfer ermittelt
die Dateimetadaten mit einem Zeitlimit. Auf macOS bestanden 196 gezielte
Tests der Linux-Sammlung und 154 der gemeinsamen Windows-Sammlung.
Zwei POSIX-Fälle wurden dort übersprungen. Die Linux-Paketprüfung am
echten Server und am echten Online-Ziel steht aus.

Für DEVICE-02 wurden zwei Partitionen desselben Geräts simuliert. Ein
gespeicherter Kopierauftrag auf der zweiten Partition verhinderte das
Auswerfen. Vor dem nativen Aufruf gleicht der Linux-Helfer die Kennungen und
Pfade aller betroffenen Partitionen erneut ab. Eine andere Partition am
selben Pfad stoppt den Vorgang. Bei einer Systemablehnung bleiben Ordner,
Auswahl und Verlauf erhalten. Bestätigt die Erkennung eine Trennung,
entfernen beide Bereiche die alten Pfade auch aus inaktiven Tabs und
wählen den vorherigen gültigen Ordner oder den Benutzerordner. Eine
verbliebene Partition wird weiterhin angezeigt. Die App meldet in diesem
Fall eine unbestätigte Trennung. Verspätete Geräteabfragen und neue
Datenträger unter einem alten Pfad wurden separat geprüft. Die Linux-
Integration verwendet die vom Desktop gemeldeten Möglichkeiten für
Auswerfen oder sicheres Abschalten. Auf dem macOS-Testhost bestanden je
41 Qt-Fälle mit Linux- und Windows-Einstieg, 110 Integrationstests
(vier plattformspezifische Varianten übersprungen) und sieben
Quelltests zu Datenträgerwechsel und Wiederaufnahme. Die sichtbare
Hardware-Abnahme mit dem nativen Linux-Paket steht aus.
[GIO-Laufwerksaktionen](https://docs.gtk.org/gio/enum.DriveStartStopType.html)

Der Nachtest startet „Sicher auswerfen“ aus Verbindungen für ein bereits
ausgehängtes USB-Volume. Ein pausierter Auftrag auf einer eingebundenen
Geschwisterpartition hält das Gerät verfügbar. Der GIO-Quelltest prüft die
Gerätekennung erneut und verwirft eine mehrdeutige Volume-ID, eine neue
Einbindung und eine geänderte Liste betroffener Partitionen. Meldet der
Desktop nach der Aktion weiterhin ein Volume desselben Geräts, bleibt die
Trennung unbestätigt. [GIO-Volume-Zuordnung](https://docs.gtk.org/gio/method.Volume.get_drive.html)

Für DEVICE-04 prüft der Mounttest, dass die sichtbar eingebundene NTFS-Schicht
den Schreibmodus bestimmt. Bei uneindeutigen Schichten wird kein Modus
abgeleitet. Der Qt-Quelltest simuliert Schreibschutz mit `EROFS` und prüft
die Meldung auf Französisch, unversehrte Quelldaten, Fortsetzen und
Rückgängig mit Bytevergleich. Auf dem Mac bestanden je 49 gezielte Tests
aus der Linux- und der gemeinsamen Windows-Sammlung sowie 32 Prüfungen
zur Wiederaufnahme und Paketierung. Das App-Fenster zeigte auf Französisch
den tatsächlichen NTFS-Modus und die Auswerfaktion des ausgehängten Volumes.

Für DEVICE-07 deckt der Hosthelfer-Test zwei AFC-Dienste mit gemeinsamer
Gerätekennung und ein weiteres per USB erkanntes iPhone ab. Der Qt-Test
öffnet den simulierten Medienordner nach der Einbindung und prüft die Bytes
der kopierten Testdatei. Separat wurden die Hinweise für ein gesperrtes Gerät
und einen fehlenden GVFS-Dateipfad geprüft. macOS öffnet den Medienimport
in „Digitale Bilder“. Linux verwendet den vom Desktop bereitgestellten
AFC-Pfad im normalen Dateibereich. Auf macOS bestanden 89 gezielte
Linux-Quelltests und 68 Tests der gemeinsamen Windows-Sammlung. Zwei
POSIX-Fälle wurden in der Windows-Sammlung übersprungen. Der Live-Test
mit USB und iPhone am Linux-Paket steht aus.
[GVFS-AFC-Implementierung](https://github.com/GNOME/gvfs/blob/master/monitor/afc/afcvolume.c)

Für START-05 und START-06 wurde die Ordnerübergabe mit zwei Qt-Prozessen
beim verzögerten Start und während des Schliessens geprüft. Der tatsächliche
Qt-Hauptprozess öffnete im Offscreen-Modus eine `file://localhost`-URL mit
Umlaut, Raute und Prozentzeichen im vorhandenen Fenster und zeigte die
Testdatei an. Die isolierte Installation ersetzte den Starter atomar. Die
Tests für START-03, START-04 und START-10 verwendeten simulierte
GIO- und XDG-Antworten. Die native Ordnerzuordnung und der Start aus einem
Linux-Dateimanager stehen aus. Auf macOS bestanden 36 gezielte Linux-Quelltests
und 33 Tests der gemeinsamen Windows-Sammlung. Drei Linux-spezifische
Startdialogfälle wurden dort übersprungen.
[Freedesktop-Spezifikation der Standardanwendung](https://specifications.freedesktop.org/mime-apps/latest/default.html)

Für AUTH-12, PROP-06, PROP-07 und SERVER-14 wurde die installierte macOS-App
in einem isolierten Profil mit Build 709 geöffnet. Der Bildabgleich umfasste
das Hauptfenster und den Dialog Verbindungen. Die Qt-Aufnahmen mit Testdaten
zeigen den Verbindungsdialog in Hell und Dunkel sowie das Serverformular bei
620 × 330 logischen Pixeln. Die Abschnittstitel passen sich dem Farbschema an.
Beim Scrollen des Serverformulars bleibt «Netzlaufwerk verbinden» sichtbar.
Der Kontostatus prüft den tatsächlich konfigurierten Startordner.
Auf macOS bestanden je 27 gezielte Qt-Fälle der Linux- und der gemeinsamen
Windows-Sammlung sowie 130 Integrations- und Serverprüfungen bei acht
plattformbedingten Überspringungen. Die Serverantworten in den Qt-Fällen
waren simuliert. Die Desktop-Abnahme des Linux-Pakets bleibt offen.
[Ubuntu-Paket für GVFS-Backends](https://packages.ubuntu.com/en/noble/libs/gvfs-backends)

Für SERVER-07 prüfte der FTPS-Loopback-Test auf macOS mit rclone 1.75.2
einen echten lokalen Server mit TLS auf Kontroll- und Datenverbindung. Die
App-Routine konnte mit der gewählten PEM-CA das Verzeichnis lesen. Der
anschliessende Download und Upload lieferten am Ziel dieselben Testbytes
wie an der Quelle. SHA-256 des Uploads war
`2581b06f0a4690c9fccca03f0fc1dad819407d0156ff40234163c63af64c43c0`.
Systemvertrauen allein, fremde CA, abweichender Servername und falsches
Passwort wurden abgewiesen. Der Austausch der gespeicherten CA-Datei
blockierte die Wiederverbindung. FTPS verwendet die passenden TLS-Flags
bei der Vorprüfung sowie beim Start von FUSE und WinFsp. Die 18 gezielten
Qt-Tests und 176 Prüfungen für Server, Online-Zugriff und Integration liefen
auf dem Mac. Die Qt-Tests umfassten den Erhalt des bisherigen Profils bei
einer neu eingegebenen Adresse. Der echte Linux-FUSE-Mount und der
WinFsp-Mount stehen zur Paketabnahme aus.
[rclone FTPS und TLS-Optionen](https://rclone.org/ftp/#tls-options)

Beim Nachtest für ARCH-01 und ARCH-02 wurde eine unnötig lange Lebensdauer
temporärer Cloud-Archive gefunden. Der Qt-Callback gibt seine Referenz jetzt
nach dem Einlesen frei. Geöffnete Tabs und laufende Aktionen behalten
ihre Kopie bis zum Abschluss. Der gezielte Nachtest prüfte die Freigabe
auch mit deaktivierter Python-Garbage-Collection. Nach der Korrektur
bestanden auf dem Mac 37 Linux-Quelltests und dieselben 37 Tests der
gemeinsamen Windows-Sammlung. Darunter sind das Wiederöffnen einer
geänderten Archivversion, Entpacken nach App-Neustart mit geprüften
Zieldaten, Google-Export, Ordner-Hover und der Dunkelmodus. Für Cloud und
Dateisystem verwendete der Lauf Testadapter. Die Paketabnahme in der
Linux-Desktop-Sitzung bleibt offen.

### Breiter Quelltest auf dem Mac

| Sammlung | Fälle | Bestanden | Fehlgeschlagen | Übersprungen |
| --- | ---: | ---: | ---: | ---: |
| Linux | 1.003 | 974 | 18 | 11 |
| Gemeinsamer Windows-Code | 1.028 | 978 | 11 | 39 |

Die beiden ersten Läufe starteten vor der Archivkorrektur im
Qt-Offscreen-Modus. Die gemeinsame Windows-Sammlung lief auf macOS.
Fehlende Linux-Schnittstellen und nicht an Kindprozesse vererbte Mountdaten
führten zu Fehlern beim Test der Kopier-Wiederaufnahme und der Schreibfehler.
Im Linux-Lauf fehlte zudem rclone im Suchpfad. Die Prüfdaten für
Google-Export, den aufgeklappten Verzeichnisbaum, die Wiederaufnahme des
Archiv-Uploads und den Dunkelmodus wurden an den aktuellen Ablauf angepasst.
Weitere Tests erreichten im breiten Lauf ihr UI-Zeitlimit. Für den Nachtest
wurden rclone und die macOS-Testadapter auch in den Kindprozessen geladen.
Am korrigierten Stand bestanden alle 18 Linux- und alle 11 gemeinsamen
Windows-Nachtests. Die Abnahmefälle und die 300 Regressionsnachtests
behalten ihren Status bis zur jeweiligen Prüfung am Linux-Paket.

### Paketprüfung und Gross-/Kleinschreibung

Der Linux-Build prüft den Start jetzt aus dem frisch entpackten Archiv. Der
Prüfbericht ordnet den Starttest der SHA-256-Summe dieses Archivs zu.
Ein fehlgeschlagener Start, ein fehlendes Starttestergebnis und eine veraltete
Abnahmeliste liessen in der macOS-Prüfumgebung jeweils das bisherige Archiv,
seine Prüfsumme und den Prüfbericht intakt. Der positive Test verwendete
die entpackte Qt-App aus dem Quellcode mit macOS-Testadaptern.
Der Download des früheren Linux-CI-Pakets für `b70467e` hatte die dort
ausgewiesene Prüfsumme. Der neue native Linux-Build steht aus.

PyInstaller und die beigefügten Python-Quellen verwenden jetzt dieselbe vorab
erzeugte Momentaufnahme. Der CI-Build vergleicht sie mit dem vorgegebenen
Git-Commit. Die Paketprüfung gleicht jede mitgelieferte Quelldatei mit
`SOURCE-REVISION.json` ab. Auf dem Mac stimmten die 88 Dateien der
Momentaufnahme mit dem Commit überein. Quelltests prüften zusätzlich eine
lokale Änderung, eine falsche Commit-Vorgabe und abweichende Archivquellen.
Im Mac-Test wurde die Qt-App aus den entpackten Quellen gestartet. Der
Paketierungsschritt hielt das vorhandene Testarchiv bei abweichenden Quellen,
veralteter Prüfliste, fehlendem Startbeleg und fehlgeschlagenem Start intakt.

Auf einem vorübergehend eingebundenen case-sensitiven APFS-Testabbild
bestanden alle 46 Commander-Werkzeugtests der beiden Sammlungen.
Der zuvor übersprungene Hardlink-Fall erhielt zwei unterschiedliche Namen
mit gleicher Datei-ID und wies den Konflikt beim Umbenennen zurück.
Die Tests liefen mit macOS-Dateisystemoperationen. Die Prüfung im
Linux-Paket für TOOLS-06 und TOOLS-08 steht aus.

Für FILE-15 bestanden je 19 ausgewählte Qt-Tests der Linux- und der gemeinsamen
Windows-Sammlung auf macOS. Ein simulierter OneDrive-Anbieter bestätigte eine
leere Datei erst nach einem erneuten App-Start. Die Dateibytes blieben leer
und die Datei am Mount behielt dieselbe Inode-Nummer. Belegte Namen und ein
später Konflikt wurden zurückgewiesen. Rückgängig stoppte bei einer
ausgetauschten Anbieter-ID. Die echte Anbieterbestätigung und Konflikte
zwischen unabhängigen Clients am Linux-Mount bleiben Teil der Paketabnahme.

Für FILE-16 bestanden je 29 ausgewählte Qt-Prüfungen der Linux- und der
gemeinsamen Windows-Sammlung auf macOS. In der simulierten OneDrive-Einbindung
war der Zielordner vor dem Start leer. Nach der Erstellung bestätigte der
simulierte Anbieter die ID und den leeren Inhalt des neuen Ordners. Ein
nachträglich hinzugefügter Eintrag blockierte den Abschluss beziehungsweise
Rückgängig, auch bei unterschiedlichen Dateilisten von Mount und Anbieter.
Nach einem Neustart des Testfensters bestätigte Fortsetzen denselben
Ordner. Fehlte er inzwischen, blieb der Auftrag angehalten. Für Kopier-
Wiederaufnahme, Cloud-Aktionen, Dateioperationen und Paketprüfung bestanden
323 weitere Quelltests der beiden Sammlungen bei 22 Überspringungen.
Die Prüfung mit echten Anbietern und Linux-Mount steht aus.

FILE-17 prüft F2 mit simulierten Anbieterantworten für alle fünf Dienste.
Der Name mit `[C]` blieb wörtlich erhalten. Eine wartende Umbenennung
änderte OneDrive erst nach Freigabe des betroffenen Auftrags. Der Nachtest
prüfte ausserdem eine verlorene Antwort, eine geänderte Quelle, einen
Namenskonflikt und die Rücknahme über die Historie. Auf macOS bestanden je
70 ausgewählte Qt-Tests der Linux- und der gemeinsamen Windows-Sammlung
sowie 230 weitere Quelltests bei zwei Überspringungen.

Die direkte pCloud-Datei-API und der rclone-pCloud-Mount können ein belegtes
Ziel ersetzen. F2 und Mehrfach-Umbenennen lehnen diesen Weg für Dateien ab.
Für reguläre Dateien in einer in OpenCommander gespeicherten pCloud-WebDAV-
Passwortverbindung prüft die App die Serverfähigkeit und die Dateiversion.
Der MOVE verlangt mit `Overwrite: F` einen freien Zielnamen und mit
`If-Match` die zuvor erfasste Version. Die Historie speichert den
Versionsbeleg und bindet Rückgängig an dieselbe Verbindung. Ein lokaler
HTTPS-Testserver deckt F2, Mehrfach-Umbenennen, späte Namenskonflikte,
veränderte Quellversionen, fehlende Vorbedingungen, eine verlorene Antwort
und Rückgängig mit einem belegten Namen oder gespeicherten Auftrag ab.
Auf dem Mac bestanden 172 gezielte Qt-Tests in den Linux- und gemeinsamen
Windows-Testsammlungen, dazu 72 Werkzeug- und Verbindungstests mit vier
plattformbedingten Überspringungen und sechs Paket-Audit-Tests.
Die Live-Prüfung muss belegen, dass pCloud diese Vorbedingungen erfüllt und
die Dateiversion über MOVE beibehält. Die Prüfung im nativen Linux-Paket
steht aus.
[pCloud-API für Dateiumbenennung](https://docs.pcloud.com/methods/file/renamefile.html)
· [WebDAV MOVE und Overwrite](https://www.rfc-editor.org/rfc/rfc4918#section-9.9)

Beim Umbenennen für CLOUD-23 bleiben Dropbox-Original und Exportansicht
demselben Objekt zugeordnet. Nach bestätigter Titeländerung erfasst die App
die neue Revision und den zugehörigen Exportbeleg. Dadurch kann das
Rückgängigmachen auch einen Export mit eingebettetem Dokumenttitel prüfen.
Bei verlorener Antwort kann eine unveränderte Exportprüfsumme den
Namenswechsel nachträglich belegen. Wenn auch der Export geändert ist,
bleibt die unklare Umbenennung zur Prüfung in der Historie. Auf macOS
bestanden je 55 gezielte Qt-Tests der Linux- und der gemeinsamen
Windows-Sammlung. Die Dropbox-Antworten und die Exportdateien kamen aus
Testdaten. Die Live-Prüfung im Linux-Paket steht aus.
[Dropbox-Export](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/export),
[Dropbox Move v2](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/move-v-2),
[rclone-Exportnamen](https://rclone.org/dropbox/#exporting-files)

Für FILE-10 sowie REG-OPEN-01 und REG-OPEN-02 übernimmt die Qt-App den
Speicherablauf von Build 709. Der lokale Zieldialog geht dem vollständigen,
versionierten Download voraus. Eine kurze Textvorschau liefert nie den
Inhalt der bearbeitbaren Kopie. Reguläres Öffnen, „Öffnen mit“ und
„Mit Standardanwendung öffnen“ aus der Vorschau verwenden denselben
Ablauf. Ein Namenskonflikt wird vorab bestätigt und vor Veröffentlichung
erneut geprüft. Die App zeigt den Downloadfortschritt. Aus der Historie
lässt sich die veröffentlichte Kopie zurücknehmen. Eine veränderte
Sicherung blockiert das Rückgängigmachen. Ein Anbieterwechsel,
ein später Namenskonflikt oder ein ausgetauschtes Ziel verhindert die
Übergabe an die externe Anwendung. Die Qt-Nachtests verwendeten kleine
Dateien und simulierte Desktop- und Anbieterantworten. Auf dem Mac
bestanden 72 gezielte Qt-Tests aus beiden Desktop-Sammlungen sowie 215
Quelltests mit 20 Überspringungen. Die native Programmauswahl und der
Live-Nachtest bleiben offen.

Beim Nachtest von START-08 lieferte die Auftragserstellung die Namensgrenze
als Tupel und das SQLite-Journal nach der Migration dieselbe Grenze als
JSON-Liste. Neue und aus älteren Aufträgen ergänzte Grenzwerte verwenden
jetzt durchgehend die gespeicherte Listenform. Der Migrationstest prüft
den wieder geöffneten Auftrag und seinen Kopierprüfpunkt.

Für CLOUD-03, NAV-09 und AUTH-10 verbindet das Pfad-Menü die vorhandenen
Dateiaktionen mit dem gerade sichtbaren Online- oder Serverort. Die
Dateiauswahl kann eine Datei, mehrere Dateien oder einen ganzen Ordner
an die vorhandene Warteschlange übergeben. Ein Wechsel des Tabs oder
eine Änderung der Anbieter-Ordner-ID während der Auswahl bricht den
Auftrag vor dem Schreiben ab. Befehle zum Aktualisieren, Anmelden,
Öffnen der Anbieter-Website und Trennen bleiben beim jeweiligen Ort.
Die ausdrückliche Cloud-Neuanmeldung kann mit der alten Einbindung
parallel bestehen und meldet gegebenenfalls ein eigenes Profil an.

Eine gespeicherte Übertragung schützt die betroffene Einbindung. Beim
fehlgeschlagenen Trennen bleiben Tab, Auswahl und Verbindung erhalten.
Nach bestätigtem Trennen zeigt der Tab den getrennten Ort und kann den
gleichen Unterordner mit der vorhandenen Anmeldung erneut öffnen. Auf
dem Mac bestanden 140 Qt-Nachtests aus der Linux- und der gemeinsamen
Windows-Sammlung sowie 210 Quelltests mit sechs Überspringungen. Die
Tests verwenden isolierte Profile, kleine Dateien, simulierte Mounts und
Anbieterlisten. Die native Linux-Abnahme und Tests mit echten Konten
stehen aus.

Für PROP-01 und PROP-03 fragt die Qt-App wie Build 709 die Eigenschaften
des beim Anbieter ausgewählten Objekts ab. Gewöhnliche Dateien werden
einzeln per `lsjson --stat` gelesen. Bei Ordnern, Dropbox-Exporten oder
einem fehlenden Identitätsfeld prüft die App die Zeile anhand der Liste
des übergeordneten Ordners. Nur Name, Typ und ursprüngliche Objekt-ID
erlauben die Anzeige der aktuellen Metadaten. Unbekannte Werte werden
entsprechend beschriftet. Ein ausgetauschtes Objekt oder eine verspätete
Antwort nach dem Tab-Wechsel erzeugt keine Eigenschaften für einen
anderen Eintrag. Die freiwillige Ordnerberechnung berücksichtigt auch
den konfigurierten Startordner der Verbindung. Der lokale rclone-Test
prüfte die Einzelobjekt-Antwort für eine kleine Unicode-Testdatei. Auf
dem Mac bestanden 102 gezielte Qt-Tests und 214 Quelltests aus beiden
Desktop-Sammlungen bei zwei Überspringungen. Die Abnahme mit echten
Cloud-Konten im Linux-Paket steht aus.
[rclone lsjson](https://rclone.org/commands/rclone_lsjson/)

## Frühere Referenz vom 10.10.2026

Referenz: `codex/mac-linux-parity`, `2f96726e07ccd687e825740c71ab255bb023ca3f`,
abgerufen am 10.10.2026. Die letzten beiden Commits ergänzen Commander-Werkzeuge,
Historienansicht und FTP/FTPS/SFTP samt Online-Werkzeugen. Frühere Commits ergänzen
Orte-Einstellungen, OneDrive-Online und Desktop-Bedienung. Linux übernimmt die
benutzbaren Funktionen mit Linux-Backends, nicht den Swift-/AppKit-Code.

| Funktion | Linux 0.3.21 | Prüfung / Unterschied |
| --- | --- | --- |
| ZIP/TAR/TGZ/7z/RAR öffnen und entpacken | libarchive, sichere Prüfung und Undo | TAR/7z-Roundtrips, echtes RAR5-Fixture, Traversal-/Link-/Spezialdatei-Ablehnung |
| Zwei Bereiche, Baum, Sortierung, Filter, Navigation | Vorhanden, auch für Online-Mounts | Bestehende UI-Tests |
| Kopieren-/Verschieben-Umschalter, Drag-and-drop, Zwischenablage | Vorhanden | Bestehende Transfer-/UI-Tests |
| Bilder/Video/Audio und Navigation | Vorhanden; zusätzliche Papierkorb-Aktion | Vorschau-Löschen, Abbruch und Wiederherstellung getestet |
| Öffnen mit, Eigenschaften, USB | Linux-GTK/GIO statt AppKit | Bestehende Host-/Eigenschaftentests |
| Suche, Pfadwechsel, Unicode, Muster, Groß-/Kleinschreibung | Neu, Strg-F | Grenzen/Links/Hidden/Abbruch getestet |
| Ordnervergleich mit Inhalt | Neu, Strg-Alt-C | Gleich große unterschiedliche Dateien getestet |
| Mehrfach-Umbenennen, Zähler, Vorschau, Rücknahme | Neu, Strg-Umschalt-M | Veraltete Vorschau, Kollision, Teilfehler und persistente Rücknahme getestet |
| Kopieraufträge pausieren und nach Neustart fortsetzen | Private persistente Warteschlange und geprüfte Zwischenstände | Lokale Prozess-/Desktop-Tests; Netzwerkzugriffe können Abbruch verzögern |
| Orte hinzufügen, umbenennen, ausblenden, umsortieren | Einstellungen, Dienstsymbole, Drag & Drop oder Rechtsklick; gespeicherte Reihenfolge | Präferenz-/Sprachtests, Persistenz, fehlende Orte, keine Aktivierung beim Ziehen |
| Kompakte Historie und Info-Schaltfläche | Neu | Rücknahme und Detaildaten bleiben erhalten |
| Online-Ladeanzeige / Abbruch | Pane-Ladebalken, Verbindungs-/Konfigurationsanzeige, Transferanzeige | Verzögerte/alte Ergebnisse getestet; Byteanzeige beim Kopieren |
| OneDrive ohne lokalen Sync-Client | Neuer rclone-Einrichtungsassistent und FUSE-Mount | Konfigurationsprotokoll ohne Konto getestet; keine echte Microsoft-Anmeldung |
| FTP, explizites FTPS, SFTP | Serverformular mit Passwort/Key/Agent, optional Secret Service, FUSE-Mount | Echter lokaler SFTP-Test für drei Anmeldearten; TLS-/Hostkey-Schutz getestet, keine persönlichen FTP/FTPS-Server |
| Online-Suche/Vergleich/Umbenennen/ZIP/Vorschau/Transfers | Gleiche Linux-Werkzeuge auf eingerichteten Mounts | Isolierter echter rclone/FUSE-Test; kein vollständiger Protokolltest gegen FTP/FTPS/SFTP/Graph |
| Google Drive, Dropbox, iCloud | Vorhandene Mounts/Sync-Ordner plus Online-Assistent | iCloud benötigt rclone mit passendem Backend; Benutzeranmeldung erforderlich |

## Unterschiede des früheren Referenzstands

- Linux benutzt rclone/FUSE statt des Mac-Graph-Clients. Graph-spezifische bedingte
  Lösch-/Versionsanforderungen werden nicht gleichwertig nachgebildet. Die eigene
  Wiederherstellungskopie ersetzt nicht den OneDrive-Web-Papierkorb.
- Konfigurierte app-eigene sowie erkannte externe fuse.rclone-Mounts verwenden eine auf Zielbelegung
  prüfende Umbenennung statt `RENAME_NOREPLACE`. Andere Clients können trotzdem
  zwischen Prüfung und Umbenennung schreiben. Kein automatischer Sync-Modus.
- Die private Konfiguration hat Rechte 0600, aber keine Keychain-Verschlüsselung.
  Konfigurationsantworten/State werden nur im Kindprozess-Environment übergeben.
  Konfigurationsfehler werden ohne mögliche Credential-Fragmente angezeigt.
- Linux bietet eine eigene SSH-Fingerprint-Anzeige über `ssh-keyscan`/`ssh-keygen`,
  mit ausdrücklicher Bestätigung erst nach unabhängigem Vergleich. Bestehende
  geänderte Schlüssel werden nicht hinzugefügt. Linux/rclone verlangt geprüfte
  `known_hosts`; die Mac-Askpass-Komponente ist nicht erforderlich. Zertifikats-/
  Hostkey-Prüfung wird nicht deaktiviert.
- Ein aktuelles rclone wird bei Bedarf app-intern geladen und anhand der offiziellen
  SHA-256-Prüfsumme geprüft. System-rclone und vorhandene Mounts bleiben unverändert.
  Benutzerkonten werden nicht automatisch angemeldet. OneDrive startet Browser-OAuth;
  iCloud verwendet Apple-ID/Passwort/2FA. Browserlogin allein reicht dort nicht.
- Remote-Listings sind begrenzt und abbrechbar. Einzelne blockierende Dateisystem-
  Lese-/Schreibaufrufe während Inhaltsprüfung/Transfer können einen Abbruch verzögern.
- iOS-Fotobibliothek, Android-Launcher-Artwork, AppKit-/Quick-Look-/NTFS-Komponenten
  sind plattformspezifisch und keine Linux-Desktop-Funktionen.

Quellstand, Installation, Sicherheitsmodell und genaue Bedienung: [README](README.md).
Backend-Dokumentation: [rclone-Konfigurationsprotokoll](https://rclone.org/commands/rclone_config_create/),
[Mount](https://rclone.org/commands/rclone_mount/), [OneDrive](https://rclone.org/onedrive/).


Nachtrag 0.3.3: Online-Bild-Thumbnails und sequenzielle JPG-Vorschau ergänzt;
Transferanzeige um Prozent/Datenmenge/Dateien/Zeit erweitert, Darkmode-Checkbox
sichtbar. Provider-Umbenennung unterstützt erkannte externe fuse.rclone-Mounts.
