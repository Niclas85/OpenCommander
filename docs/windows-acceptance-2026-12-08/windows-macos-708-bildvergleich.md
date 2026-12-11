# Windows-Abgleich mit macOS Build 708

Windows-Basis `b70467e`, macOS-Verhalten `95c069a`, Bildreferenz `780b6e6`. Die fünf Mac-PNGs wurden auf dem Windows-Rechner direkt geöffnet. Die Hauptfensteraufnahme zeigt Build 542 und der iCloud-Dialog Build 656. Für spätere Funktionen gilt die Build-708-Übergabe. [Mac-Bildübersicht](https://github.com/Niclas85/OpenCommander/tree/codex/windows-macos-ui-reference/docs/macos-ui-reference)

Die vorhandenen Windows-Korrekturen und Prüfunterlagen blieben erhalten. Der Arbeitszweig `codex/windows-macos-708` enthält beide Windows-Übergabecommits und die gesicherten lokalen Änderungen. Die frühere Arbeitskopie wurde in `94c95faa293bc06cce8cabc5a8363432c3242540` gesichert.

## Bildvergleich

Die Windows-Aufnahmen stammen aus der vollständig entpackten EXE. Beide Ansichten verwenden für den Suchvergleich eigene Ordner `Left` und `Right` mit den sichtbaren Referenznamen `Favorite A`, `Favorite B`, `Alpha.txt` und `Second.txt`. Die Pfade, Inhalte und Datenträger sind Windows-Testdaten. Die Skalierung wurde pro Qt-Prozess gesetzt, ohne die globale Windows-Anzeige zu ändern.

| Ansicht | Anpassung und verbleibender Unterschied | Windows-Aufnahme |
| --- | --- | --- |
| Hauptfenster | Reihenfolge und Farbgruppen entsprechen der Referenz. Hilfe, Orteinstellungen, Übertragungen und Verbindungen stehen oben. Der Baum und die Dateiliste sind bezeichnet. Die Bereiche behalten eigene Ordner-Tabs. Laufwerksnamen, Fensterschaltflächen und Symbole des Windows-Dateisystems kommen von Windows. | [Hell](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/main-en-light-1.png), [Dunkel bei 150 %](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/main-de-dark-1.5.png) |
| Orte | Eigene Leiste mit separater horizontaler Scrollspur. Windows zeigt Laufwerksbuchstaben, UNC-Freigaben und vorhandene Provider-Mounts. | [Orte](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/locations-en-light-1.5-small.png) |
| Verbindungen | Direkt erreichbar. Die Windows-Ansicht zeigt Laufwerke, Server und Cloud-Orte im eigenen Fenster. | [Verbindungen](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/connections-de-light-1.png) |
| Suche | Suchpfad und Dateimuster stehen nebeneinander im Formular. Gross-/Kleinschreibung ist anfänglich aus. Treffer enthalten den vollständigen Pfad. Windows verwendet einen eigenen Dialog mit Ergebnisliste. | [Hell](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/search-en-light-1.png), [Dunkel](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/search-de-dark-1.5.png), [Treffer](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/search-results-de-dark-1.png) |
| iCloud | Nächster Schritt, Abbruch und der Unterschied zwischen Webanmeldung und App-Verbindung sind im Windows-Dialog sichtbar. Die Aufnahme zeigt den Einstieg ohne Kontoangaben. | [iCloud](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/icloud-de-light-1.png) |
| Übertragungen | Gemeinsame Auslastung mit 1–4 und Statusfilter. Nach dem Entfernen abgeschlossener Karten richtet sich die Seitennavigation nach der verbleibenden Trefferzahl. | [Übertragungen](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/transfers-de-dark-1.5.png) |
| Historie | Aktion, Ziel und Zeitpunkt stehen auf der Karte. Rückgängig bleibt für unterstützte Vorgänge verfügbar. Anbieter-Papierkorb-Einträge verweisen zur Wiederherstellung auf den Anbieter. Windows kann die Historie andocken oder als eigenes Fenster öffnen. | [Historie](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/history-en-light-1.png) |
| Hilfe | Windows-Kürzel und Links zum Handbuch im eigenen Dialog. | [Hilfe](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/help-de-dark-1.png) |

Die 19 Ansichten stammen aus dem vollständig entpackten Prüf-ZIP von `d400052`. Die Übersicht enthält Sprache, Modus, Abmessung und SHA-256 jeder Aufnahme. [Aufnahmen und Prüfsummen](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/captures.json)

Im aktuellen Windows-Hauptfenster richtet sich die Datumsspalte nach der Breite der Dateiliste. Bei breitem Ordnerbaum und schmaler Dateiliste priorisiert die Ansicht den Namen, die Grösse und den Typ. Die Mac-Referenz zeigt das Datum bei ihrer gezeigten Baum- und Fensterbreite. [Windows-Hauptfenster](../../build/qa-cloud-archive-refresh-d8c2062/windows-screenshots/main-en-light-1.png)

## Abnahme und offene Varianten

Die Fallmatrix hat 158 Zeilen. Sie dokumentiert 127 bestandene und 31 blockierte Fälle aus den jeweils angegebenen Windows-Paketen. Der zuvor fehlgeschlagene FTP-Rückgängig-Nachtest ist mit der Korrektur nachgeprüft. Die zusätzlich betroffenen Varianten aus Build 708 und ihre aktuellen Nachweise werden getrennt erfasst.

| Prüfumfang | Bestanden | Fehlgeschlagen | Blockiert | Teilbelegt | Nicht geprüft | Nicht zutreffend |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 158 Windows-Abnahmefälle | 127 | 0 | 31 | 0 | 0 | 0 |
| 300 historische Mac-Regressionen unter Windows | 26 | 0 | 11 | 8 | 255 | 0 |
| 14 Build-708-Varianten | 1 | 0 | 2 | 11 | 0 | 0 |

- Google Drive, Dropbox und OneDrive lieferten im Freigabetest die richtige synthetische Datei im abgemeldeten Edge. Die Anbieterfreigaben wurden einzeln entfernt. Ein Test mit einer Organisationsrichtlinie, die öffentliche Freigaben verbietet, steht aus. [CLOUD-09](../evidence/windows-goal-local/cloud-09-native-anonymous-browser-and-provider-revoke-20261211.json)
- Der vorige Windows-Regressionslauf zum Layoutstand `1ff9d5b` ergab 724 bestanden, 4 fehlgeschlagen und 8 übersprungen. Das kleine Fenster erhielt eine scrollbare Werkzeugleiste und eine begrenzte Transferüberschrift. Die Tests der Ziehvorschau berücksichtigen die Begrenzung am Fensterrand. Der Videotest bestand im gezielten Nachlauf. Der anschliessende gezielte Lauf ergab 9 bestanden. [Gesamtlauf](../../build/qa-macos-708-layout-20261211/windows-regression.xml) · [Gezielter Nachlauf](../../build/windows-708-offscreen-failures-recheck.xml)
- Für physischen Medienwechsel fehlen zwei gesunde, entbehrliche Datenträger und Bedienung am Rechner. Für den echten Widerruf einer OneDrive-Anmeldung und die erneute Freigabe fehlt ein dedizierter, separat widerrufbarer Testzugang. Für pCloud-WebDAV fehlt die separate Zugangsdatenprüfung gegen den europäischen HTTPS-Endpunkt.
- Die Windows-Computersteuerung kann einen Zieh-Endpunkt ausserhalb des Quellfensters nicht auslösen. Für die aktuelle EXE stehen deshalb echte Explorer-Ziehgesten in beiden Richtungen aus. Die internen Gesten sind davon getrennt geprüft. [Explorer-Protokoll](windows-explorer-smb-nachtest.md)

[158 Windows-Fälle](windows-acceptance-cases.csv) · [300 historische Regressionen](windows-mac-regressions-nachtest.csv)

## Prüfläufe mit c99c270

[Übersicht der Build-708-Varianten](windows-build-708-varianten.csv) · [Paket- und Laufzeitbelege](../evidence/windows-goal-local/windows-macos-708-release-candidate-20261211.json)

- Die entpackte EXE zeigte den isolierten OneDrive-Ort und die Datei nach regulärem Beenden und erneutem Start ohne Anmeldedialog. Die Originalkonfiguration blieb unverändert und die Testdatei wurde entfernt.
- Google Drive bestätigte den Papierkorbzustand anhand der Objekt-IDs für Datei, nichtleeren Ordner und Google-Dokument. Die Kontroll-Datei blieb erreichbar. Die Wiederherstellung erfolgte beim Anbieter. Der Inhalt und der Google-Dokumenttyp blieben erhalten. Der Lauf verwendete den mit dem Paket abgeglichenen Qt-Code.
- Lokales HTTPS-WebDAV lehnte das nicht vertrauenswürdige Zertifikat und das falsche Passwort getrennt ab. Der gültige Zugang öffnete den Bereich. Unicode-Upload und -Download stimmten überein. Der Test änderte den Windows-Zertifikatsspeicher nicht. Der Lauf verwendete den mit dem Paket abgeglichenen Qt-Code.
- Drei lokale NTFS-Kopien und zwei HTTPS-WebDAV-Kopien nutzten dieselbe Warteschlange. Beim Senken auf 2 liefen alle begonnenen Vorgänge weiter. Der fünfte begann erst bei freiem Platz. Alle fünf Zielprüfsummen stimmten und die gespeicherte Grenze wurde erneut geladen. Der Lauf verwendete abgeglichenen Windows-Paketcode. [Einzelbeleg](../evidence/windows-goal-local/windows-708-mixed-queue-c99c270.json)
- Im historischen Regressionsregister stehen 269 Fälle zur individuellen Prüfung aus. 10 haben dokumentierte offene Voraussetzungen, zwei Fälle sind teilbelegt, ein Fall ist fehlgeschlagen und achtzehn Einzelergebnisse sind vollständig dokumentiert. Frühere Verweise auf einen gesperrten Desktop wurden als historische Vorläufe gekennzeichnet.

## Automatisierter Vorlauf mit c99c270

- Der automatisierte Windows-Nachlauf für `c99c270` ergab 730 bestanden, 0 fehlgeschlagen und 8 übersprungen. Paketstart, Qt-Kopiervorgang, Bildanzeige, Download und TLS sind im gepackten Selbsttest belegt. [JUnit-Bericht](../../build/qa-macos-708-delivery-20261211/windows-regression.xml)
- REG-XP-022 ist in zwei Profilen nachgestellt. Neuer und vorbereiteter Auftrag zeigten bei entzogenen NTFS-Leserechten den Zugriffsfehler. Nach Wiederherstellung der Rechte schlossen dieselben Aufträge mit identischen SHA-256-Werten ab. [Einzelbeleg](../evidence/windows-goal-local/reg-xp-022-read-denial-and-resumption-c99c270.json)
- Das lokale x64-Prüf-ZIP aus `c99c270` hat SHA-256 `cb3ce1b4683a8ebecc38cd881aab40ca5e8b556156f889440fe9b8ec84b44956`. [ZIP](../../build/qa-macos-708-delivery-20261211/windows/artifacts/OpenCommander-windows-x64.zip)

## Windows-Nachtest nach der OneDrive-Korrektur

OpenCommander 0.3.25rc13 x64 aus Produktcommit `cd994f8`. Der gespeicherte OneDrive-Unterordner wird bei der Objektprüfung ab dem Laufwerksstamm aufgelöst. In einem isolierten Profil bestätigte OneDrive die Wiederherstellung einer Datei und fünf nichtleerer Ordner. Alle wiederhergestellten Inhalte und die unberührte Kontroll-Datei stimmten per SHA-256. [Nachweis](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Dropbox bestätigte eine gelöschte Datei und einen nichtleeren Ordner im nativen Nachtest von `c99c270`. Die Wiederherstellung der Datei wurde per SHA-256 geprüft. Die Wiederherstellung des Ordners über die Dropbox-Website ist noch offen. [Nachweis](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Die aktuellen Nachtests dokumentieren Entf im Pfadfeld und in der Dateiliste, Rückgängig, das Entfernen einer Verknüpfung und einer Auftragskarte per Tastatur, 80 sichtbare Einträge pro Liste und die FTP-Mehrfachauswahl im geöffneten Kontextmenü. [Einzelbelege](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Alle 19 Ansichten wurden mit der entpackten EXE nach der Korrektur erneut aufgenommen. Bei 150 Prozent wurde der Qt-Prozess skaliert. [Windows-Bildübersicht](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/captures.json)

SHA-256 des aktuellen ZIP `2a113f8e4faf0369a5932588726fb2d67fadae533b9c3d5dcb60ee352df9fa79`. [Windows-x64-ZIP](../../build/qa-macos-708-onedrive-20261211/windows/artifacts/OpenCommander-windows-x64.zip)

Ein Live-Nachtest an der vorhandenen SMB-Freigabe belegt Kopieren, Verschieben und Rückgängig mit Datei und verschachteltem Ordner in beide Richtungen. Beim Fortsetzen wurde eine unveränderte Quellsicherung bereinigt. Eine veränderte Quellsicherung blieb erhalten und der Auftrag wurde blockiert. [SMB-Beleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Der lokale HTTPS-WebDAV-Test unterbrach nach erfolgreicher Zugangskontrolle den tatsächlichen Testserver beim Einbinden. Der Dialog blieb bedienbar und zeigte den fehlgeschlagenen Mount. Nach erneuter Verbindung stimmte die Unicode-Datei in beiden Richtungen. Der Test änderte den Windows-Zertifikatsspeicher nicht. [WebDAV-Beleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Dropbox → Google Drive bestand mit einem gezielt unterbrochenen HTTPS-Pfad für das Testprofil. Nach manuellem Pausieren und Fortsetzen blieben Auftragskennung und Quelle erhalten. Die Inhalte auf beiden Anbietern stimmten. Rückgängig entfernte die Google-Drive-Kopie. [Transferbeleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Bei iCloud Drive bestätigte der native Windows-Nachtest die Anbieteraktion an einer eigenen Datei und einem nichtleeren Ordner. Der unabhängige Listenabruf enthielt danach nur die unveränderte Kontroll-Datei. «Zuletzt gelöscht» und die Wiederherstellung bleiben separat offen. [iCloud-Beleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

Der registrierte externe pCloud-Ort war für die lesende Dateiprüfung erreichbar. Die separate Abfrage des Papierkorbs verlangte eine Anmeldung. Für pCloud-EU-WebDAV lag kein gespeicherter EU-Zugang im Testprofil vor. [Prüfbeleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json) · [pCloud-API](https://docs.pcloud.com/methods/trash/trash_list.html)

Der automatisierte Nachlauf mit der korrigierten Windows-Mount-Prüfung ergab 740 bestanden, 0 fehlgeschlagen und 8 übersprungen. Die zuvor fehlgeschlagene Prüfung benutzte den Linux-Stellvertreter für die Windows-Mount-Erkennung. Der Test prüft nun den nativen Windows-Zweig und wartet auf den korrekten Auftragszustand. [JUnit-Bericht](../../build/qa-macos-708-onedrive-20261211/windows-regression-retest.xml)

Der zunächst übersprungene Wechsel des rclone-Laufzeitpakets wurde separat nachgeholt. Der isolierte WinFsp-Test stellte einen zurückgestellten Upload von rclone 1.75.1 in der gepackten 1.75.2 bytegleich fertig. Das ältere Paket wurde vor der Ausführung per SHA-256 geprüft. [JUnit-Einzeltest](../../build/qa-macos-708-onedrive-20261211/rclone-compatibility.xml) · [Offizielle rclone-Version 1.75.1](https://downloads.rclone.org/v1.75.1/)

Ein separater Linux-Kontrolllauf in WSL2 ergab 79 bestanden, 0 fehlgeschlagen und 1 übersprungen. Der Lauf prüfte Papierkorb, Cloud-Dateiliste, Anmeldung und Serververbindungen des gemeinsamen Codes. [JUnit-Bericht](../../build/qa-macos-708-onedrive-20261211/linux-shared-code.xml)

Windows erkannte den exFAT-Datenträger E: mit dem Status «Full Repair Needed». Für einen erneuten physischen Wechseltest fehlen ein gesundes Testmedium und ein zweites entbehrliches Medium mit demselben Laufwerksbuchstaben. [Datenträgerbeleg](../evidence/windows-goal-local/windows-macos-708-onedrive-and-native-retests-cd994f8.json)

## Übertragungen und volles Ziel in der entpackten EXE

Die Windows-EXE zeigte bei 50 abgeschlossenen Aufträgen und einem manuell pausierten Auftrag die Seite 1/2. Alle 50 Zielinhalte und die 51 Quelldateien entsprachen ihren SHA-256-Werten. Beim geplanten Seitenwechsel überlagerte die Windows-Firewallabfrage für Rclone das Fenster. Der Seitenwechsel und das Aufräumen bleiben für diese EXE separat offen. [Nachweis](../evidence/windows-goal-local/windows-708-queue-pages-and-full-target-cd994f8.json)

REG-XP-016 wurde mit 11 MiB Testdaten im selben Paket nachgestellt. Nach einer vorbereiteten Pause mit 1 MiB bestätigte die EXE beim Wiederanlauf 6 MiB und meldete dann den vollen Datenträger. Nach Vergrössern des isolierten Testabbilds schloss der nächste EXE-Start denselben Auftrag ab. Ziel, Quelle und Kontroll-Datei wurden unabhängig geprüft. Ein Abbruch des ursprünglichen Prozesses in einer separaten Windows-VM und der Fortsetzen-Knopf nach ENOSPC sind weiterhin separat zu prüfen. [Nachweis](../evidence/windows-goal-local/windows-708-queue-pages-and-full-target-cd994f8.json)

REG-XP-027 bestand mit zwei isolierten Dropbox-Dateien und einer lokalen Kontroll-Datei. Die Eigenschaften gehörten zur angeklickten Datei und stimmten in Typ, Pfad, Grösse und Änderungszeit mit dem Anbieter überein. Der Lauf verwendete nativen Windows-Qt-Code mit geprüftem Gleichstand zur EXE. [Dropbox-Einzelbeleg](../evidence/windows-goal-local/reg-xp-027-dropbox-properties-cd994f8.json)

## Google-Drive-Verknüpfungen in der Windows-Grössenberechnung

Mit Produktcommit `cd994f8` zeigte der native Windows-Eigenschaftendialog 354 Byte, drei Dateien und drei Ordner. Der Inhalt am Ziel der Google-Drive-Verknüpfung floss mit 255 Byte in diese Summe ein. Der Nachtest mit `d400052` zeigte 99 Byte, zwei Dateien, zwei Ordner und keinen Fehler. Er las auch einen japanischen Ordnernamen exakt. [Vorher und Nachher](../evidence/windows-goal-local/reg-xp-028-google-drive-shortcuts-d400052.json)

Bei einer separaten fehlgeschlagenen Anbieterabfrage für einen Unterordner blieb die verfügbare Summe von 99 Byte sichtbar und der Dialog zeigte einen Zugriffsfehler. Die beiden Läufe verwendeten native Qt-Dialoge mit dem Code aus der entpackten EXE. [Vollständiges Resultat](../../build/qa-macos-708-drive-size-utf8-20261211/drive-properties-shortcuts-excluded.png) · [Teilresultat](../../build/qa-macos-708-drive-size-utf8-20261211/drive-properties-partial-listing.png)

Aktuelles Windows-x64-Prüf-ZIP aus `d400052` mit SHA-256 `27d9806da6870e58fc62f339bb6cd386845da603067192696bd6a39f87af785a`. [Paket](../../build/qa-macos-708-drive-size-utf8-20261211/windows/artifacts/OpenCommander-windows-x64.zip)

Die 19 Ansichten aus Deutsch und Englisch, Hell und Dunkel sowie 100 und 150 Prozent wurden mit der neu entpackten EXE erneut aufgenommen. [Bildübersicht des aktuellen Pakets](../../build/qa-macos-708-drive-size-utf8-20261211/windows-screenshots/captures.json)

REG-XP-101 bestand erneut im nativen Windows-Lauf. F5 startete den Dropbox-Download in den lokalen Zielordner. Nach dem kontrollierten Ausfall der echten HTTPS-Verbindung schloss derselbe Auftrag bytegenau ab. Die lokale Kontroll-Datei und genau ein Historieneintrag blieben erhalten. [Dropbox-Nachweis](../evidence/windows-goal-local/reg-xp-028-google-drive-shortcuts-d400052.json)

Gezielte Cloud- und Eigenschaftentests unter Windows ergaben 42 bestanden, 0 fehlgeschlagen und 0 übersprungen.

Windows-UI- und Cloud-Nachlauf mit dem ersten Korrekturcommit ergaben 256 bestanden, 0 fehlgeschlagen und 0 übersprungen.

Linux-Kontrolllauf in WSL2 ergaben 42 bestanden, 0 fehlgeschlagen und 0 übersprungen.

Automatisierter Windows-Gesamtlauf für d400052 ergaben 742 bestanden, 0 fehlgeschlagen und 8 übersprungen.

## Ordnergrösse beim erneuten Berechnen

Der Live-Nachtest mit Google Drive bestätigte den Unterschied zum Mac. Während eines zweiten Abrufs blieb in `d400052` die vorherige Summe von 555 Byte sichtbar. `c47cafd` zeigt währenddessen «Calculating folder size …», meldet das Zeitlimit und berechnet nach einer tatsächlich geänderten Datei 811 Byte. Die Qt-Dialoge verwendeten den Code der jeweiligen entpackten EXE. [Einzelbeleg](../evidence/windows-goal-local/reg-xp-074-windows-drive-recalculation-c47cafd.json)

[Laufende Berechnung](../../build/qa-macos-708-size-refresh-20261211/drive-size-recalculation-pending.png) · [Zeitlimit](../../build/qa-macos-708-size-refresh-20261211/drive-size-recalculation-timeout.png) · [Neues Ergebnis](../../build/qa-macos-708-size-refresh-20261211/drive-size-recalculation-recovered.png)

Windows-x64-Prüf-ZIP aus `c47cafd` mit SHA-256 `bb52bbf7ca0bd8650dbb52bda54744d7dc4820e8caf594a4f2561ec3bc72ccb7`. [Paket](../../build/qa-macos-708-size-refresh-20261211/windows/artifacts/OpenCommander-windows-x64.zip)

REG-XP-007 bestätigte bei echten Google-Drive-Daten und einem lokalen NTFS-Verweis jeweils 7 Byte. Der rekursive Abruf begann erst beim Klick auf «Ordnergrösse berechnen». Das Linkziel blieb ausserhalb der Summe. [Einzelbeleg](../evidence/windows-goal-local/reg-xp-074-windows-drive-recalculation-c47cafd.json)

19 Ansichten der neu entpackten Windows-EXE sind erneut erfasst. [Bildübersicht](../../build/qa-macos-708-size-refresh-20261211/windows-screenshots/captures.json)

REG-XP-100 wurde im Paketcode von c47cafd reproduziert. Ein Dateiname löst bei einem Verbindungsabbruch fälschlich eine Anmeldeaufforderung aus und die vorhandene Liste wird verworfen. Die eigenständige HTTP-401-Kontrolle meldet die Anmeldung erwartungsgemäss. [Fehlerbeleg](../evidence/windows-goal-local/reg-xp-100-windows-cloud-error-baseline-c47cafd.json)

Gezielte Tests ergaben 5 bestanden, 0 fehlgeschlagen und 0 übersprungen. [JUnit-Bericht](../../build/windows-drive-size-recalculation-targeted.xml)

Windows-UI- und Eigenschaftentests ergaben 223 bestanden, 0 fehlgeschlagen und 0 übersprungen. [JUnit-Bericht](../../build/windows-drive-size-recalculation-ui.xml)

## Dropbox-Fehlermeldungen und Wiederholung

REG-XP-100 ist mit dem Paketcode von `fa96067` nachgeprüft. Nach einem simulierten Verbindungsabbruch blieb die datierte Liste mit derselben Dropbox-Objekt-ID sichtbar. Die automatische Wiederholung lud die Datei erneut. Ein simulierter HTTP-403-Fehler meldete fehlende Zugriffsrechte. Dropbox beantwortete eine separate Anfrage mit einem absichtlich ungültigen Testtoken mit HTTP 401. Die App blendete in diesem Zustand die bisherige Liste aus und bot eine erneute Anmeldung an. Mit der gültigen Testkonfiguration erschien dieselbe Datei wieder. Die ursprüngliche Konfiguration und die Kontroll-Datei blieben unverändert. [Einzelbeleg](../evidence/windows-goal-local/reg-xp-100-windows-cloud-error-fa96067.json)

[Zwischengespeicherte Liste](../../build/qa-cloud-auth-fa96067/cloud-diagnostic-cached-and-retry.png) · [Fehlende Zugriffsrechte](../../build/qa-cloud-auth-fa96067/cloud-diagnostic-access-denied.png) · [Wiederanmeldung](../../build/qa-cloud-auth-fa96067/cloud-diagnostic-auth-required.png)

Die Fehlerzustände wurden im nativen Windows-Qt-Fenster mit Modulen geprüft, deren Bytecode mit der eingefrorenen EXE übereinstimmt. Der Starttest der eingefrorenen EXE bestand im Build-Verzeichnis. Ein zweites Entpacken scheiterte am freien Speicher. Alle 680 Dateien im ZIP wurden per SHA-256 gegen das geprüfte Build-Verzeichnis verglichen. [Windows-x64-Paket](../../build/qa-cloud-auth-fa96067/windows/artifacts/OpenCommander-windows-x64.zip) · [Starttest](../../build/qa-cloud-auth-fa96067/package-smoke.json)

SHA-256 des Windows-Pakets `87b073520345b6199253e9965ad7d75de2eac360ea258e3837d18e3a0254f236`.

Die gezielten Windows-Tests ergaben 92 bestanden und 1 übersprungen. Der gezielte Linux-Kontrolllauf in WSL2 ergab 54 bestanden. [Windows-JUnit](../../build/windows-cloud-error-100-targeted-final.xml) · [Linux-JUnit](../../build/qa-cloud-auth-fa96067/linux-cloud-errors.xml)

Die eingefrorene EXE wurde zusätzlich für 21 Vergleichsaufnahmen gestartet. Dazu gehören Deutsch und Englisch, hell und dunkel, kompakte Fenster sowie 100, 150 und 200 Prozent im Qt-Prozess. Bei 200 Prozent benötigen das kompakte Fenster und die Ortsleiste Scrollen für Inhalte ausserhalb des sichtbaren Ausschnitts. Ein Wechsel der systemweiten Windows-Anzeigeskalierung ist separat offen. [Bildübersicht](../../build/qa-cloud-auth-fa96067/windows-screenshots/captures.json) · [Kompakt bei 200 Prozent](../../build/qa-cloud-auth-fa96067/windows-screenshots/main-en-dark-2-small.png)


## OneDrive-Ordner in der Historie rückgängig machen

REG-XP-103 bestand in zwei Varianten. Die Rücknahme des leeren Ordners entfernte den ursprünglichen Namen. Der unabhängige Provider-Abruf bestätigte dieselbe OneDrive-ID unter dem Wiederherstellungsnamen. Beim zweiten Ordner ergänzte der Test vor der Rücknahme eine Datei. Die App stoppte den Eingriff sichtbar. Der Ordner blieb mit derselben Anbieter-ID und die hinzugefügte Datei bytegleich erhalten. Der Lauf verwendete native Qt-Dialoge mit dem gegen die eingefrorene EXE geprüften Paketcode. [OneDrive-Nachweis](../evidence/windows-goal-local/reg-xp-103-windows-onedrive-undo-fa96067.json)


## Windows-Gesamtlauf für fa96067

753 Tests bestanden, 8 wurden übersprungen. Ein Prüffall scheiterte bei der Vorbereitung, als auf C: kein freier Speicher für die 2-MiB-Testdatei verfügbar war. Der gezielte Nachlauf bestand und bestätigte, dass OpenCommander einen gleich grossen, veränderten Zwischenstand trotz zurückgesetzter Dateizeit erkennt. Beide Läufe sind getrennt protokolliert. [Gesamtlauf](../../build/qa-cloud-auth-fa96067/windows-regression.xml) · [Gezielter Nachlauf](../../build/qa-cloud-auth-fa96067/checkpoint-retest.xml)


## Umbenennung auf der SMB-Freigabe

Windows behandelte bei der Rücknahme in fa96067 den alten Namen einer reinen Schreibweisenänderung als belegt. Die Korrektur in d4bd0a8 erlaubt die Umbenennung, wenn beide Schreibweisen dieselbe Datei bezeichnen. Die native Umbenennung schützt weiterhin bestehende unabhängige Ziele. Beim Paket-Nachtest war nach einem neuen Prozess der ursprüngliche Unicode-Name wieder gelistet. Datei-ID und SHA-256 der Datei und der Kontroll-Dateien stimmen. Das Einfügen mit Ctrl+V, Bestätigen und Abbrechen mit Escape bestanden ebenfalls. [SMB-Beleg](../evidence/windows-goal-local/reg-xp-105-107-windows-smb-rename-d4bd0a8.json)

Einzelumbenennung, Rückgängig und früh oder spät belegte Ziele bestanden. Bei der Mehrfachumbenennung zeigte sich ein weiterer Fehler. Windows meldete für denselben unveränderten SMB-Ordner nacheinander zwei um 15 ms abweichende Änderungszeiten. Die App wies eine frische Vorschau zweimal als veraltet zurück. Mit stabilen Metadaten bestanden Datei und nichtleerer Ordner, Rückgängig und der Rollback nach einem verspäteten Zielkonflikt. [SMB-Beleg](../evidence/windows-goal-local/reg-xp-105-107-windows-smb-rename-d4bd0a8.json)

Der normale Paketzusammenbau scheiterte beim Kopieren der Abhängigkeiten am freien Speicher auf C:. Das portable Prüfpaket enthält die neu eingefrorenen GUI- und Hilfsprogramme sowie den geänderten Quelltext. Die übrigen Dateien wurden per SHA-256 gegen das vorherige ZIP abgeglichen. Der Vergleich der eingebetteten Module wies in beiden Exe-Dateien ausschliesslich das geänderte Modul nach. Starttest und Laufzeitprüfung bestanden. [OpenCommander.exe](../../build/qa-smb-case-undo-d4bd0a8/portable/OpenCommander/OpenCommander.exe) · [680 SHA-256-Prüfsummen](../../build/qa-smb-case-undo-d4bd0a8/portable/SHA256SUMS) · [Paketvergleich](../../build/qa-smb-case-undo-d4bd0a8/portable-comparison.json)

SHA-256 der Manifestdatei `dccc970633c16786dad5ae793cde6f5481780b9617e3d2c360063ca460923e89`. Der gezielte Windows-Nachlauf für Umbenennen und Rückgängig ergab 31 bestandene Tests. Unter Linux blieb eine Datei mit abweichender Schreibweise beim Konflikt erhalten. [Windows-JUnit](../../build/qa-cloud-auth-fa96067/smb-case-undo-targeted.xml) · [Linux-Kontrolle](../../build/qa-smb-case-undo-d4bd0a8/linux-rename.log)


## Frische SMB-Vorschau bei der Mehrfachumbenennung

REG-XP-107 bestand mit dem Windows-Paket aus `442328e`. Die Prüfung liest die Metadaten von SMB-Ordnern bei Vorschau und Ausführung erneut. Beim frischen Ordner wurden Datei und Unterordner ohne zusätzliche Vorbereitung umbenannt. Die App stoppte bei einer realen Änderung zwischen Vorschau und Ausführung. Beim verspäteten Konflikt blieben die belegte Datei und beide Quellen erhalten. Der Rollback machte den bereits ausgeführten ersten Schritt rückgängig. 41 gezielte Windows-Tests bestanden. [SMB-Nachtest](../evidence/windows-goal-local/reg-xp-107-windows-smb-preview-442328e.json) · [JUnit](../../build/qa-smb-case-undo-d4bd0a8/smb-directory-metadata-targeted.xml)

Das neue ZIP wurde auf C: erstellt. Alle 680 ZIP-Einträge sind bytegleich mit dem Ordner, aus dem die neue EXE den Starttest bestand. [Windows-x64-ZIP](../../build/qa-smb-metadata-refresh-442328e/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-smb-metadata-refresh-442328e/SHA256SUMS)


## Leere und beschädigte ZIP-Dateien auf FTP

In d4bd0a8 meldete die App für ein leeres ZIP «Abgeschlossen». a7a33e9 meldet getrennt, dass das Archiv leer oder beschädigt ist. Bei beiden direkten Tests auf einem eigenen FTP-Server rief die App keine Erstellung des Staging-Ordners auf. Quelle, Ziel und Historie blieben unverändert. Ein gültiges Archiv veröffentlichte die Unicode-Datei und einen leeren Unterordner. Das erneute Öffnen der gespeicherten FTP-Verbindung und des Historieneintrags in einem eigenen Prozess gelang. Der Rückgängig-Vorgang wurde mit dem gespeicherten Fingerabdruck abgeblockt. Nur die Änderungszeit des Hauptordners wich nach dem neuen Prozess ab. Die entpackten Originalbytes blieben erhalten. [FTP-Nachweis](../evidence/windows-goal-local/reg-arch-01-windows-ftp-extraction-a7a33e9.json)

22 gezielte Windows-Tests bestanden. Darunter ist das Ersetzen des Quellarchivs nach dem Schliessen des Lesezugriffs mit anschliessender Rücknahme. Der Linux-Kontrolllauf prüfte leere, beschädigte und gültige ZIPs sowie Rückgängig. [Windows-JUnit](../../build/qa-ftp-empty-archive-5093e4e/archive-final-targeted.xml) · [Linux-Beleg](../../build/qa-archive-final-a7a33e9/linux-controls.log)

Alle 680 Einträge im ZIP aus `a7a33e9` wurden per SHA-256 gegen das portable Paket geprüft. Die EXE in diesem Ordner bestand den Starttest. Das zweite Entpacken auf C: brach wegen fehlenden freien Speichers ab. [Windows-x64-ZIP](../../build/qa-archive-final-a7a33e9/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-archive-final-a7a33e9/SHA256SUMS) · [Starttest](../../build/qa-archive-final-a7a33e9/package-smoke.json)


## FTP-Rückgängig und Schutz des Archivziels

Das Windows-Paket `619455a` machte das Entpacken nach regulärem Beenden und erneutem Öffnen in einem eigenen Prozess rückgängig. Bei FTP-Ordnern berücksichtigt der gespeicherte Nachweis die Zeitauflösung des Verzeichnisses und bindet den Auftrag an dieselbe FTP-Verbindung. Eine am Server geänderte, gleich grosse Datei mit identischem Zeitstempel blieb trotz Rückgängig bytegenau erhalten. Alte FTP-Einträge behalten ihren bisherigen Nachweis. [Testbeleg](../evidence/windows-goal-local/reg-arch-01-02-ftp-restart-and-target-619455a.json)

Beim Entpacken kontrolliert die App jetzt die Identität des ausgewählten Zielordners. Der gezielte Durchlauf tauschte den Windows-Ordner während des verzögerten FTP-Abrufs aus. Die sichtbare Meldung nannte den Zielwechsel. Beide Kontroll-Dateien und das Quellarchiv blieben unverändert und die Historie enthielt keinen Eintrag. Die Kopiervarianten FTP zu NTFS, NTFS zu FTP und innerhalb des FTP-Servers bestanden mit Namenskonflikt und Rückgängig. Ein einzelnes Archivmitglied und der aktuelle Archiv-Unterordner liessen sich getrennt entpacken. [Testbeleg](../evidence/windows-goal-local/reg-arch-01-02-ftp-restart-and-target-619455a.json)

70 gezielte Windows-Tests bestanden. Die 21 neuen Vergleichsaufnahmen stammen aus der eingefrorenen EXE dieses Pakets und umfassen Deutsch, Englisch, Hell, Dunkel und Qt-Skalierung bis 200 Prozent. Die systemweite Windows-Skalierung bleibt separat offen. [Windows-JUnit](../../build/qa-archive-target-619455a/focused-windows.xml) · [Bildübersicht](../../build/qa-archive-target-619455a/windows-screenshots/captures.json)

Der Starttest lief mit der EXE im portablen Ordner. Alle 680 ZIP-Einträge wurden gegen diesen Ordner per SHA-256 geprüft. [Windows-x64-Paket](../../build/qa-archive-target-619455a/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-archive-target-619455a/SHA256SUMS) · [Starttest](../../build/qa-archive-target-619455a/package-smoke.json)

Der zusätzliche Neustartlauf nutzte zwei getrennt gespeicherte FTP-Verbindungen. FTP zu NTFS und das Entpacken des ausgewählten Archivordners nach FTP liessen sich im neuen Prozess rückgängig machen. Bei NTFS zu FTP, FTP zu FTP und dem ausgewählten einzelnen Archivmitglied meldete die App das unveränderte FTP-Ergebnis als nicht verifizierbar. Im Nachweis änderte sich ausschliesslich die Genauigkeit der Änderungszeit der einzelnen Datei. [Neustartvarianten](../evidence/windows-goal-local/reg-arch-01-02-ftp-restart-and-target-619455a.json)


## FTP-Einzeldateien nach Neustart und gruppiertes Rückgängig

REG-ARCH-02 bestand in fünf einzeln gestarteten Windows-Nachtests aus dem entpackten ZIP `7216c6a`. FTP zu NTFS, NTFS zu FTP und zwischen zwei separat eingerichteten FTP-Orten wurden zusammen mit der Einzel- und Ordnerauswahl geprüft. Nach App-Neustart stellte jeweils ein Klick auf Rückgängig den sichtbaren Zielbestand wieder her. Quelle und Kontrolldateien blieben unverändert. Ein früherer kombinierter Durchlauf meldete WinError 1117 am Testmount, bevor die Extraktion Zielinhalte anlegte. Die getrennten Nachtests begannen jeweils mit einem neuen FTP-Testprofil. [Einzelbelege](../evidence/windows-goal-local/reg-arch-02-03-ftp-file-reconnect-7216c6a.json)

REG-ARCH-03 bestätigte eine gemeinsame Historienkarte für Datei und Ordner. Beim teilweisen Rückgängig blieb der serverseitig geänderte Eintrag erhalten. Der unveränderte Eintrag wurde zurückgenommen. Nach Wiederherstellung der erwarteten Bytes wurde der verbleibende Eintrag im nächsten Prozess rückgängig gemacht. Ein eigener Lauf stoppte den echten lokalen FTP-Server nach der Veröffentlichung des ersten Eintrags. Der erste Eintrag und die Kontrolldatei blieben erhalten. Für die zweite Datei gab es vor und nach dem Neustart keinen fortsetzbaren Auftrag. [Einzelbelege](../evidence/windows-goal-local/reg-arch-02-03-ftp-file-reconnect-7216c6a.json)

Alle 680 Dateien des entpackten Windows-Pakets wurden mit dem ZIP abgeglichen. Der eingefrorene Starttest bestand. 21 Ansichten wurden mit der entpackten EXE erneut aufgenommen. Beide bisherigen Linux-Prüfsummenformate blieben im Vergleich bytegleich. Kopieren und Rückgängig nach Laden der gespeicherten Historie bestanden unter Linux. [Windows-x64-ZIP](../../build/qa-ftp-file-7216c6a/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-ftp-file-7216c6a/windows/artifacts/SHA256SUMS) · [Bildübersicht](../../build/qa-ftp-file-7216c6a/windows-screenshots/captures.json) · [Linux-Beleg](../../build/qa-ftp-file-7216c6a/linux-fingerprint.log)


### Automatisierter Windows-Gesamtlauf für 7216c6a

763 Tests bestanden und 8 wurden übersprungen. Fünf schlugen fehl und ein weiterer endete mit einem Fehler bei der Testbereinigung. Ein Drag-and-drop-Test konnte wegen des vollen Laufwerks C: seine SQLite-Warteschlange nicht lesen. Alle sechs betroffenen Tests bestanden im gezielten Nachlauf. Ein weiterer Gesamtlauf mit mehr freiem Speicher aus dem archivierten Quellstand wurde gestartet. [Erster Gesamtlauf](../../build/qa-ftp-file-7216c6a/windows-regression.xml) · [Gezielter Nachlauf](../../build/qa-ftp-file-7216c6a/regression-failures-retest.xml) · [Wiederholung](../../build/qa-ftp-file-7216c6a/windows-regression-retry.log)


### FTP-Archiv im Dateibereich

In REG-ARCH-04 öffnete ein Doppelklick das FTP-ZIP im selben Dateibereich. Zurück, Vorwärts und Übergeordnet funktionierten. Die Textvorschau zeigte den Unicode-Dateiinhalt. Gezieltes Entpacken veröffentlichte nur die gewählte Datei und Rückgängig stellte den Zielbestand wieder her. Ein beschädigtes ZIP zeigte eine Meldung im Dateibereich. Der Windows-«Öffnen mit»-Dialog, temporäre Dateien und der Ortswechsel während eines verzögerten Abrufs sind in diesem Lauf offen. [Einzelbeleg](../evidence/windows-goal-local/reg-arch-02-03-ftp-file-reconnect-7216c6a.json)

Die Wiederholung aus dem reinen Git-Quellarchiv ergab 753 bestanden, 4 fehlgeschlagen und 19 übersprungen. Alle vier fehlgeschlagenen Prüfungen benötigten das dort fehlende rclone-Programm und bestanden gezielt mit dem SHA-256-geprüften rclone aus dem Windows-Paket. Der ergänzte Gesamtlauf mit dieser Laufzeit endete mit 768 bestandenen und 8 übersprungenen Tests. [Gesamtlauf ohne rclone](../../build/qa-ftp-file-7216c6a/windows-regression-retry.xml) · [Erster Nachtest](../../build/qa-ftp-file-7216c6a/restored-runtime-fixtures.xml) · [iCloud](../../build/qa-ftp-file-7216c6a/restored-runtime-icloud-ui.xml) · [OAuth](../../build/qa-ftp-file-7216c6a/restored-runtime-oauth.xml) · [Gesamtlauf mit rclone](../../build/qa-ftp-file-7216c6a/windows-regression-runtime-equipped.xml)

## Wiederaufnahme von FTP-Archiven und Rückgängig nach Remount

REG-ARCH-03 ist mit `9ff52fd` nachgeprüft. Ein eigener FTP-Testserver stoppte nach der Veröffentlichung des ersten Ordners. Der zweite Archiveintrag blieb in einem dauerhaft gespeicherten Auftrag. Nach dem Neustart der Verbindung und der App setzte ein Klick auf «Fortsetzen» denselben Auftrag fort und ergänzte dessen ursprünglichen Historieneintrag. Ein dritter Prozess nahm beide Archiveinträge gemeinsam zurück. Beide Zielinhalte wurden vor der Rücknahme geprüft. Quelle und unabhängige Ziel-Kontrolldatei blieben unverändert. Der Nachtest führte die native Windows-Qt-Oberfläche mit dem bytecodegeprüften Inhalt des entpackten Pakets aus. [FTP-Nachweise](../evidence/windows-goal-local/reg-arch-03-ftp-resume-and-grouped-undo-9ff52fd.json) · [Blockierter Auftrag](../../build/qa-ftp-remount-9ff52fd/ftp-archive-blocked.png)

In `c2c5740` gelang bereits die Wiederaufnahme. Rückgängig stoppte, weil der remountete WinFsp-Datenträger eine neue Volume-ID meldete und sich der vom Mount gelieferte Zeitstempel des Hauptordners geändert hatte. Der neue Nachweis für fortsetzbare FTP-Archive berücksichtigt diese Eigenschaften und prüft den ursprünglichen FTP-Endpunkt, den Verzeichnisinhalt, Dateimodus, Datei-Zeitstempel und SHA-256. Im Gegenlauf änderte der Server ein Byte bei unveränderter Grösse und Änderungszeit. Die App erhielt die geänderte Datei, nahm die unabhängige Datei zurück und schloss Rückgängig nach Wiederherstellung der erwarteten Bytes ab. Bestehende Historieneinträge verwenden weiterhin ihr gespeichertes Nachweisformat. [Vorher und nachher](../evidence/windows-goal-local/reg-arch-03-ftp-resume-and-grouped-undo-9ff52fd.json)

Die entpackte EXE aus `9ff52fd` bestand den Starttest. Alle 680 Dateien wurden gegen das ZIP geprüft. SHA-256 des ZIP ist `7a77e1984db7fc6767952bc7b61744a79f90064f8ded118caf6e34895df30f49`. 15 gezielte Windows-Tests bestanden. Der lokale Linux-Kontrolllauf bestätigte Kopieren und Rückgängig aus der gespeicherten Historie im ursprünglichen Nachweisformat. Der vollständige automatisierte Windows-Lauf des vorherigen Codes `c2c5740` ergab 770 bestandene und 8 übersprungene Tests. [Windows-x64-ZIP](../../build/qa-ftp-remount-9ff52fd/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-ftp-remount-9ff52fd/windows/artifacts/SHA256SUMS) · [15 FTP-Tests](../../build/qa-ftp-remount-9ff52fd/ftp-remount-proof-regression.xml) · [Gesamtlauf c2c5740](../../build/qa-ftp-resume-c2c5740/windows-regression.xml) · [Linux-Kontrolle](../../build/qa-ftp-remount-9ff52fd/linux-local-controls.log)

Die EXE aus `9ff52fd` lieferte 21 neue Referenzansichten. Die Bildübersicht erfasst Deutsch und Englisch, Hell und Dunkel, Fenstergrössen und Qt-Skalierung von 100, 150 und 200 Prozent. [Windows-Aufnahmen und Prüfsummen](../../build/qa-ftp-remount-9ff52fd/windows-screenshots/captures.json)

## Seitenwechsel und Aufräumen bei 51 Aufträgen

Der native Qt-Nachtest mit Paketcode `c2c5740` führte 50 echte NTFS-Kopien durch. Auf Seite 2/2 war der pausierte Auftrag sichtbar. Nach «Alle abgeschlossenen entfernen» verschwanden sowohl die 50 Karten als auch die Seitennavigation. Pausierter Auftrag, 50 Historieneinträge und SHA-256 aller Quellen und Ziele blieben erhalten. Die separat gestartete EXE erreichte mit 51 neuen Testaufträgen Seite 1/2 und bestätigte alle 50 Zielprüfsummen. Die Windows-Firewallabfrage für Rclone blockierte dort die sichtbare Bedienung von Seitenwechsel und Aufräumen. [Ergebnis und Testumfang](../evidence/windows-goal-local/windows-708-queue-pages-c2c5740.json) · [Seite 2/2](../../build/qa-ftp-resume-c2c5740/transfer-page-before-clear.png) · [Nach dem Aufräumen](../../build/qa-ftp-resume-c2c5740/transfer-page-after-clear.png)

## FTP-Archiv öffnen und als lokale Kopie speichern

In `9ff52fd` übergab «Öffnen mit …» den FTP-Pfad direkt an die Windows-App-Auswahl. `3d0e034` fragt für Archive an gespeicherten FTP- und FTPS-Orten zuerst nach dem lokalen Speicherort. Der Nachtest mit echtem FTP-Server brach den sichtbaren Qt-Speicherdialog einmal ab und speicherte im zweiten Durchlauf ein Archiv. Beim Abbruch gab es weder Kopie noch Übergabe. Die gespeicherte Kopie stimmte per SHA-256 mit dem Serveroriginal überein. Die Abbruchantwort an der Schnittstelle für die Windows-App-Auswahl liess die gewählte Kopie bestehen. Ein Prüfadapter erfasste diese Übergabe. Die nativen Windows-Dialoge bleiben separat zu prüfen. [Testbeleg](../evidence/windows-goal-local/reg-arch-04-ftp-save-and-navigation-3d0e034.json) · [Speicherdialog](../../build/qa-ftp-open-with-3d0e034/ftp-open-with-save-copy.png)

Ein verzögerter Archivabruf überschrieb nach seiner Freigabe den inzwischen gewählten lokalen Ordner nicht. Auch der Wechsel aus dem bereits geöffneten Archiv blieb nach erneutem Start in einem eigenen Windows-Prozess erhalten. Die ZIP-Quelle und die Kontrolldateien stimmten mit dem ursprünglichen Manifest überein. [Testbeleg REG-ARCH-04](../evidence/windows-goal-local/reg-arch-04-ftp-save-and-navigation-3d0e034.json)

Das Windows-x64-ZIP aus `3d0e034` wurde vollständig auf dem Windows-Rechner entpackt. Alle 680 Dateien, der Starttest der EXE und 21 Ansichtsaufnahmen wurden bestätigt. SHA-256 des ZIP ist `ff3a993beedd6cfdd8f004f3b06fb987a82eb614ce9e81a3f9e174e3296b8db6`. [Windows-x64-ZIP](../../build/qa-ftp-open-with-3d0e034/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-ftp-open-with-3d0e034/windows/artifacts/SHA256SUMS) · [Bildübersicht](../../build/qa-ftp-open-with-3d0e034/windows-screenshots/captures.json)

## F5 und F6 in geöffneten Archiven

REG-ARCH-05 bestand mit `3d0e034`. Windows-Qt-Tastaturereignisse für F5 und F6 prüften das ausgewählte Unicode-Mitglied im geöffneten FTP-ZIP. F5 entpackte genau dieses Mitglied nach NTFS und F6 meldete den Schreibschutz. Weitere Durchläufe prüften den lokalen Archiv-Unterordner ohne Auswahl sowie das vollständige Archiv von NTFS und FTP nach FTP. Alle vier Extraktionen liessen sich in einem neuen Prozess rückgängig machen. Eine zweite Tastaturprüfung bestätigte, dass F5 bei einem geöffneten ZIP als Ziel abweist und ein ZIP aus der normalen Ordnerliste mit übereinstimmender SHA-256 kopiert. [Testbelege](../evidence/windows-goal-local/reg-arch-05-f5-f6-and-native-ntfs-3d0e034.json)

In REG-ARCH-06 bestätigten sechs NTFS-Läufe die Varianten Zielordnerwechsel, Abbruch und normaler Abschluss jeweils mit ZIP und TAR.GZ. Während der verzögerten Lesezugriffe meldete die App den Zielwechsel und stoppte vor der Veröffentlichung. Beide Abbrüche erhielten den ursprünglichen Bestand. Beide normalen Kopien wurden im nächsten Prozess rückgängig gemacht. Die Variante auf einem separaten gesunden Wechselmedium bleibt offen. [Testbelege](../evidence/windows-goal-local/reg-arch-06-zip-tar-target-and-cancel-3d0e034.json) · [Verzögertes TAR.GZ bei Zielwechsel](../../build/qa-ftp-open-with-3d0e034/target-change-tar.gz-swap.png)

Der erste automatisierte Windows-Gesamtlauf von `3d0e034` ergab 778 bestanden, 1 fehlgeschlagen und 8 übersprungen. Die Variante «Ersetzen» im Dialog für einen simulierten Remote-Konflikt überschritt dabei die Wartefrist von 20 Sekunden. Der gezielte Nachlauf mit dieser Variante und sieben verwandten Dialogtests bestand vollständig. Der separate Gesamtnachlauf ergab 779 bestanden und 8 übersprungen. Im entpackten Paket `3d0e034` bestand auch der erneut ausgeführte FTP-Abbruch mit Wiederaufnahme und gruppiertem Rückgängig über drei Prozesse. [Erster Gesamtlauf](../../build/qa-ftp-open-with-3d0e034/windows-regression.xml) · [Gezielter Nachlauf](../../build/qa-ftp-open-with-3d0e034/windows-ui-recheck.xml) · [Vollständiger Nachlauf](../../build/qa-ftp-open-with-3d0e034/windows-regression-clean-rerun.xml) · [FTP-Nachtest](../evidence/windows-goal-local/windows-regression-3d0e034-and-clean-isolated-retest.json)

## Cloud-Archiv mit geänderter Objektversion

Der kontrollierte Provider-Transport von REG-ARCH-07 lieferte ein anderes ZIP mit demselben Namen, derselben Grösse und derselben Änderungszeit. `3d0e034` öffnete oder entpackte die Ersatzversion aus der alten Dateizeile, ohne die Anbieter-Version abzufragen. In `22a55e1` prüft Windows die ausgewählte Objektversion direkt beim Anbieter vor und nach dem Lesen. Alle vier Gegenproben stoppten mit sichtbarer Meldung. Der Online-Ort, die Ziel-Kontrolldatei und die leere Historie blieben erhalten. Eine frisch gelistete Version öffnete korrekt und liess sich per F5 auszugsweise entpacken. Ein eigener Prozess nahm diese Extraktion zurück. [Versionswechsel und Kontrollen](../evidence/windows-goal-local/reg-arch-07-cloud-archive-revision-22a55e1.json) · [Meldung beim Auspacken](../../build/qa-cloud-archive-version-22a55e1/cloud-archive-extract_after_read.png)

Das ZIP aus `22a55e1` wurde unter Windows vollständig entpackt. Alle 680 Dateien und der Starttest der EXE wurden bestätigt. Die SHA-256 des ZIP lautet `ae121f86dc908bb28d2223692a42791641a83cd740a80a996116a2ddf4fa5e4e`. Im nativen Nachtest mit bytecodegeprüftem Paketcode bestanden der Cloud-Versionswechsel und erneut der FTP-Verbindungsabbruch mit Wiederaufnahme und gruppiertem Rückgängig. 40 gezielte Windows-Tests bestanden. Unter Linux bestanden Entpacken, Rückgängig nach erneutem Laden und die Quellprüfung vor der Veröffentlichung im isolierten Kontrolllauf. [Windows-x64-ZIP](../../build/qa-cloud-archive-version-22a55e1/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-cloud-archive-version-22a55e1/windows/artifacts/SHA256SUMS) · [21 Ansichten](../../build/qa-cloud-archive-version-22a55e1/windows-screenshots/captures.json) · [Linux-Kontrolle](../../build/qa-cloud-archive-version-22a55e1/linux-archive-standalone.log)

Der erneute lesende Datenträgercheck zeigte das USB-Laufwerk E: mit exFAT, Status «Warning» und Betriebsstatus «Full Repair Needed». Der Medienwechsel-Nachtest braucht weiterhin ein gesundes, entbehrliches Medium. Auf dem verbundenen Datenträger wurde weder geschrieben noch eine Reparatur gestartet.

## SFTP-Anmeldefehler und Google-Expertenoptionen

In REG-AUTH-01 lehnte ein eigener SFTP-Server das falsche Testpasswort ab. Die App meldete den Fehler verständlich und liess den Dialog zur Korrektur offen. Mit gültigen Zugangsdaten öffnete sie den ausgewählten Startordner und las die Testdatei bytegleich. Die beiden synthetischen Passwörter fehlten in der gespeicherten Konfiguration, Historie und den Prüfprotokollen. [SFTP-Testbeleg](../evidence/windows-goal-local/reg-auth-01-03-sftp-and-google-22a55e1.json) · [Abgelehnte Anmeldung](../../build/qa-cloud-archive-version-22a55e1/sftp-wrong-password.png) · [Verbundener Startordner](../../build/qa-cloud-archive-version-22a55e1/sftp-connected-control-folder.png)

REG-AUTH-03 bestätigte, dass die Google-Expertenoption beim Ausschalten beide Eingaben löscht. Eine danach einzeln eingegebene Client-ID führte vor dem Browserstart zur Meldung über das fehlende Secret. Für den Wechsel zwischen zwei echten Google-Registrierungen fehlen dafür autorisierte Testregistrierungen. [Google-Testbeleg](../evidence/windows-goal-local/reg-auth-01-03-sftp-and-google-22a55e1.json) · [Meldung im Dialog](../../build/qa-cloud-archive-version-22a55e1/google-oauth-incomplete-settings.png)

## Aktuelles Windows-Paket d8c2062

Eine Hintergrundaktualisierung konnte die Prüfung eines Cloud-Archivs in `22a55e1` unterbrechen. In diesem Fall blieb der Ordner geöffnet und der Status zeigte «Bereit». Der automatisierte Nachtest reproduzierte den fehlenden Hinweis mit gezielt ausgelöster Aktualisierung. `d8c2062` hält die Archivprüfung während dieser Aktualisierung aktiv. Im Nachtest des entpackten Pakets erschien nach Freigabe des Lesens die erwartete Versionsmeldung. Auch die drei übrigen Gegenproben, die frische Auswahl und Rückgängig nach App-Neustart bestanden. [Vorher-Nachher-Belege](../evidence/windows-goal-local/windows-archive-refresh-history-d8c2062.json) · [Status im Nachtest](../../build/qa-cloud-archive-refresh-d8c2062/cloud-archive-open_after_read.png)

Die 680 Dateien des Windows-x64-ZIP wurden nach dem Entpacken geprüft. Die EXE bestand den Starttest und lieferte 21 Ansichten. Weitere Nachtests bestätigten den FTP-Abbruch mit Fortsetzen und gruppiertem Rückgängig, die lokale Linux-ZIP-Extraktion und 40 gezielte Windows-Regressionsprüfungen. SHA-256 des ZIP ist `3fd91c39662ec8f5b367d154d9ff5a494e024cc5a4921faf6a4330c1801dd96d`. [Windows-x64-ZIP](../../build/qa-cloud-archive-refresh-d8c2062/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-cloud-archive-refresh-d8c2062/windows/artifacts/SHA256SUMS) · [21 Ansichten](../../build/qa-cloud-archive-refresh-d8c2062/windows-screenshots/captures.json) · [Gezielte Windows-Tests](../../build/qa-cloud-archive-refresh-d8c2062/cloud-archive-refresh-targeted.xml) · [Linux-Kontrolle](../../build/qa-cloud-archive-refresh-d8c2062/linux-archive-controls.log)

Der Windows-Gesamtlauf für `d8c2062` endete nach 392,61 Sekunden mit 786 bestandenen und 8 übersprungenen Tests. Der Gesamtlauf des vorherigen Builds `22a55e1` hatte den gezielt korrigierten Fehler bei der Hintergrundaktualisierung gefunden. [Windows-Gesamtlauf](../../build/qa-cloud-archive-refresh-d8c2062/windows-regression.xml) · [Gezielte Reproduktion in 22a55e1](../../build/qa-cloud-archive-version-22a55e1/windows-predecessor-refresh-repro.log)

Beim Nachtest der abgetrennten Historie machte Strg+Z die eigene NTFS-Kopie rückgängig. Quelle und Kontrolldatei blieben bytegleich. Die Schaltfläche dockte das separate Historienfenster wieder an. [Historie vor Rückgängig](../../build/qa-cloud-archive-refresh-d8c2062/history-detached-before-undo.png) · [Historie nach Andocken](../../build/qa-cloud-archive-refresh-d8c2062/history-reattached-after-undo.png)

Im aktuellen Paket bestätigten drei NTFS- und zwei HTTPS-WebDAV-Kopien gemeinsam die Zustände 1/1, 4/4, 4/2, 2/2 und 0/2. Beim Senken des Limits liefen begonnene Aufträge weiter. Alle fünf Zielprüfsummen stimmten. 50 weitere NTFS-Kopien füllten zwei Seiten. Aufräumen entfernte alle abgeschlossenen Karten und blendete die Navigation aus. Verlauf, Daten und ein pausierter Auftrag blieben erhalten. Die Nachweise verwendeten die native Windows-Qt-Oberfläche mit abgeglichenem Inhalt des Pakets. [Warteschlange und Prüfsummen](../evidence/windows-goal-local/windows-708-transfer-controls-d8c2062.json) · [Seite 2/2](../../build/qa-cloud-archive-refresh-d8c2062/transfer-page-before-clear.png) · [Aufgeräumte Warteschlange](../../build/qa-cloud-archive-refresh-d8c2062/transfer-page-after-clear.png)

## Windows-Paket 0a56ef2

In REG-XP-021 hielten zwei getrennte WinFsp-Einbindungen den WebDAV-Abruf des Dialogs und die ungecachte Kontrolle gleichzeitig am Server. Der ältere Dialog blieb beim Beenden des blockierten Helfers hängen. Die neue Version zeigt nach 15,12 Sekunden auf Englisch und nach 15,20 Sekunden auf Deutsch eine Zeitüberschreitung und eine unbekannte Ordnergrösse. Nach Serverfreigabe lieferte ein erneuter Klick in beiden Durchläufen exakt 8’017 Byte, drei Dateien und zwei Unterordner. [Testbeleg](../evidence/windows-goal-local/windows-folder-properties-0a56ef2.json) · [Deutsche Zeitüberschreitung](../../build/qa-folder-final-0a56ef2/folder-size-timeout-de.png) · [Erneute Berechnung](../../build/qa-folder-final-0a56ef2/folder-size-recovered-de.png)

In REG-PROP-01 übernahm der alte Dialog die 71 Byte des Ersatzordners. Der Nachtest blockierte den Austausch vor und während der NTFS-Berechnung, den Ersatz durch eine Windows-Junction sowie den Wechsel an derselben Adresse vom NTFS-Testordner auf ein eigenständiges WinFsp-Volume. Neu geöffnete Dialoge zeigten den jeweiligen richtigen Wert. SHA-256 der Kontrolldateien blieb gleich. WinFsp kann nach Ablauf seines Caches neue Verzeichniskennungen melden. Die App prüft dort die Volume-Identität. Der Austausch innerhalb desselben WinFsp-Volumes und der native symbolische Link bleiben separat offen. Windows verweigerte die Erstellung des Links mit Fehler 1314. [Testbeleg](../evidence/windows-goal-local/windows-folder-properties-0a56ef2.json) · [Wechsel auf ein anderes Volume](../../build/qa-folder-final-0a56ef2/folder-other-volume.png)

REG-XP-008 bestätigte mit drei eigenen Bilddateien den Wechsel per Pfeiltaste bei laufendem Abruf. Das neue Bild blieb nach der verspäteten Antwort sichtbar. Fortschrittsanzeige und Abbruch verschwanden nach dem Rendern auch aus der Qt-Barrierefreiheit. Escape schloss die nächste laufende Vorschau, deren temporäre Datei anschliessend entfernt wurde. In REG-XP-005 aktualisierte der kontrollierte Transport für Dropbox und Google Drive beide Dateibereiche mit je einer Anfrage. Nach dem Wechsel des linken Bereichs zu NTFS erreichte die gehaltene Antwort weiterhin den rechten Bereich. Der OneDrive-Alias nach Kontowechsel und die Live-Anbieterfälle bleiben offen. [Vorschaubeleg](../evidence/windows-goal-local/reg-xp-008-windows-preview-keyboard-0a56ef2.json) · [Cloud-Listenbeleg](../evidence/windows-goal-local/reg-xp-005-windows-shared-cloud-refresh-0a56ef2.json)

Alle 680 Dateien des neuen Windows-x64-ZIP wurden nach dem Entpacken geprüft. Die EXE bestand den Starttest und lieferte 21 Ansichten. 12 gezielte Windows-Prüfungen bestanden. SHA-256 des ZIP ist `07f8788c4bbc318a68f456ef439bba4f4eabac25402bc26412e9b8a7a49d4772`. [Windows-x64-ZIP](../../build/qa-folder-final-0a56ef2/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-folder-final-0a56ef2/windows/artifacts/SHA256SUMS) · [21 Ansichten](../../build/qa-folder-final-0a56ef2/windows-screenshots/captures.json) · [Gezielte Prüfungen](../../build/qa-folder-final-0a56ef2/windows-folder-rclone-targeted.xml)

Der vollständige Windows-Regressionslauf des neuen Paketcodes ergab 791 bestanden und 8 übersprungen. Die zwei Aufräumfehler des vorherigen Laufs unter `e6e0b92` liessen sich weder im gezielten Nachtest noch im vollständigen Lauf von `0a56ef2` reproduzieren. [Windows-Gesamtlauf](../../build/qa-folder-final-0a56ef2/windows-regression.xml) · [Gezielter Nachtest der Aufräumfehler](../../build/qa-folder-final-0a56ef2/windows-teardown-recheck.xml)

REG-XP-003 und REC-05 bestanden erneut auf WinFsp-WebDAV ohne Append. Nach 4 MiB von 12 MiB pausierte der Auftrag. Ein separater Windows-Qt-Prozess setzte dieselbe Auftrags-ID fort. Nur die Teildatei begann erneut bei Byte null. Die fertige Datei behielt ihre NTFS-Datei-ID und ihre Prüfsumme. Beide endgültigen Dateien stimmten beim direkten WebDAV-Abruf mit den Quellprüfsummen überein. Ein Verlaufseintrag blieb, die Warteschlange und das Zwischenverzeichnis waren leer. Acht verwendete Module wurden gegen das EXE-Archiv abgeglichen. [Prüfsummen und Serverereignisse](../evidence/windows-goal-local/reg-xp-003-resume-without-append-0a56ef2.json) · [Pause bei 33 %](../../build/qa-rec05-proof-0a56ef2/pause.png) · [Abgeschlossen](../../build/qa-rec05-proof-0a56ef2/resume.png)

In REG-XP-006 öffnete die entpackte EXE beide NTFS-Ordner mit kanonisch gleichwertigen Unicode-Namen. Drei getrennte Shell-Aufrufe erreichten dasselbe laufende Fenster. Zwei frische Starts zeigten die jeweils richtige Kontrolldatei. Die Windows-Zwischenablage lieferte bei sechs Kontextmenüprüfungen die erwarteten relativen Namen. Für diesen Teil dienten zwei NTFS-Wurzeln als Drive- und Dropbox-Modelle. Der vorhandene Explorer-Menüeintrag verweist auf eine andere EXE. Der Menüaufruf mit dem aktuellen Paket, die Standardzuordnung im Testkonto und der Live-Nachtest für beide Cloud-Anbieter stehen aus. [Shell- und Zwischenablage-Belege](../evidence/windows-goal-local/reg-xp-006-windows-unicode-0a56ef2.json) · [NFC](../../build/qa-unicode-0a56ef2/folder-NFC.png) · [NFD](../../build/qa-unicode-0a56ef2/folder-NFD.png)

REG-XP-016 prüfte die Wiederaufnahme auf einem vollen eigenen WSL2-Testvolume. Der Auftrag stoppte bei 6 von 11 MiB und zeigte den konkreten Speicherfehler in den Kartendetails. Der tatsächlich geschriebene Teil stimmte bytegenau mit dem Anfang der Quelle überein. Nach Vergrössern des Volumes schloss dieselbe Auftrags-ID über «Fortsetzen» ab. Quelle und Ziel hatten denselben SHA-256-Wert. Die Kontrolldatei blieb erhalten, der Zwischenordner verschwand und der Verlauf enthielt genau einen Eintrag. Die entpackte EXE zeigte die pausierte Karte. Eine Rclone-Firewall-Abfrage blockierte dort die Eingabe. Beide Klicks auf «Fortsetzen» erfolgten im nativen Windows-Qt-Nachtest mit dem gegen die EXE abgeglichenen Code. REC-03 bleibt bis zum Prozessabbruchtest in einer getrennten Windows-VM blockiert. [Testbeleg](../evidence/windows-goal-local/reg-xp-016-windows-full-target-resume-0a56ef2.json) · [Volles Ziel](../../build/qa-space-final-0a56ef2/blocked.png) · [Abschluss](../../build/qa-space-final-0a56ef2/finish.png)

REG-XP-017 bestand mit einem eigenen NTFS-Testordner und echten Windows-Junctions. Der D2-Testplaner in `6151287` ermittelte für den direkten Pfad und die zugelassene Junction dasselbe physische Ziel. Er stoppte vor der Anlage eines Journals oder von Testdaten, wenn Zielvolume oder Berichtspfad ausserhalb des übergebenen Testordners lagen. Vier gezielte Windows-Prüfungen bestanden. Die entpackte EXE aus `0a56ef2` zeigte beim Start über beide Pfade dieselbe 52-Byte-Datei. Der SAFE-06-Netzlauf bleibt offen. [Prüfsummen und Planungsbeleg](../evidence/windows-goal-local/reg-xp-017-windows-d2-junction-0a56ef2.json) · [Aufnahme der Junction](../../build/qa-d2-junction-0a56ef2/junction.png) · [Vier Windows-Prüfungen](../../build/qa-d2-junction-0a56ef2/d2-planner.xml)

## Windows-Paket db63413

Im Kontrolllauf von `0a56ef2` blockierten alle vier WinFsp-WebDAV-Kopien auch bei durchgehend erreichbaren Servern. WinFsp meldete die gerade geschriebene Zwischendatei beim ersten Metadatenabruf als fehlend. Die Server empfingen zu diesem Zeitpunkt weiterhin Daten. `db63413` wartet unter Windows bei einem solchen frisch geschriebenen rclone-Zwischenstand abbrechbar auf die erwartete Grösse. Nach verzögert sichtbarem Upload bestätigt das Rücklesen die SHA-256-Prüfsumme vor dem Abschluss. Ein Nachtest weist auch eine gleich grosse Zwischendatei mit anderem Inhalt ab. [Fehlerreproduktion und Nachtest](../evidence/windows-goal-local/safe-06-windows-winfsp-outage-db63413.json)

Im Paketnachtest liefen vier WinFsp-WebDAV-Aufträge parallel. Ein Auftrag wurde pausiert. Während des Uploads eines anderen Auftrags wurde dessen lokaler Testserver gestoppt und der nicht mehr erreichbare TCP-Port bestätigt. Zwei weitere Ziele empfingen weiterhin Daten. Nach Wiederverbindung schlossen dieselben vier Aufträge ab. Alle 88 MiB Nutzdaten, vier Marker und vier unveränderte Kontrolldateien wurden unabhängig geprüft. Im Verlauf standen vier Einträge. Auch REC-05 bestand mit dem neuen Paket nach App-Neustart auf einem Ziel ohne Append. Die fertige Datei behielt ihre Kennung, die Teildatei wurde neu geschrieben. Für den vollständigen SAFE-06-Fall fehlen die vier getrennten SMB-Testlaufwerke und der vorgesehene Gastlauf. [Prüfsummen und Zustände](../evidence/windows-goal-local/safe-06-windows-winfsp-outage-db63413.json) · [Pause und Verbindungsfehler](../../build/qa-safe06-native-db63413/paused-and-blocked.png) · [Vier Abschlüsse](../../build/qa-safe06-native-db63413/four-complete.png)

Das entpackte Paket enthält 680 geprüfte Dateien. Der Starttest der EXE bestand und sie lieferte 21 Ansichten. SHA-256 des Windows-ZIP ist `b338e63a446d7a6f468bf0883e88ff0ebff60b4e720a4b5090c93984d138ad87`. [Windows-ZIP](../../build/qa-safe06-package-db63413/windows/artifacts/OpenCommander-windows-x64.zip) · [SHA-256](../../build/qa-safe06-package-db63413/windows/artifacts/SHA256SUMS) · [21 Ansichten](../../build/qa-safe06-package-db63413/windows-screenshots/captures.json)

Der Windows-Gesamtlauf ergab 796 bestanden, 0 fehlgeschlagen, 1 Fehler und 8 übersprungen. Beim Schliessen eines Testfensters nach der Prüfung der Dateiauswahl trat ein Timeout auf. Alle drei gezielten Nachtests bestanden. Ein zweiter Gesamtlauf wurde nach Abschluss der übrigen Paketprüfungen gestartet. Auf Linux bestanden Pause bei 1 MiB, Fortsetzen mit SHA-256-Vergleich und Rückgängig. [Erster Gesamtlauf](../../build/qa-safe06-package-db63413/windows-regression.xml) · [Gezielter Nachtest](../../build/qa-safe06-package-db63413/windows-teardown-recheck.xml) · [Linux-Gegenprobe](../../build/qa-safe06-package-db63413/linux-resume.log)
