# Neue Windows-Befunde vom 8. Dezember 2026

| ID | Betroffene Fälle | Ausgangsbefund | Korrektur und Beleg | Status |
| --- | --- | --- | --- | --- |
| WIN-20261208-01 | SAFE-09 | In der Hilfe des vorher installierten Builds fehlte der Verweis auf haenggi.vip. | In `53514eae` ergänzt. Der Qt-Test überprüft die geöffnete HTTPS-Adresse und die Erreichbarkeit der Aktion bei fehlendem Offline-Handbuch. [Gezielter Testlauf](../evidence/windows-acceptance-20261208/final-targeted-ui.xml) | Automatisiert bestätigt. Sichtbarer Browseraufruf aus der finalen EXE steht aus. |
| WIN-20261208-02 | AUTH-06, REG-XP-154, REG-XP-156 | Die Apple-Sitzungsdiagnosen mit HTTP 421 führten beim Listen und beim Anmelden zur allgemeinen Fehlermeldung. Vier gezielte Windows-Prüfvarianten reproduzierten den Befund. | In `79d5b36` wird zur erneuten Anmeldung mit Gerätebestätigung aufgefordert. Ein beliebiger HTTP 421 bleibt allgemein. Bei einer ungültigen Sitzung wird die gespeicherte Dateiliste verworfen. [Vorher](../evidence/windows-acceptance-20261208/recent-mac-before.xml) · [Nachher](../evidence/windows-acceptance-20261208/final-core.xml) | Automatisiert bestätigt. Live-Dialog und Apple-Gegenproben stehen aus. |
| WIN-20261208-03 | AUTH-09, REG-XP-157 | Nach einem fehlgeschlagenen Start des Standardbrowsers fehlte der kopierbare Anmeldelink. | In `79d5b36` kopiert der Assistent den Link des aktuellen Versuchs auf Wunsch und blendet die Aktion bei Abbruch aus. [Vorher](../evidence/windows-acceptance-20261208/recent-mac-before.xml) · [Nachher](../evidence/windows-acceptance-20261208/final-targeted-ui.xml) | Automatisiert bestätigt. Separater echter Browser und Anmeldeabschluss stehen aus. |
| WIN-20261208-04 | START-01, SAFE-08, Paketierung | Der gepackte Qt-Selbsttest meldet erfolgreiche Prüfschritte. Der reguläre Build bricht trotzdem ab, weil der Testprozess nach 60 Sekunden noch läuft. | `79d5b36` beendet die Diagnose-Ereignisschleife, sobald das Fenster geordnet geschlossen ist. Der 60-Sekunden-Abbruch trat im regulären Build erneut auf. Das Paket wurde aus dem eingefrorenen und geprüften Artefakt mit identischer ZIP-Struktur erstellt. [Regulärer Build](../evidence/windows-acceptance-20261208/final-build.log) · [Paketverifikation](../evidence/windows-acceptance-20261208/final-package-verification.json) | Offen. Die Ursache des Paketierungs-Zeitlimits ist unbestätigt. |

Die drei korrigierten Produktbefunde zählen als automatisierte Nachprüfung. Der vierte Befund betrifft den Diagnose- und Paketierungsablauf. Eine abgeschlossene sichtbare Produktabnahme setzt die jeweils genannten Nachtests voraus.

### Nachprüfung vom 10. Dezember

WIN-20261208-04 trat beim regulären Neubau, im nativen Selbsttest und im Offscreen-Selbsttest nicht wieder auf. Der reguläre Build und der native Test des neu entpackten ZIP endeten mit Exitcode 0. Die Ursache der früheren Zeitlimits bleibt unbelegt. [Paketbeleg](../evidence/windows-acceptance-20261210/stock-extracted-identity.json)

### WIN-20261210-01 · Vorschau blockiert bei langer Einzelzeile

In MEDIA-10 blieb die alte EXE bei einer 2’097’316-Byte-Textdatei in «Loading…» hängen und meldete «Responding = false». Commit `f3bf05f` nutzt für lange Zeilen die horizontale Darstellung mit QPlainTextEdit. Die neue EXE zeigte dieselbe Datei mit dem sichtbaren 2-MiB-Hinweis und liess sich normal über Esc schliessen. Die UTF-8- und Binärgegenproben bestanden ebenfalls. Je drei gezielte Tests bestanden unter Windows und Linux. [Fehlerbeleg](../evidence/windows-goal-local/media-10-frozen-before.json) · [Paket-Nachtest](../evidence/windows-goal-local/media-10-frozen-after.json)

### WIN-20261210-02 · Beschriftungen im Suchdialog kaum lesbar

Im gepackten Windows-Dunkelmodus standen «Search path» und «Case sensitive» in heller Schrift auf dem hellen Standardhintergrund des scrollbaren Dialoginhalts. Zwei Tests reproduzierten unter Windows den Standardhintergrund in beiden Themen. Commit `99bf215` wendet die Hintergrundfarbe des aktiven Themas auch auf den scrollbaren Inhalt an. Beide Farbtests und vier weitere gezielte GUI-Tests bestanden. [Vorher](../evidence/windows-goal-local/tools-theme-before.xml) · [Nachher](../evidence/windows-goal-local/tools-theme-after.xml)

Der reguläre Paketbau und der Selbsttest der gepackten App bestanden. In der neu entpackten EXE waren beide Beschriftungen auf dem dunklen Hintergrund lesbar. Teilnamensuche, Platzhalter, Gross-/Kleinschreibung, abweichender Suchpfad, versteckte Datei und Sprung zum markierten Treffer sind für TOOLS-01 bestätigt. [Paketprüfung](../evidence/windows-goal-local/tools-theme-package.json) · [Sichtbarer Suchtest](../evidence/windows-goal-local/tools-01-search-ui.json)

### WIN-20261210-03 · Sichtbare Blockade beim Filtern der D2-Liste

Die entpackte EXE aus `99bf215` zeigte 20’001 Wurzeleinträge auf NTFS. Absteigendes Sortieren und der Sprung ans Listenende waren sichtbar. Nach Eingaben im Filter meldete Windows bei mehreren getrennten Stichproben «Responding = false». Der Prozess erholte sich und zeigte für den letzten eingegebenen Filter `1` 13’439 Treffer. Ein separater Messlauf mit den ausgelieferten Qt-Quellen zeigte höchstens 481 ms zwischen Ereignissen. Das erklärt die sichtbare Blockade nicht. In der instrumentierten Windows-Variante traten auf dem GUI-Thread Aufrufe der Tabellendaten und eine COM-Ausnahme auf. Der Anteil der Computersteuerung an der Blockade und die genaue Ursache sind offen. SAFE-04 bleibt offen. [Sichtbarer Befund](../evidence/windows-goal-local/safe-04-d2-native-observation.json) · [Interne Messung](../evidence/windows-goal-local/safe-04-d2-timing.json)

Im sichtbaren Qt-Testfenster mit Paketquellen wurde die Folge absteigend sortieren, erste Datei markieren, per Strg+Ende ans Listenende springen und `19999` eintippen zweimal wiederholt. Beide Läufe zeigten genau einen Treffer. Die längste einzelne Eingabe dauerte 714 ms. Qt meldete in beiden Durchläufen die Barrierefreiheit als aktiv. Der Test verwendete programmatische Qt-Tastenereignisse ohne externe Bildschirmabfragen. Er grenzt die sichtbare Blockade ein. [Kontrollmessung](../evidence/windows-goal-local/safe-04-d2-control-sequence.json)

### WIN-20261210-04 · Kopie startete nach normalem Schliessen automatisch

REC-01 verlangt für Windows die explizite Wiederaufnahme nach dem Neustart. Die alte Version speicherte bei normalem Schliessen eine automatisch fortsetzbare Pause. Die Windows-Korrektur in `40d7849` speichert den Status so, dass der neu gestartete Prozess auf «Fortsetzen» wartet. Die Windows-Regression prüft aktive und eingeplante Aufträge gemeinsam. Im neu entpackten Paket wartete der D2-Auftrag nach 497 geprüften Dateien mit derselben ID und denselben Stichprobenwerten auf die Schaltfläche. [Regression vorher](../evidence/windows-goal-local/rec-01-before.xml) · [Regression nachher](../evidence/windows-goal-local/rec-01-after.xml) · [Paketprüfung](../evidence/windows-goal-local/rec-01-package.json)

Nach «Fortsetzen» zeigte der Auftrag bis zum Ende der Prüfung 99 Prozent, danach 100 Prozent. Der unabhängige Zielvergleich bestätigte alle 20’004 SHA-256-Werte, 106 Ordner inkl. Wurzel und 7’520’021’232 Bytes. Alle 17 geprüften Stichproben behielten NTFS-Datei-ID und Änderungszeit. Die Warteschlange war danach leer. Die Historie enthielt genau einen Abschlussdatensatz für den D2-Ordner. Die App meldete beim lokalen NTFS-Kopieren zusätzlich «NAS/Online: Dateiattribute nur teilweise übernommen». Der Lauf bestätigt Pfade und Dateiinhalte. Der Attributhinweis ist unter WIN-20261210-05 erfasst. [Vollständiger App- und Prüfsummenbeleg](../evidence/windows-goal-local/rec-01-d2-windows-pass.json)

### WIN-20261210-05 · Unzutreffender Attributhinweis bei lokalen NTFS-Kopien

Python 3.12 meldete bei der bisherigen Attributübernahme unter Windows die fehlende Unterstützung für `chmod(..., follow_symlinks=False)`. Commit `9689366` setzt «Versteckt» und «Schreibgeschützt» über einen Windows-Dateihandle. Die Zeitstempel werden separat übernommen. Die beiden gezielten Fehlerreproduktionen für direkte Kopie und Warteschlange schlugen vorher fehl. Nach der Korrektur bestanden acht Windows-Regressionstests. Der reguläre Paketbau bestand ebenfalls. Im neu entpackten Paket bestanden zudem drei Kopier- und Verschiebevorgänge über die echte SMB-Freigabe. [Vorher](../evidence/windows-goal-local/windows-metadata-before.xml) · [Nachher](../evidence/windows-goal-local/windows-metadata-after.xml) · [Paket und SMB-Lauf](../evidence/windows-explorer-smb-followup/smb-9689366.json)

Die sichtbare F5-Kopie desselben NTFS-Prüfordners mit beiden Windows-Paketen bestätigte den Unterschied. Vorher fehlte der Schreibschutz bei einer Datei und die Warnung war in den Transferdetails sichtbar. Nachher waren alle fünf Zielobjekte mit den erwarteten Attributen und Änderungszeiten vorhanden. Alle drei SHA-256-Werte stimmten. Die Warnung erschien in den Transferdetails nicht mehr. [Vergleich beider EXE-Dateien](../evidence/windows-goal-local/ntfs-metadata-installed-before-after.json)

### WIN-20261210-06 · pCloud-Ansicht blockiert nach Neustart

Beim zweiten Start von `7cc4f3e` mit einer wiederhergestellten pCloud-Ansicht war das Fenster in allen Stichproben bis 21,2 Sekunden nicht ansprechbar. Die Diagnose zeigte einen lokalen Bildleser auf dem noch nicht registrierten WinFsp-Pfad. `3b5c8e1` stellt beide Ansichten nach erfolgreichem Hintergrund-Mount wieder her. Im korrigierten Paket war die Oberfläche ab der ersten Stichprobe nach 2,2 Sekunden ansprechbar und die gespeicherte pCloud-Dateiliste erschien ohne erneute Anmeldung. [App- und Zeitbeleg](../evidence/windows-goal-local/parity-8b7b631-native.json) · [Regressionstest](../evidence/windows-goal-local/parity-8b7b631-cloud-restore-windows.xml)

### WIN-20261210-07 · OneDrive-Vorabprüfung im Windows-Paket scheitert beim TLS-Start

Das eingefrorene Minimalprogramm aus der zuerst verwendeten Python-Umgebung scheiterte beim Erzeugen des TLS-Kontexts mit `FileNotFoundError 2`. Mit der offiziellen Windows-Distribution von CPython 3.12.10 erreichte es Graph. Der reguläre Neubau mit dieser Umgebung und der neuen TLS-Paketprüfung aus `84c4ea3` bestand. Im entpackten Paket bestätigte die App den Papierkorbvorgang für eine synthetische OneDrive-Datei. Eine unabhängige Abfrage fand die Datei im aktiven Laufwerk nicht mehr. [Paketprüfung](../evidence/windows-goal-local/onedrive-recycle-final-package.json) · [Live-Nachweis](../evidence/windows-goal-local/onedrive-recycle-final-live.json)

### WIN-20261210-08 · Startmeldung benennt beschädigte Wiederherstellungsdaten nicht

Bei einer beschädigten Kopierwarteschlange zeigte Windows nur den SQLite-Fehler. Bei einer beschädigten Historie erschien nur der JSON-Parserfehler. Commit `b947691` benennt die betroffene Dateiart und weist auf die Wiederherstellung aus einer intakten Sicherung hin. Drei gezielte Startvarianten reproduzierten die frühere Meldung und bestanden nach der Korrektur. Die neue EXE wurde aus dem regulär gebauten ZIP entpackt und mit beiden beschädigten Profilkopien sowie einer intakten Sicherungskopie gestartet. Die Testdaten blieben unverändert. [Regression vorher](../evidence/windows-goal-local/rec-12-diagnostic-before.xml) · [Regression nachher](../evidence/windows-goal-local/rec-12-diagnostic-after.xml) · [Nativer Nachtest](../evidence/windows-goal-local/rec-12-native-corrupt-journals-b947691.json)

### WIN-20261210-09 · Öffnen mit weist den Windows-Programmverweis von Paint ab

Der bisherige Dialog in `b947691` konnte den Programmverweis einer installierten Windows-App nicht öffnen. `a458eb5` stellt die native Windows-App-Auswahl wieder her. `c66626b` ordnet ihr das aufrufende OpenCommander-Fenster zu, damit sie sichtbar über der App erscheint. Im entpackten Paket bot Windows Paint für das tatsächlich angeklickte PNG an. Fünf gezielte Windows-Regressionen bestätigten den Aufruf, die Pfadübergabe, den Abbruch und die Fehlerbehandlung. Der sichtbare Nachtest mit der entpackten EXE ed3c109 bestätigte den Start mit dem richtigen PNG samt Farbtestmuster. Der Abbruch und «Nur einmal» erhielten die Standardzuordnungen. [Paketnachtest](../evidence/windows-goal-local/file-10-native-open-with-complete-ed3c109.json) [Regressionen](../evidence/windows-goal-local/file-10-owned-picker-regressions.xml) · [Nativer Teilbeleg](../evidence/windows-goal-local/file-10-native-picker-partial-c66626b.json)

### WIN-20261211-01 · Statusleiste meldet Fortsetzen eines wartenden Auftrags

Beim erneuten Start eines Auftrags hinter einer Pfadsperre meldete die Karte korrekt Warten, während die Statusleiste Fortsetzen anzeigte. Jetzt zeigt die Statusleiste den aktuellen Kartentext. Im Windows-Test-ZIP `c9fce4c9313c` nannten beide Anzeigen dieselbe Pfadsperre. [Nativer Nachtest](../evidence/windows-goal-local/job-05-native-corrected-reservation-status.json) · [Vorher](../evidence/windows-goal-local/job-05-status-before.xml) · [Nachher](../evidence/windows-goal-local/job-05-status-after.xml)

### WIN-20261211-02 · Aktive Kopie zeigt bei Stillstand weiter eine Restzeit

Nach mehreren Sekunden ohne neue Bytes berechnete die Karte eine Restzeit aus dem bisherigen Durchschnitt. Seit der Korrektur zeigt die Karte nach fünf Sekunden ohne neue Bytes die Restzeit als unbekannt an. Beim nächsten Fortschritt wird sie neu geschätzt. [Repro vor der Korrektur](../evidence/windows-goal-local/job-02-stalled-eta-before.xml) · [Regression nach der Korrektur](../evidence/windows-goal-local/job-02-stalled-eta-after.xml)

### WIN-20261211-03 · WebDAV-Kopie bei externem VFS-Schreibcache bleibt im Zwischenordner

Im Vergleichslauf mit einem externen WinFsp-Mount und rclone `--vfs-cache-mode writes --vfs-write-back 0s` war die nummerierte Kopie in der App sichtbar. Die App meldete «Cloud sync unverified». Der direkte WebDAV-Abruf fand am endgültigen Pfad keine Kopie. Auf dem Server lag der vollständige Inhalt im Zwischenordner, und rclone meldete einen nicht leeren Zwischenordner. Der Befund für extern gepufferte WebDAV-Mounts ist offen. Mit dem standardmässigen Mount ohne Schreibcache bestätigte der Server beide Kopien unter ihrem endgültigen Namen. [Serverantworten, Prüfsummen und Bildschirmaufnahmen](../evidence/windows-goal-local/file-07-native-webdav-conflict-and-server-sha256.json)

#### Nachtest für Verschieben mit F6

Im bisherigen Paket entfernte F6 bei diesem externen Mount die lokale synthetische Quelle. Die App zeigte «Cloud sync unverified». Das Serverprotokoll belegt, dass der Upload in den Zwischenordner begonnen hatte, bevor rclone die Datei im Cache an den endgültigen Pfad umbenannte. Der Upload endete unter dem alten Zwischenpfad, und der Server führte keinen endgültigen Dateinamen. Die Korrektur schützt in diesem Fall die Quelle. Ein gestarteter Auftrag bleibt mit konkreter Meldung im Journal. Nach erneutem Einbinden ohne Schreibcache konnte derselbe Auftrag fortgesetzt werden. Eine direkte Serverabfrage bestätigte den endgültigen Namen und dieselbe SHA-256-Prüfsumme, die beiden vorhandenen Serverdateien blieben erhalten. Der Nachtest des korrigierten Quellcodes lief mit WinFsp unter Windows. Das eingefrorene Windows-Paket mit dieser Korrektur und die Ursache beim gepufferten Kopieren bleiben offen. [Windows-Engine, Serverabrufe und Ablaufprotokoll](../evidence/windows-goal-local/webdav-vfs-move-source-retention.json) · [Sieben Regressionstests](../evidence/windows-goal-local/webdav-vfs-move-source-retention.xml)

#### Nachtest im regulären Windows-Paket

Das ZIP `f23bf839780e` enthält die Schutzkorrektur. Der native F6-Auftrag blieb bei aktivem externem Schreibcache mit unveränderter Quelle und unverändertem Serverbestand stehen. Ein Neustart und erneutes Einbinden ohne Schreibcache ermöglichten die Fortsetzung aus demselben Journal. Der Server bestätigte den endgültigen Dateinamen und die SHA-256-Prüfsumme. Die Veröffentlichung bei gepuffertem Kopieren bleibt offen. [Paketprüfung, Serverabgleich und Bildschirmaufnahmen](../evidence/windows-goal-local/webdav-vfs-move-packaged-retest.json)

### WIN-20261211-04 · Rückgängig verweigert die unveränderte WebDAV-Zieldatei

Nach erfolgreichem Verschieben und direktem WebDAV-Abgleich meldete Rückgängig eine geänderte oder nicht verifizierbare Zieldatei. Der direkte Serverabruf und der WinFsp-Pfad lieferten weiterhin dieselbe SHA-256-Prüfsumme. Die App hatte im Verlauf einen anderen Dateifingerabdruck gespeichert und liess sowohl den Serverinhalt als auch den Verlauf unangetastet. Die genaue Ursache des abweichenden Dateifingerabdrucks ist offen. [Paketprüfung, Serverabgleich und Bildschirmaufnahmen](../evidence/windows-goal-local/webdav-vfs-move-packaged-retest.json)

#### Korrektur und Nachtest unter Windows

WinFsp lieferte zunächst einen zwischengespeicherten Zeitstempel mit Nachkommastellen. Nach der WebDAV-Aktualisierung meldete derselbe Mount dieselbe Sekunde ohne Nachkommastellen. Neue Nachweise für erkannte WebDAV-Mounts vergleichen den Zeitstempel mit Sekundengenauigkeit und prüfen weiterhin Dateiinhalte sowie Mount. Im regulären Windows-Paket stellte Rückgängig die Quelldatei nach einem App-Neustart mit identischer SHA-256-Prüfsumme wieder her. Die neue Zieldatei war anschliessend direkt auf dem Server nicht mehr vorhanden, die zwei vorhandenen Dateien blieben unverändert. Bereits gespeicherte Nachweise behalten ihr bisheriges Format. [Zeitstempelvergleich vor und nach der Korrektur](../evidence/windows-goal-local/webdav-undo-precision-windows-source.json) · [Paket, direkte Serverabfragen und Bildschirmaufnahmen](../evidence/windows-goal-local/webdav-undo-precision-packaged-retest.json)

### Nachtest zu WIN-20261211-03 · Gepufferte WebDAV-Kopien werden nach Upload veröffentlicht

Die Warteschlange prüft bei einem erkannten rclone-Schreibcache vor dem Umbenennen, ob alle Staging-Dateien vom Cache als hochgeladen gemeldet sind. Ist der Upload-Status nicht feststellbar, bleibt der Auftrag samt Staging zur erneuten Prüfung gespeichert. Im Windows-ZIP `0e612ef0345b` zeigt das rclone-Protokoll bei vier Sekunden Schreibverzögerung für alle vier Dateien zuerst den vollständigen Upload und danach die Umbenennung. Direkte Serverabrufe bestätigten die nummerierte Kopie, den Ordner mit Unterordner, die leere Datei und alle SHA-256-Werte. Die Kontrollobjekte blieben unverändert. Der Synchronisationsstatus externer Mounts bleibt in der App als unbestätigt gekennzeichnet. [Paketbeleg, rclone-Protokoll und direkte Serverabfragen](../evidence/windows-goal-local/webdav-writeback-publication-packaged-retest.json)

### WIN-20261211-05 · Fortsetzen einer geprüften WinFsp-Teildatei blockiert

Der alte Build meldete bei einem WebDAV-Mount ohne VFS-Cache «Zwischenstand geändert». Nach Schliessen des Handles und Aktualisierung des WinFsp-Verzeichniscaches änderte sich die Mount-Datei-ID bei gleichem Inhalt, gleicher Grösse und gleicher Zeitmarke. Windows prüft und entfernt den verifizierten Zwischenstand jetzt mit offenem Prüfhandle und erzeugt nur die unvollständige Datei neu. Das korrigierte Paket setzte den ursprünglichen Auftrag fort. Die fertige Datei behielt ihre Server-ID samt SHA-256. [Paketbeleg](../evidence/windows-goal-local/rec-05-packaged-retest.json)

### WIN-20261211-06 · rclone.conf behält alte NTFS-Leseberechtigung

Ein Testprofil mit einem expliziten Leserecht für «Jeder» behielt dieses Recht in der Dateizugriffsliste, obwohl der Ordner geschützt war. Der Windows-Start und die Online-Konfiguration schützen jetzt Ordner und Datei über geöffnete Handles. Das reguläre Paket migrierte die Berechtigungen, erhielt den Inhalt und liess die Zugriffsrechte eines unabhängigen Unterordners unverändert. [Paketmigration](../evidence/windows-goal-local/safe-01-package-acl-migration.json)

### WIN-20261211-07 · Späte Metadaten überschreiben die Ordnergrösse

Ein kontrolliert verzögerter Eigenschaftenabruf überschrieb ein bereits angezeigtes Grössenresultat. Der Dialog hält beide Ergebnisse jetzt getrennt vor und zeigt den neuen Grössenstatus direkt an. Zwei Regressionen bestätigen, dass Berechnungsergebnis und Timeout bei der späteren Aktualisierung sichtbar bleiben. [Regressionen](../evidence/windows-goal-local/prop-03-windows-properties-regressions.xml)

### WIN-20261211-08 · Eigenschaftendialog ragt bei hoher Skalierung aus der Arbeitsfläche

Bei 1366 × 768 Pixeln und 200 % war der Dialog vor der Korrektur 720 logische Pixel hoch, die Arbeitsfläche nur 384. Der Dialog verwendet jetzt die vorhandene qt-basierte Begrenzung auf seine Bildschirmarbeitsfläche. Rahmen und Schliessen-Schaltfläche lagen in allen getesteten Kombinationen innerhalb der Arbeitsfläche. [Bildschirmmatrix](../evidence/windows-goal-local/prop-01-02-03-windows-properties-matrix.json)

### WIN-20261211-09 · Kopfzeile und Dialoge überschreiten kleine Windows-Arbeitsflächen

Bei 1366×768 und 200 % begrenzten die Mindestgrössen die Anpassung des Hauptfensters. Für schmale Fenster nutzt die Kopfzeile bei ausreichender Höhe zwei Zeilen. Auf kurzen Arbeitsflächen bleiben die Bedienfelder in einer Zeile erreichbar. Die Einstellungen umbrechen Hinweise und verwenden kürzere Beschriftungen bei wenig Platz. Hilfe und Vorschauen passen sich beim Öffnen der verfügbaren Fläche an. [Nachtest in sechs Konfigurationen](../evidence/windows-goal-local/prop-04-05-06-07-windows-keyboard-and-layout.json)

### WIN-20261211-10 · Cloud-Speicherlimit ohne passenden Handlungshinweis

HTTP 507 zeigte vorher einen allgemeinen Cloud-Fehler. Storage-Quota-Texte konnten als Anfragelimit erscheinen. Die Klassifizierung fordert bei vollem Speicher jetzt zum Freigeben von Platz auf und reicht keine Rohmeldung durch. Ein echter 507 des isolierten WebDAV-Adapters bestätigte den Hinweis in beiden Designs. [Testmatrix](../evidence/windows-goal-local/prop-08-windows-error-theme-matrix.json)

### WIN-20261211-11 · Ordnervergleich am WinFsp-Wurzelpfad blockiert oder meldet unveränderte Datei als nicht lesbar

Windows meldet einen WinFsp-Verzeichnismount als Junction. OpenCommander prüft jetzt laufenden rclone-Mount und Dateisystem, bevor der Vergleich ihn als Wurzel akzeptiert. Beim Inhaltsvergleich bleiben die Handles während der Pfad- und Identitätsprüfung offen. Ein erneuter Vergleich nach dem Abbruch meldete identische und abweichende Dateien korrekt. [WinFsp-Nachtest](../evidence/windows-goal-local/tools-04-native-windows-cloud-compare-cancel.json)

### WIN-20261211-12 · Lokale Windows-Ordner mit 20.001 Einträgen werden langsam eingelesen

Die lokale Dateisuche fragt unter Windows keine DOS-Kurznamen mehr an. Der unabhängige Abgleich bestätigte identische Metadaten und reduzierte die Auflistung von rund 5,1 s auf 95–126 ms. Der Zeitgrenzwert für den gesamten nativen Desktop-Ablauf bleibt in SAFE-04 offen. [Messwerte](../evidence/windows-goal-local/safe-04-native-windows-directory-enumeration.json)

### WIN-20261211-13 · Vorschau meldet Timeout erst nach Ende des Windows-Lesezugriffs

Bei 39 Sekunden stand weiterhin der Ladehinweis in der Vorschau. Der Worker wartete auf das Ende des blockierten Helpers. Die Vorschau setzt nun ihr eigenes 30-Sekunden-Leerlauflimit, räumt beim Abbruch die Bedienelemente auf und ignoriert späte Ergebnisse. Der Hintergrundprozess bleibt für die Bereinigung verantwortlich. [Belege](../evidence/windows-goal-local/cloud-06-07-and-media-09-windows-idle-and-concurrent-listing.json)

### WIN-20261211-14 · Gemeinsame Cloud-Liste scheitert beim Öffnen der Backend-Konfiguration

Parallele Dateibereiche konkurrierten vor dem Zusammenführen ihrer Abfragen beim schreibenden Öffnen derselben rclone-Konfiguration. Windows zeigte WinError 32. Die Listenabfrage ermittelt jetzt den Pfad ohne Dateizugriff. Die Vorbereitung und ACL-Prüfung bleiben beim Start und Verbindungsaufbau. [Belege](../evidence/windows-goal-local/cloud-06-07-and-media-09-windows-idle-and-concurrent-listing.json)

### WIN-20261211-15 · Externer WinFsp-Mount beim Start als lokal eingestuft

Ein Fenster, das direkt auf einem externen WinFsp-Verzeichnis startete, konnte die lokale Bilddekodierung aufrufen, bevor die Hintergrundsuche das Laufwerk registriert hatte. Windows registriert passende aktive Mounts bei der Wiederherstellung der Dateibereiche. Erkennt die laufende Suche einen neuen Mount, entfernt der Dateibereich den lokalen Dateiwächter und lädt die Online-Liste. Die Grössenprüfung greift auch bei vorhandenen Miniaturen im Cache. [Testbelege](../evidence/windows-goal-local/media-09-external-winfsp-startup.json)

### WIN-20261211-16 · Tief verschachtelter Ordner bleibt seitlich ausserhalb des sichtbaren Bereichs

Bei schmalem Ordnerbaum konnte Qt vertikal zur richtigen Zeile springen, während die Einrückung den gesamten Namen rechts aus dem Fenster schob. Die Ansicht richtet beim Scrollen die horizontale Position am tatsächlichen Namensrechteck aus. Der nachgestellte Ziehvorgang klappte danach den richtigen Ordner auf. [Testbelege](../evidence/windows-goal-local/nav-02-deep-tree-hover-20261211.json)

### WIN-20261211-17 · TAR-Sonderdatei wird als ZIP-Eintrag bezeichnet

FIFO, Zeichen- und Blockgeräte werden beim Entpacken eines TAR vor der Ausgabe abgewiesen. Die gemeinsame Fehlermeldung nennt dabei ZIP. Die Abweichung betrifft den Text. [Testbeleg](../evidence/windows-goal-local/arch-06-native-windows-size-and-special-types-20261211.json)

WIN-20261211-17 ist korrigiert und im nativen Wiederholungslauf bestätigt. [Testbelege](../evidence/windows-goal-local/arch-06-native-windows-archive-message-fixed-20261211.json)

### WIN-20261211-18 · Zwei Windows-Pfade konnten auf denselben Quellordner zeigen

Der Hauptpfad und eine NTFS-Junction zu ihm können denselben Zielordner bezeichnen. Der Validator prüft hierfür aufgelöste Elternpfade vor der Planung und vor der Wiederaufnahme. Bei einer Überschneidung bleiben Quelle und Ziel unverändert und der Auftrag zeigt den Grund. [Testbelege](../evidence/windows-goal-local/file-09-windows-alias-containment-native-20261211.json)

### WIN-20261211-19 · Kopierbefehl startet in leerem Cloud-Ziel nicht

WinFsp kann ERROR_FILE_NOT_FOUND liefern, wenn der Ordner existiert und keine Einträge enthält. OpenCommander zeigte dies bisher als fehlendes Ziel. Der Windows-Helfer prüft jetzt den Ordner, bevor er den Sonderfall als leere Liste behandelt. Fehlende Ziele bleiben Fehler. [Testbelege](../evidence/windows-goal-local/cloud-03-empty-target-f5-fix-and-d1-progress-20261211.json)

### WIN-20261213-01 · Cloud-Kopie abgeschlossen, Rückgängig ohne Prüfnachweis

Beim echten Dropbox-zu-Google-Drive-Transfer aus der EXE b7be091 stimmten beide Anbieterdateien, doch die Historie enthielt keinen Prüfnachweis für das veröffentlichte Ziel. «Rückgängig» blieb gesperrt. Der spätere getrennte WinFsp-Lesetest lieferte zwei gleiche Fingerabdrücke. Commit `67d4431` hält Kopien an direkte Cloud-Ziele bis zum gegen das Journal geprüften Fingerabdruck offen. Bei einem vorübergehenden Fehler prüft «Fortsetzen» das bestehende Ziel, bevor die App den Abschluss speichert. Die gezielte Windows-Regression und der vollständige Live-Nachtest in der korrigierten EXE bestanden. [Fehlerbeleg](../evidence/windows-goal-local/dropbox-drive-packaged-undo-failure-b7be091.json)

Im Paket `67d4431` war das Zurücknehmen nach realem TLS-Ausfall, manueller Pause und Wiederaufnahme erfolgreich. [Windows-Live-Nachtest](../evidence/windows-goal-local/dropbox-drive-packaged-outage-undo-67d4431.json)

### WIN-20261213-02 · Wiederaufnahme übersieht Quelländerung bei wiederhergestelltem NTFS-Zeitstempel

In `67d4431` blieb die Änderung eines Bytes hinter dem gespeicherten Kopierstand unbemerkt, wenn Grösse und angezeigte Änderungszeit gleich blieben. Neue NTFS-Kopierstände speichern in `d0869f6` zusätzlich die Änderungszeit, die Windows über das geöffnete Dateihandle liefert. Die entpackte EXE blockierte im Nachtest beide geänderten Quellen und die veränderte Teildatei. Ein unveränderter Auftrag mit einem älteren Journal wurde mit gleichem SHA-256 abgeschlossen. [Vorher und nachher](../evidence/windows-goal-local/rec-06-07-ntfs-checkpoint-tamper-and-change-time-d0869f6.json)

### WIN-20261213-03 · Geänderte Cloud-Konfiguration öffnet ein anderes Konto ohne Bestätigung

Bei einer unbekannten Konfiguration muss der normale Verbindungsversuch gemäss REG-AUTH-04 stoppen. 1ed1b4a zeigte in einem neuen Windows-Prozess am ursprünglichen Google-Drive-Ort sofort die Liste des anderen Testkontos. Der Kontoabgleich in der Dateiliste schützt den einzelnen Provider-Abruf, während Build 708 den zuvor bestätigten Zustand über den Prozesswechsel erhält. Der Versuch war auf Dateilisten begrenzt und hat keine Aussagen zur Sicherheit eines früheren Rückgängig-Belegs getroffen. Offen sind die dauerhafte Kontobindung, die Wiederherstellung bei beiden bekannten Übergangszuständen sowie der Bestätigungsdialog mit Schutz vor zwischenzeitlichen Änderungen. [Reproduktion im Windows-Paket](../evidence/windows-goal-local/reg-auth-04-windows-account-binding-before-1ed1b4a.json)

In 51ce10e wurde der direkte Zugriff auf die unbekannte Konfiguration im entpackten Paket blockiert. Ablehnung und veraltete Bestätigung erhielten die alte Bindung. Erst die aktuelle Bestätigung schaltete den synthetischen Ort um. Die Prozessabbruchvarianten des Tokenwechsels und frühere Vorgänge sind in der Fallmatrix separat ausgewiesen. [Nachtest](../evidence/windows-goal-local/reg-auth-04-windows-account-binding-after-51ce10e.json)

### REG-DROP-03 · Ablegen einer Webadresse meldet dem Absender Kopiererfolg

Die entpackte Windows-EXE c07a5b7 lieferte bei einer nativen Ziehgeste mit HTTPS-Adresse den Kopiereffekt zurück und zeigte einen englischen Hinweis. Reiner Text wurde ohne Hinweis abgewiesen. In e1d9951 gab die App für beide Eingaben «Ignorieren» zurück. Die deutsche Oberfläche erklärte, welche Elemente abgelegt werden können. Beide Ziele und die Datei-Historie blieben leer. Relative Dateiadressen und gemischte Dateilisten wurden in Datei- und Baumansicht gezielt nachgeprüft. [Paket-Nachtest](../evidence/windows-goal-local/reg-drop-03-unsupported-native-ole-e1d9951.json)

### REG-CLOUD-24 · Fortschritt eines Cloud-Ordnerdownloads fehlt nach einem Prozessabbruch

439574e startete einen unterbrochenen Dropbox-Ordnerdownload beim App-Start automatisch und zeigte keinen zuvor bestätigten Dateizähler. dc5ebdd legt den bestätigten Fortschritt getrennt von den einzelnen Datei-Prüfbelegen ab und pausiert den unterbrochenen Auftrag beim Neustart. Der Nachtest bestätigte den Wechsel von einer Datei und 5 Bytes auf zwei Dateien und 12 Bytes nach zwei gezielten Abbrüchen auf NTFS und eine echte SMB-Freigabe. Beide Dateien wurden ohne erneutes Lesen über Dropbox veröffentlicht und SHA-256-geprüft. [Fehler- und Nachtestbeleg](../evidence/windows-goal-local/reg-cloud-24-windows-dropbox-download-counter-dc5ebdd.json)

### REG-NAS-28 · Wiederaufnahme lehnt kanonisch gleichwertigen SMB-Dateinamen ab

Nach Behebung eines Zielbytefehlers hielt dc5ebdd den Auftrag wegen der abweichenden Unicode-Normalform von «Grüße.bin» an. d652aed ordnet auf der SMB-Freigabe eindeutige kanonisch gleichwertige Namen denselben Kopierbelegen zu. Die Inhaltsprüfung und die Prüfung überzähliger Dateien bleiben aktiv. Rückgängig setzt die belegte Originalschreibweise innerhalb seiner privaten Kopie wieder ein. [Fehler- und Nachtestbeleg](../evidence/windows-goal-local/reg-nas-28-windows-smb-unicode-move-d652aed.json)

### REG-AUTH-05 · Microsoft-Gerätecode und lokalisierte Anmeldefehler

Die Windows-Basis bot nur die Browser-Anmeldung mit automatischer Rückleitung an. b7a1394 ergänzt den in der Mac-Referenz verwendeten Gerätecode als zweite Option. Der gerätespezifische Assistent übersetzt nur bekannte Microsoft-Fehlercodes. Andere Antworten erhalten einen allgemeinen Hinweis, ohne Anbietertext zu übernehmen. Ein Abbruch verwirft auch verspätet gelieferte Antworten. [Windows-Nachtest](../evidence/windows-goal-local/reg-auth-05-windows-onedrive-device-code-b7a1394.json)

### REG-CLOUD-07 · OneDrive-Namenskonflikt erscheint als unterbrochene Veröffentlichung

Bei einer gleichnamigen fremden OneDrive-Datei zeigte b7a1394 zunächst nur den Zielpfad und nach dem App-Neustart eine unterbrochene Veröffentlichung. e3f0b96 prüft das Ziel vor dem ersten Datenschreiben und fordert die Veröffentlichung der eigenen Anbieterdaten ohne Ersetzen des vorhandenen Namens an. Ein HTTP-409 belässt die fremde Datei und die Zwischendatei an ihrem jeweiligen Ort. Der Auftrag bleibt zur Fortsetzung gespeichert. [Fehler- und Nachtestbeleg](../evidence/windows-goal-local/reg-cloud-07-windows-onedrive-equal-name-race-e3f0b96.json)

### REG-CLOUD-21 · Unterbrochene Dropbox-Einzeldatei setzt sich ohne gespeicherten Fortschritt fort

e3f0b96 setzte eine vollständig geprüfte Dropbox-Einzeldatei beim Neustart automatisch fort. ed50e11 speichert die bestätigten Bytes und hält den Auftrag bis zum Fortsetzen pausiert. Die pausierte Karte zeigt vor dem Fortsetzen 0 von 1 Dateien. Der Nachtest bestätigte ausserdem, dass Bytes der unbestätigten zweiten Datei bei einem Ordnerdownload nach dem Prozessabbruch aus der Fortschrittsanzeige verschwinden. [Windows-Nachtest](../evidence/windows-goal-local/reg-cloud-21-windows-dropbox-process-interruption-ed50e11.json)

### REG-CLOUD-12 · Fehlender Wiederverbindungshinweis und ungeprüfter Abbruch bei SMB-Download

ed50e11 markierte einen Dropbox-Download beim fehlenden SMB-Ziel als Fehler. Beim Abbruch nach Veröffentlichung fehlte ein geprüfter Rückgängig-Beleg für die Einzeldatei. c1dc220 pausiert den Auftrag mit einem Wiederverbindungshinweis und prüft die bereits veröffentlichte Kopie gegen den gespeicherten Beleg. ac5c9a2 übernimmt die bestätigte Dateizahl in den Abschlussstatus. [Fehler- und Windows-Nachtestbeleg](../evidence/windows-goal-local/reg-cloud-12-windows-dropbox-smb-detach-ac5c9a2.json)

### REG-CLOUD-09 · Lokaler Abbruch schliesst eine ungeprüfte Kopie ab

ac5c9a2 schloss den Abbruch nach Dateiveröffentlichung ohne geprüften Rückgängig-Beleg ab. Bei einer zwischenzeitlich geänderten Zieldatei verschwand der Auftrag ohne sichtbaren Konflikt. 1c4894b prüft den veröffentlichten Inhalt gegen den gespeicherten Kopierstand. 86e6502 erhält zusätzlich das Verhalten alter Aufträge ohne gespeicherte Cloud-Pfade. [Windows-Nachtest](../evidence/windows-goal-local/reg-cloud-09-windows-dropbox-local-cancel.json)

### REG-CLOUD-09 · Unterbrochenes Verschieben setzt die Quellensicherung ungefragt fort

86e6502 startete bereits veröffentlichte Dropbox-Verschiebungen beim Öffnen der App wieder. 9b6e42b lässt die Aufträge pausiert und prüft beim Abbruch, wo das ursprüngliche Dropbox-Objekt liegt. Die Historie erfasst den verifizierten Zustand als Kopie oder Verschiebung. [Nachtest mit Anbieter-ID und SHA-256](../evidence/windows-goal-local/reg-cloud-09-windows-dropbox-local-cancel.json)

### REG-NAS-02 · Wartende SMB-Löschung geht beim App-Neustart verloren

9b6e42b schloss die unabhängige SMB-Löschung ab, verlor beim App-Neustart jedoch die wartende Löschung der Kopierquelle. 74a967a speichert die bestätigte Anforderung bis zum Start und prüft dann Freigabe und Identität der SMB-Objekte. [Windows-Nachtest](../evidence/windows-goal-local/reg-nas-02-windows-smb-delete-queue-74a967a.json)

### REG-NAS-15 · Getrenntes SMB-Laufwerk zeigt nur einen Deskriptorfehler

74a967a zeigte nach der Unterbrechung einer SMB-Kopie «Angehalten – Fehler» und «Bad file descriptor». c7ec9cd erkennt die fehlende ursprüngliche Abbildung bei einem Schreibfehler und beim Pausieren. Nach der Wiederverbindung zeigt ein erneuter manueller Halt den gewöhnlichen Pausenstatus. [Windows-Nachtest](../evidence/windows-goal-local/reg-nas-15-windows-smb-reconnect-pause-c7ec9cd.json)

### REG-XP-083 und REG-XP-094 · Fotos-Konfigurationen erscheinen als iCloud Drive

c7ec9cd zeigte externe Fotos-Mounts als Drive und fragte einen gespeicherten Fotos-Ort bei direkter Pfadnavigation ab. 419a01c prüft den ausgewählten Dienst und verhindert im Fotos-Ort Drive-Aktionen und Anbieterabfragen. [Direkter Nachtest](../evidence/windows-goal-local/reg-xp-083-windows-direct-icloud-service-419a01c.json) · [Externer Nachtest](../evidence/windows-goal-local/reg-xp-094-windows-external-icloud-service-419a01c.json)

### REG-XP-093 · Der iCloud-Assistent hält einen fehlgeschlagenen Anmeldeversuch offen

419a01c behandelte Antwortdaten mit nächstem Feld als wiederholbare Eingabe, obwohl Passwort, Gerätevertrauen oder Webzugriff bereits abgewiesen waren. Der neue Build trennt diese Fälle von einem tatsächlich abgelehnten Code oder einem vorübergehenden Anbieterfehler und setzt das Abfragelimit am Codefeld um. [Nachtest auf Deutsch und Englisch](../evidence/windows-goal-local/reg-xp-093-windows-native-icloud-wizard-3018102.json)

### REG-XP-091 · OneDrive-Ordnergrösse folgt Verknüpfungen auf fremde Laufwerke

3018102 zählte eine fremde Datei mit und versuchte, einen fremden Ordner aufzulisten. f84ba17 prüft die von rclone gelieferten OneDrive-Identitäten. Eindeutig fremde Links bleiben ausserhalb der rekursiven Berechnung. Ein Eintrag ohne nutzbare ID zählt als Zugriffsfehler. [Vorher- und Nachtest](../evidence/windows-goal-local/reg-xp-091-windows-onedrive-folder-size-f84ba17.json)

### WIN-20261214-12 · Windows-Lesefehler und verdeckte Ladeaktion bei 150 %

Der Ausgangsbuild zeigte den rohen Win32-Lesefehler. Im ersten kompakten Paketnachtest verdeckte die Übertragungsleiste die Ladeaktion. Build 7102454 zeigt die verständliche Meldung und positioniert die Ladeaktion über der Dateiliste. Der Paketnachtest bestätigte den Klick und die Wiederherstellung auf Deutsch und Englisch. [Vor- und Nachtest](../evidence/windows-goal-local/device-05-windows-drive-read-failure-7102454.json)

### WIN-20261215-01 · Windows-Dateieigenschaften kannten den Volume-Schreibschutz nicht

Der Ausgangsbuild meldete den Dateisystemtyp, den Volume-Schreibschutz und den Dateizugriff als unbekannt. 7ddfc34 verwendet native Windows-Abfragen und unterscheidet fehlenden Dateischreibzugriff bei beschreibbarem NTFS. [Vor- und Nachtest](../evidence/windows-goal-local/reg-ntfs-02-windows-properties-access-7ddfc34.json)

### WIN-20261215-01 · Englische Tasten im deutschen Erststart-Dialog

Im Windows-Qt-Nachtest von START-03 zeigte v36 einen deutschen Dialogtext mit «Yes» und «No». Die sichere Vorauswahl «No» und die gespeicherte Ablehnung funktionierten. 8c7596d korrigiert die Tastenbeschriftung im deutschen und englischen App-Modus. Im Windows-Qt-Nachtest mit dem Modul aus dem v37-Paket bestätigten Esc und der Klick auf «No» jeweils die Ablehnung. Die Windows-Ordnerzuordnung blieb unverändert. [Screenshot nach Korrektur](../evidence/windows-goal-local/start-03-windows-localized-first-start-v37-8c7596d-de.png) · [Paket-Nachtest](../evidence/windows-goal-local/start-03-windows-localized-first-start-v37-8c7596d.json) [Screenshot vor Korrektur](../evidence/windows-goal-local/reg-xp-025-windows-shell-folder-handoff-6b61c68-prompt-de.png) · [Prüfbeleg](../evidence/windows-goal-local/reg-xp-025-windows-shell-folder-handoff-6b61c68.json)

### WIN-20261215-02 · SMB-Miniatur bleibt nach Herausscrollen aktiv

Im Windows-Paket v37 belegte die Miniatur der ersten SMB-Zeile nach dem Scrollen aus der sichtbaren Liste weiterhin den Platz für diese Freigabe. Die App signalisierte den Abbruch erst beim Ordnerwechsel und verwarf anschliessend das verspätete Resultat. Die Mac-Referenz 95c069a bricht in Pane.swift den Miniaturauftrag bereits ab, wenn die Zelle die Ansicht verlässt. Der Windows-Nachtest hielt das nach einem echten SMB-Lesevorgang dekodierte Bild vor seiner Veröffentlichung an. In d4213be brach der Worker den Auftrag bereits beim Herausscrollen ab. Der SMB-Platz wurde erst beim tatsächlichen Ende des Workers frei. Die App verwarf das alte Bild. [Nachtest](../evidence/windows-goal-local/reg-thumb-02-windows-smb-scroll-cancel-v38-d4213be.json) [Prüfbeleg](../evidence/windows-goal-local/reg-thumb-02-windows-smb-scroll-v37-8c7596d.json)

### WIN-20261215-03 · Namensfilter brach ausgeblendete SMB-Miniatur nicht ab

Der Windows-Regressionstest schlug in v38 für den Namensfilter fehl. Der parallel ausgeführte Scrollfall bestand. Commit 7c4e28e löst die Sichtbarkeitsprüfung auch nach dem Anwenden des Filters aus. Auf der SMB-Testfreigabe bestätigte v39 die beiden Filtervarianten sowie die korrekte Miniatur nach dem beendeten alten Auftrag. [Prüfbeleg](../evidence/windows-goal-local/reg-thumb-02-windows-smb-name-filter-v39-7c4e28e.json)

### WIN-20261215-04 · Rückgängig verliert den Eintrag bei fehlender SMB-Quelle

In v39 konnte die App eine unterbrochene Rücknahme abschliessen, obwohl das ursprünglich wiederhergestellte SMB-Quellverzeichnis inzwischen fehlte. Beim fehlenden SMB-Ziel erschien WinError 3. 3a0cfd8 und a469bee erhalten den offenen Eintrag und benennen die betroffene Seite. In beiden Richtungen bestätigte v40 die fehlenden und ausgetauschten Verzeichnisse, die Wiederaufnahme am Originalpfad und beide Datei-SHA-256. [Prüfbeleg](../evidence/windows-goal-local/reg-fs-05-windows-smb-move-undo-recovery-v40-a469bee.json)

### WIN-20261215-05 · Erster Rückgängig-Versuch schrieb in Ersatzordner

In v40 liess sich das Problem für ein fehlendes SMB-Quellverzeichnis mit und ohne Ersetzen sowie für ein anderes Verzeichnis am gleichen Pfad nachstellen. Windows v41 speichert die ursprüngliche Quellordnerkennung beim Verschieben. Auf der echten SMB-Testfreigabe hielt der erste Rückgängig-Versuch an, wenn der Quellordner fehlte oder am selben Pfad durch einen anderen Ordner ersetzt war. Das galt mit und ohne «Ersetzen». Die App behielt den Historieneintrag und schrieb erst nach Rückkehr des Originals. SHA-256 der wiederhergestellten Dateien und der Kontrolldatei stimmten. [Prüfbeleg](../evidence/windows-goal-local/reg-fs-05-first-undo-windows-smb-v41-c7e17b9.json)

### WIN-20261215-06 · Google-Hinweis ausserhalb der sichtbaren Anmeldeauswahl

In v41 lag der Hinweis bei kompaktem Fenster vollständig ausserhalb des sichtbaren Formularbereichs, während die Auswahl und Schaltfläche bereits sichtbar waren. 4721998 zeigt den Hinweis unmittelbar vor der Auswahl. Im gepackten Windows-Qt-Code waren bei 100 und 150 Prozent je 32 logische Pixel Hinweistext sichtbar. Der Text blieb beim Wechsel zur Expertenansicht verborgen. [Vorher](../../build/qa-google-choice-hint-v42/v41-1.5/de-browser-preselected.png) · [Nachher](../../build/qa-google-choice-hint-v42/v42-1.5/de-browser-preselected.png) · [Prüfbeleg](../evidence/windows-goal-local/auth-09-windows-google-choice-visible-hint-v42-4721998.json)

### WIN-20261215-07 · WinFsp-Zugriffsfehler und Rückstände beim fehlgeschlagenen Start

v42 meldete bei verweigertem Lesen des Registrierungsschlüssels irreführend eine fehlende Installation. Wenn der rclone-Prozess nicht gestartet werden konnte, blieben die temporären Steuerdaten hängen. 5b70c93 unterscheidet die Meldungen und räumt nach einem fehlgeschlagenen Start auf. Die mit kontrollierten Systemantworten geprüfte lokale Dateiansicht blieb bedienbar. [A/B-Prüfbeleg](../evidence/windows-goal-local/start-09-winfsp-preflight-and-mount-retry-v43-5b70c93.json)

### WIN-20261215-08 · WebDAV-Orte ohne Symbol

v43 zeigte WebDAV-Orte ohne Symbol. 93f6f61 verwendet die gemeinsame Qt-Kennzeichnung für Netzlaufwerke. Die Ortsleiste und beide Verbindungsauswahlen verwendeten das Symbol im v44-Nachtest mit zwei authentifizierten HTTPS-Testorten. [Vorher](../../build/qa-v43-webdav-tls-auth-final/hostname.png) · [Nachher](../../build/qa-webdav-icon-v44/tls/hostname.png) · [Prüfbeleg](../evidence/windows-goal-local/windows-v44-webdav-place-icons-and-authenticated-transport-93f6f61.json)

### WIN-20261215-09 · Ordnerbaum bleibt nach WebDAV-Verbindung auf dem lokalen Ordner

Windows v44 aus 93f6f61, bestehende Aufnahme des authentifizierten HTTPS-Loopback-Tests mit gegen das Paket abgeglichenem Windows-Qt-Code. Der rechte Bereich zeigt «QA hostname» und die Datei «QA remote control.txt». Der Ordnerbaum markiert weiterhin den zuvor geöffneten lokalen Ordner «right». Der Verbindungsdialog ist geschlossen. Mac Build 708 beschreibt die Online-Navigation über Dateiliste und Ordnerbaum. Windows legt das asynchrone Baummodell bisher für direkte Cloud-Profile an. WebDAV gehört zu den separaten Serverprofilen, und die lokale Baumsynchronisation überspringt entfernte Pfade. Die Aufnahme belegt den Fehler für WebDAV. Generische UNC-Pfade brauchen einen eigenen Nachweis. [Windows-Screenshot](../evidence/windows-goal-local/windows-v44-webdav-folder-tree-baseline-93f6f61.png) · [HTTPS-Prüfprotokoll](../evidence/windows-goal-local/windows-v44-webdav-place-icons-and-authenticated-transport-93f6f61.json) · [Mac-Handbuch Build 708](https://github.com/Niclas85/OpenCommander/blob/95c069a/ios/OpenCommander/CommanderHandbook.swift#L27)

Der Nachtest soll nach erfolgreicher Verbindung den WebDAV-Stamm markieren, einen Unterordner per Maus und Tastatur öffnen und die Rückkehr zum lokalen Baum zeigen. Bei einer verzögerten Serverantwort muss die gegenüberliegende Dateiliste bedienbar bleiben. Späte Antworten dürfen die nachträglich gewählte Baumposition nicht überschreiben.

Windows v45 aus `24c7893` korrigiert den WebDAV-Fall. Der Baum markierte am authentifizierten HTTPS-Testserver den Stamm. Pfeil rechts lud den Zweig, ein Mausklick öffnete den Unterordner und Zurück markierte wieder den Serverstamm. Beim Wechsel auf NTFS erschien der lokale Baum. Der andere Bereich blieb beim lokalen Ordner. Die vier Profilarten wurden mit kontrollierter NTFS-Testliste geprüft. [Testbeleg](../evidence/windows-goal-local/windows-v45-webdav-folder-tree-24c7893.json) · [Geöffneter Zweig](../evidence/windows-goal-local/windows-v45-webdav-folder-tree-expanded-24c7893.png) · [Geöffneter Unterordner](../evidence/windows-goal-local/windows-v45-webdav-folder-tree-child-24c7893.png)

Der Protokollnachtest mit Windows v45 bestand auch mit FTP, explizitem FTPS und SFTP an drei getrennten Loopback-Testservern. Tastatur und Maus öffneten in jedem Lauf den richtigen Zweig. Zurück und der Wechsel nach NTFS stellten jeweils die erwartete Baumposition wieder her. Die im Unterordner kopierte Datei stimmte mit dem unabhängigen Serverabruf überein. Rückgängig entfernte nur die lokale Kopie. Die Verbindung wurde im App-Dialog getrennt. Der Test prüfte das Ende aller Testprozesse, die Entfernung der privaten Schlüsseldateien und das reguläre Schliessen der App. [Prüfprotokoll mit SHA-256](../evidence/windows-goal-local/windows-v45-ftp-ftps-sftp-folder-tree-24c7893.json) · [FTP](../evidence/windows-goal-local/windows-v45-ftp-folder-tree-24c7893.png) · [FTPS](../evidence/windows-goal-local/windows-v45-ftps-folder-tree-24c7893.png) · [SFTP](../evidence/windows-goal-local/windows-v45-sftp-folder-tree-24c7893.png)

### WIN-20261215-10 · UNC-Ordnerbaum blieb beim letzten lokalen Pfad

Windows v45 zeigte nach Eingabe eines UNC-Ordners die entfernte Dateiliste und den lokalen Ordnerbaum. v46 bildet den SMB-Stamm aus der UNC-Schreibweise und lädt die Verzeichnisdaten im Hintergrund. Auf der echten Windows-SMB-Testfreigabe bestätigten normale und erweiterte UNC-Pfade denselben Ordner. Zwei kontrolliert verzögerte Ergebnisse wurden nach dem Wechsel auf NTFS verworfen. Die andere Dateiliste blieb lokal nutzbar, und das Auswahlfeld zeigte weiterhin den Pfad mit Unicode und Prozentzeichen. REG-NAS-11 ist für UNC nachgeprüft. [Testbeleg](../evidence/windows-goal-local/reg-nas-11-windows-v46-unc-folder-tree-23ffef1.json) · [SMB-Ordneransicht](../evidence/windows-goal-local/windows-v46-smb-folder-tree-23ffef1.png)

### WIN-20261215-11 · SMB-Netzlaufwerk mit Buchstaben blieb im lokalen Ordnerbaum

Windows v46 löste die Baumansicht für direkte UNC-Pfade. Der gezielte Vorher-Test über einen zugeordneten Buchstaben zeigte noch den vorherigen lokalen Baum. Windows v47 verwendet den Laufwerksbuchstaben als Baumstamm, wenn Windows ihn als Netzlaufwerk erkennt. Der Nachtest verwendete eine echte temporäre Windows-Zuordnung auf der SMB-Testfreigabe. Er bestand für beide Pfadschreibweisen sowie für das Kopieren mit SHA-256, Rückgängig und den Wechsel zurück zu UNC. [Testprotokoll](../evidence/windows-goal-local/reg-nas-11-windows-v47-mapped-smb-folder-tree-014f278.json) · [Ordneransicht am Netzlaufwerk](../evidence/windows-goal-local/windows-v47-mapped-smb-folder-tree-014f278.png)

### WIN-20261215-12 · Abgetrennte Historie lag nach kleinerer Arbeitsfläche ausserhalb des Bildschirms

Im v47-Nachtest blieb der Rahmen der abgetrennten Historie bei einer verkleinerten Testarbeitsfläche unverändert bei x=700 und y=490. Die Andock-Schaltfläche war nicht erreichbar. Windows v48 passt die abgetrennte Historie auf ihrem eigenen Bildschirm an und prüft beim Wiederöffnen dieselbe Begrenzung. Im gepackten Windows-Qt-Code bei 100 und 150 Prozent blieb der gesamte Historienrahmen erreichbar. Strg+Z entfernte die eigene Kopie. Andocken per Maus und ein erneutes Öffnen des Profils bestätigten den gespeicherten Zustand. Der physische Monitorwechsel bleibt offen. [Prüfprotokoll](../evidence/windows-goal-local/windows-v48-detached-history-workarea-f989a7c.json) · [Deutsch bei 150 %](../evidence/windows-goal-local/history-work-area-windows-v48-history-workarea-1.5.png) · [Englisch bei 100 %](../evidence/windows-goal-local/history-work-area-windows-v48-history-workarea-1.png)

### WIN-20261215-13 · Angedockte Historie und offene Übertragungen machten das Hauptfenster zu hoch

Bei einer simulierten Arbeitsfläche von 800 × 480 blieb der Rahmen in v48 nach dem erneuten Andocken der Historie und mit aufgeklappten Übertragungen 582 logische Pixel hoch. Windows v49 macht den Arbeitsbereich bei geringer Höhe scrollbar. In beiden geprüften Skalen passte der Rahmen vollständig. Die obere Werkzeugleiste, der Übertragungsfilter und die Parallelitätswahl blieben erreichbar. Strg+Z entfernte die Testkopie. Beim Wiederöffnen blieben Historie und gewähltes Limit erhalten. Der Hintergrund folgt dem gewählten Farbschema. [Prüfprotokoll](../evidence/windows-goal-local/windows-v49-compact-main-workarea-4e8cbf4.json) · [Deutsch bei 150 %](../evidence/windows-goal-local/windows-v49-workspace-frame-v49-1.5.png) · [Englisch bei 100 %](../evidence/windows-goal-local/windows-v49-workspace-frame-v49-1.png)

### WIN-20261215-14 · Abbruch eines pausierten SMB-Auftrags ging beim getrennten Ziel verloren

In Windows v49 zeigte «Abbrechen» bei einem getrennten SMB-Ziel wieder den normalen Pausenstatus. Im gespeicherten Auftrag stand kein Bereinigungsmerkmal. Windows v50 speichert die ausstehende Bereinigung, hält den Pfad reserviert und zeigt «Bereinigung fortsetzen». Nach Wiedereinbinden derselben Testfreigabe entfernte die App den Zwischenstand mit derselben Auftrags-ID. Das ursprünglich vorhandene Ziel und die Kontrolldatei stimmten per SHA-256. Ein Kopierbeleg entstand nur in der separaten bewusst fortgesetzten Variante, in der Rückgängig das Original wiederherstellte. [Prüfprotokoll mit Auftrags-IDs und Prüfsummen](../evidence/windows-goal-local/reg-nas-01-03-windows-v50-smb-offline-replace-9afeca7.json) · [Ausstehende Bereinigung](../evidence/windows-goal-local/windows-v50-smb-replace-cancel-cancel-offline.png) · [Abgebrochener Auftrag](../evidence/windows-goal-local/windows-v50-smb-replace-cancel-reconnected-cancelled.png)

### WIN-20261215-15 · Wiederaufnahme meldete die getrennte SMB-Quelle nur als Netzlaufwerk

v50 erhielt den gespeicherten Zwischenstand und liess nach Rückkehr der Quelle dieselbe Kopie weiterlaufen. Die Meldung bezeichnete die Quelle jedoch nur als Laufwerk. v51 benennt den Quellpfad und unterscheidet zwischen fehlender Freigabe und einer anderen Freigabe am selben Buchstaben. Mit einer byteidentischen Datei unter der anderen Zuordnung blieb der Auftrag ebenso gesperrt wie ohne Zuordnung. Nach Rückkehr der ursprünglichen Freigabe bestätigten die unabhängigen Prüfsummen die vollständige Kopie und das Rückgängigmachen. [Prüfprotokoll](../evidence/windows-goal-local/reg-nas-01-windows-v51-offline-smb-source-2227250.json) · [Meldung bei anderer SMB-Quelle](../evidence/windows-goal-local/windows-v51-smb-source-foreign.png)

### WIN-20261215-16 · Direkter Microsoft-Gerätecode und rclone-Auswahl für OneDrive fehlten

Windows v51 führte neue OneDrive-Verbindungen durch den allgemeinen Assistenten. In v52 öffnet die Microsoft-Aktion den vorausgewählten Gerätecode-Ablauf. «OneDrive (rclone)» startet rclone auch bei verfügbarer nativer Registrierung. Der deutsch- und englischsprachige Paketnachtest belegt beide Wege bis zur kontrollierten Codeanzeige beziehungsweise zur ersten rclone-Frage. Abbrechen entfernt den eigenen Entwurf. Für den Live-Gerätecode wird eine geeignete öffentliche Microsoft-App-Registrierung benötigt. [Prüfprotokoll](../evidence/windows-goal-local/reg-xp-153-windows-v52-onedrive-entry-3ea240c.json)

### WIN-20261215-17 · Microsoft-Hinweis und Client-ID im kompakten Dialog abgeschnitten

Bei 690 × 460 logischen Pixeln zeigte v52 die Schaltfläche zum Anfordern des Gerätecodes, während der Hinweis und das Eingabefeld erst nach Scrollen erreichbar waren. In v53 zeigt der direkte OneDrive-Einstieg den Hinweis neben den passenden Einstellungen und fokussiert das Client-ID-Feld, wenn eine ID benötigt wird. In den geprüften Ansichten auf Deutsch und Englisch blieben alle drei Elemente vollständig sichtbar. [Prüfprotokoll](../evidence/windows-goal-local/reg-xp-153-windows-v53-compact-device-code-71f6e33.json) · [Vorlauf](../evidence/windows-goal-local/windows-oneDrive-device-baseline-de-150-71f6e33.png) · [Nachtest](../evidence/windows-goal-local/windows-oneDrive-device-fixed-de-150-71f6e33.png)

### WIN-20261215-18 · Bestätigungshinweis zur OneDrive-Laufwerkswahl war im kleinen Dialog verdeckt

In v53 zeigten beide Sprachen die Laufwerksliste und die Schaltfläche, während der Bestätigungshinweis ausserhalb des sichtbaren Bereichs lag und die Auswahlliste keinen zugänglichen Namen hatte. v54 zeigt den Hinweis direkt über der Liste und benennt das Feld. Die Liste ohne persönlichen Speicher blieb ungewählt. Im Fünferangebot wurde die vorgeschlagene persönliche Laufwerks-ID erst nach Bestätigung gespeichert und blieb beim erneuten Öffnen erhalten. [Vorlauf](../evidence/windows-goal-local/windows-v54-onedrive-drive-choice-baseline-de-150-5b339ab.png) · [Nachtest](../evidence/windows-goal-local/windows-v54-onedrive-drive-choice-fixed-de-150-5b339ab.png) · [Prüfprotokoll](../evidence/windows-goal-local/auth-04-windows-v54-onedrive-drive-choice-5b339ab.json)

### WIN-20261215-19 · Eigenschaften meldeten für WinFsp das Host-Dateisystem und eine unbelegte Kapazität

Das Pfad-basierte Volume-Ergebnis des schreibgeschützten WinFsp-WebDAV-Ordners war NTFS. Die Abfrage über das geöffnete Windows-Handle ergab FUSE-rclone. v55 übernimmt den bestätigten Typ. Bei diesem virtuellen Volume bleiben unbelegte Rechte, Eigentümer, Kapazität und ein unbestätigtes Schreibschutzmerkmal unbekannt. Die physische NTFS-Kontrolle lieferte dieselben Dateisystem- und Zugriffsangaben. [Prüfprotokoll](../evidence/windows-goal-local/windows-v55-winfsp-volume-properties-6a9e6e9.json) · [Windows-API](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getvolumeinformationbyhandlew)


### Ordneraustausch innerhalb desselben WinFsp-Volumes

REG-PROP-01 zeigte in v55 die 71 Byte eines Ersatzordners im ursprünglich für 17 Byte geöffneten Dialog. Commit da42ddb ergänzt den gemeldeten Erstellungszeitpunkt zur Volume-Kennung. v56 erkennt den Austausch bei unterschiedlichem Zeitstempel und berechnet nach erneutem Öffnen die 71 Byte. Der unveränderte Ordner bleibt nach Ablauf des WinFsp-Caches berechenbar. Bei der Gegenprobe mit gleichem Zeitstempel blieb der Austausch unerkannt. v74 weist in diesem Fall darauf hin, dass die ausgewiesene Grösse für den aktuellen Pfad gilt und die Einbindung keine eindeutige Ordnerkennung meldet. [Nachtest in der entpackten EXE](../evidence/windows-goal-local/reg-prop-01-windows-v74-mounted-folder-id-1c12225.json) [Testbeleg und Paketprüfung](../evidence/windows-goal-local/reg-prop-01-winfsp-folder-replacement-da42ddb.json)


### WIN-20261215-20 · Kurze Windows-Lesesperre stoppt das Speichern der Historie

Ein Windows-Prozess hielt das eigene Testjournal ohne Freigabe zum Ersetzen offen. Der direkte Versuch auf v65 lieferte WinError 5. Die entpackte EXE speicherte den Kopierauftrag mit einem Fehler, während die ursprüngliche Historie und das Ziel unverändert blieben. v66 aus 77f740d versucht das atomare Ersetzen bei den Windows-Zugriffs- und Freigabefehlern insgesamt höchstens 775 Millisekunden erneut. Nach Freigabe im kurzen Nachtest schloss die App die Kopie selbständig ab. Quelle und Ziel stimmten per SHA-256. Genau ein Historieneintrag entstand. «Rückgängig» entfernte nur die Kopie. Bei anhaltender Sperre blieben Historie und Ziel bytegleich und der Auftrag zeigte den Fehler. [Paket-Nachtest und Prüfsummen](../evidence/windows-goal-local/windows-v66-native-history-lock-77f740d.json)


### WIN-20261215-21 · Kompakte Karte wiederholt die Fehlermeldung bei gesperrter Historie

Windows v66 zeigt beim wieder geöffneten blockierten Kopierauftrag nach Prüfung der Daten zweimal «Angehalten – Fehler · Details öffnen» im selben Kartenkopf. Die Karte lässt sich fortsetzen und der Auftrag schliesst ab. Windows v67 aus 30543b6 zeigt den Status einmal und behält den Prüfstand bei 99 Prozent. Die entpackte EXE bestätigte Deutsch und Englisch sowie Fortsetzen und Rückgängig. Zehn gezielte Tests bestanden. [Paket-Nachtest](../evidence/windows-goal-local/windows-v67-transfer-status-30543b6.json) · [Windows-Aufnahme](../evidence/windows-goal-local/windows-v66-native-history-lock-resume-77f740d-after-publication-paused-after-restart.png) · [Prüfprotokoll](../evidence/windows-goal-local/windows-v66-native-history-lock-resume-77f740d.json)


### WIN-20261215-22 · Serverdialog meldete bei falschem Protokoll ein Problem mit Zugangsdaten

In v67 meldete eine FTP-Adresse im SFTP-Dialog einen Fehler zu Zugangsdaten und Suchparametern. Ein leerer expliziter Port wurde durch den Standardport ersetzt. Ungültige Portangaben und eine fehlende IPv6-Klammer zeigten unübersetzte Parser-Fehler. Windows v68 nennt das erwartete Protokoll und weist fehlerhafte Adressen und Ports mit verständlichen Hinweisen ab. [Vor- und Nachtest](../evidence/windows-goal-local/windows-v68-server-input-e248f47.json) · [Dialogaufnahme](../evidence/windows-goal-local/windows-v68-server-input-e248f47-de-mismatch.png)


### WIN-20261215-23 · Volles Profilvolume wurde als laufende OpenCommander-Instanz gemeldet

Die entpackte EXE v68 endete bei null freien Bytes mit der falschen Meldung, das Profil werde bereits verwendet. Ein Zwischenstand erkannte den Platzmangel, hinterliess aber eine leere Qt-Sperrdatei. Windows v71 prüft den freien Platz vor dem Anlegen der Sperre. Der echte Versuch auf einem 12-MiB-Testvolume bestätigte die Meldung, die beiden lokalisierten Aktionen und das Erwerben der regulären Sperre im selben Prozess nach Speicherfreigabe. Die Warteschlange blieb bytegleich. [Prüfprotokoll](../evidence/windows-goal-local/windows-v71-full-profile-startup-9371c68.json) · [Qt-Profilsperre](https://doc.qt.io/qt-6/qlockfile.html)

### WIN-20261215-24 · Fehlgeschlagene Wiederaufnahmeprüfung meldet 100 Prozent

Die entpackte Windows-v71-EXE aus `9371c68` zeigt nach einem SHA-256-Konflikt im gespeicherten Zwischenstand «Stopped – error» und «Verification 100%» gleichzeitig. Die Bytezählung erreicht 131’072 von 131’072, bevor der Vergleich fehlschlägt. Das Journal zählt null von einer bestätigten Datei. Die zweite Datei wurde nur im privaten Zwischenordner fertiggestellt. Die App veröffentlichte keinen Zielordner und erzeugte keinen Beleg. Die Wiederaufnahme nach bytegenauer Reparatur bestand. v72 aus `d82f591` begrenzt den Prüfstand auf 99 Prozent, solange eine gespeicherte Datei die Prüfung noch nicht bestanden hat. Die entpackte EXE bestätigte den Fehlerstatus und 99 Prozent auf Deutsch und Englisch. Erst der erfolgreiche Abschluss zeigte 100 Prozent. [Nachtest im Windows-Paket](../evidence/windows-goal-local/windows-v72-native-recovery-verification-d82f591.json) [Prüfprotokoll](../evidence/windows-goal-local/rec-06-windows-v71-completed-folder-checkpoint-9371c68.json) · [Gestoppte Karte, lokale Aufnahme](../../build/qa-v71-rec06-folder/79b41428d0/changed-checkpoint-rejected.png)

### WIN-20261215-25 · App-Start auf einem beschreibbaren WinFsp-Profilvolume scheiterte

Windows v72 beendete sich beim Ermitteln des IPC-Namens mit WinError 1005, obwohl Dateizugriff und die Windows-Profilrechte auf dem Volume funktionierten. v73 verwendet in diesem Fehlerfall den normalisierten NT-Pfad des geöffneten Ordners. Die entpackte EXE startete mit einem Profil auf dem eigenen RAM-Volume und funktionierte auch nach dessen vollständiger Belegung und Speicherfreigabe. Zwölf gezielte Tests sowie der Paket-Selbsttest bestanden. [Prüfprotokoll](../evidence/windows-goal-local/windows-v73-native-full-profile-webdav-1c1298c.json)

### WIN-20261215-26 · Kleine Fenster liessen die Windows-Werkzeugleiste im Qt-Überlauf enden

In v74 war die horizontale Werkzeugleisten-Scrollspur bei 150 Prozent Qt-Skalierung inaktiv. Die verkleinerte Qt-Werkzeugleiste schob «Werkzeuge» und «Versteckte Dateien» in den Überlauf. v75 hält die vollständige Werkzeugleiste im Scrollbereich. Im nativen Paketnachtest scrollte ein Klick auf die sichtbare Leiste zu «Versteckte Dateien», und die Aktion blieb nach dem Schliessen gespeichert. Sechs gezielte Tests sowie der Paket-Selbsttest bestanden. [Bildvergleich und Prüfnachweis](../evidence/windows-goal-local/windows-v75-macos-reference-views-9e17acd.json)

### WIN-20261215-27 · Auffälliger Handle-Anstieg bei wiederholten Dialogzyklen

Windows v75 aus `9e17acd`. Beide Paketläufe absolvierten jeweils 50 Zyklen mit 150 Dialogen. Jede temporäre JPEG-Kopie stimmte per SHA-256 und wurde beim Schliessen der Vorschau entfernt. Beide App-Prozesse beendeten sich regulär. Nach fünf Sekunden stieg die Handle-Zahl gegenüber dem aufgewärmten Ausgangswert um 33 beziehungsweise 26. Im Diagnoselauf betrug die Änderung nach 35 Sekunden +14. Die Prüfschwelle lag bei einer Zunahme von weniger als 32. Die stärkste beobachtete Änderung lag im Messintervall für die Eigenschaften. Dieses Intervall enthält auch die Tastatursteuerung per Windows-Nachricht und die Hintergrundarbeit der App. Eine getrennte Gegenprobe steht aus. Der frühere D2-Fortsetzungsbeleg bleibt separat. [Messprotokoll](../evidence/windows-goal-local/safe-07-windows-v75-native-dialog-soak-9e17acd.json)

#### Eingrenzung von WIN-20261215-27

Windows v75 aus `9e17acd` wurde in zwei frischen Profilen geprüft. 50-mal Eigenschaften über das Kontextmenü öffnen und schliessen ergab +55 Windows-Handles unmittelbar danach, +34 nach fünf und +33 nach 55 Sekunden. In der Gegenprobe wurde das gleiche Menü 50-mal geöffnet und mit Escape geschlossen. Sie lag bei +22, +27 und +5. Die native Eigenschaften-Fensterkennung verschwand nach jedem Schliessen. Beide Prozesse endeten regulär. Die Messung nutzte keine Strg+I-Simulation. [Messprotokoll](../evidence/windows-goal-local/safe-07-windows-v75-properties-menu-isolation-9e17acd.json)

### WIN-20261215-28 · Geschlossene Dateikontextmenüs bleiben als Qt-Objekte erhalten

Die aktuelle Qt-Methode behielt nach 16 regulär geschlossenen Menüs ebenso viele Kindobjekte. Der im Speicher geprüfte Aufräumkandidat liess nach 16 Wiederholungen kein geschlossenes Menü zurück. Korrektur und Nachprüfung im Windows-Paket sind unten dokumentiert. Dieser Befund belegt noch keine Zuordnung zum Handle-Anstieg in WIN-20261215-27. [Messprotokoll](../evidence/windows-goal-local/safe-07-windows-v75-properties-menu-isolation-9e17acd.json)

#### Korrektur und Paketnachtest zu WIN-20261215-28

Commit 2930c03 gibt temporäre Dateikontextmenüs nach Gebrauch frei. Zwei gezielte Tests reproduzierten die verbliebenen Qt-Objekte vorher. Danach bestanden vier Tests, darunter Datei-, Leerflächen- und Online-Kontextmenüs. Die entpackte Windows-v76-EXE zerstörte alle 100 nativen Menüfenster nach dem Schliessen. Beide Testprozesse endeten regulär. Unmittelbar nach 50 Durchläufen lag der Handle-Stand bei Eigenschaften +45 und im reinen Menü-Kontrolllauf +23. Nach 55 Sekunden lagen die Änderungen bei +18 und +7. Die Ursache des separaten Eigenschaften-Befunds ist noch offen. [Prüfprotokoll](../evidence/windows-goal-local/safe-07-windows-v76-context-menu-lifetime-2930c03.json)

Der gemischte Nachtest mit Vorschau, Eigenschaften und Einstellungen umfasste weitere 150 Dialoge. Die temporären ZIP-Bildkopien stimmten per SHA-256 und wurden nach jedem Schliessen entfernt. Nach fünf Sekunden lag der Handle-Stand bei +27, nach 35 Sekunden bei +15. Die Thread-Zahl änderte sich bis dahin um -8. Der pausierte D2-Auftrag wurde in dieser Paketmessung nicht erneut geprüft.

#### Wiederholung von SAFE-07 mit pausiertem Kopierauftrag in v76

FileEngine bereitete einen pausierten 8-MiB-NTFS-Auftrag mit 1 MiB Daten im Zwischenstand vor. Die unveränderte v76-EXE öffnete und schloss ZIP-Vorschau, Eigenschaften und Einstellungen je 50-mal. Nach jeweils fünf Zyklen wurden die Auftragskennung, das gespeicherte Journal und die Prüfsumme des Zwischenstands erneut kontrolliert. Beim regulären Schliessen und Wiederöffnen blieb der Zwischenstand erhalten. «Resume» schloss den ursprünglichen Auftrag ab. Beide SHA-256-Werte stimmten. Das Ziel enthielt genau die neue Kopie und die unveränderte Kontrolldatei. Queue und Staging waren bereinigt. Die Handle-Änderung betrug nach fünf Sekunden +35 und nach 35 Sekunden +27. Alle Vorschaukopien wurden nach dem Schliessen entfernt. [Prüfprotokoll](../evidence/windows-goal-local/safe-07-windows-v76-persisted-copy-soak-2930c03.json)

### WIN-20261215-29 · Erledigte Hintergrundaufgaben hielten Dialogreferenzen

Die Windows-Qt-Diagnose behielt ursprünglich 55 abgeschlossene Eigenschaften-Aufgaben, 55 Signalsender und 55 Dialogreferenzen sogar nach expliziter Speicherbereinigung. Die Textdialog-Kontrolle ohne Hintergrundaufgabe behielt keine dieser Referenzen. Eine schwache Referenz im Aufräum-Callback beseitigte den Zyklus. Der gezielte Regressionstest schlug vorher fehl. Nach aef7b02 bestanden 21 gezielte Tests. Im unveränderten Paket v77 liefen 50 Vorschau-, Eigenschaften- und Einstellungszyklen mit pausiertem 8-MiB-Kopierauftrag. Journal und 1-MiB-Zwischenstand blieben erhalten. Nach regulärem Neustart bestätigte SHA-256 den Zielinhalt. Der Handle-Stand lag nach fünf Sekunden bei -20 und nach 35 Sekunden bei -30. Der Status für SAFE-07 lautet «Bestanden». [Prüfprotokoll](../evidence/windows-goal-local/safe-07-windows-v77-background-task-lifetime-aef7b02.json)

### WIN-20261215-30 · Erledigte Aufgaben im Verbindungsdialog blieben erhalten

Die Verbindungsansicht gab erledigte Aufgaben für Aktualisieren, Mount und Trennen nicht vollständig frei. Commit 304364b verwendet den bereits korrigierten gemeinsamen Aufräumpfad. Der gezielte Regressionstest reproduzierte vorher die gehaltenen Referenzen. Nachher bestanden 21 Tests. Die entpackte v78-EXE bestätigte zwölf abgeschlossene manuelle Aktualisierungen pro Sprache, die unveränderte NFS-Statusmeldung beim stillen Aktualisieren und reguläres Schliessen. Kein Verbindungsprofil entstand. Der Betrieb eines echten NFS-Exports bleibt separat offen. [Prüfprotokoll](../evidence/windows-goal-local/windows-v78-connections-task-lifetime-304364b.json)

### WIN-20261215-31 · Historie behielt geschlossene Details und abgeschlossene Miniaturaufgaben

Geschlossene Detaildialoge blieben zuvor als Qt-Fenster erhalten. Erledigte Miniaturaufgaben hielten ihre Signalsender. Commit 3b104fc gibt beide frei. Die zwei Regressionstests schlugen vor der Korrektur fehl. Danach bestanden 18 damit verbundene Tests. Die entpackte v79-EXE zeigte die synthetische Miniatur im angedockten Verlauf. Zwölf Info-Fenster der abgetrennten Historie verschwanden nach dem Schliessen. Die Historie liess sich wieder andocken. Der Zustand und der bestehende Kopierbeleg blieben nach einem regulären Neustart gespeichert. Rückgängig entfernte nur die verifizierte Kopie. Quelle und Kontrollziel blieben bytegleich. [Prüfprotokoll](../evidence/windows-goal-local/windows-v79-history-lifetime-3b104fc.json)

### WIN-20261215-32 · Dateilisten-Miniaturen hielten erledigte Aufgaben

Zwei Regressionstests reproduzierten gehaltene Miniaturaufgaben bei lokalen und kontrollierten Online-Bildern. Commit c055fe9 nutzt den gemeinsamen Aufräumpfad und entfernt die Selbstreferenz im Fortschrittsaufruf. Im breiten Lauf bestanden 31 von 32 Tests. Der Vorschautest mit bewusst blockierter Hintergrundübertragung scheiterte am bereits entfernten Zwischenpfad. Die Einzelwiederholung sowie beide neuen Freigabetests bestanden. Im nativen Vergleich zeigten beide entpackten Windows-Pakete alle 56 synthetischen NTFS-Miniaturen mit den erwarteten Farben und prüften die Dateiinhalte bytegleich. Nach 35 Sekunden Ruhezeit lag der Handle-Stand gegenüber dem Aufwärmwert bei v79 +21, bei v80 -35. Beide Prozesse endeten regulär. Die aktuellen Online-Quellen wurden mit kontrolliertem Transport im Quelltest geprüft. [Prüfprotokoll](../evidence/windows-goal-local/windows-v80-thumbnail-task-lifetime-c055fe9.json)

### WIN-20261215-33 · Dateiaktionen und Ortesuche behielten abgeschlossene Aufgaben

Zwei gezielte Tests bestätigten, dass die Hintergrundaufgaben für Dateiaktionen und die Ortesuche nach Abschluss referenziert blieben. Commit 9f44394 nutzt den gemeinsamen Aufräumpfad für beide Aufgaben und behält den separaten Pool für Dateiaktionen bei. Danach bestanden 17 gezielte Tests. In beiden nativen Paketen folgten nach vier Aufwärmzyklen je 24 Entpack- und Rückgängig-Zyklen. SHA-256 bestätigte den entpackten Eintrag, die private Wiederherstellungskopie, das Archiv und die unabhängige Zieldatei. Der Handle-Stand nach 35 Sekunden Ruhezeit lag in v80 bei -15, in v81 bei -21 gegenüber dem Wert nach dem Aufwärmen. Die Prozesse schlossen regulär. [Prüfprotokoll](../evidence/windows-goal-local/windows-v81-operation-and-inventory-lifetime-9f44394.json)


### WIN-20261215-34 · Eigenschaften zeigen ein korrekt gespeichertes NTFS-Datum vor 1970 als fehlend

In der entpackten Windows-v81-EXE aus 9f44394 zeigte der Eigenschaften-Dialog bei einem gültigen Erstellungsdatum von 1969 «Not reported by filesystem». GetFileTime las denselben Zeitstempel vor und nach dem Dialog korrekt aus. Die Änderung von 1971 und die Kontrolldatei von 1972 wurden korrekt angezeigt. Beide Inhalte blieben per SHA-256 unverändert. Die Windows-Laufzeit verwirft den negativen Unix-Zeitstempel bei datetime.fromtimestamp. Die Korrektur und der Nachtest im neu gebauten Paket bleiben offen. Der separate schreibgeschützte Wiederanschluss des NTFS-Abbilds steht weiterhin aus. [Prüfprotokoll](../evidence/windows-goal-local/reg-xp-014-windows-v81-ntfs-properties-9f44394.json) · [1969](../evidence/windows-goal-local/reg-xp-014-windows-v81-ntfs-properties-9f44394-1.png) · [Kontrolle 1972](../evidence/windows-goal-local/reg-xp-014-windows-v81-ntfs-properties-9f44394-2.png)


### Nachtest zu WIN-20261215-34

Commit 9b98f1b verwendet unter Windows für negative Unix-Zeitstempel die lokale Qt-Zeitumrechnung. Die neue Regression schlug mit dem unveränderten v81-Paketcode fehl. Mit der Korrektur bestanden alle 26 Eigenschaftentests. Der entpackte v82-Kandidat ersetzte das Eigenschaftenmodul in der GUI-EXE und im mitgelieferten Quellcode. Alle 749 Manifest-Einträge wurden verifiziert. Der Pakethelfer blieb bytegleich. Der native Eigenschaften-Dialog zeigte den 30.12.1969 15:22:35 und beide späteren Zeitwerte korrekt an. Der unabhängige GetFileTime-Abgleich und SHA-256 stimmten. Beide Testprozesse schlossen regulär. Die schreibgeschützte Wiederanbindung eines separaten NTFS-Testabbilds bleibt offen. [Prüfprotokoll](../evidence/windows-goal-local/reg-xp-014-windows-v82-ntfs-properties-9b98f1b.json) · [1969](../evidence/windows-goal-local/reg-xp-014-windows-v82-ntfs-properties-9b98f1b-1.png) · [Kontrolle 1972](../evidence/windows-goal-local/reg-xp-014-windows-v82-ntfs-properties-9b98f1b-2.png)


### Leerer privater NTFS-Transferordner nach Rückgängig

Commit 8764806 bindet das Aufräumen des privaten NTFS-Transferordners an die Wiederherstellung der gesicherten Originaldatei. Windows löscht den Ordner nur, wenn er leer ist. Der Test mit dem unveränderten v82-Paketcode reproduzierte den leeren Restordner. Im korrigierten Code bestanden 16 gezielte Windows-Tests. Eine unabhängige Datei in einem nichtleeren Transferordner blieb erhalten. Der native v83-Nachtest bestätigte ARCH-04 und FILE-06 über vier regulär beendete App-Prozesse. Das Original wurde nach einem Neustart per SHA-256 wiederhergestellt, die Quelle und Kontrolle blieben unverändert und der private Transferordner war entfernt. Der zuvor wegen Speichermangels abgebrochene Paket-Selbsttest bestand. Die Windows-Paketprüfung und alle 749 Einträge des ZIP bestanden ebenfalls. ZIP-SHA-256: 869725dad04fd4633629055961889c5647c115cb437444cd81f085b34a63ac18. [Nachweis](../evidence/windows-goal-local/windows-v83-ntfs-undo-stage-8764806.json) · [Windows-x64-ZIP](../../build/qa-v83-undo-stage/package-reviewed/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-v83-undo-stage/package-reviewed/artifacts/SHA256SUMS)


### Windows · Fokuszeile bei mehrzeiligem Hinweis abgeschnitten

Ein mehrzeiliger Hinweis oberhalb der Dateiliste reproduzierte den Tastaturfehler mit dem v83-Paketcode. Die Mindesthöhe des inneren Splitters berücksichtigte den auf die tatsächliche Breite umgebrochenen Text nicht. Commit efc0777 setzt die Mindesthöhe aus den Breiten und Layouts der beiden Dateibereichsspalten zusammen. Alle 15 gezielten v84-Tests bestanden. Im frisch entpackten v84-ZIP markierte Pfeil nach unten bei 150 Prozent Qt-Skalierung die zweite, zuvor verdeckte Datei im deutschen Dunkelmodus. Die Zeile und der mehrzeilige Filterhinweis waren vollständig sichtbar. Alle Prüfsummen blieben gleich, das Testfenster schloss regulär. Der Paket-Selbsttest und alle 749 Dateien aus dem ZIP wurden bestätigt. [Prüfprotokoll](../evidence/windows-goal-local/windows-v84-wrapped-pane-keyboard-efc0777.json) · [Dateibereich](../evidence/windows-goal-local/windows-v84-wrapped-pane-keyboard-efc0777.png) · [Windows-v84-ZIP](../../build/qa-v84-wrapped-pane/package-reviewed/artifacts/OpenCommander-windows-x64.zip) · [ZIP SHA-256](../../build/qa-v84-wrapped-pane/package-reviewed/artifacts/SHA256SUMS)

## Nachträge zu Windows v100 bis v103

### WIN-20261216-01 · Windows-Titelleiste bleibt im dunklen Design hell

Betroffene Fälle **PROP-04, PROP-06**. Die entpackte Windows-v99-EXE zeigte im dunklen Design weiterhin einen hellen nativen Fensterrahmen. Windows v100 aus `fb27a662` passt den Rahmen beim Umschalten an. Hauptfenster und Hilfe wechselten in der entpackten EXE von Dunkel zu Hell und zurück. Windows-Hochkontrast behält seinen Systemrahmen. Behoben und im Paket nachgeprüft. [Prüfprotokoll](../evidence/windows-goal-local/windows-v100-native-theme-and-views-fb27a662.json)

### WIN-20261216-02 · Kurzhilfe zeigt Tastenkürzel in der falschen Sprachform

Betroffene Fälle **PROP-05**. Zwei gezielte Prüfungen schlugen mit dem v100-Paketcode fehl. Windows v101 aus `ed05fefc` zeigt Strg in der deutschen und Ctrl in der englischen Hilfe. Die Suche findet beide Schreibweisen. Die entpackte EXE zeigte die Sprachvarianten bei 100 und 150 Prozent Qt-Skalierung. Der Nachtest mit dem abgeglichenen Paketcode öffnete die Vorschau per Strg+Y. Behoben und im Paket nachgeprüft. [Prüfprotokoll](../evidence/windows-goal-local/prop-05-windows-v101-localized-help-ed05fefc.json)

### WIN-20261216-03 · USB-Laufwerke erscheinen mit dem Symbol eines internen Laufwerks

Betroffene Fälle **PLACE-02, DEVICE-01**. v101 nutzte dasselbe Standardsymbol für USB und interne Laufwerke. In Windows v102 aus `17fcb01c` verwendet die Ortsleiste ein orangefarbenes USB-Symbol. Die entpackte App zeigte beide USB-Laufwerke auch im Verbindungsdialog mit Textbeschriftung. Der Nachtest umfasste Hell und Dunkel auf Englisch sowie Deutsch bei 150 Prozent Qt-Skalierung. Behoben und im Paket nachgeprüft. [Prüfprotokoll](../evidence/windows-goal-local/place-02-windows-v102-usb-drive-icons-17fcb01c.json)

### WIN-20261216-04 · Online-Einrichtung verspricht Wiederherstellungskopien

Betroffene Fälle **TRASH-01, PROP-08**. Der sichtbare v102-Dialog kündigte Wiederherstellungskopien an. Für unterstützte direkte Cloud-Orte nutzt die Windows-App den Anbieter-Papierkorb. Windows v103 aus `8f5f9e4b` erklärt die Wiederherstellung beim Anbieter auf Deutsch und Englisch. Der deutsche Dialog und der anschliessende Papierkorbtest mit einem isolierten OneDrive-Dienst bestanden im entpackten Paket. Behoben und im Paket nachgeprüft. [Prüfprotokoll](../evidence/windows-goal-local/windows-v103-online-provider-trash-note-8f5f9e4b.json)

### WIN-20261216-05 · V102-Prüfpaket enthält die registrierte Google-OAuth-Identität nicht

Betroffene Fälle **AUTH-09, SAFE-09**. Die verpflichtende Prüfung auf die Google-Desktop-Identität scheiterte beim neutralen v102-ZIP. Das separate v102-Paket für Google und das v103-Paket enthalten die bereits geprüfte Publisher-Konfiguration. Die frische Extraktion und die Prüfung der Standardauswahl für neue Verbindungen bestanden. Die neue Anmeldung mit separatem Testkonto bleibt offen. [Prüfprotokoll](../evidence/windows-goal-local/auth-09-windows-v102-publisher-google-package-17fcb01c.json)

### WIN-20261216-06 · Zeitabweichungen bei Parallelität und Schliessen im v103-Gesamtlauf

Betroffene Fälle **JOB-06, REC-02, DEVICE-04, SAFE-08**. Ein Qt-Zeitgeber meldete 625 ms Unterbrechung bei 500 ms Testgrenze. Zwei weitere Tests erfüllten ihre fachlichen Prüfungen, doch die Fenster schlossen beim Aufräumen erst nach Ablauf der Grenze von 20 Sekunden. In den isolierten Wiederholungen und im Nachlauf mit 73 Fällen in ursprünglicher relativer Reihenfolge blieben alle drei Auffälligkeiten aus. Der vollständige Kontrolllauf aus demselben Commit bestand die drei Tests ebenfalls mit unveränderten Zeitgrenzen. Die Ursache des ersten Befunds bleibt ungeklärt. [Vollständiger Kontrolllauf](../evidence/windows-goal-local/windows-v103-isolated-control-regression-8f5f9e4b.json) [Prüfprotokoll](../evidence/windows-goal-local/windows-v103-full-regression-and-timing-8f5f9e4b.json)

## Windows v104

### WIN-20261216-07 · Tab überspringt die Apple-ID-Anmeldung

Betroffene Fälle **AUTH-05, PROP-05**. In Windows v103 führte Tab vom Anzeigenamen direkt zum iCloud.com-Aufruf. v104 aus `cda5ee4c` setzt die Reihenfolge nach dem Umsetzen der Steuerelemente neu. Der Regressionstest schlug vor der Änderung fehl. Im frisch entpackten Paket waren Vorwärts- und Rückwärtsnavigation sichtbar korrekt. Der Teiltest zur echten Apple-ID-Anmeldung bleibt offen. [Prüfprotokoll](../evidence/windows-goal-local/windows-v104-icloud-tab-order-cda5ee4c.json)

### WIN-20261216-08 · pCloud-Papierkorbauftrag erfasst spätes Laufwerk nicht

Betroffene Fälle **JOB-04, JOB-05, 708-TRASH-GUARDS**. In v104 konnte nach Bekanntwerden eines neuen Mounts eine Kopie parallel über denselben Alias anlaufen. v105 aus `84e88468` erweitert die Reservierung nach der Windows-Laufwerkserkennung. Die Regression prüft das wartende und laufende Stadium. In der nativen Gegenprobe wartete die Kopie am echten WinFsp-Mount bis nach der kontrollierten Providerantwort. Die lokale Vergleichskopie lief weiter. [Prüfprotokoll](../evidence/windows-goal-local/windows-v105-pcloud-late-mount-84e88468.json)


### WIN-20261216-09 · Dropbox fordert bei abgewiesenem Zugriffstoken zu früh eine Neuanmeldung

Betroffener Fall **CLOUD-05**. v106 aus a4792ff9 versucht bei einer direkten Windows-Dateiliste zuerst die vorhandene Sitzung zu erneuern. Der Nachtest der entpackten EXE bestätigte die Erneuerung nach HTTP 401, die unveränderte Kontobindung und den erneuten Abruf nach App-Neustart. Der simulierte Widerruf blieb von der erfolgreichen Erneuerung unterscheidbar. Für den Live-Widerruf fehlt ein separates Dropbox-Testkonto. [Prüfprotokoll](../evidence/windows-goal-local/windows-v106-dropbox-renewal-a4792ff9.json)


### WIN-20261216-10 · Vorübergehende Dateisperre unterbricht das Speichern einer OneDrive-Sitzung

Betroffener Fall **CLOUD-05**. Eine Rotation beim Anbieter konnte erfolgreich sein, obwohl Windows das Ersetzen der lokalen Konfiguration vorübergehend verweigerte. v107 aus d893b082 speichert denselben bereits empfangenen Schlüssel nach Freigabe der Konfiguration. Kontobindung und Neustart bestanden in der entpackten Windows-EXE. [Prüfprotokoll](../evidence/windows-goal-local/windows-v107-onedrive-sharing-lock-d893b082.json)


### WIN-20261216-11 · Zu viel Abstand vor den Anmeldeaktionen im iCloud-Dialog

Betroffene Fälle **AUTH-05 und PROP-05**. In v107 lag der Freiraum zwischen Anleitung und Apple-ID-Aktion. v108 aus 57226216 belässt den Platz unter dem Aktionsbereich. Die Prüfung bei 580 und 760 logischen Pixeln schlug vorher fehl. Im entpackten Paket bestätigten die Aufnahmen die veränderte Position und der native Nachtest die Tastaturreihenfolge und den weiter scrollbaren Textbereich. [Bildmanifest und Testprotokoll](../evidence/windows-goal-local/windows-v108-icloud-layout-57226216.json)


### WIN-20261216-12 · Gesperrte Profildatei verwirft eine bereits bestätigte Anmeldung

Betroffene Fälle **AUTH-05 und AUTH-06**. Eine native Dateisperre verhinderte den Austausch der privaten Windows-Konfiguration. v108 verwarf den bestätigten Entwurf. v109 aus 74597d77 lässt denselben Entwurf nach Aufheben der Sperre erneut speichern. Die kontrollierte Anmeldeprüfung wurde dabei nicht wiederholt. Abbrechen entfernte den Entwurf bei unveränderter Kontrollverbindung. [Nativer Vorher-Nachher-Test](../evidence/windows-goal-local/windows-v109-verified-sign-in-save-retry-74597d77.json)

### WIN-20261216-13 · Zielordner in schmaler Windows-Adresszeile gekürzt

Betroffene Fälle **NAV-01, PROP-06 und PROP-07**. Im vollständigen v112-Regressionslauf zeigte das Feld nur den abgeschnittenen Zielordner. v113 kürzt zuerst die übergeordneten Ordner. Das vollständige Feld, die Auswahl beim Fokussieren und der Ordnerwechsel per Enter wurden mit den Modulen aus der EXE nachgeprüft. [v112-Gesamtlauf](../evidence/windows-goal-local/windows-v112-full-regression-b3180637.json) · [Paket- und Nachtestprotokoll](../evidence/windows-goal-local/windows-v113-narrow-pane-destination-c7683ec5.json)

### WIN-20261216-14 · Registerkarte zeigt internen Online-Einhängepunkt

Beim Wiederöffnen des iCloud-Orts zeigte v113 eine interne `oc_…`-Kennung. v114 aus `3b347ff1` übernimmt den gespeicherten Ortsnamen für die aktive Registerkarte am Stamm des Online-Orts. Der Windows-Nachtest prüft lokale und gespeicherte Ansichten, den Unterordner und die Wiederherstellung. Zwei echte iCloud-Prozessstarts zeigten den Namen und dieselbe geprüfte Testdatei. [Paket- und Neustartbeleg](../evidence/windows-goal-local/windows-v114-online-tab-icloud-restart-3b347ff1.json)

### WIN-20261216-15 · Geöffnete Ortsansicht behält den alten Anzeigenamen

Der Umbenennungstest reproduzierte den veralteten Registerkartennamen in v114 und den veralteten Ordnerbaumnamen in v115. v116 aus `d23e0ce8` aktualisiert beide im geöffneten Dateibereich. Die Vorher-Nachher-Prüfung verwendete die unveränderten Windows-EXEs, einen isolierten Graph-Testdienst und einen schreibgeschützten WinFsp-Mount. [Paket- und Dialogbeleg](../evidence/windows-goal-local/windows-v116-online-location-rename-d23e0ce8.json)

### WIN-20261216-14 · Mitgelieferter WPD-Helfer startet nicht

Windows v129 zeigte das physisch angeschlossene Garmin-Gerät, konnte den Ort aber nicht öffnen. Beim Start aus dem eingefrorenen Helfer wurde der Ordner `helpers` doppelt angehängt. Commit `2893b19b` nutzt in dieser Situation den vorhandenen Helferpfad. 39 gezielte Tests bestanden. Die frisch entpackte v130-EXE öffnete das echte Gerät, zeigte die Speicherliste und schloss das Testfenster. [Vorher, Nachtest und Paketprüfung](../evidence/windows-goal-local/device-01-windows-v130-garmin-wpd-2893b19b.json)

### WIN-20261216-15 · MTP-Gerät erscheint als Festplatte

Die Korrekturen aus `172da926` und `67c14b0b` verwenden das native Windows-Gerätesymbol. In der entpackten v132-EXE erschien es unter «Orte» und «Verbindungen». Der echte Garmin-Speicher liess sich öffnen und der isolierte Mount sauber aushängen. Fünf gezielte Windows- und fünf Linux-Prüfungen bestanden. Vier Linux-Prüfungen wurden übersprungen. [Prüfbelege](../evidence/windows-goal-local/windows-v130-v132-native-views-and-portable-icon.json)

### WIN-20261216-16 · «Öffnen / Einbinden» lässt den Verbindungsdialog offen

Im nativen v132-Fenster band der Befehl den Garmin-Speicher ein, ohne den Dateibereich zu wechseln. Der Dialog blieb sichtbar. Commit `90288c4b` öffnet bei erfolgreicher Einbindung den angeforderten Speicher im ursprünglichen Dateibereich und blendet den Dialog aus. Ohne Dateipfad zeigt der Dialog einen Hinweis. Wenn im ursprünglichen Bereich bereits weiter navigiert wurde, bleibt die Ansicht erhalten. Der Nachtest in der entpackten v133-EXE bestätigte den Ablauf am echten Garmin-Gerät. Acht gezielte Windows- und drei Linux-Prüfungen bestanden. [Vorher, Nachher und Paketprüfung](../evidence/windows-goal-local/device-01-windows-v133-connections-mount-90288c4b.json)

### WIN-20261216-17 · Trennen eines MTP-Geräts übersieht pausierte Aufträge

Im nativen v133-Test sprang der betroffene Dateibereich beim Trennen des Garmin-Speichers in den Benutzerordner. Ein gezielter Regressionstest zeigte ausserdem, dass ein pausierter Auftrag das Trennen nicht verhinderte. v134 sperrt die Aktion bei einem offenen Auftrag und kehrt nach einem erfolgreichen Trennen zum vorherigen Ordner zurück. Die unveränderte v134-EXE zeigte beide Meldungen mit dem physischen Garmin-Gerät. Die pausierte Auftrags-ID, die unabhängige lokale Datei und der zweite Dateibereich blieben erhalten. Acht gezielte Windows- und vier Linux-Prüfungen bestanden. [Vorher, Nachtest und Paketprüfung](../evidence/windows-goal-local/device-02-windows-v134-portable-disconnect-6edf6d67.json)

### WIN-20261217-01 · Nativer Windows-WebDAV-Dialog und Dateikopie

Die native Verbindung aktualisierte bisher die Anzeige, öffnete den Zielordner aber nicht. `f7c33442` öffnet die Freigabe und zeigt bei einem nicht erreichbaren WebDAV-Pfad einen Hinweis auf Adresse, WebClient und Online-Orte. Der Test mit dem physischen Windows-Redirector ergab beim Kopieren einen zweiten Fehler. Die Abfrage der Dateidatenströme lieferte WinError 1450, obwohl Windows für dieses Volume keine Unterstützung benannter Datenströme meldete. `c6c7af34` behandelt diese Kombination. Ist die Volumeauskunft unklar oder sind Datenströme unterstützt, bleibt der Auftrag im Fehlerfall blockiert. Die entpackte v136-EXE kopierte in beide Richtungen. Beide SHA-256-Werte stimmten mit der jeweiligen Quelle. Testfenster, temporäre Verbindung und Testserver wurden geschlossen. [Prüfbeleg](../evidence/windows-goal-local/windows-v136-native-webclient-webdav-roundtrip-c6c7af34.json)

### WIN-20261217-02 · Herkunftsordner in kleinem Windows-Fenster abgeschnitten

Beim Wechsel in den Elternordner war die richtige Zeile ausgewählt. Im entpackten v136-Paket waren davon am unteren Tabellenrand nur drei Pixel sichtbar. v139 zieht die Zeile nach dem späteren Ändern der sichtbaren Tabellenhöhe erneut vollständig ins Sichtfeld. Die v139-EXE bestand sowohl die Hoch-Schaltfläche als auch Alt+Hoch bei 100 und 150 Prozent. Sieben Windows- und neun Linux-Prüfungen bestanden. Eine Linux-Prüfung war Windows-spezifisch. [Vorher, Nachtest und Paketprüfung](../evidence/windows-goal-local/nav-03-windows-v139-native-parent-navigation-71c8e46f.json)

### WIN-20261217-03 · Zwischenablage und direkte Übertragung im Dateikontextmenü

Windows zeigte unter «Kopieren» den direkten F5-Transfer. Build 708 verwendet für «Kopieren» die Zwischenablage. v148 ergänzte die Zwischenablageaktionen und unterschied die direkte Übertragung im Menü. Der v148-Gesamtlauf zeigte, dass die ausführliche Beschriftung auch in der Werkzeugleiste erschien. v149 beschränkt sie auf das Kontextmenü und erhält die globale F5-/F6-Aktion. Die entpackte EXE kopierte aus dem Kontextmenü per F5-Menüeintrag in den anderen Bereich. Rückgängig entfernte die per SHA-256 bestätigte Kopie. Die Menübefehle zur Zwischenablage wurden im nativen Modul geprüft. [v148-Fehlerbeleg](../evidence/windows-goal-local/windows-v148-full-run-toolbar-regression-d77d826b.json) · [v149-Paketnachtest](../evidence/windows-goal-local/windows-v149-context-menu-toolbar-preview-4b4f1fca.json)

### WIN-20261217-04 · Erneuerter Cloud-Zugang geht bei kurzer Windows-Dateisperre verloren

Beim Laden einer Dateiliste erhielten fünf Windows-Tests nach einer erfolgreich simulierten Erneuerung WinError 5 beim Ersetzen der Profildatei. Die Korrektur in `a66a5dd9` verwendet den begrenzten lokalen Speicherversuch auch für Erneuerungen während des Listenabrufs. Die Windows-App prüft die Kontozuordnung und den übernommenen Zugang. Der native v150-Test mit privatem Profil und lokalem Anbieter zeigte nach dem Listenfehler und einem Neustart die erwartete Datei. Der Testdienst bestätigte, dass die zweite App-Instanz den zuvor erneuerten Zugang verwendete. [Vorher, nachher und Paketbeleg](../evidence/windows-goal-local/auth-07-windows-v150-listing-renewal-lock-a66a5dd9.json)

### WIN-20261217-05 · Erzwungene Cloud-Erneuerung geht nach dem Folgefehler im Listenabruf verloren

Rclone erneuerte nach der ersten HTTP-401-Antwort den Zugang erfolgreich. Ein vorübergehender Fehler beim direkt anschliessenden Abruf liess v150 weiterhin den alten Zugang verwenden. `d9bd147a` speichert ein vollständiges Erneuerungsergebnis nach unveränderter Kontokonfiguration auch bei diesem Folgefehler. Die entpackte v151-EXE zeigte mit dem Google-Drive- und dem Dropbox-Testdienst den vorübergehenden Listenfehler und öffnete die Testdatei nach dem Neustart mit dem erneuerten Zugang. Sechs Gegenproben prüften den Widerruf, unvollständige Daten und eine abweichende Clientkonfiguration. [Vorher, nachher und Paketbelege](../evidence/windows-goal-local/auth-07-windows-v151-forced-renewal-listing-d9bd147a.json)

### WIN-20261217-06 · Neuer Cloud-Mount startet mit altem Zugang oder scheitert kurz vor dem Ablauf

Die entpackte v151-EXE übergab einen bereits abgelaufenen Zugang direkt an den Mount-Prozess. `462ae571` prüft und erneuert ihn vor dem Einhängen. Im v152-Grenztest behielt rclone einen noch kurz gültigen Zugang während der Vorprüfung. `4646d1de` erzwingt die Erneuerung in diesem Zeitfenster ausschliesslich im privaten Konfigurationsentwurf. Der native v153-Nachtest speicherte den neu ausgestellten Zugang, öffnete die beiden lokalen WinFsp-Testorte und lud deren synthetische Dateiliste nach einem Neustart. Die Testvolumes wurden jeweils wieder ausgehängt. [Vorher, nachher und Paketbelege](../evidence/windows-goal-local/auth-07-windows-v153-cold-mount-renewal-4646d1de.json) · [rclone `about`](https://rclone.org/commands/rclone_about/)

### WIN-20261217-07 · Tastatur-Kontextmenü ersetzte die Dateiauswahl

**OpenCommander Windows v154 x64, Commit f56440c7.** Das Tastatur-Kontextmenü öffnet an der ausgewählten Dateizeile und erhält die Mehrfachauswahl. In der entpackten EXE kopierte die Menüaktion die beiden ausgewählten Dateien mit identischer SHA-256. Rückgängig entfernte die Kopien. Geprüft auf Englisch in Hell bei 100 Prozent und auf Deutsch im kleineren dunklen Fenster bei 150 Prozent Qt-Skalierung. 38 gezielte Windows- und zehn Ubuntu-Tests bestanden. Zwei Ubuntu-Varianten wurden übersprungen. Alle 757 ZIP-Einträge wurden per SHA-256 geprüft. [Prüfbeleg für das Tastaturmenü](../evidence/windows-goal-local/windows-v154-native-keyboard-context-menu-f56440c7.json) Ein Rechtsklick verwendet weiterhin die angeklickte Zeile. [Windows-Dokumentation zum Kontextmenü](https://learn.microsoft.com/en-us/windows/win32/menurc/wm-contextmenu)

### WIN-20261217-08 · Weiterlaufender OneDrive-Mount erneuert den Zugang

**AUTH-07 fehlgeschlagen.** In v153 und v154 erneuerte der laufende WinFsp-Mount den Zugang desselben synthetischen OneDrive-Kontos, während die App geschlossen war. Der nächste Start verlangte eine neue Kontobestätigung und zeigte die Dateiliste nicht. Die bisherige Bindung blieb erhalten. Beim v154-Versuch musste der Prüfer den eigenen Prozess nach Ablauf der regulären Schliessfrist beenden. Das Testlaufwerk wurde ausgehängt. [Prüfbeleg für v153 und v154](../evidence/windows-goal-local/auth-07-windows-running-mount-renewal-v153-v154.json) In v155 behoben und in der entpackten EXE nachgeprüft. [Paketnachtest und SHA-256](../evidence/windows-goal-local/auth-07-windows-v155-running-mount-renewal-4c7bee41.json) · [Dateiliste nach Neustart](../evidence/windows-goal-local/v155-onedrive-restored-after-mount-renewal.png)

### WIN-20261217-09 · Abgelehnte Kontobestätigung erschien erneut

Die entpackte v155-EXE öffnete die Kontobestätigung nach «Nein» bei einer erneuten Hintergrundaktualisierung nochmals. Unter v156 blieb der Dialog geschlossen. Im Dateibereich war die Schaltfläche zur bewussten Wiederholung sichtbar. Beide Sprachvarianten schlossen anschliessend regulär. [Paketnachtest und SHA-256](../evidence/windows-goal-local/windows-v156-cloud-confirmation-979bd92d.json) · [Englisch bei 100 %](../evidence/windows-goal-local/v156-account-confirmation-en-1.png) · [Deutsch bei 150 %](../evidence/windows-goal-local/v156-account-confirmation-de-1.5.png)

### WIN-20261217-10 · Deutsche Kontobestätigung hatte englische Schaltflächen

In der nativen v156-Ansicht bei 150 Prozent hiessen die Schaltflächen trotz deutschem Dialog «Yes» und «No». V157 zeigt «Ja» und «Nein» und behält die ablehnende Voreinstellung. Die entpackte EXE bestand in beiden Sprachen und zusätzlich auf Deutsch im dunklen Design bei 200 Prozent Qt-Skalierung. [Deutsch bei 150 %](../evidence/windows-goal-local/v157-account-confirmation-de-1.5.png) · [Englisch bei 100 %](../evidence/windows-goal-local/v157-account-confirmation-en-1.png) · [Deutsch dunkel bei 200 %](../evidence/windows-goal-local/v157-account-confirmation-de-2.png) · [Paketnachtest und SHA-256](../evidence/windows-goal-local/windows-v157-cloud-confirmation-d44e7850.json)

### WIN-20261217-11 · ZIP-Übergabe mit zu langem virtuellen Dateinamen

Die native Windows-Shell übernahm im v157-Test bei 260 UTF-16-Einheiten einen leeren Ordner, kopierte aber vor Ablauf der Prüffrist keine Datei. V158 stoppt den Wechsel zum Pfadangebot, wenn ein exakter verschachtelter Name nicht in den virtuellen Dateideskriptor passt. In der entpackten v158-EXE gelang die tatsächliche Ziehgeste aus dem ZIP zu einem separaten Windows-Explorer-Fenster für Einzeldatei, Ordner und Mehrfachauswahl. Führende Leerzeichen, Unicode, leere Ordner und SHA-256 stimmten. Im zweiten OpenCommander-Bereich blieben dieselben Namen erhalten. Die Windows-Shell übernahm bei 259 UTF-16-Einheiten den vollständigen relativen Namen. Bei 260 Einheiten stoppte OpenCommander die Übergabe mit einem Hinweis, bevor im Explorer etwas entstand. Die sichtbare Ziehgeste im zweiten OpenCommander-Bereich entpackte denselben langen Namen bytegleich. CON.txt löste wie erwartet eine sichtbare Meldung aus. Beide Anwendungen wurden nach dem Test geschlossen. [Prüfbelege, Paket-SHA-256 und Screenshot](../evidence/windows-goal-local/windows-v158-explorer-and-archive-name-limit-7d237b52.json)

### WIN-20261217-12 · Vorübergehender Dropbox-Anmeldefehler wurde als Ordnerfehler angezeigt

Das entpackte v159-Paket meldete einen allgemeinen Ordner- und Berechtigungsfehler, als beim Erneuern des Dropbox-Zugangs HTTP 503 auftrat. rclone lieferte den OAuth-Code «temporarily_unavailable» in Anführungszeichen. OpenCommander entfernte den Code beim Bereinigen der Diagnose. V160 erkennt den begrenzten Satz der OAuth-Codes vor der Bereinigung und zeigt bei diesem Ausfall «Erneut laden». Der Nachtest prüfte Wiederholung, Neustart, unveränderte Kontobindung und die Anmeldeaufforderung bei abgewiesenem Erneuerungstoken. Der Dropbox-Dienst und die Zugangsdaten waren lokale Testdaten. [Paketnachtest](../evidence/windows-goal-local/cloud-05-v160-dropbox-transient-and-revoked-8dadbba5.json)

### WIN-20261217-13 · Kaltstart während eines Dropbox-Anmeldeausfalls

V160 wiederholte beim Kaltstart einen bereits abgewiesenen Zugang, nachdem dessen Erneuerung vorübergehend fehlgeschlagen war. Im 46-Sekunden-Prüffenster erschien kein «Erneut laden». V161 gibt den vorübergehenden Erneuerungsfehler an die Oberfläche zurück. Die Wiederholung beginnt dadurch eine neue Prüfung des Zugangs. Der Nachtest im unveränderten Windows-Paket verwendete einen privaten Testanbieter und bestätigte die erhaltene Kontobindung, die Dateiliste nach Wiederholung und Neustart und die Meldung bei einem endgültig abgelehnten Erneuerungstoken. [Paketnachtest](../evidence/windows-goal-local/cloud-05-v161-dropbox-cold-start-f8dead0d.json)

### WIN-20261217-14 · Dropbox-Richtlinienablehnung wirkte wie unklarer Freigabeausgang

V161 warnte bei zwei strukturierten Dropbox-Konflikten, dass möglicherweise bereits ein Link aktiv ist. Die Antworten beschrieben eine klare Zugriffs- oder Einstellungsablehnung. V162 zeigt dafür den Hinweis auf Kontorichtlinie und Berechtigungen. Im nativen Test blieben Kopieren und Öffnen deaktiviert. Ein unklarer Konflikt behielt die bisherige Warnung. Beide Sprachvarianten wurden mit eigenen Testdaten über einen lokalen HTTPS-Anbieter geprüft. [Paketnachtest](../evidence/windows-goal-local/cloud-09-v162-dropbox-sharing-policy-02cc8061.json)

### WIN-20261217-15 · Ausstehender Abbruch bei verlorenem WebDAV-Ziel

Windows v162 hielt einen Upload nach dem Verbindungsverlust an. Beim Abbruch blieb WinError 53 sichtbar und der gespeicherte Auftrag erhielt keinen Bereinigungsstatus. V163 speichert diesen Status, wenn der native WebDAV-Netzwerkpfad bei der Bereinigung wegfällt. Der Nachtest prüfte den Neustart bei getrenntem Ziel, dieselbe Auftrags-ID, die Wiederverbindung und die SHA-256 der unveränderten Dateien. [Fehler und Paketnachtest](../evidence/windows-goal-local/rec-11-windows-v163-native-webdav-offline-cancel-fe9f5a75.json)

### WIN-20261217-16 · Erster Wiederholungsversuch bei der WebDAV-Quellbereinigung

Im nativen v163-Test blieb das verifizierte NTFS-Ziel erhalten, nachdem der eigene WebDAV-Testserver das Löschen der Quellsicherung mit HTTP 503 abgewiesen hatte. Beim ersten Fortsetzen nach einem App-Neustart meldete Windows WinError 145. Der Server erhielt keinen zweiten Löschversuch. Der Wiederholungslauf wartete 28 Sekunden, bestätigte den Zugriff auf die Quellsicherung über den nativen Pfad und schloss denselben Auftrag über «Resume» ab. Windows meldete dabei keine bestehende Zuordnung, die der Helfer hätte trennen können. Der zuerst blockierte Auftrag wurde nach Neustart des eigenen Testservers mit derselben ID ebenfalls abgeschlossen. Die Ursache des frühen Fehlers bleibt offen. [Prüfbeleg](../evidence/windows-goal-local/rec-10-windows-v163-native-webdav-move-cleanup-fe9f5a75.json)

**Nachtest v164.** Windows v164 wiederholt nach WinError 145 eine bereits begonnene native WebDAV-Quellbereinigung in begrenzten Abständen. Vor dem erneuten Löschen prüft die App die verifizierte Zielkopie erneut. Fremde Einträge werden nicht bereinigt. Im entpackten Paket wurde die Testverbindung nach dem ersten HTTP 503 wieder freigegeben. Nach dem App-Neustart schloss ein einzelner Klick auf «Resume» denselben Auftrag nach 34,47 Sekunden ab. Das Ziel und die Kontrolldateien stimmten per SHA-256. Die eigene Quellsicherung wurde entfernt. Die gezielten Tests bestätigten ausserdem, dass ein geändertes Ziel die erneute Quellbereinigung blockiert. [Paketnachtest](../evidence/windows-goal-local/rec-10-windows-v164-webdav-first-resume-ab164fdc.json)

### WIN-20261217-17 · Gepufferte WebDAV-Daten wurden als Übertragungsfortschritt angezeigt

Windows v163 zeigte nach einer unterbrochenen Dateiübertragung 99 Prozent und die volle Bytezahl, obwohl nur ein Teil der Datei auf dem Testserver vorlag. Der Zähler mass die vom Windows-Dateizugriff angenommenen Daten. Im entpackten v165-Paket blieb bei einem nativen WebDAV-Upload der Serverfortschritt als unbekannt gekennzeichnet, während der Windows-Client noch Daten puffern konnte. Die Details zeigten separat, wie viele Bytes die App an Windows übergeben hatte. Nach Verbindungsverlust, Abbruch und App-Neustart blieb die ausstehende Bereinigung sichtbar. Nach Wiederverbindung wurde nur der Zwischenstand entfernt. Ein neuer Auftrag zeigte nach bestätigtem Abschluss 100 Prozent. Die Datei auf dem Testserver stimmte per SHA-256. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/job-01-rec-11-windows-v165-webdav-progress-b39af9ff.json)

### WIN-20261217-18 · WebDAV-Fortschritt hinter einem zugeordneten Laufwerksbuchstaben

V165 zeigte bei einem nativen Windows-WebDAV-Laufwerk 99 Prozent, während der Testserver erst rund 4,4 von 16 MiB enthielt. Die Anzeige blieb nach App-Neustart ohne Laufwerkszuordnung bestehen. V166 erkennt WebDAV am gespeicherten UNC-Ziel des Auftrags. Die gewöhnliche SMB-Zuordnung behält ihre bisherige Anzeige. Die entpackte v167 erkannte den ursprünglichen WebDAV-Zielpfad auch hinter dem temporären Laufwerksbuchstaben und zeigte den Serverfortschritt vor dem Ausfall und nach dem Neustart als unbekannt. Der erste Fortsetzungsversuch ohne Zuordnung liess denselben Auftrag wartend gespeichert. Nach dem erneuten Einbinden derselben Freigabe wurde derselbe Auftrag abgeschlossen. Die Ziel-SHA-256 stimmte, und die Prozentanzeige zeigte 100 Prozent. V167 schloss auch den in v166 bei der Datenstromprüfung angehaltenen Auftrag mit unveränderter Auftrags-ID und SHA-256 ab. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/job-01-rec-08-windows-v167-mapped-webdav-resume-d6556710.json)

### WIN-20261217-19 · Datenstromprüfung blockierte die Veröffentlichung auf einem zugeordneten WebDAV-Laufwerk

V166 hatte die Datei nach Wiederverbindung vollständig übertragen und erneut gelesen. Die Prüfung benannter Windows-Datenströme meldete auf dem Laufwerksbuchstaben WinError 1450, auch wenn Windows keine solchen Datenströme für das Volume meldete. V167 prüft diese Volumeneigenschaft auch bei einer WebDAV-Zuordnung und bestätigt danach erneut die unveränderte Zuordnung. Fehler bei einem SMB-Pfad, einem Volume mit benannten Datenströmen oder einer inzwischen getrennten Zuordnung bleiben sichtbar. Das entpackte Paket bestand den Neu- und den Nachlauf des in v166 gespeicherten Auftrags. [Prüfbeleg](../evidence/windows-goal-local/job-01-rec-08-windows-v167-mapped-webdav-resume-d6556710.json)

### WIN-20261217-20 · Zuordnung eines WebDAV-Unterordners blockierte den Kopierauftrag

V167 behandelte eine Windows-Laufwerkszuordnung auf einen WebDAV-Unterordner beim Kopieren wie SMB und blockierte mit «SMB meldet keine Dateiidentität». V168 erkennt den Protokolltyp am Wurzelanteil des UNC-Pfads. Die SMB-Prüfung bleibt für eine normale Freigabe mit einem Unterordner namens DavWWWRoot aktiv. V168 erkennt einen nativen Windows-WebDAV-Laufwerksbuchstaben, der direkt auf einen Unterordner zeigt. Im entpackten Paket blieb derselbe Auftrag nach Ausfall des lokalen Testservers und App-Neustart gespeichert. Die Wiederaufnahme ohne Zuordnung wartete. Nach Wiederverbindung wurde derselbe Auftrag abgeschlossen und die Zieldatei per SHA-256 bestätigt. Die Kontrolldatei ausserhalb des eingebundenen Unterordners blieb unverändert. Der zuvor in v167 blockierte Testauftrag wurde abgebrochen, sein privater Zwischenstand entfernt und die Kopie neu gestartet. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/job-01-rec-08-windows-v168-scoped-webdav-7fdc5dbe.json)

### WIN-20261217-21 · Alte WebDAV-Reservierung blockierte nach dem Schreiben

V168 schrieb beim Fortsetzen eines aus v167 übernommenen WebDAV-Auftrags die Zieldatei, blieb danach aber mit WinError 145 an der alten, unbestätigten Reservierung hängen. V169 hält einen noch unveröffentlichten Altauftrag vor dem Schreiben an und erklärt, wie er abgebrochen und mit den fehlenden Elementen neu gestartet wird. Erst nach ausdrücklichem Abbrechen wurde der Zwischenordner entfernt. Der neue Auftrag stimmte per SHA-256. War die Zieldatei bereits in v168 geschrieben, benennt v169 diesen Zustand und lässt Datei und Zwischenordner zur Prüfung erhalten. Bei einem in v169 neu begonnenen Auftrag gelang die Wiederaufnahme nach Ausfall mit derselben Auftrags-ID und korrekter Ziel-SHA-256. [Reproduktion und Paketnachtest](../evidence/windows-goal-local/job-01-rec-08-v169-legacy-webdav-reservation-36856e59.json)

### WIN-20261217-22 · WebDAV-Ersetzen bei abweichender Gross-/Kleinschreibung

V169 blockierte beim Ersetzen auf einem zugeordneten Windows-WebDAV-Unterordner mit WinError 183, wenn sich die Dateinamen nur in der Gross-/Kleinschreibung unterschieden. Der ursprüngliche Zielinhalt und die neue Kopie waren im Zwischenordner per SHA-256 nachweisbar. Bei identischer Schreibweise bestand die Kontrollprobe. V170 verwendete die tatsächliche Schreibweise des Zieleintrags. «Beide behalten» schrieb eine getrennte Kopie und Rückgängig entfernte nur diese. «Ersetzen» erhielt die Zielschreibweise. Nach regulärem App-Neustart stellte Rückgängig den ursprünglichen Namen und Inhalt wieder her. Beide Inhalte und die Kontrolldateien stimmten per SHA-256. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/file-07-trash-05-v170-webdav-replace-spelling-c1190420.json)

### WIN-20261217-23 · Gepufferte WinFsp-Bytes nach Verlust des Zielmediums

Im entpackten v170-Paket zeigte die pausierte Karte 17 Prozent und 17 von 96 MiB, obwohl auf dem NTFS-Backing einer eigenen WinFsp-Einbindung erst rund 2,78 MiB lagen. Die Anzeige blieb nach App-Neustart ohne Ziel bestehen. V171 kennzeichnet den Zielfortschritt in diesem Zustand als unbestätigt und zeigt die an Windows übergebene Bytezahl in den Details. Der 96-MiB-Auftrag blieb ohne Enddatei am Ziel gespeichert. Nach erneuter Einbindung schloss dieselbe ID mit genau einem Beleg, 100 Prozent und korrekter SHA-256 ab. WinFsp schrieb die angebrochene Datei beim Fortsetzen neu. Rückgängig nach App-Neustart entfernte nur die neue Kopie. Quelle und Kontrolldatei blieben unverändert. [Reproduktion und Nachtest](../evidence/windows-goal-local/device-03-v171-winfsp-reconnect-progress-83ec0480.json)

### WIN-20261217-24 · Fokussierte Werkzeugleistenaktion nach Verkleinern ausserhalb der Ansicht

In v171 blieb «Versteckte Dateien» nach dem erneuten Verkleinern fokussiert, lag aber rechts ausserhalb der sichtbaren Werkzeugleiste. Die Leertaste löste die unsichtbare Aktion aus. V172 scrollt beim Verkleinern zur fokussierten Schaltfläche. Der sichtbare Fokus blieb im entpackten Paket auf Deutsch im dunklen Design bei 150 Prozent und auf Englisch im hellen Design bei 100 Prozent Qt-Prozessskalierung erhalten. Tab, Aktivierung mit der Leertaste und die gespeicherte Einstellung nach App-Neustart wurden geprüft. Die Testdateien stimmten per SHA-256. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/prop-06-07-v172-toolbar-focus-after-resize-620bd9c5.json)

### WIN-20261217-25 · Orte-Leiste blendete fokussierten Favoriten beim Verkleinern aus

In v172 lag ein per Tab fokussierter Favorit nach dem Verkleinern ausserhalb der sichtbaren Orte-Leiste. Die Leertaste öffnete den Ort trotzdem. In v173 scrollt dieselbe Leiste beim Verkleinern zum fokussierten Favoriten. Im entpackten Paket bestand der Ablauf auf Deutsch im dunklen Design bei 150 Prozent und auf Englisch im hellen Design bei 100 Prozent Qt-Prozessskalierung. Die Leertaste öffnete den gewählten Testordner im aktiven Dateibereich. Der zweite Bereich, die Favoritenreihenfolge und die Prüfsummen der Testdateien blieben unverändert. Die Tastaturprobe an der Werkzeugleiste bestand ebenfalls. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/place-01-prop-06-07-v173-places-resize-focus-911ed389.json)

### WIN-20261217-26 · Lange Dateinamen in der Bestätigung für den Anbieter-Papierkorb

V173 kürzte den langen Dateinamen in der Bestätigung zum Anbieter-Papierkorb so, dass sein Mittelteil nicht überprüfbar war. V174 stellt vollständige Namen bei Bedarf in den Details bereit. In der entpackten Windows-EXE zeigte der aufgeklappte Dialog den ganzen Namen. Im isolierten OneDrive-Testdienst erzeugten Abbrechen und die Bestätigung nach einer Änderung der Dateiversion keinen Löschaufruf. Eine erneute Auswahl und Bestätigung der aktuellen Version verschob genau diese Datei in den Testpapierkorb. Die unabhängige Wiederherstellung ergab dieselbe SHA-256. Die lokale Kontrolldatei blieb unverändert, und es entstanden weder Inhaltsdownload noch lokaler Wiederherstellungsordner. [Fehlerbeleg und Nachtest](../evidence/windows-goal-local/trash-01-03-v174-full-names-onedrive-stale-confirmation-dd416560.json)

### WIN-20261217-27 · OneDrive-Papierkorb überschritt die bestätigte Dateiversion

Im entpackten Windows-Paket v174 verschob die OneDrive-Papierkorbaktion die nach Öffnen des Dialogs geänderten Bytes, obwohl die Objekt-ID, Grösse und angezeigte Änderungszeit gleich geblieben waren. V175 liest die OneDrive-Objektversion im Hintergrund, bevor die Bestätigung verfügbar ist. Im lokalen Testdienst erkannte sie beim Bestätigen die geänderte ETag und liess den Bestand ohne Löschaufruf und ohne Historieneintrag erhalten. Eine neue Bestätigung verschob die aktualisierte Datei mit der passenden ETag in den Testpapierkorb. Wiederherstellung und SHA-256 stimmten. Es gab keinen Inhaltsabruf und keinen lokalen Wiederherstellungsordner. [Reproduktion und Paketnachtest](../evidence/windows-goal-local/trash-01-03-v175-onedrive-confirmed-version-4d121647.json)

### WIN-20261217-28 · Laufwerksname im Ordnerbaum

Im englischen v175 zeigten beide Ordnerbäume «Lokaler Datenträger (C:)». Die entpackte v176 zeigte «Local Disk (C:)» bei 100 Prozent und «Lokaler Datenträger (C:)» bei 150 Prozent auf beiden Seiten. Der Qt-Nachtest prüfte den direkten Sprachwechsel und die unveränderte Qt-Anzeige für benannte Volumes. [Paketnachtest](../evidence/windows-goal-local/prop-04-v176-windows-tree-drive-language-729ca9bd.json)

### WIN-20261217-29 · Bildlauf bei einem verschobenen Drag-Ziel

Vor der Korrektur begann der Bildlauf beim Verschieben der Ansicht unter dem gehaltenen Zeiger in einer Prüffolge nicht. In der Gegenprobe scrollte die Liste weiter, obwohl der Zeiger ausserhalb lag. V177 berechnet die lokale Zeigerposition bei jedem Bildlaufschritt aus der Bildschirmposition. Beide Varianten und der bestehende Randbildlauf bestanden bei 100 und 150 Prozent Qt-Skalierung mit Modulen, deren Code mit der entpackten EXE abgeglichen wurde. Die Prüffolgen hinterliessen keine Aufträge oder Historieneinträge. Im echten Windows-Explorer wurde eine eigene Datei bei gedrückter Maustaste über OpenCommander gehalten. Beim Verschieben des Fensters um 34 Bildpunkte blieb der Mauszeiger stehen und die Dateiliste scrollte. Eine zweite Geste klappte den Zielordner im Baum auf. Nach Escape blieben alle Testdateien per SHA-256 unverändert und beide Testfenster schlossen. Datei, Ordner inklusive leerem Unterordner und Mehrfachauswahl waren in beiden Richtungen mit passender SHA-256 nachweisbar. Die Diagnose bestätigte, dass der frühere Prüfcode beim letzten Drop unterhalb der geschrumpften Dateiliste losliess. Die Liste hatte beide Dateien beim Überfahren angenommen und erhielt dort kein Drop-Ereignis. Mit neu ermittelter freier Zielfläche bestanden alle sechs Kopiergesten in einer Folge am unveränderten Paket v177. Strg+Z entfernte danach die drei eingehenden Kopien einzeln aus dem Ziel. Quellen, aufbewahrte Kopien und Kontrolldatei stimmten per SHA-256. [Prüfbelege](../evidence/windows-goal-local/file-03-v177-drag-hover-coordinate-layout-501ab8e5.json)

### WIN-20261217-30 · Dropbox-Papierkorb überschritt die bestätigte Dateirevision

Im entpackten Windows-Paket v177 wurde im lokalen Dropbox-Testdienst die nach Öffnen des Dialogs geänderte Datei verschoben. ID, Grösse und Änderungszeit blieben gleich. V178 liest die Dropbox-Revision vor der Bestätigung und bindet die Papierkorbaktion daran. Die alte Revision wurde mit HTTP 409 abgewiesen. Die geänderten Bytes blieben erhalten und die Historie blieb leer. Nach einer neuen Bestätigung akzeptierte der Testdienst die aktuelle Revision mit HTTP 200. Die Wiederherstellung im Testdienst lieferte dieselbe SHA-256. Lokale Kontrolldateien blieben unverändert. [Reproduktion und Paketnachtest](../evidence/windows-goal-local/trash-01-03-v178-dropbox-confirmed-revision-ed42da5c.json)

### v178 · Prüfkorrektur beim Ziehen in einen Ordner

Im ersten Qt-Offscreen-Test prüften Kopieren und Verschieben die bereits ausgeblendete Ziehvorschau, bevor Qt das Objekt aus der Warteschlange gelöscht hatte. Der Test prüft jetzt das sofortige Ausblenden und separat das Löschen des Objekts im nächsten Ereignisschritt. 13 Offscreen-Nachtests bestanden. Die 11 zusätzlichen nativen Tests mit Modulen aus der entpackten v178-EXE bestanden bereits vor der Testkorrektur. Produktpaket ed42da5c, Testkorrektur 6884cf04. [JUnit-Nachweise und Prüfsummen](../evidence/windows-goal-local/file-03-v178-drag-preview-test-lifecycle-ed42da5c.json)

### v181 · Fusszeile bei erforderlicher OneDrive-Kontobestätigung

Im entpackten Windows-Paket öffneten Startpfad und gespeicherter Ort denselben OneDrive-Stamm. Beide Dateibereiche teilten eine angehaltene Graph-Listenanfrage. Nach dem Wechsel links zu NTFS erschien die verspätete Liste nur rechts. Beim Wechsel zwischen zwei isolierten Testkonten mit derselben Stammordner-ID verwarf die App das verspätete Ergebnis aus dem alten Konto. V180 zeigte dabei in der Fusszeile weiterhin «Verbunden». V181 fordert dort die Bestätigung der Kontobindung. Erst danach erschien die Datei aus dem neuen Testkonto. Die Authentifizierung und Graph-Anfragen liefen gegen einen lokalen Testdienst. Die separate Navigation über eine OneDrive-Objekt-ID bleibt offen. [Prüfbeleg mit Vorher-nachher-Aufnahmen](../evidence/windows-goal-local/reg-xp-089-v181-onedrive-binding-status-0e93fb11.json)

### WIN-20261218-01 · OneDrive-Papierkorbbestätigung bei persönlicher Laufwerks-ID

In der installierten v186 blieb die Bestätigung für eine eigene OneDrive-Datei gesperrt. rclone und Microsoft Graph schrieben dieselbe 16-stellige persönliche Laufwerks-ID in unterschiedlicher Gross- und Kleinschreibung. v187 akzeptiert diese beiden Schreibweisen. Unterschiedliche Laufwerke und abweichende undurchsichtige IDs werden weiterhin abgewiesen. Die unveränderte Objekt-ID und der Versionsabgleich bleiben verpflichtend. In 72 gezielten Regressionstests und im Live-Nachtest mit der entpackten Windows-EXE bestanden die Korrektur und die Wiederherstellung. [Reproduktion](../evidence/windows-goal-local/windows-v186-onedrive-personal-cid-trash-reproduction.json) [Paketnachtest](../evidence/windows-goal-local/windows-v187-onedrive-personal-cid-trash-and-restore.json)

### WIN-20261218-02 · Zugriffsfehler in der Sprache der App

Cloud- und Dateisystemfehler können den Windows-Systemtext in der Systemsprache enthalten. Im englischen v186-Transferdialog stand beim verweigerten NTFS-Zugriff nur der deutsche Systemtext. Das Korrekturpaket erklärt die nötigen Dateirechte in der Sprache der App. Der Windows-Fehlercode und Systemtext stehen weiterhin in den Details. Nachtests in Deutsch und Englisch bestanden in der entpackten EXE. Der separate Platzmangeltest auf dem 12-MiB-Volume bestätigte erneut Fortsetzen und Rückgängig mit SHA-256. [Paketnachtest](../evidence/windows-goal-local/file-11-v186-v188-native-enospc-and-acl.json)

### WIN-20261218-03 · OneDrive-Freigabe bei persönlicher Laufwerks-ID

V193 blockierte eine echte OneDrive-Freigabe, weil rclone und die gespeicherte Verbindung dieselbe persönliche Laufwerks-ID unterschiedlich schrieben. Commit 82e20ec4 verwendet den bestehenden Vergleich für persönliche CIDs. Andere Laufwerke und abweichende opaque IDs werden weiterhin zurückgewiesen. Die entpackte v194-EXE erstellte den anonymen Leselink nach Bestätigung. Ein isolierter Edge bestätigte die Datei-SHA-256. Microsoft Graph bestätigte die ursprünglichen Berechtigungen nach Widerruf. Ein neuer abgemeldeter Edge erhielt keine Dateibytes mehr. Die OneDrive-Download-API antwortete mit HTTP 404. 74 gezielte Windows-Tests bestanden. [Prüfbeleg](../evidence/windows-goal-local/cloud-09-v194-live-onedrive-personal-cid-share-and-revoke.json)

### WIN-20261219-01 · Abgelaufene iCloud-Sitzung beim Windows-Kaltstart

V194 meldete bei einem fehlgeschlagenen iCloud-Mount nur einen allgemeinen Fehler. V195 prüft in diesem Fall die gespeicherte iCloud-Sitzung mit dem mitgelieferten Helfer. Apple liefert den Ablaufgrund als JSON im Fehlertext. Die App übernimmt daraus nur die bekannte Kennung und zeigt die Reparaturaktion im wiederhergestellten Dateibereich. Der Live-Nachtest mit gespeicherten iCloud-Dienstadressen im entpackten Paket und 115 gezielte Tests bestanden. [Testbeleg](../evidence/windows-goal-local/auth-06-v195-native-cold-icloud-expired-session.json)

V196 erweitert die Prüfung auf einen leeren Cache für iCloud-Dienstadressen. Der Helfer gibt die Apple-Sitzungsablehnung zurück, sobald die Prüfung ohne gespeichertes Passwort läuft. Der entpackte Windows-Build zeigte beim Kaltstart die Reparaturaktion. 117 gezielte Tests bestanden. [Nachtest](../evidence/windows-goal-local/auth-06-v196-native-live-icloud-empty-endpoint-cache.json)
