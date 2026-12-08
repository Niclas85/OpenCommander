# NTFS-Abnahme vom 28. November 2026

Der NTFS-Recovery-Test hing mit Xcode 26.3 in der Initialisierung von
AddressSanitizer. Das Stack-Sampling und ein minimales C-Kontrollprogramm
zeigten den Hänger schon vor `main()`. Der Test beendet sich jetzt nach
20 Sekunden mit Status 124. Standardmässig bleiben ASan und UBSan aktiv.
Für die Diagnose auf diesem Mac lief die Recovery-Suite explizit mit UBSan.
[LLVM-Fehlerbericht](https://github.com/llvm/llvm-project/issues/200447)

- Der UBSan-Lauf endete mit Status 0 und 41 PASS-Ausgaben. Dazu gehören die
  schreibfreie Untersuchung, Journalreplay im RAM, Rücklesen nach einem
  Checkpoint sowie bytegenaues Rollback nach einem Schreib- oder Flush-Fehler.
- Der native NTFS-Engine-Test endete mit Status 0 und 19 PASS-Ausgaben.
- Der ursprüngliche Test mit dem eingebundenen virtuellen NTFS-Abbild zeigte
  drei Fehler in der Warteschlange. Ein separater Aufruftest bestätigte
  `ENOTSUP` für exklusives Umbenennen von Datei und Ordner sowie für
  Hardlinks. Metadatenkopie, Synchronisieren, gewöhnliches Umbenennen im
  Testordner und die Eigentumsmarkierung per xattr funktionierten.
- Neue Datei- und Ordnerkopien ins FSKit-NTFS-Ziel verwenden die bestehende
  Warteschlange mit exklusiver Anlage des Ziels. Das Löschen verwendet die
  normale Umbenennung nur ins abgesicherte private Wiederherstellungsverzeichnis.
  Auf einem 64-MiB-Testabbild sind bytegleiche Datei- und Ordnerkopien sowie das
  Löschen und Wiederherstellen einer Unicode-Datei erfolgreich. Bei einer
  Kollision mit abweichender Gross-/Kleinschreibung wurde der zweite Inhalt
  unter einem freien Namen gespeichert. Explizites Ersetzen und Rückgängig
  stellten den ursprünglichen Inhalt wieder her und erhielten die Quelle.
- Dasselbe Abbild liess sich via FSKit schreibgeschützt wieder einhängen. Die
  kopierte Unicode-Datei wurde bytegleich gelesen, der Schreibversuch erhielt
  `EROFS`, und das abgehängte Abbild hatte dieselbe SHA-256-Prüfsumme.
- Der bisherige Warteschlangenpfad scheiterte beim Verschieben einer Datei
  von NTFS nach APFS mit `EIO`. Der korrigierte Pfad überprüft das Ziel vor
  dem Verschieben der Quelle in einen privaten Wiederherstellungsordner.
  Der vollständige Nachtest verschob Dateien und Ordner jeweils in beide
  Richtungen und stellte die ursprünglichen Inhalte per Rückgängig wieder her.
  Bei einer veränderten Zieldatei unmittelbar vor dem Entfernen der Quelle
  stoppte der Auftrag. Die NTFS-Quelle und die unabhängige Änderung am
  APFS-Ziel blieben dabei bytegleich erhalten.
- Der Regressionstest des Transferjournals endete auf lokalen Testdateien
  mit Status 0. Er prüfte unter anderem ältere Journale, Prozessabbrüche
  und Abbruchversuche vor und nach der Sicherung der Quelle.
- Der installierte FSKit-Treiber meldete für eine reine Änderung der
  Gross-/Kleinschreibung mit `RENAME_EXCL` den Fehler `ENOTSUP`.
  OpenCommander kann diese Änderung jetzt ausführen, wenn beide
  Schreibweisen auf demselben FSKit-NTFS-Verzeichnis auf denselben Eintrag
  zeigen. Mit einer Unicode-Datei und einem Ordner wurden exakte Schreibweise,
  gleichbleibende Dateisystem-ID, Inhalt und Rückgängig aus einem gespeicherten
  Verlaufseintrag geprüft. Ein bereits belegtes unabhängiges Ziel blieb
  erhalten.
- F2 und der Umbenennen-Dialog können Datei und Ordner auf einen anderen
  freien NTFS-Namen umbenennen. Wenn FSKit das exklusive Umbenennen ablehnt,
  legt die Warteschlange den gewünschten Zielnamen exklusiv an, prüft den
  Inhalt und sichert erst dann die Quelle. Dabei kann sich die Dateisystem-ID
  ändern. Bei einem spät belegten Ziel blieben beide Inhalte und die
  Verzeichnisbelegung unverändert. Der einzelne Vorgang erscheint als
  Umbenennen in der Historie. Ein sichtbarer F2-Test am eingebundenen Abbild
  bestätigte den exakten Zielnamen und Rückgängig nach einem App-Neustart.
- Der FSKit-Lauf prüfte zwei echte Prozessabbrüche unmittelbar vor und nach
  dem Verschieben der NTFS-Quelle in den privaten Wiederherstellungsordner.
  Vor diesem Schritt verweigerte OpenCommander den Rückgängig-Nachweis.
  Der explizite Abbruch entfernte die Zielkopie und erhielt die Quelle.
  Nach diesem Schritt wurde Rückgängig anhand der geprüften Zieldatei und
  der gesicherten Quelle rekonstruiert. Alle Dateien des Transferjournals
  blieben bei der Rekonstruktion bytegleich, obwohl dort noch kein
  Abschluss vermerkt war. Rückgängig stellte den ursprünglichen Inhalt
  und Namen wieder her.
- Die Stapelumbenennung verwendet dieses Verfahren für andere Basisnamen,
  wenn FSKit die exklusive Umbenennung ablehnt. Das Stapeljournal bindet den
  Transfer an die geprüfte Quelle und den exakten Zielnamen, bevor es sichtbare
  Änderungen gibt. Auf einem frisch formatierten 64-MiB-Abbild prüfte der
  Testclient eine Unicode-Datei und einen befüllten Ordner. Zweimaliger Import
  der gespeicherten Historie ergab einen einzigen Eintrag für den Stapel.
  Rückgängig stellte beide Namen und Inhalte wieder her. Eine nach dem ersten
  Eintrag erzeugte Kollision liess das fremde Ziel stehen und rollte den
  ersten Eintrag zurück. Zwei echte Prozessabbrüche direkt vor und nach
  Sicherung der Quelle liessen sich über die gespeicherte Rückgängig-Aktion
  auflösen. Der Lauf endete mit Status 0 und 22 PASS-Ausgaben einschliesslich
  der Treibersignatur. Der APFS-Vergleichslauf endete ebenfalls mit Status 0
  und 27 PASS-Ausgaben. Im separaten Catalyst-Testbuild 532 wurde eine Datei
  zusammen mit einem befüllten Ordner über die Mehrfachumbenennung
  ausgewählt, in der Vorschau geprüft und umbenannt. Der Test bestätigte
  die exakten Namen und Bytes sowie einen einzigen Historieneintrag.
  Nach regulärem Beenden und erneutem Öffnen derselben Test-App stellte die
  sichtbare Rückgängig-Aktion beide Namen und Inhalte wieder her. Ein
  Prozessabbruch während Rückgängig selbst steht noch aus.
- Die separate FSKit-Suite bestand über den produktiven Treiber aus Build 530.
  Sie prüfte Schreiben, Kopieren, Umbenennen, Ersetzen, Löschen, Kürzen, Zeitstempel
  und Verzeichnis-Paginierung. Apples NTFS-Treiber öffnete das Testabbild
  anschliessend schreibgeschützt und bestätigte Daten, Zeitstempel sowie die
  gespeicherten Namens- und Löschänderungen.
- Die lokale Swift-Dateioperationssuite auf APFS endete ebenfalls mit
  Status 0. Sie prüfte gespeichertes Rückgängig bei reiner Änderung der
  Gross-/Kleinschreibung sowie Konflikte mit Hardlinks und Symlinks.
- Ein neuer 6-MiB-Kopierauftrag stoppte nach exakt 1 MiB. Der Test verglich
  die Teildatei und den gespeicherten Journalstand. Nach dem Abhängen und
  Start eines neuen Testprozesses meldete der Auftrag, dass das Laufwerk
  erneut verbunden werden muss. Der leere Einhängepunkt blieb leer. Nach
  dem Wiedereinhängen setzte ein weiterer Prozess dieselbe Auftrags-ID fort.
  Die Zieldatei entsprach der Quelle bytegenau. Rückgängig entfernte das
  Ergebnis und erhielt die Quelle.
- Der erweiterte Wiederaufnahmetest setzte zwischenzeitlich ein anderes,
  beschreibbares NTFS-Abbild an denselben Einhängepunkt. OpenCommander
  identifizierte das falsche Laufwerk vor dem Lesen des Transferjournals.
  Die Kontroll-Datei auf dem Ersatzlaufwerk blieb bytegleich und es erschienen
  weder Ausgabe noch neue Verzeichniseinträge. Danach setzte der gleiche
  Auftrag auf dem Original erfolgreich fort, einschliesslich Rückgängig.
  Der vollständige erweiterte Lauf endete mit Status 0. Ein Vergleich des
  gesamten Ersatzabbilds wurde verworfen, weil sich bei den Vorläufen
  auch Dateisystemmetadaten der schreibbaren Einbindung änderten.

Die Prüfungen verwenden den installierten FSKit-Treiber aus Build 530 und
kompilieren den Testclient aus dem aktuellen Quellstand. Tests auf Elements,
die zugehörigen NAS-Transfers und die vollständige Abnahmematrix bleiben offen.
Der Neustarttest deckt neue
Kopieraufträge ab. Die Migration bereits begonnener Aufträge des älteren
Transferverfahrens bleibt offen. Die installierte App wurde
für diese Tests nicht ersetzt. Der Mac wurde nicht neu gestartet.

Die Rohprotokolle liegen in
`ntfs/NTFS3G/.build-native/acceptance-20261030/ntfs-recovery-fskit-20261128`.

## Drive-Ordner in Einstellungen → Orte

Im selben Catalyst-Testbuild 532 wurde nach «Google Drive» gefiltert.
«Vom Mac entfernen …» öffnete beim aktiven Ort den Dialog zur Google-Sync-App.
Beim markierten Archiv erschien die Papierkorb-Bestätigung. Beide Dialoge
wurden für die vorhandenen Ordner abgebrochen.

Ein eigens für den Test angelegtes und markiertes Archiv wurde über dieselbe
Oberfläche in den macOS-Papierkorb verschoben. Die Warteschlange bestätigte
den Historieneintrag. Nach regulärem Neustart der Test-App stellte die
Rückgängig-Schaltfläche die ursprüngliche Position, die Markierung und den
Inhalt wieder her. Die Testdateien wurden danach entfernt. Die direkte
Rückgängig-Bedienung bei gleichzeitig offenen Einstellungen und
Übertragungen konnte die UI-Automation in den Vorläufen nicht bestätigen.

## 29. November – Prozessabbruch beim Rückgängig einer NTFS-Stapelumbenennung

Ein eigener Testprozess wurde auf einem virtuellen FSKit-NTFS-Abbild nach der
Dateiwiederherstellung und vor dem Speichern des Rückgängig-Belegs beendet.
Der ursprüngliche Name und die Bytes waren vorhanden. Beim erneuten Lesen des
Stapeljournals erschien der Vorgang dennoch wieder in der Historie. Der
Ausgangslauf reproduzierte den Fehler mit `Completed FSKit Undo remained pending
after process restart`. Der Nachweis steht in
`batch-undo-baseline-live-20261129.log`.

Die Änderung bindet die Rückübertragung an den ursprünglichen Journaleintrag,
das NTFS-Volume und die erwarteten Dateidaten. Die Wiederherstellung kann dadurch
denselben Rücktransfer fortsetzen. Ein bereits ausgeführtes Rückgängig wird
beim Einlesen der Historie anhand beider Dateiversionen geprüft. Der Gegenlauf
testet einen Abbruch vor dem Speichern des Belegs sowie während des Schreibens
einer eigenen Testdatei. Die erste Umsetzung verglich den Metadatenplan von Quelle und Ziel
bytegenau und wies dabei einen gültigen NTFS-Ordner ab. Der Nachtest verwendet
dieselben Metadatenregeln wie die ursprüngliche Übertragung.

Der korrigierte Lauf endete mit Status 0 und 25 PASS-Meldungen. Nach einem
SIGKILL vor dem Speichern des Belegs verschwand der veraltete Historieneintrag
beim Einlesen des Journals. Ein zweiter SIGKILL stoppte die Wiederherstellung
einer 3-MiB-Datei mitten im Schreiben. Die umbenannte Datei war weiterhin
vollständig und die teilweise wiederhergestellte Datei war ein exaktes Präfix.
Explizites Rückgängig setzte dieselbe Übertragung fort und stellte den
Originalnamen und sämtliche Bytes wieder her. Das virtuelle NTFS-Abbild wurde
ausgehängt. Der Nachweis steht in `batch-undo-metadata-live-20261129.log`.
Die Tests verwendeten den produktiven FSKit-Treiber und einen isolierten
nativen Testclient. Der sichtbare Test in der App und die physische
Datenträgerprüfung stehen aus.

Der Mac-Catalyst-Build war erfolgreich. Der erste App-Teststart stoppte an
einer ungültigen Kennung des isolierten Testprofils. Im korrigierten Profil
startete die Test-App mit einer Kopie des alten Journals und einem Klon des
NTFS-Abbilds. Die gespeicherte Historie enthielt danach nur den unabhängigen
Kontrolleintrag. Der SHA-256-Wert der wiederhergestellten Datei und der des
Originalabbilds stimmten. Das ist ein Nachweis im gestarteten Testprogramm.
Die Bildschirmsperre verhinderte die Sichtprüfung der Historie.
Prüfbelege sind `batch-undo-catalyst-20261129.log` und
`ntfs-undo-catalyst-startup-20261129.json`.

Die APFS-Vergleichssuite meldete 10 PASS-Prüfungen, darunter Rückgängig,
Kollisionen, unvollständige Umbenennungsjournale und deren Zusammenführung
mit der gespeicherten Historie. Nachweis ist `batch-undo-apfs-20261129.log`.

Beim neuen Vorbereitungstest endete der Prozess, nachdem der private
Journalentwurf gespeichert war und bevor er seinen endgültigen Namen erhielt.
Die umbenannte Datei blieb vollständig. Das nächste Rückgängig erzeugte einen
vollständigen Rücktransfer, stellte den Originalnamen samt Inhalt wieder her
und schloss den Historieneintrag ab. Der Lauf auf einem isolierten virtuellen
NTFS-Abbild endete mit Status 0 und 26 PASS-Meldungen. Das Abbild wurde
ausgehängt. Nachweis ist `batch-undo-prepare-live-20261129.log`.

Der Mac-Catalyst-Build der erweiterten Änderung war beim zweiten Lauf
erfolgreich. Der erste Lauf konnte drei Anhänge des Xcode-Buildcaches nicht
speichern. Der fehlerhafte Cache-Eintrag wurde separat abgelegt und der Build
mit unveränderten geprüften Quellen wiederholt. Nachweis ist
`batch-undo-prepare-catalyst-retry-20261129.log`.

## 29. November – NTFS-Treiber der installierten App erneut geprüft

Das neu erzeugte 64-MiB-NTFS-Abbild bestand 27 Prüfpunkte. Der installierte
FSKit-Treiber konnte unter anderem Unicode-Dateien schreiben, umbenennen,
ersetzen und löschen. Apples NTFS-Treiber las nach dem erneuten Einhängen
die erwarteten Bytes und Zeitstempel und lehnte eine Dateierstellung mit
`EROFS` ab. Die fünf Gruppen zur Zugriffsrichtlinie des aktuellen
Hilfsdienstes bestanden ebenfalls. Belege sind `run.log`, `access.log`
und das SHA-256-geprüfte komprimierte Testabbild unter
`fskit-current-recheck.4sW3Ye`. Das Abbild wurde ausgeworfen. Elements
war weiterhin über USB schreibgeschützt eingebunden. Der physische
Schreibtest für DEVICE-04 bleibt offen.

## 29. November – Elements physisch schreibbar eingebunden

Der Mac verweigerte dem installierten NTFS-Hilfsdienst zuerst den
Gerätezugriff. Nach Bestätigung im macOS-Dialog war der Vollzugriff für
OpenCommander aktiv. Der erste Versuch endete bei sehr knappem Speicher
mit einer allgemeinen Ablehnung des Hilfsdienstes. Elements wurde wieder
schreibgeschützt eingebunden. Beim regulären App-Neustart mit mehr freiem
Speicher band der Hilfsdienst dieselbe USB-Partition über `openntfs`
schreibbar ein. `diskutil` und die Mounttabelle bestätigten die Identität
und den Schreibstatus.

Ein eigenes Verzeichnis auf Elements nahm eine 39-Byte-Datei an. `fsync`,
bytegenaues Rücklesen und Entfernen der eigenen Testdatei und ihres
Verzeichnisses gelangen. Nach Rücknahme des temporären Vollzugriffs und
erneutem Start von OpenCommander blieb das Volume eingebunden und
schreibbar. Ein zweiter unabhängiger Schreib-/Lesetest bestätigte denselben
SHA-256-Wert. Die Rohgeräteberechtigung war wieder `0640 root:operator`.
Belege befinden sich unter `elements-remount-20261129.Yzs4r7`. Der Test
verifiziert den aktuellen Mount und zwei physische Schreib-/Leseläufe.
Die vollständige native Kopier-, Umbenennungs-, Lösch- und
Rückgängig-Sequenz für DEVICE-04 wurde anschliessend geprüft.

## 29. November – DEVICE-04 in der nativen Oberfläche bestanden

Build 530 kopierte die 61 Nutzbytes einer eigenen Datei zunächst in einen
Zwischenordner. Die Veröffentlichung endete mit POSIX `ENOTSUP` (45).
Der separat gestartete und signierte Build 540 konnte diesen Altauftrag
noch nicht fortsetzen. Das Journal und die Quelldaten blieben erhalten.

Mit Build 540 und dem weiterhin geladenen FSKit-Treiber der installierten
Build-530-App wurde ein neuer Auftrag direkt im Fenster gestartet. F5
kopierte die Testdatei vollständig auf die physische USB-Festplatte, F2
benannte sie um, und der OpenCommander-Papierkorb entfernte sie aus der
sichtbaren Liste. «Rückgängig» stellte denselben Namen und dieselben
61 Bytes wieder her. Die lokale Quelle und die unabhängige Kontrolldatei
blieben unverändert. Das Journal bestätigte Abschluss und Historieneintrag.

Auf einem separaten schreibgeschützten NTFS-Abbild zeigte derselbe Build
beim Kopierbefehl «Dieser Speicherort ist schreibgeschützt». Die Zieldatei
wurde nicht angelegt. Der SHA-256-Wert des ausgeworfenen Abbilds entsprach
dem vor dem Einhängen. Elements blieb schreibbar eingebunden.
Beleg ist `elements-remount-20261129.Yzs4r7/device-04-native-proof.json`.
Der fehlgeschlagene Altauftrag bleibt für die Wiederaufnahmeprüfung
erhalten. Build 540 wurde als separate Testkopie ausgeführt.

## 29. November – Physischer Transfer zwischen Elements und NAS

In der separaten Testkopie von Build 540 lagen zwei eigene Testdateien mit
je 786432 Bytes auf Elements (NTFS über FSKit) beziehungsweise auf der
Freigabe Public (SMB). F5 kopierte beide Dateien jeweils auf das andere
Volume. Die Zieldateien stimmten bytegenau mit den Quellen überein.
«Rückgängig» entfernte beide erzeugten Kopien und liess die Originale
bytegenau erhalten.

F6 verschob anschliessend beide Dateien in jeweils entgegengesetzter
Richtung. Die unabhängige Prüfung bestätigte die SHA-256-Werte am Ziel
und die Abwesenheit der Dateien an ihrem Ausgangsort. «Rückgängig»
stellte beide Dateien am ursprünglichen Ort bytegenau wieder her und
entfernte die Zieldateien. Die Dateilisten zeigten wieder ihre jeweiligen
Originale. Alle vier Aufträge waren abgeschlossen und in der Historie
erfasst. Nach beiden Rückgängig-Sequenzen war die isolierte Historie leer.

Die Nachweise liegen unter `physical-elements-nas-540.bfFOff`. Der Durchlauf
deckt die direkten Kopier- und Verschiebevorgänge mit Rückgängig ab. Die
Unterbrechung mit anschliessender Wiederverbindung ist Teil von REC-08 und
bleibt offen.

## 29. November – Alter NTFS-Auftrag auf der physischen Elements

Der frühere Kopierweg scheiterte im eigenen Testordner auf Elements
erneut beim Veröffentlichen. Die 1’048’593 Bytes im Zwischenstand
stimmten mit der lokalen Quelle überein. Ein neuer Swift-Prozess öffnete
die gespeicherte Warteschlange und setzte denselben Auftrag mit der
aktuellen Migrationslogik fort.

Eine unabhängige Datei am Ziel blockierte vorher die Migration und
blieb bytegenau erhalten. Nach Entfernen dieser Testdatei wechselte
der Auftrag zum NTFS-kompatiblen Kopierweg. Die Auftrags-ID blieb
erhalten. Die veröffentlichte Datei und das Original waren bytegleich.
Der Abschlussbeleg ermöglichte Rückgängig. Danach war das Ziel wieder
frei, die lokale Quelle unverändert und der alte Zwischenstand
bereinigt.

Der Test führte den aktuellen Swift-Quellcode in zwei Prozessen aus.
Der ursprüngliche fehlgeschlagene Auftrag aus dem App-Fenster ist
für den sichtbaren Nachtest weiter vorhanden. Belege liegen unter
`elements-remount-20261129.Yzs4r7/physical-legacy-ntfs-resume.r45fy0jz`.

## 3. Dezember – Elements nach erneutem Anschliessen

macOS erkannte die physische USB-Partition und band sie als NTFS unter
`/Volumes/Elements` ein. Die Mounttabelle und `diskutil` bestätigten
Schreibschutz für das eingehängte Volume. Der OpenCommander-Hilfsdienst
war registriert und aktiviert. Die installierte App war Build 603.

Die Signaturprüfung der Dateisystemerweiterung bestand. Beim Einhängen
eines separaten, neu formatierten 64-MiB-Testabbilds meldete macOS
`Module com.github.niklaus85.OpenCommander.NTFSModuleV2 is disabled!`
und beendete den Mount mit Status 69. Das Abbild wurde ausgeworfen.
Auf Elements erfolgte weder ein Schreibversuch noch ein erneutes
Einhängen. Der aktuelle physische Nachtest bleibt offen.

Die FSKit-Erweiterung kann in der Abfrageliste fehlen und sich beim
Mount trotzdem ausdrücklich als deaktiviert melden. Der korrigierte
Automount behält diese Diagnose nach dem Rückfall auf den
schreibgeschützten Mount bei. Für die laufende App stoppt er weitere
automatische Schreibmounts bis zu «Schreibzugriff erneut versuchen».
Die Meldung zu einem allgemeinen Status 69 bleibt davon getrennt.

`tests/run-ntfs-access-tests.sh` endete mit Status 0 und zwölf
PASS-Ausgaben. Darunter sind die Unterscheidung des exakten
Modulfehlers, die Laufwerksidentität, der schreibgeschützte Rückfall,
die Abweisung eines direkten unprivilegierten Dienststarts sowie der
anschliessende Swift-Typecheck des Automount-Codes. Ein Lauf mit zwei
physischen NTFS-Geräten wurde für diese Änderung noch nicht durchgeführt.
