# Speicher für den vollständigen D2-Lauf

## Speicherdiagnose für die macOS-Test-VM am 28. November

Zwei bekannte fehlerhafte Abschnitte aus dem 16,8-GB-Apple-Archiv wurden
erneut per HTTPS bezogen. Beide SHA-256-Werte entsprachen den unabhängig
ermittelten Apple-Referenzen. Die Abschnitte wurden gleichzeitig auf dem
internen APFS und in zwei neu angelegten Dateien auf der SMB-Freigabe
gespeichert. Auf beiden Speicherorten lieferten zwei unabhängige
Wiederöffnungen ohne Dateicache dieselben Prüfsummen wie Apple. In der
früheren NAS-Archivdatei lieferten dieselben beiden Bereiche bei jeder
Wiederöffnung abweichende Werte. Der ältere VM-Systemdatenträger hatte in
den geprüften Headerbereichen keine Partitionstabelle.

Die zwei neuen Kontrolldateien wurden nach dem Vergleich entfernt. Die
Rekonstruktion schreibt die 126 Abschnitte sequenziell in eine neue Datei
im eigenen Testverzeichnis. Jeder Abschnitt wird gegen die Apple-Referenz
geprüft und direkt nach dem Schreiben ohne Dateicache zurückgelesen. Bei
einem Fehler im alten Archiv wird der betroffene Abschnitt frisch bezogen.
Nach dem Schliessen folgen ein vollständiger Prüfsummenlauf und die
ZIP-Integritätsprüfung. Die Nachweise liegen im Verzeichnis
`macos-vm-preflight.o1n4Iq/restore-20261128/restore-storage-control`
unter den D2-Testbelegen. Der Speichervergleich ist abgeschlossen.
Die vollständige Archivprüfung, die Gastinstallation und der D2-Lauf
stehen aus.

Ein eigener Installationsprozess wartet auf den Nachweis aller 126
Abschnitte und des ZIP-Tests. Anschliessend verwendet er ein neues
APFS-Abbild auf dem NAS und prüft das Wiederherstellungsarchiv nach der
Installation erneut auf unveränderte Identität, Grösse und Änderungszeit.
Der Start des Gasts ist an den Installationsbeleg gebunden. Der Starter
bereitet vier eigene Datenträger für die Testaufträge vor und bindet die
Eingaben schreibgeschützt sowie den Belegordner separat ein.

Das Archiv des aktuellen Mac-Testbuilds wurde entpackt, die Signatur
geprüft und das ausführbare Programm bytegenau mit dem bereits in der
Eigenschaften-Abnahme verwendeten Testbuild verglichen. Der Bootstrap
prüft dieses Archiv per SHA-256 und verweigerte den Start auf dem
produktiven Mac wie vorgesehen.

Beim erneuten Öffnen des sequenziell rekonstruierten Archivs wichen die
Bytes in Abschnitt 40 von der Referenz ab. Die Installation blieb
gesperrt. Für den nächsten Versuch stellt ein lokaler HTTP-Dienst das
Archiv über einen schreibgeschützten rclone-NFS-Export bereit. Er prüft
jeden Abschnitt vor der Ausgabe und bezieht einen abweichenden Abschnitt
erneut von Apple. Ein unabhängiger Lesevorgang prüfte Abschnitt 40 durch den
neuen Einhängepunkt erfolgreich. Ein Schreibversuch im isolierten Export
wurde abgewiesen. Apples Virtualization-Framework akzeptierte die
Metadaten des Abbilds und bestätigte Build 24G90 sowie eine kompatible
Gastkonfiguration. Der vollständige ZIP-Test läuft über diesen Export.
Erst sein erfolgreicher Abschluss gibt die Installation frei.

Für REC-03 liegt zusätzlich ein Gastprüfer mit dem aktuellen Testbuild vor.
Der Prüfer wartet auf den sichtbaren Kopier- und Fortsetzen-Befehl im
Gastfenster. Er protokolliert die Auftragskennung, beendet ausschliesslich
den eigenen Testprozess am gespeicherten Zwischenstand und prüft nach dem
Fortsetzen beide vollständigen D2-Dateibäume. Der Hosttest bestätigte,
dass sich der Prüfer ausserhalb des Gasts nicht ausführen lässt.

Der vollständige D2-Datensatz umfasst 20.000 kleine Dateien und vier große Dateien mit zusammen rund 7 GiB. Quelle und vollständige Zielkopie brauchen zusammen rund 14 GiB. Die Vorbereitungsroutine verlangt 17,5 GiB einschließlich Reserve für Dateisystem und laufenden Betrieb.

Beim ersten Bereinigungsschritt wurden 44 neu erzeugbare OpenCommander-Buildprodukte und Compilerverzeichnisse entfernt. Die freie Kapazität stieg dabei von rund 1,0 auf 4,15 GiB. Regenerierbare Gradle-Transformations- und Buildcaches gaben weitere 1,7 GiB frei. Zwei eigene abgeschlossene OpenCommander-Testordner wurden archiviert. Vor ihrer Entfernung wurden Pfade und SHA-256-Werte aus dem Archiv mit den Originalen verglichen. Die Archivierung eines NAS-Testordners stoppte an den für Fehlertests angelegten Spezialdateien. Dieser Ordner blieb erhalten. Die freie Kapazität lag danach bei 7,1 GiB. Spätere Checks maßen 3,29 GiB und zuletzt rund 640 MiB. Die Ursache für die Schwankung wurde nicht festgestellt.

Die bestehende D2-Vorbereitung unterstützt jetzt einen gewählten Datenpfad. Bei einem separaten Laufwerk liegen Quelle und Ziel dort, das isolierte App-Profil liegt weiter unter `/private/tmp`. `--check-only` misst beide Volumes und legt keine Dateien an. Im Test lieferte der Check wegen fehlender Kapazität Status 78. Ein separater Versuch bestätigte, dass eine eigene Datei vollständig alloziert wird, der gespeicherte SHA-256 stimmt und der Schreiber eine bestehende Datei nicht überschreibt.

Der vollständige D2-Lauf wurde wegen fehlender Kapazität nicht gestartet. Beim Abgleich war kein externes physisches Testlaufwerk angeschlossen. Persönliche Dateien, Simulatorgeräte, bestehende Projektdaten und die signierten Installationssicherungen blieben erhalten.

Die Messwerte stehen in `storage-cleanup-r1366.json`, `storage-gradle-rebuildable-r1367.json`, `verified-own-fixtures-storage-r1369/manifest.json` und `d2-capacity-preflight-r1371.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`.

## Erneute Speicherprüfung vor D2

Die Bereinigung regenerierbarer Gradle- und OpenCommander-Compilerdateien erhöhte den unmittelbar gemessenen freien Speicher von 479 MiB auf rund 2,3 GiB. Zwei eigene NTFS-Abbilder und zwei abgeschlossene NAS-Journal-Testordner wurden nach Archivprüfung und SHA-256-Abgleich entfernt. Während der anschließenden Tests schwankte die verfügbare Kapazität erneut. Die D2-Vorprüfung r1454 meldete 1.674.010.624 freie Byte und beendete sich mit Status 78, bevor sie einen Datensatz anlegte. Es war weiterhin kein externes physisches Laufwerk eingebunden. Bei Verwendung eines separaten Datenlaufwerks benötigt das lokale Testprofil zusätzlich 3 GiB freie Kapazität.

Die signierte und notarisierte NTFS-Version Build 45 ist unter `/Applications/OpenCommander.app` installiert. Die Prüfung des installierten Pakets bestätigte Gatekeeper, Notarisierung, Verteilungsprofile und den schreibfähigen FSKit-Treiber. Der Mac wurde während dieser Prüfung nicht neu gestartet.

Die aktuellen Läufe für Cloud- und lokale Warteschlangen, Ordner-Wiederaufnahme, NAS-Journale, sichere Dateioperationen, Abschlussverlauf und NTFS-Registrierung bestanden. Die größere Cloud-Checkpoint-Suite erreichte bei beiden Neuübersetzungen wegen zu wenig Speicher keine Testausführung. Die native Oberflächen-Suite meldete in ihrer Vorprüfung, dass macOS eine Benutzerauthentifizierung verlangt. WebDAV war vom Lauf ausgenommen.

Die erneute D2-Vorprüfung r1761 meldete 9.694.310.400 freie Byte bei 18.790.481.920 benötigten Byte. Sie endete vor Anlage des Datensatzes mit Status 78. Der Nachweis ist `d2-capacity-preflight-r1761.json`.

Die Vorprüfung r1851 mass 3.729.768.448 freie Byte und endete wieder vor Anlage des Datensatzes mit Status 78. Der vollständige D2-Lauf bleibt offen. Der Nachweis ist `d2-capacity-r1851.json`.

Während r1854 sank der freie Speicher unter 400 MB. Zwölf eigene, ausgehängte NTFS- und exFAT-Testabbilder aus sechs abgeschlossenen Läufen wurden komprimiert. Die entpackten Abbilder wurden vor dem Entfernen der unkomprimierten Kopien mit den Original-Prüfsummen verglichen. Der verfügbare Platz stieg unmittelbar von 391.696.384 auf 869.490.688 Byte. Das ist weiterhin zu wenig für D2. Nachweis ist `owned-image-archives-r1854/manifest.json`.

Bei der erneuten Vorprüfung r1857 waren 13.814.104.064 Byte verfügbar; das aktuelle Fixture verlangt 18.790.481.920 Byte. Der Lauf endete mit Status 78 vor dem Anlegen der D2-Daten. Es war kein separates Datenlaufwerk eingebunden. Nachweis: `d2-capacity-r1857.json`.

## D2-Testdaten auf echtem SMB

Am 14. November war das NAS wieder unter `/Volumes/Public` eingebunden. Die D2-Vorprüfung erlaubte die Vorbereitung auf dem NAS mit einem separaten Profil auf APFS. Die vier grossen Dateien waren vollständig geschrieben und synchronisiert. Die 20.000 kleinen Dateien wurden zum Zeitpunkt der letzten Prüfung noch angelegt. Eine unabhängige Manifestprüfung wartet auf den vollständigen Datensatz. Der native D2-Transferlauf mit diesem Datensatz ist noch offen. Der Verlauf steht in `d2-smb-preparation-r1870.log`.

Ein separater Lauf mit eigenen Dateien auf demselben NAS bestand 16 SMB-Prüfschritte, darunter Wiederaufnahme im neuen Prozess, Ersetzen, Verschieben und Rückgängig. Die Tests simulierten verlorene Bestätigungen während echter SMB-Schreibvorgänge. Die getestete ACL wurde vom Server nicht unterstützt. Die Quelle blieb dabei erhalten. Unabhängige Lesezugriffe bestätigten die Bytes an fünf Pfaden. In der signierten Build-105-App erschien beim Kopieren auf das NAS der Namenskonflikt. Nach «Ersetzen» zeigte der Auftrag 100 Prozent. Rückgängig in der Historie und ein unabhängiger Lesezugriff bestätigten die ursprünglichen NAS-Bytes und den unveränderten Inhalt der lokalen Quelle. Nachweise sind `nas-physical-b105-r1870.log`, `nas-physical-b105-proof-r1870.json` und `nas-native-replace-undo-b105-r1870.json`.

Im Folgelauf wurden zwei gleichnamige Testdateien mit unterschiedlichen Inhalten verwendet. F6 mit «Ersetzen» verschob zuerst vom echten NAS auf ein beschreibbares NTFS-Abbild und danach in Gegenrichtung. Nach jedem abgeschlossenen Auftrag bestätigte ein unabhängiger Abruf den erwarteten Zielinhalt und das Fehlen des Quellnamens. Zweimal «Rückgängig» über den jeweiligen Historieneintrag stellte beide Originale bytegenau wieder her. Das Abbild wurde getrennt. Nachweise sind `ntfs-smb-inward-moved-r1871.json`, `ntfs-smb-outward-moved-r1871.json` und `ntfs-smb-native-final-r1871.json`. Elements war an diesem Lauf nicht beteiligt.

Vier abgeschlossene Testordner wurden auf das NAS archiviert. Vor dem Entfernen der lokalen Testkopien wurden alle archivierten Dateipfade und SHA-256-Prüfsummen mit den Originalen abgeglichen. Zusätzlich wurden drei ausgehängte NTFS-Testabbilder mit Prüfsummenprüfung komprimiert und zwei regenerierbare Compiler-Caches entfernt. Der freie lokale Speicher schwankte während der SMB-Vorbereitung weiter.

## Pause beim Vorbereiten einer 2-GiB-SMB-Kopie

Build 105 zeigte beim Pausieren an, dass die Pause noch vorbereitet wurde. Die Quellprüfung lief zunächst weiter. Der Auftrag erreichte die gespeicherte Pause erst nach 131,78 aktiven Sekunden und hatte bereits ein privates Journal angelegt. Es waren noch keine Nutzdaten kopiert.

Build 106 prüft Pause und Abbruch während der Quell- und Zielprüfung. Bei derselben 2-GiB-Quelle auf dem NAS und einem separaten leeren Ziel speicherte Build 106 die Pause nach 8,66 aktiven Sekunden. Die Karte bot «Fortsetzen», das Ziel blieb leer, und der Auftrag hatte noch kein Journal angelegt. Die Werte sind aktive Auftragszeiten, keine gemessene Eingabelatenz. Die NAS-Journalsuite bestand mit 53 PASS-Zeilen. Der neue Test unterbrach die Quellprüfung und bestätigte nach einem ausdrücklichen erneuten Start identische Zielbytes.

Build 106 wurde signiert, notarisiert, installiert und gestartet. Historie, Warteschlangen und der geprüfte gespeicherte Fensterzustand blieben erhalten. Der Mac blieb in derselben Boot-Sitzung. Die native Fortsetzung des gespeicherten 2-GiB-Auftrags und der vollständige D2-Lauf sind separat zu prüfen. Nachweise sind `d2-smb-large-progress-r1872.jsonl`, `d2-native-pause-b106-r1872.json`, `nas-plan-pause-r1872.log` und `postinstall-b106-r1872.json`.

In einem neuen isolierten Build-106-Prozess wurde derselbe gespeicherte Auftrag wieder angezeigt und fortgesetzt. Während der Quellprüfung liessen sich Hilfe und «Einstellungen / Orte» öffnen und schliessen. Während der anschliessenden Kopie liessen sich ein lokaler Testordner und danach der ursprüngliche NAS-Ordner öffnen. Die Auftragskarte zeigte dabei 2 bis 6 Prozent; das Protokoll der Warteschlange bestätigte den Fortschritt in Byte. Für diesen Schritt wurden weder die Reaktionszeit bis zur Bildschirmausgabe noch die Fensterbewegung gemessen. Der Abschluss mit Historieneintrag und unabhängigen Quell- und Zielprüfsummen war zum Zeitpunkt dieser Beobachtung noch offen. Nachweis ist `d2-smb-native-interaction-b106-r1874.json`.

Die Vorbereitung des vollständigen SMB-Datensatzes endete mit Status 0 nach 1.706,1 Sekunden. Das dabei erzeugte Manifest enthält 20.004 Dateien mit 7.522.886.128 Byte. Davon liegen 5.375.402.480 Byte im gemischten Verzeichnisbaum. Die vier grossen Dateien wurden vollständig alloziert und synchronisiert. Die unabhängige Leseprüfung des Manifests auf dem NAS läuft. Nachweise sind `d2-smb-fixture-r1870.json` und `d2-smb-preparation-r1870.log`.

Die unabhängige Leseprüfung brach an `Mixed/A/Chunk.bin` ab. Ein erneuter SHA-256-Abruf bestätigte trotz korrekter Grösse eine Abweichung vom Vorabmanifest. Der gemischte Baum wurde bis dahin von OpenCommander nicht kopiert. Die separate 2-GiB-Quelle stimmte in der Blockprüfung mit ihrem Manifest überein, und ihr eigener Kopierauftrag läuft weiter. Die Ursache für die Abweichung der Testquelle ist offen. Die Vorbereitung liest künftig jede geschriebene Datei zurück und veröffentlicht das Manifest erst nach erfolgreichem Vergleich. Ein isolierter Test bestätigte, dass korrekt geschriebene Bytes akzeptiert und ein vorhandener Pfad sowie eine gleich grosse, veränderte Testdatei abgewiesen werden. Nachweis für die Änderung ist `d2-fixture-readback-test-r1875.json`.

Der Blockvergleich fand genau ein abweichendes Byte bei Offset 1.728.655.708 (ab null). Die drei anderen grossen Quelldateien entsprachen dem ursprünglichen Manifest. Aus dem wiederholten unveränderten Block liess sich eine separate Testdatei mit exakt der ursprünglichen SHA-256-Prüfsumme rekonstruieren. Das fehlerhafte Original blieb für die Untersuchung erhalten. Die Prüfung der 20.000 kleinen Dateien läuft vor dem Einsatz des gemischten Baums weiter. Nachweise sind `d2-smb-source-block-audit-r1875.json` und `d2-source-replacement-r1875.json`.

Der abweichende Wert war beim Standardzugriff und bei einem Lesezugriff mit angefordertem `F_NOCACHE` identisch. Die Zuordnung der Ursache zu einem bestimmten Gerät oder einer bestimmten Schicht bleibt offen. Der neue unabhängige Prüfer `ios/tests/MacAcceptanceTests/verify-d2-copy.py` vergleicht beide Dateibäume mit dem ursprünglichen Manifest. Er prüft SHA-256, Unicode-Namen und leere Ordner und nimmt nur die ausdrücklich übergebenen Journalpfade aus. Ein kleiner Test wies sowohl eine gleich grosse manipulierte Datei als auch ein zusätzliches Verzeichnis mit journalähnlichem Namen ab.

Beim getrennten 2-GiB-Auftrag waren alle 2.147.483.648 Byte geschrieben. Die Warteschlange zeigte weiter «Prüfen» und einen steigenden Zähler für die gelesenen Bytes. Ein Historieneintrag lag zu diesem Zeitpunkt noch nicht vor. Nachweis ist `d2-smb-resumed-b106-r1872.jsonl`. Der vollständige D2-Transfer bleibt bis zum Abschluss der Quelldatenprüfung ausstehend.

## Verzeichnisprüfung bei grossen NAS-Kopien

Bei der Abschlussprüfung wird die Liste der direkt enthaltenen Dateien und Unterordner jetzt einmal aus dem Auftragsmanifest aufgebaut. Zuvor wurde für jeden Ordner das ganze Manifest erneut durchsucht. Die Prüfung zusätzlicher oder fehlender Einträge bleibt gleich. Mit den 20.004 Dateipfaden des D2-Manifests lieferten beide Verfahren dieselben Eintragsmengen für alle 108 Verzeichnisse einschliesslich der Wurzel. Die reine Rechenzeit sank in dieser Stichprobe von 1,279 auf 0,124 Sekunden. Die Messung umfasst keinen NAS-Zugriff und keine UI-Latenz. Die NAS-Journaltests endeten mit Status 0 und 53 PASS-Zeilen. Nachweise sind `d2-children-benchmark-r1877.json` und `nas-child-inventory-r1877.log`.

Ein gesonderter Lauf mit demselben Quellstand auf der echten SMB-Freigabe endete mit Status 0 und 16 PASS-Zeilen. Er prüfte unter anderem Teilkopie mit Prozesswechsel, Ersetzen mit Rückgängig und Wiederaufnahme nach absichtlich verlorenen Bestätigungen. Die ACL-Variante wurde vom NAS abgewiesen; die Quelle blieb erhalten. Nachweis ist `nas-child-physical-r1877.log`. Eine Prozessprobe des getrennten Build-106-Auftrags zeigte während unverändertem Fortschrittszähler echte Leseaktivität in der Prüfung des Rückgängig-Belegs. Nachweis ist `d2-b106-verification-process-r1877.txt`.

Build 107 wurde signiert, von Apple notarisiert und installiert. Die Prüfung bestätigte die schreibfähige FSKit-Erweiterung sowie den Erhalt von Historie, Warteschlangen und dem geprüften Fensterzustand. Das System blieb in derselben Boot-Sitzung. Der separate grosse Auftrag wurde weiterhin im isolierten Build-106-Profil beobachtet. Nachweise sind `installed-distribution-b107-r1877.log` und `postinstall-b107-r1877.json`.

## Zweistündiger Cloud-Dauerlauf mit simulierten Unterbrechungen

Der Lauf beendete sich nach 7.202,901 Sekunden mit Status 0. Vier unabhängige Testkanäle durchliefen 5.838 Verschiebungen mit Rückgängig und Bytevergleich, 5.838 simulierte Verbindungsausfälle und 1.948 Pausen mit Wiederaufnahme aus dem Journal. Alle Kanäle meldeten Abschluss ohne offene Anfragen. Die Simulation lief auf Adaptern für den produktiven Cloud-Client. Die Prüfung mit echten Netzwechseln und vier parallelen Aufträgen in der Oberfläche bleibt ausstehend. Nachweise sind `cloud-endurance-b102-r1860.log` und `cloud-endurance-b102-final-r1877.json`.

## Rückgängig-Beleg nach grossen NAS-Kopien

Eine Prozessprobe von Build 106 hat einen vollständigen zusätzlichen Lesevorgang in der allgemeinen Momentaufnahme des Ziels gezeigt. Für Belege mit eigenem NAS-Journal wird diese Momentaufnahme nicht benötigt. Die Abschlussprüfung liest das Ziel weiterhin aus dem Journal nach, vergleicht Inhalt und Metadaten und prüft bei Ersetzen oder Verschieben auch die behaltenen Versionen. Ein Regressionstest hat den journalgebundenen Beleg serialisiert und wieder geladen. Bei einem nachträglich geänderten Byte verweigerte die Anwendung sowohl einen neuen Beleg als auch das Rückgängig mit dem gespeicherten Beleg. Quelle und verändertes Ziel blieben erhalten. Nachweise sind `d2-b106-verification-second-r1877.txt`, `local-completion-with-plain-receipt-r1878.log` und `nas-journal-receipt-r1878.log`.

Der isolierte Build-106-Auftrag mit der ID `B42BA713-2AA1-4129-9FA0-AD4D783B188A` erreichte nach dem App-Neustart den gespeicherten Zustand «Fertig» mit 2.147.483.648 Byte, 1 von 1 Datei und bestätigtem Historieneintrag. Die unabhängige SHA-256-Nachprüfung läuft. Der gesperrte Mac verhinderte eine erneute Beobachtung der Karte in der Oberfläche. Die separate Prüfung aller 20.000 kleinen D2-Quelldateien endete ohne Abweichung. Sie bestätigte auch die erwarteten Pfade und leeren Ordner. Nachweise sind `d2-smb-resumed-b106-r1872.jsonl` und `d2-smb-small-source-verification-r1875.json`.

Die lokalen Abschluss- und NAS-Journaltests sowie der erneute Lauf mit 16 Prüfschritten auf dem echten SMB-Server endeten jeweils mit Status 0. Build 108 wurde signiert, von Apple notarisiert und installiert. Das installierte Paket bestand die Prüfungen für Gatekeeper und schreibfähiges FSKit. Historie, Warteschlangen und geprüfter Fensterzustand blieben beim App-Neustart erhalten. Der Mac wurde nicht neu gestartet. Nachweise sind `nas-receipt-physical-r1878.log`, `installed-distribution-b108-r1878.log` und `postinstall-b108-r1878.json`.

Die unabhängige Abschlussprüfung der separaten 2-GiB-Kopie verglich Quelle und Ziel vollständig. Beide stimmten mit der vorab aufgezeichneten SHA-256-Prüfsumme überein. Der ursprüngliche Auftrag war abgeschlossen und in der Historie gespeichert. Der rekonstruierte D2-Quellbaum ist ebenfalls geprüft. Alle 20.004 Dateien und die erwarteten Verzeichnisse entsprechen dem unveränderten Manifest. Die abweichende ursprüngliche Testdatei liegt separat für die Untersuchung vor. Nachweise sind `d2-smb-large-final-b106-r1872.json` und `d2-smb-source-restored-r1875.json`. Der vollständige Zielbaum wurde zu diesem Zeitpunkt noch nicht erzeugt.

Nach der Installation von Build 108 liefen zusätzlich zwei Image-Suiten erfolgreich durch. Der exFAT-Lauf enthielt 39 PASS-Zeilen. Der NTFS/exFAT-Lauf mit der installierten FSKit-Erweiterung enthielt 25. Verschieben in beiden Richtungen, Wiederaufnahme nach erneutem Einhängen und Rückgängig wurden bytegenau geprüft. Die Testabbilder wurden ausgehängt. Für diesen Lauf war keine physische Elements-Festplatte angeschlossen. Nachweise sind `exfat-receipt-r1878.log` und `ntfs-exfat-receipt-r1878.log`.

## Vollständige NAS-Kopie mit isolierter Warteschlange

Der Mac war für den Oberflächentest weiterhin gesperrt. Aus dem Quellstand von Build 108 wurde deshalb ein separater Testprozess für die produktive Kopierwarteschlange und den Historienspeicher kompiliert. Er verwendet ausschliesslich das geprüfte D2-Quellverzeichnis, ein neues leeres Ziel auf demselben SMB-Volume und einen privaten Historienspeicher. Der erste Start wurde vor dem Anlegen eines Auftrags abgewiesen, weil Foundation den temporären Pfad als `/tmp` zurückgab. Nach dem Abgleich auf denselben exakt benannten Testpfad meldete die gespeicherte Warteschlange zwei laufende Aufträge für `Large2GiB.bin` und `Mixed`. Ein separater Prozess wartet auf beide abgeschlossenen Aufträge und prüft danach beide Verzeichnisbäume anhand des ursprünglichen Manifests. Nachweise liegen in `d2-queue-r1879` unter dem Abnahmeverzeichnis. Die native Bedienung und echte Netzwechsel bleiben separat zu prüfen.

## Wiederaufnahme nach Wechsel des NTFS-Mediums

Mit der installierten Erweiterung von Build 108 wurde ein zweites Testabbild mit abweichender NTFS-Seriennummer und identischen Journalpfaden am gleichen Einhängepfad angeschlossen. Die Warteschlange verweigerte die Fortsetzung und den vorgemerkten Abbruch auf dem zweiten Abbild. Dessen Dateien, die Prüfpunkte und die Pfadreservierungen blieben erhalten. Nach dem erneuten Einhängen des ursprünglichen Abbilds wurden Datei und Ordner über einen neuen Prozess bytegenau fortgesetzt. Das vorgemerkte Abbrechen entfernte nur die zugehörige Teilkopie. Auch Rückgängig für die Ordnerkopie bestand. Die Abbilder wurden getrennt. Nachweis ist `ntfs-wrong-volume-b108-r1881.log`. Der native Ablauf mit einem physischen Laufwerk und vollständigem D2-Datensatz bleibt offen.

Der laufende D2-Test endete mit einem Prüffehler beim Ziel der separaten 2-GiB-Datei. Die Warteschlange hatte 2.147.483.648 geschriebene und geprüfte Byte gespeichert, aber keine fertige Datei und keinen Historieneintrag. Die Teststeuerung beendete sich beim ersten Fehler. Der zweite Auftrag war noch in der Quellplanung. Die Zieldatei und das private Journal der ersten Kopie blieben erhalten. Eine unabhängige Analyse liest die Quelle und das Ziel vollständig, das Ziel zusätzlich über einen Deskriptor mit angefordertem `F_NOCACHE`. Nachweise stehen in `d2-queue-r1879/run.log` und dem gespeichertem Auftragszustand.

Die vollständige Cloud-Wiederaufnahmesuite endete mit Status 0 und 501 PASS-Zeilen, darunter Zusammenfassungen und Ausgaben von Kindprozessen. Kontrollierte Cloud-Transporte deckten Prozessabbrüche bei Veröffentlichung und Quellverschiebung, die Wiederaufnahme, persistente Historie und Rückgängig ab. Nachweis ist `cloud-checkpoint-b108-r1881.log`.

Die unabhängige Analyse bestätigte die ursprüngliche SHA-256-Prüfsumme der Quelle und genau ein abweichendes Byte im Ziel bei Offset 959.784.142 (ab null). Der Standardzugriff und der Zugriff mit angefordertem `F_NOCACHE` lieferten dieselbe Abweichung. Damit hat OpenCommander den beschädigten Zielinhalt erkannt und zu Recht keinen Erfolg gespeichert. Die Ursache der Byteabweichung ist offen. Nachweis ist `d2-queue-r1879/target-integrity-r1881.json`.

Der zweite Auftrag `7B3E26AF-5B1B-45FD-AC34-C4B18DB274D0` wurde in einem neuen Testprozess als pausiert wieder geladen. Nach ausdrücklichem Fortsetzen zeigte dieselbe gespeicherte ID wieder die Quellplanung. Das fehlerhafte Ziel und das Journal des separaten 2-GiB-Auftrags blieben für die Diagnose erhalten. Nachweis ist `d2-queue-r1879/resume-mixed-r1881.log`.

Ein zusätzlicher Lesezugriff auf die betroffene Stelle bestätigte, dass genau ein Bit abweicht. Als Kontrolle kopiert das macOS-Werkzeug `dd` dieselbe 2-GiB-Quelle in ein neues, isoliertes Verzeichnis auf derselben SMB-Freigabe. Nach der Synchronisation liest ein separater Prüfschritt das Ziel vollständig zurück und vergleicht es mit der ursprünglichen SHA-256-Prüfsumme. Der Kontrolllauf war zuletzt noch aktiv. Auch die Quellplanung des ursprünglichen Verzeichnisauftrags war weiterhin aktiv. Eine Prozessprobe zeigte dabei die Erfassung der SMB-Metadaten. Nachweise sind `d2-queue-r1879/target-bit-difference-r1882.json`, `d2-queue-r1879/smb-system-copy-r1882.log` und `d2-queue-r1879/mixed-process-r1882.txt`.

## Sichtbarer Fortschritt bei der NAS-Quellplanung

Die Detailansicht zeigt während der NAS-Quellplanung die Zahl der bereits geprüften Dateien. Gesamtzahl, kopierte Bytes und Prozentwert werden aus dem vollständigen Plan abgeleitet und bleiben bis dahin offen. Die Anzeige wird höchstens viermal pro Sekunde aktualisiert. Der Test mit 1.001 Dateien bestätigt eine lückenlose Zählung vor Publikation des Ziels. Der laufende D2-Auftrag verwendet weiterhin den ursprünglichen Testprozess. Nachweise stehen in `nas-journal-planning-r1883.log`, `transfer-queue-planning-r1883.log` und `transfer-card-planning-r1883.log`.

Build 109 wurde signiert, von Apple notarisiert und installiert. Die Prüfung des installierten Pakets bestätigte Gatekeeper und die schreibfähige NTFS-Erweiterung. Historie, Warteschlangen und der geprüfte Fensterzustand blieben erhalten. macOS wurde nicht neu gestartet. Die visuelle Prüfung der neuen Anzeige wartet auf die entsperrte Oberfläche. Nachweise sind `postinstall-b109-r1883.json` und `installed-distribution-b109-r1883.log`.

## Vergleich der SMB-Zugriffe

Eine Prozessprobe während der laufenden Tests erfasste drei unterschiedliche Aufrufer im Dateisystem. Das macOS-Werkzeug `dd` wartete in `read`, der Verzeichnisauftrag beim Öffnen einer Quelldatei und der separate NAS-Test beim Abruf von Dateiattributen. Die letzte Byteprobe von `dd` meldete 1.530.920.960 übertragene Byte. Das Ziel war zu diesem Zeitpunkt noch nicht vollständig gelesen und geprüft. Die Proben belegen Wartezeit bei SMB-Zugriffen, lassen aber die Ursache der früheren Bitabweichung offen. Nachweise sind `d2-queue-r1879/*-smb-r1884.sample` und `d2-queue-r1879/smb-system-copy-r1882.log`.

Die Cloud-Identitätsprüfung, OAuth-Tests sowie die CloudFileClient- und OneDrive-Suiten wurden mit dem Quellstand von Build 109 erneut ausgeführt. Alle vier Prozesse endeten mit Status 0. Geprüft wurden unter anderem abgebrochene Anmeldungen, verspätete OAuth-Rückrufe, geänderte Konto- und Ordneridentitäten und Rückgängig nach Prozessabbruch. Die Tests verwendeten isolierte Transportschnittstellen und einen lokalen OAuth-Rückrufserver. Persönliche Anmeldungen und tatsächliche öffentliche Freigaben waren nicht Teil dieser Runde. Die vier Protokolle enden auf `-b109-r1884.log`.

Die Prozessprobe des SMB-Tests zeigte einen zusätzlichen Dateisystemaufruf aus `URL.appendingPathComponent`, bevor der NAS-Kopierer seine eigene Pfadprüfung ausführte. Der Kopierer übergibt nun den bekannten Typ für Journalpfade, Verzeichnisse und Manifest-Einträge. Die expliziten Prüfungen von Pfad, Dateiidentität, Inhalt und Metadaten bleiben bestehen. Die lokalen Journal- und Abschlussläufe waren erfolgreich. Der isolierte Zeitvergleich auf dem NAS und die laufenden grossen Kopien haben noch keinen Endbefund geliefert.

Der Vergleich von 24 identischen Dateipfaden auf der SMB-Freigabe ist abgeschlossen. Die Variante mit impliziter Typabfrage benötigte insgesamt 101,029 Sekunden. Mit übergebenem Dateityp dauerte das Zusammensetzen derselben Pfade 0,00034 Sekunden. Die Reihenfolge wechselte bei jedem Pfad. Gemessen wurde nur die URL-Konstruktion während der beobachteten SMB-Verzögerung. Nachweis ist `smb-explicit-path-type-r1885.json`.

Build 110 wurde von Apple notarisiert, installiert und gestartet. Die Paketprüfung bestätigte die schreibfähige NTFS-Erweiterung. Historie, Warteschlange und geprüfter Fensterzustand blieben über den App-Wechsel erhalten. macOS blieb in derselben Boot-Sitzung. Der unabhängige `dd`-Vergleich hat alle 2.147.483.648 Byte geschrieben und prüft die Ziel-Prüfsumme. Nachweise sind `postinstall-b110-r1885.json`, `installed-distribution-b110-r1885.log` und `d2-queue-r1879/smb-system-copy-r1882.log`.

Der unabhängige `dd`-Vergleich endete mit Status 0. Auf derselben SMB-Freigabe entsprach die Zielkopie mit 2.147.483.648 Byte exakt der ursprünglichen SHA-256-Prüfsumme. Der Blockvergleich fand keine Abweichung. Dieser eine Kontrolllauf erklärt die frühere sporadische Bitabweichung nicht. Der ursprüngliche fehlerhafte Auftrag bleibt als solcher erhalten. Für den weiterhin laufenden Verzeichnisauftrag wartet ein unabhängiger Prüfer auf seinen eigenen Abschlussbeleg und prüft anschliessend genau den Teilbaum `Mixed` mit 20.003 Dateien, Unicode-Pfaden und den leeren Ordnern. Nachweise sind `d2-queue-r1879/smb-system-copy-r1882.json` und `d2-queue-r1879/mixed-independent-r1886.log`.

Der SMB-Testlauf von Build 109 hat nach den beobachteten Verzögerungen alle 16 Prüfungen bestanden. Unter Build 110 bestanden alle 26 Wiederaufnahmeszenarien auf isolierten Loopback-NFS-Freigaben. Dazu gehörten der Medienwechsel, ein anderer Export am selben Pfad, Ersetzen, Abbrechen, Rückgängig und eine getrennte Prüfsumme auf dem Backend, nachdem die App noch ausstehende Synchronisierung gemeldet hatte. Alle Test-Mounts wurden ausgehängt. Nachweise sind `nas-planning-physical-r1883.log` und `nfs-full-b110-r1886.log`.

Auch der SMB-Testlauf aus dem Quellstand von Build 110 bestand die 16 Szenarien auf der echten Freigabe. Die frühere 2-GiB-Abweichung wird mit dem aktuellen Build in einem neuen Auftrag und einem eigenen leeren Ziel geprüft. Die gespeicherte Warteschlange bestätigt die aktive Planung für die ursprüngliche Quelle. Der Prüfer vergleicht nach Abschluss beide Dateihashes mit dem unveränderten Manifest und verlangt den Historienbeleg. Der frühere fehlerhafte Zielpfad und sein Journal bleiben für die Diagnose erhalten. Der separate Verzeichnisauftrag läuft weiter. Nachweise sind `nas-path-type-b110-r1886.log` und `d2-queue-r1887/run.log`.

Die Quellplanung verwendet nun denselben offenen Deskriptor für SHA-256 und Metadaten. Vor dem Lesen wird geprüft, ob Dateisystem, Inode, Typ und bei Dateien auch Grösse mit dem zuvor gelesenen Pfad übereinstimmen. Die nachgelagerte Identitätsprüfung beim Schliessen des SMB-Handles bleibt erhalten. Dies spart ein Öffnen pro Quelldatei. Die lokalen Journal- und Abschlusstests sind bestanden. Der zugehörige Test auf der echten SMB-Freigabe sowie Build 111 laufen weiter. Nachweise sind `nas-journal-same-descriptor-r1888.log` und `local-completion-same-descriptor-r1888.log`.

Der zugehörige SMB-Lauf endete mit Status 0 und 16 PASS-Zeilen. Build 111 wurde signiert, von Apple notarisiert, installiert und gestartet. Die NTFS-Paketprüfung und der Vergleich des gespeicherten Zustands waren erfolgreich. Die laufenden D2-Aufträge verwenden ihre ursprünglichen Prozesse. Nachweise sind `nas-same-descriptor-r1888.log`, `installed-distribution-b111-r1888.log` und `postinstall-b111-r1888.json`.

Mit der installierten FSKit-Erweiterung von Build 111 wurde der NTFS/exFAT-Lauf auf zwei isolierten Abbildern erfolgreich wiederholt. Er prüfte in beiden Richtungen unter anderem Kopieren, Verschieben, Namenskonflikte, ein getrenntes Ziel, Wiederaufnahme nach erneutem Einhängen und Rückgängig. Beide Abbilder wurden getrennt. Nachweis ist `ntfs-exfat-b111-r1889.log`. Elements war nicht angeschlossen.

Die isolierte 2-GiB-Wiederholung aus dem Quellstand von Build 110 erreichte «Fertig» mit einem bestätigten Historieneintrag. Die unabhängige SHA-256-Prüfung läuft. Der frühere fehlerhafte Auftrag bleibt separat erhalten. Der mit Build-111-Quellen gestartete Live-Test Dropbox → Google Drive stoppte vor der Anlage von Testdateien. Beide vorhandenen Kontobindungen lieferten `cloud_config_changed`. Es wurde weder eine Neuanmeldung noch eine Änderung der Bindungen ausgelöst. Nachweise sind `d2-queue-r1887/run.log` und `live-cross-queued-b111-r1889.log`.

Die unabhängige Prüfung der Wiederholung endete erfolgreich. Quelle und neues Ziel stimmen über alle 2.147.483.648 Byte mit der ursprünglichen SHA-256-Prüfsumme überein. Der Abschlussbeleg enthält die ursprüngliche ID dieser Wiederholung und die bestätigte Historie. Nachweis ist `d2-queue-r1887/verified.json`. Die Ursache des sporadischen früheren Bitfehlers ist weiterhin offen.

Eine lesende Diagnose hat die Ursache der fehlgeschlagenen Cloud-Vorprüfung eingegrenzt. Die aktuellen Konfigurationen von Google Drive und Dropbox passen jeweils nicht zu ihrem gespeicherten Fingerabdruck. Beide Dateien waren während der Prüfung stabil und für keine Bindung war eine Token-Aktualisierung vorgemerkt. Die Ausgabe enthält nur Wahrheitswerte je Anbieter. Die Diagnose hat keine Bindung geändert. Die Cloud-Lease-Suite prüfte mit synthetischen Konten unter anderem die Übernahme regulärer Token-Aktualisierungen, die Ablehnung unerwarteter Änderungen und das erneute Bestätigen mit Erhalt der alten Kontozuordnung. Nachweise sind `cloud-pin-diagnostic-r1890.json` und `cloud-lease-b111-r1890.log`.

Der aktive D2-Verzeichnisauftrag wurde beim Lesen einer Unicode-Datei im dritten Teilordner von `Mixed/B` beobachtet. Eine zweite Probe erfasste später `Mixed/B/Batch-003`. Die Quellplanung schreitet damit voran. Kopierabschluss und Zielvergleich stehen aus. Nachweis ist `d2-queue-r1879/mixed-path-observation-r1891.txt`.

Die aktuellen Loopback-Tests für FTP, FTPS und SFTP bestanden. Geprüft wurden unter anderem Passwort und Schlüssel, falsche Kennwörter und Zertifikate, ein tatsächlicher TCP-Verbindungsabbruch mit Wiederholung, exakte Dateiinhalte und Wiederherstellung. Die separaten Tests für lokale Vorschaugrenzen, Suche, Vergleich und Mehrfachumbenennung bestanden ebenfalls. Nachweise sind `remote-b111-r1891.log`, `image-preview-b111-r1891.log` und `commander-tools-b111-r1891.log`. Die Live-Matrix für Cloud-Vorschauen steht separat aus.

Die Cloud-Bridge liest die rclone-Prüfsumme aus einem regulären, dem Benutzer gehörenden Eintrag. Symbolische Links, FIFOs, überlange Inhalte und für andere Benutzer beschreibbare Dateien werden abgelehnt. Der isolierte Test mit echter HTTPS-Bereitstellung umfasste 25 PASS-Zeilen. Er prüfte auch den erneuten Zugriff auf die frisch installierte Test-Runtime. Nachweis ist `runtime-marker-final-r1892.log`.

Build 112 wurde signiert, von Apple notarisiert, installiert und gestartet. Das installierte Paket bestand Gatekeeper und die Prüfung der schreibfähigen FSKit-Erweiterung. Historie, Warteschlangen und der geprüfte Fensterzustand blieben erhalten. Der Mac wurde nicht neu gestartet. Der getrennte SMB-Auftrag und sein Prüfer liefen beim Versionswechsel weiter. Nachweise sind `postinstall-b112-r1892.json` und `installed-distribution-b112-r1892.log`.

Beim Erkennen externer rclone-Mounts prüft OpenCommander das Dateisystem zusätzlich über die bereits geöffneten Ordner und die Konfigurationsdatei. Der Test auf vier gleichzeitig eingehängten Loopback-NFS-Freigaben bestätigte die getrennten Anbieteranzeigen, exakte Testinhalte und die Ablehnung von Konfigurationen auf den Freigaben. Der Lauf meldete 21 bestandene Prüfungen. Alle vier Mounts wurden getrennt. Der Wechsel eines Mounts genau während des Öffnens wurde nicht erzwungen. Nachweis ist `storage-mount-trust-r1893.log`.

Build 113 wurde signiert, notarisiert, installiert und gestartet. Das installierte Paket bestand Gatekeeper und die Prüfung der schreibfähigen FSKit-Erweiterung. Anschliessend bestanden 25 Prüfungen mit zwei isolierten NTFS- und exFAT-Abbildern, darunter die Wiederaufnahme und Rückgängig in beiden Richtungen. Beide Abbilder wurden ausgehängt. Elements war nicht verfügbar. Der Mac wurde nicht neu gestartet. Nachweise sind `postinstall-b113-r1893.json`, `installed-distribution-b113-r1893.log` und `ntfs-exfat-b113-r1893.log`. Die NAS-Quellplanung wurde zwischenzeitlich bei `Mixed/C/Batch-003` beobachtet.

Auf der echten SMB-Freigabe wurde ein isolierter Testprozess nach dem Synchronisieren des ersten Datenblocks mit SIGKILL beendet. Das Journal war weiterhin lesbar und meldete keinen Abschluss. Ein neuer Prozess setzte denselben Auftrag fort. Ein unabhängiger SHA-256-Vergleich bestätigte die unveränderte Quelle und das exakte 3.145.745-Byte-Ziel. Die Suite meldete 18 PASS-Zeilen. Der neue Test deckt den Kopiermotor auf SMB ab. Die sichtbare Wiederaufnahme im vollständigen D2-Szenario bleibt offen. Nachweise sind `nas-crash-conclusive-b113-r1894.log` und `nas-crash-readback-b113-r1894.json`.

Ein isolierter APFS→SMB-Verschiebeauftrag wurde nach der Sicherung der Quelle per SIGKILL unterbrochen. Der neue Prozess verweigerte die Fortsetzung, solange eine neu angelegte Testdatei am ursprünglichen Quellpfad lag. Das verifizierte Ziel und die neue Datei blieben vorhanden. Nach dem Sichern der neuen Datei an einem separaten Pfad wurden derselbe Auftrag und Rückgängig abgeschlossen. Die unabhängige Kontrolle bestätigte die ursprüngliche SHA-256-Prüfsumme, die neue Datei und das entfernte NAS-Ziel. Die SMB-Suite meldete 20 PASS-Zeilen. Der getrennte grosse D2-Auftrag hatte unterdessen mit dem Schreiben von `Mixed/A` begonnen. Nachweise sind `nas-move-cleanup-b113-r1895.log` und `nas-move-cleanup-readback-r1895.json`.

Für den Ausfalltest wurde die separate SMB-Freigabe `Test` ausgehängt. Nach einem simulierten Verlust der Schreibbestätigung lag dort bereits ein 1-MiB-Teilstand. Ohne Freigabe verweigerte ein neuer Prozess die Fortsetzung und liess den leeren Einhängepunkt und das lokale Journal unverändert. Nach dem erneuten Einhängen konnte derselbe Auftrag fortgesetzt werden. Quelle und Ziel stimmten über 8 MiB per unabhängigem SHA-256-Vergleich überein. Die Freigabe `Public` mit dem laufenden D2-Auftrag blieb verbunden. Nachweis ist `smb-isolated-remount-r1896.json`.

Beim Abbrechen auf der ausgehängten SMB-Freigabe blieb die Bereinigung korrekt vorgemerkt. Nach erneutem Einhängen änderte der Server jedoch beim Umbenennen der Teildatei in den privaten Journalordner deren Inode-Nummer. Die korrigierte SMB-Prüfung verwendet am öffentlichen Pfad weiterhin die gespeicherte Inode-Nummer. Im privaten Wiederherstellungsordner prüft sie Kennzeichnung, Inhalt und Identität am dort geöffneten Pfad. Der bereits blockierte Auftrag konnte danach bereinigt werden. Ein frischer Lauf bestätigte alle drei Phasen mit derselben Auftrags-ID und entfernte genau die 2-MiB-Teildatei. Die Quelldatei und die unabhängige Testdatei blieben bitgenau erhalten. Nachweise sind `smb-offline-cancel-r1897.json` und `smb-replay-retired-r1897.log`.

Die korrigierte Version Build 114 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für die schreibfähige FSKit-Erweiterung bestanden. Der geprüfte Anwendungszustand blieb erhalten und der Mac wurde nicht neu gestartet. Die 53 NAS-Journal-Prüfungen bestanden. Nachweise sind `postinstall-b114-r1897.json` und `installed-distribution-b114-r1897.log`.

Die wiederholbare SMB-Suite unterbricht die Bereinigung jetzt unmittelbar nach dem Verschieben der Teildatei. Sie prüft, dass veränderte Bytes trotz gültiger Kennzeichnung die Bereinigung stoppen und eine neue Datei am ehemaligen Ziel unberührt bleibt. Nach Wiederherstellung der Test-Teildatei wurde nur diese bereinigt. Der Lauf meldete 21 PASS-Zeilen. Nachweise sind `smb-retired-integrity-r1898.log` und `smb-retired-integrity-r1898.json`.

Die NAS-Kopie speichert den letzten synchronisierten Datenblock und die anschliessende Dateiverifikation bei Erfolg im selben Journal-Eintrag. Das spart einen synchronisierten Journalschreibvorgang pro erfolgreich kopierter Datei mit Daten. Bei einem Prüffehler bleibt der Offset ohne Abschlussmarkierung erhalten. Die Tests bestätigten die Wiederaufnahme in einem neuen Prozess. NAS-Journal, Warteschlange und reale SMB-Freigabe meldeten 55, 58 und 21 PASS-Zeilen. Der bereits laufende D2-Prozess verwendet den bisherigen Code. Nachweise sind `nas-final-block-r1899.log`, `queue-final-block-r1899.log` und `smb-final-block-r1899.log`.

Build 115 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für schreibfähiges NTFS bestanden. Der geprüfte Anwendungszustand blieb erhalten. Der Mac wurde nicht neu gestartet. Nachweis ist `postinstall-b115-r1899.json`.

Auf der echten SMB-Freigabe wurde der Kopiermotor viermal mit 30 kleinen Unicode-Dateien gemessen, abwechselnd mit altem und neuem Code. Alle vier Ziele stimmten bei Namen und SHA-256 mit dem Ausgangsmanifest überein. Die Zahl der Journaleinträge sank von 124 auf 94. Die reine Kopierphase dauerte im Mittel 6.81 s vorher und 6.28 s nachher. Quellplanung und unabhängige Verifikation wurden separat ausgeführt. Der grosse D2-Auftrag lief parallel. Nachweis ist `nas-benchmark-r1900/result.json`.

OneDrive-Ordnerlisten sind jetzt auf 1.000 Antwortseiten und 100.000 Einträge begrenzt. Fortlaufende leere Seiten oder übergrosse Listen führen zu einem Fehler. Die 103 OneDrive-Prüfungen umfassten die beiden neuen Grenzfälle über einen kontrollierten Microsoft-Graph-Transport. Eine echte Kontoanmeldung war nicht Teil dieses Laufs. Nachweis ist `onedrive-page-bounds-r1901.log`.

Build 116 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und das Paket mit schreibfähiger NTFS-FSKit-Erweiterung bestanden. Geprüfter Anwendungszustand und macOS-Sitzung blieben erhalten. Nachweis ist `postinstall-b116-r1901.json`.

OneDrive akzeptiert die vollständige Fortsetzungs-URL von Microsoft Graph. Seitenübergreifend müssen die Eintrags-IDs eindeutig sein. Meldet Graph einen Elternordner, muss er mit dem angefragten Unterordner übereinstimmen. Getestet wurden eine Fortsetzung über den kanonischen Laufwerkspfad, eine doppelte ID und ein anderer Elternordner. Die Suite meldete 104 bestandene Prüfungen mit kontrolliertem Transport. Nachweis ist `onedrive-identity-r1902.log`. [Microsoft Graph: Ordnerinhalt](https://learn.microsoft.com/graph/api/driveitem-list-children?view=graph-rest-1.0)

Build 117 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Prüfung der schreibfähigen FSKit-Erweiterung bestanden. Die erste Abfrage des Notarisierungstickets wurde durch einen Netzfehler unterbrochen. Die Wiederholung war erfolgreich. Nachweis ist `postinstall-b117-r1902.json`.

Mit der installierten NTFS-Erweiterung aus Build 117 bestanden zwei Läufe auf isolierten Abbildern mit 29 und 22 PASS-Zeilen. Ein anderes Abbild mit identischen Journalpfaden und neuer NTFS-Seriennummer wurde bei Fortsetzen und Abbrechen abgelehnt. Nach erneutem Einhängen des Originals gelangen Dateikopie, Ordner-Wiederaufnahme und Rückgängig. Apples eigener NTFS-Treiber öffnete das zweite Testabbild schreibgeschützt und bestätigte die gespeicherten Unicode-Inhalte, Zeitstempel, Umbenennungen und Löschungen. Alle Abbilder wurden ausgehängt. Elements war nicht angeschlossen. Nachweise sind `ntfs-wrong-volume-b117-r1903.log` und `ntfs-fskit-b117-r1903.log`.

Wenn ein externer Drag-and-drop-Anbieter mehrere Dateiformate anbietet und das erste nicht liefern kann, versucht OpenCommander die nächste geeignete Darstellung. Im Test blieben der Dateiname und die exakten Bytes erhalten. Eine bereitgestellte Kopie verleiht keine Berechtigung, die Quelldatei zu verschieben. Die NSItemProvider-Suite meldete 19 bestandene Prüfungen. Der Test verwendete die native Schnittstelle mit einer kontrollierten Quelle. Die sichtbare Ziehgeste blieb wegen des gesperrten Mac ungeprüft. Nachweis ist `file-drop-alternatives-r1904.log`.

Build 118 mit der Drag-and-drop-Korrektur wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Prüfung der schreibfähigen NTFS-Erweiterung bestanden. Der geprüfte App-Zustand blieb erhalten. Der Mac wurde nicht neu gestartet. Nachweis ist `postinstall-b118-r1904.json`.

Ein neuer zweistündiger Cloud-Dauerlauf mit den aktuellen Quellen ist gestartet. Der Test zählt jetzt nur den gezielt ausgelösten Netzfehler und explizite Abbrüche. Bei der Wiederaufnahme muss genau der ursprüngliche Auftrag im Journal stehen. Alle vier parallelen Testabläufe haben bereits geprüfte Zyklen abgeschlossen. Das Gesamtergebnis steht aus. Die Verbindungsfehler werden im Testadapter ausgelöst. Startnachweis ist `endurance-strict-start-r1905.json`.

Die Cloud-Warteschlange bestand 61 Testgruppen. Ein echter Abbruch eines isolierten Kindprozesses erhielt Auftrags-ID und Kontobindung. Offline- und Anmeldefehler beim Abbrechen blieben nach dem Öffnen im Journal und führten nicht zu einem Neustart des Schreibvorgangs. Die Cloud-Antworten wurden im Adapter kontrolliert. Nachweis ist `cloud-queue-b118-r1906.log`. Der parallele D2-Auftrag hat den ersten 2-GiB-Block erreicht und kopiert ihn auf die SMB-Freigabe.

Die Cloud-Bridge unterscheidet defekte symbolische Links von fehlenden Kontobindungen. Sie lehnt Spezialdateien beim Einlesen ohne Blockieren ab. Eine gültige Bindung behält ihre bisherige Identität. Alle 17 Prüfungen mit isolierten Testkonten bestanden. Die bestehenden Live-Bindungen bleiben separat zu bestätigen. Nachweis ist `cloud-lease-pin-r1907.log`.

Build 119 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für die schreibfähige FSKit-Erweiterung bestanden. Der geprüfte Anwendungszustand blieb erhalten. Der Mac wurde nicht neu gestartet. Nachweis ist `postinstall-b119-r1907.json`.

Der erste 2-GiB-Block des laufenden D2-SMB-Auftrags wurde unabhängig geprüft. Quelle und Ziel entsprechen über 2.147.483.648 Byte der ursprünglichen SHA-256-Prüfsumme aus dem Manifest. Der Nachweis gilt für `Mixed/A/Chunk.bin`. Die vollständige Baumprüfung läuft nach Abschluss des Auftrags. Nachweis ist `d2-queue-r1879/first-chunk-independent-r1908.json`.

Die bestehende Warteschlange für Online-Vorschaubilder wurde für den Test in das Vorschau-Modul verschoben. Der Test bestätigte höchstens zwei gleichzeitige Aufgaben, höchstens eine je Cloud-Konfiguration und dass abgebrochene Arbeit ihren Platz erst beim tatsächlichen Ende freigibt. Die Suite meldete 16 PASS-Zeilen. Sichtbares Scrollen, der Cache und die Live-Anbieter-Matrix bleiben separat zu prüfen. Nachweis ist `image-queue-r1909.log`.

OneDrive-Vorschaubilder melden keinen Fortschritt im Vordergrund mehr. Geprüfte Downloads werden in einem privaten Verzeichnis bereitgestellt. Erst danach meldet die App Abschluss. Fehler oder Abbruch räumen das eigene Verzeichnis auf. Die Suite meldete 105 bestandene Prüfungen mit kontrollierten Graph-Antworten. Nachweis ist `onedrive-preview-r1910.log`.

Build 120 wurde signiert, notarisiert, installiert und gestartet. Geprüfter Anwendungszustand und macOS-Sitzung blieben erhalten. Gatekeeper und die Paketprüfung der schreibfähigen NTFS-Erweiterung bestanden. Nachweis ist `postinstall-b120-r1910.json`.

Build 120 wurde zwischen der echten SMB-Freigabe `Public` und einem schreibbar eingehängten NTFS-Abbild geprüft. Rekursive Kopie, Ersetzen mit gesichertem Vorgänger sowie Verschieben in beide Richtungen mit exakten Inhalten, einem Dateiattribut und erhaltenen Wiederherstellungskopien bestanden. Der Lauf meldete 39 PASS-Zeilen einschliesslich Vorbereitung des Abbilds. Separat bestanden 25 Prüfungen zwischen NTFS und exFAT, auch nach erneutem Einhängen. Alle Testabbilder wurden ausgehängt. Nachweise sind `smb-ntfs-image-retry-r1911.log` und `ntfs-exfat-b120-r1911.log`.

Mit den Quellen von Build 120 bestanden 21 Cloud-Ordnerfälle mit realem Prozessabbruch. Geprüft wurden unter anderem Zielveröffentlichung, Aufbewahren der vorherigen Version und der Quelle, Abbrechen und unterbrochenes Rückgängig. Das erneute Öffnen behielt den ursprünglichen Auftrag und startete erst nach der ausdrücklichen Fortsetzung. Die Abschlüsse ergaben genau einen dauerhaften Historieneintrag. Rückgängig stellte die geprüften Inhalte wieder her. Die Cloud-Anbieter wurden über isolierte Adapter nachgebildet. Nachweis ist `cloud-provider-process-b120-r1912.log`.

Unbekannte Cloud- und Serverfehler werden jetzt auch in Dialogen lokalisiert behandelt. Die App zeigt für unbekannte Fehler einen allgemeinen Text, während bekannte Fehler ihre konkrete Meldung behalten. Ein Test mit einer synthetischen Diagnose samt Token bestätigte dies für beide Fehlerdomänen in 20 Sprachen. Nachweis ist `localized-provider-r1913.log`.

Build 121 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Prüfung der schreibfähigen NTFS-Erweiterung bestanden. Der geprüfte Anwendungszustand und die macOS-Sitzung blieben erhalten. Nachweis ist `postinstall-b121-r1913.json`.

Die beiden Funktionen für öffentliche Freigabelinks verlangen eine bestätigte Kontobindung. Ohne Bestätigung oder nach einem Kontowechsel führen sie keine Freigabe aus. Der bestehende Dialog übergibt das bestätigte Konto erst bei Erstellen. Die kontrollierten Tests meldeten 105 OneDrive- und 113 CloudClient-PASS-Zeilen. Dabei wurden keine echten Freigaben geändert. Nachweise sind `onedrive-sharing-r1914.log` und `cloud-sharing-r1914.log`.

Build 122 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung der schreibfähigen NTFS-Erweiterung bestanden. Der geprüfte Anwendungszustand blieb erhalten. Nachweis ist `postinstall-b122-r1914.json`.

Zwei gleichzeitige Browser-Abfragen mit demselben Profil erhielten je 20.000 Cloud-Einträge aus einem einzigen simulierten Anbieteraufruf. Die IDs und Unicode-Namen stimmten überein. Die Verarbeitung dauerte 0,526 Sekunden. Dies misst den Client mit kontrollierten Antworten. Der erste Versuch verwendete eigenständige Transfer-Clients und wurde auf die von beiden Browserbereichen verwendete Client-Factory korrigiert. Nachweis ist `cloud-scale-browser-b122-r1915.log`.

Beim Wiederöffnen eines gespeicherten Cloud-Pfads muss jeder Abschnitt eindeutig auf einen normalen Ordner zeigen. Verknüpfungen und gelöschte Einträge werden abgelehnt. Der kontrollierte OneDrive-Lauf meldete 106 PASS-Zeilen. Der sichtbare App-Neustart mit Live-Konten bleibt separat zu prüfen. Nachweis ist `onedrive-saved-navigation-r1916.log`.

Build 123 wurde signiert, notarisiert, installiert und gestartet. Die Paketprüfung für die schreibfähige NTFS-Erweiterung bestand. Der geprüfte Anwendungszustand und die macOS-Sitzung blieben erhalten. Nachweis ist `postinstall-b123-r1916.json`.

Mit dem signierten Build 123 bestand der lokale Finder-Test mit separatem App-Profil und eigenen Testdateien. Finder → OpenCommander kopierte mit Option und verschob mit Command. Der sichtbare Knopf «Rückgängig» stellte beim Verschieben die Quelle wieder her und entfernte das Ziel. OpenCommander → Finder kopierte und behielt die Quelle. Der unabhängige Vergleich bestätigte den Dateiinhalt in beiden Richtungen und nach Rückgängig. Nachweis ist `drag-build123-r1917-readback.log`. Der Lauf deckt die lokalen Finder-Fälle ab. Die übrigen externen Apps und Cloud-Kombinationen werden separat geprüft.

Mit dem signierten Build 123 bestand auch der lokale TextEdit-Test in beiden Richtungen. Das Ziehen des Dokument-Symbols in OpenCommander kopierte die Datei bytegenau. In Gegenrichtung fügte TextEdit die genaue Datei-URL ein, und die Quelldatei blieb erhalten. Cmd-Z mit Speichern stellte den Text in TextEdit dabei nicht wieder her. Der synthetische Text wurde deshalb direkt wieder eingesetzt, gespeichert und unabhängig verglichen. Nachweis ist `drag-textedit-readback-r1918.log`.

Beim Ziehen einer PNG-Datei auf die Bildfläche eines geöffneten Vorschau-Dokuments wurde kein neues Bild geöffnet. Derselbe Versuch mit einer bytegleichen Finder-Datei ergab dasselbe. Vorschau behielt jeweils das ursprünglich geöffnete Dokument. Die SHA-256-Prüfung bestätigte unveränderte Testdateien. Dieser Kontrolltest gilt nur für die Bildfläche. Nachweis ist `drag-preview-readback-r1919.log`.

Im signierten Build 123 erzeugte F5 zwanzig echte lokale Kopieraufträge in einem separaten Profil mit 34 vorbereiteten pausierten Aufträgen. Die Übersicht zeigte 54 Aufträge auf zwei Seiten. «Alle abgeschlossenen entfernen» auf Seite zwei entfernte genau die zwanzig abgeschlossenen Karten und sprang auf die verbliebene Seite. Nach Schliessen und Öffnen blieben 34 pausierte Karten sichtbar. Die Historie behielt zwanzig Rückgängig-Einträge, alle zwanzig Kopien waren bytegleich und die Ziele der pausierten Aufträge blieben leer. Dies ist der lokale UI-Nachweis für JOB-11. Die D2-Messung unter Last bleibt offen. Nachweis ist `native-queue-pages-r1920.json`.

Die installierte NTFS-Erweiterung von Build 124 bestand drei Läufe mit isolierten Abbildern. NTFS↔exFAT erhielt Unicode-Namen und vorhandene Dateien, kopierte und verschob in beide Richtungen und stellte unterbrochene Verschiebungen nach erneutem Einhängen wieder her. Rückgängig stellte die exakten Ausgangsdateien wieder her. Ein anderes NTFS-Abbild am gleichen Pfad wurde anhand seiner Seriennummer abgewiesen. Erst das ursprüngliche Abbild erlaubte die Fortsetzung. Apples unabhängiger NTFS-Leser verifizierte nach schreibgeschütztem Einhängen Inhalt, Namen und Zeitstempel. Alle Testabbilder wurden ausgehängt. Die Komponentenprüfungen mit Abbildern ergänzen die Abnahme. Für die physische USB-Prüfung war kein externes Laufwerk verfügbar. Nachweise sind `ntfs-exfat-b124-r1922.log`, `ntfs-wrong-volume-b124-r1922.log` und `fskit-installed-b124-r1922.log`.

Mit dem installierten NTFS-Treiber aus Build 124 lief der Transfer zwischen der echten SMB-Freigabe und einem frischen NTFS-Abbild in beide Richtungen. Der erweiterte Test ersetzte einen NTFS-Ordner vom NAS aus mit anderen Bytes. Er prüfte den neuen Inhalt und die alte Sicherung. Rückgängig stellte die alte Zielversion wieder her und behielt die neue Quelle. Der Lauf prüfte ausserdem die Wiederaufnahme nach dem gezielten Ende eines eigenen SMB-Testprozesses und den Schutz einer neu angelegten Datei am ursprünglichen Quellpfad. Das NAS unterstützte die getestete explizite ACL nicht. In diesem Fall blieb die Quelle erhalten. Das ist ein Test der Transferlogik mit echtem SMB und einem virtuellen NTFS-Abbild. Nachweis ist `smb-ntfs-distinct-replacement-b124-r1923.log`.

Der installierte Build 125 bestand den FSKit-Regressionstest mit einem neuen NTFS-Abbild. Die schreibbare Einbindung bestätigte Kopieren, Umbenennen, Löschen, Kürzen und Synchronisieren. Apples schreibgeschützte NTFS-Einbindung las danach die persistierten Daten und Zeitstempel unabhängig aus. Das Testabbild wurde ausgehängt. Ein physisches externes Laufwerk war nicht verfügbar. Nachweis ist `fskit-installed-b125-r1930.log`.

Für den laufenden D2-SMB-Auftrag wurde auch `Mixed/B/Chunk.bin` unabhängig vollständig gelesen. Quelle und Ziel stimmten für alle 2.147.483.648 Byte mit der ursprünglichen SHA-256-Prüfsumme überein. Die Metadaten der geöffneten Dateien blieben während des Vergleichs stabil. Nachweis ist `d2-queue-r1879/second-chunk-independent-r1930.json`. Der vollständige Abgleich des Verzeichnisses beginnt nach der Abschlussquittung des Auftrags.

Der Lauf mit dem produktiven OneDrive-Client und der gemeinsamen Client-Factory endete mit 39 PASS-Zeilen. Geprüft wurden Cloud-Verschiebungen OneDrive↔Google Drive und OneDrive↔Dropbox in beiden Richtungen mit exakten Bytes und Rückgängig an Quelle und Ziel. Der Lauf prüfte ausserdem das Abbrechen einer ausstehenden Ordnerprüfung sowie gezielte Prozessabbrüche nach Zielveröffentlichung und während Rückgängig. Die Wiederaufnahme verwendete denselben Auftrag und erzeugte genau einen Historieneintrag. Die Anbieterantworten waren kontrolliert. Der Live-Mehranbieter-Test bleibt offen. Nachweis ist `cloud-native-graph-r1931.log`.

Der kontrollierte Cloud-zu-Cloud-Lauf endete mit 76 PASS-Zeilen. Sechs gezielt beendete eigene Prozesse öffneten den ursprünglichen Auftrag nach Zielveröffentlichung oder Quellsicherung erneut. Eine spätere Änderung oder Entfernung der Quelle blieb erhalten. Die veröffentlichten Bytes, genau ein Historieneintrag und Rückgängig wurden unabhängig geprüft. Die Anbieter wurden im Test nachgebildet. Nachweis ist `cloud-cross-copy-b125-r1932.log`.

Der kontrollierte Sitzungstest bestand drei Warteschlangengruppen und sechs Prüfgruppen zur Speicheridentität. Nach simuliertem Speicherplatzmangel beim Schreiben der Historie öffnete die App-Sitzung denselben abgeschlossenen Cloud-Auftrag erneut und schrieb den Historieneintrag, ohne den Anbieter erneut zu verändern. Ein lokaler Auftrag mit kollidierendem Pfad belegte währenddessen keinen Arbeitsplatz und wurde nach Freigabe des Pfads abgeschlossen. Nachweis ist `cloud-session-r1933.log`.

Der gemischte SMB-Auftrag hat alle 20.003 Dateien mit insgesamt 5.375.402.480 Byte kopiert und pro Datei geprüft. Alle drei grossen Dateien mit zusammen 5 GiB stimmen zusätzlich auf Quelle und Ziel mit den ursprünglichen SHA-256-Werten überein. Der Auftrag prüft noch den gesamten Zielbaum für die Abschlussquittung. Danach folgt der unabhängige Abgleich aller Dateien und Verzeichnisse. Der neue Teilnachweis ist `d2-queue-r1879/third-chunk-independent-r1934.json`.

Eine Prozessprobe des laufenden D2-Auftrags bestätigte weitere SMB-Lese- und Eigentumsprüfungen nach 20.003 von 20.003 Einzelprüfungen. Der aktuelle NAS-Kopierer prüft nun vor jedem Eintrag der abschliessenden Inventur, ob Pause oder Abbrechen angefordert wurde. Im Regressionstest wurde nach der letzten Datei pausiert und das eigene Ziel vorübergehend umbenannt. Der Auftrag speicherte den pausierten Zustand, bevor er auf das Ziel zugriff. Nach Wiederherstellen des Pfads setzte er fort und lieferte die exakten Bytes. Die Journalsuite bestand mit 56 PASS-Zeilen. Der originale D2-Prozess läuft mit seinem unveränderten Binary weiter. Nachweise sind `d2-queue-r1879/final-verify-r1935.sample` und `nas-final-control-r1935.log`.

Der zweistündige Cloud-Dauerlauf bestand nach 7.205,1 Sekunden mit Status 0. Vier parallele Abläufe schlossen zusammen 5.698 Zyklen mit gezielten Verbindungsfehlern, Wiederaufnahme, exakten Daten und gespeichertem Rückgängig ab. Danach war keine Anfrage mehr aktiv. Der Netzfehler wurde im Testadapter ausgelöst. Der Test mit echten Netzwechseln und Anbieterkonten bleibt separat. Nachweise sind `cloud-endurance-b118-r1905.log` und `cloud-endurance-result-r1935.json`.

Build 126 mit der Reaktion auf Pause und Abbrechen während der NAS-Abschlussprüfung wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für den schreibfähigen NTFS-Treiber bestanden. Der verglichene App-Zustand und die macOS-Boot-Sitzung blieben erhalten. Nachweis ist `postinstall-b126-r1935.json`.

Der installierte Build 126 bestand den NTFS-Abbildtest mit 22 PASS-Zeilen. Nach dem Schreibtest bestätigte Apples schreibgeschützte Einbindung Inhalte, Namen und Zeitstempel. Beide Einbindungen wurden ausgehängt. Ein physisches Laufwerk war weiterhin nicht verfügbar. Beim D2-NAS-Auftrag zeigen mehrere Beobachtungen aufeinanderfolgende Dateipfade in der abschliessenden Prüfung. Der ursprüngliche Prozess arbeitet weiter. Abschlussbeleg und unabhängige Gesamtprüfung stehen aus. Nachweise sind `fskit-installed-b126-r1936.log` und `d2-queue-r1879/final-progress-r1936.json`.

Die Detailanzeige der NAS-Abschlussprüfung zählt die gelesenen Bytes jetzt über den gesamten Baum. Zuvor sprang der Zähler bei jeder Datei wieder auf null. Der Zwei-Dateien-Test bestätigte einen durchgehend steigenden Zähler bis zur Gesamtzahl, exakte Zieldaten und Wiederaufnahme nach Pause. Die Journalsuite meldete 56 bestandene Prüfungen. Nachweis ist `nas-cumulative-verification-r1937.log`.

Der Build 127 mit dem kumulierten Prüfzähler wurde installiert und gestartet. Signatur, Apple-Notarisierung, Gatekeeper und die Paketprüfung der schreibfähigen NTFS-Erweiterung wurden bestätigt. Historie, Warteschlangen und der geprüfte Zustand der Dateibereiche blieben erhalten. Die macOS-Boot-Sitzung änderte sich nicht. Nachweis ist `postinstall-b127-r1937.json`.

Mit der installierten Erweiterung von Build 127 bestand der NTFS↔exFAT-Test auf zwei Testabbildern. Er bestätigte Namenskonflikte, exakte Kopien, Verschieben, Abweisen eines ausgehängten Ziels sowie Wiederaufnahme und Rückgängig nach erneutem Einhängen in beide Richtungen. Beide Testabbilder wurden ausgehängt. Ein physisches externes Laufwerk war nicht verfügbar. Nachweis ist `ntfs-exfat-b127-r1938.log`.

Ein ausgetauschter Zielpfad konnte bei der NAS-Abschlussprüfung oder beim Wiederöffnen eines Auftrags blockieren, wenn an seiner Stelle eine Named Pipe ohne Schreiber lag. Die Prüfung öffnet den Pfad jetzt ohne blockierendes Warten und prüft Dateityp, Gerät und Eigentumsmarkierung vor dem Lesen. Zwei getrennte Prozesse verweigerten den manipulierten Zielpfad bei der Abschlussprüfung und nach Neustart des Testprozesses. Beide liessen die Named Pipe und die Quelldatei intakt. Nach Rückkehr der ursprünglichen Zielkopie schloss der Auftrag ab und Rückgängig stellte die Quelldatei bytegenau wieder her. Die Journalsuite meldete 58 PASS-Zeilen. Nachweis ist `nas-fifo-r1940.log`.

Der separate Lauf auf der echten SMB-Freigabe meldete 21 PASS-Zeilen. Darunter waren konkurrierende Aufträge mit gleichem Zielnamen, Wiederaufnahme nach Prozessabbruch, Ersetzen mit Rückgängig und Metadaten beim Hin- und Rückkopieren. Die Freigabe wies die getestete ACL-/Hidden-Kombination ab. Der Verschiebeauftrag erhielt die Quelle in diesem Fall. Nachweis ist `nas-real-smb-r1940.log`. Die Prozessprobe `d2-queue-r1879/final-stage-r1940.sample` belegt, dass die Abschlussprüfung des ursprünglichen D2-Grossauftrags weiterhin Dateien öffnet, liest und ihre Eigentumsmarkierungen prüft.

Build 128 wurde signiert, notarisiert, installiert und gestartet. Die Paketprüfung bestätigte den schreibfähigen FSKit-Treiber. Historie, Warteschlangen und die geprüfte Fensterkonfiguration waren nach dem Neustart der App vorhanden. Die Mac-Boot-Sitzung blieb dieselbe. Die anschliessende Kopier-, Konflikt-, Wiederaufnahme- und Rückgängig-Suite mit NTFS- und exFAT-Testabbild meldete 25 PASS-Zeilen und hängte beide Abbilder aus. Elements war nicht verfügbar. Nachweise sind `postinstall-b128-r1940.json`, `installed-distribution-b128-r1940.log` und `ntfs-exfat-b128-r1940.log`.

Der unabhängige D2-Prüfer vergleicht jetzt vor und nach dem Hashen auch die Dateisystemidentität und Zeitstempel des geöffneten Objekts mit denen des sichtbaren Pfads. Ein lokaler Test tauschte die Datei beim Hashen gegen eine zweite mit gleichem Inhalt und gleicher Änderungszeit aus. Der Prüfer verweigerte den Abschluss. Auf der unveränderten Originalfreigabe bestätigte er 200 Dateien aus einem D2-Verzeichnis. Nachweise sind `d2-verifier-identity-r1941.log` und `d2-verifier-real-smb-r1941.log`.

Für die separate 2-GiB-Datei startete ein neuer Auftrag mit dem aktuellen Quellstand, der ursprünglichen Testquelle und einem neu angelegten SMB-Ziel. Vor dem Start wurde die Quelle erneut vollständig mit dem ursprünglichen Manifest verglichen. Der alte, wegen einer Prüfsummenabweichung abgelehnte Zielstand bleibt für die Untersuchung erhalten. Der neue Auftrag erfordert eine Warteschlangenquittung, eine bestätigte Historie und den anschliessenden unabhängigen SHA-256-Abgleich beider Dateien. Der ursprüngliche Mixed-Auftrag läuft in seinem eigenen Prozess weiter. Arbeitsprotokoll ist `d2-large-r1941/queue.log`.

Der neue 2-GiB-Auftrag schrieb alle 2.147.483.648 Byte und stoppte bei der Zielprüfung (`OpenCommander.NASExclusiveCopy`, Fehlercode 3). Der unabhängige Blockvergleich bestätigte die ursprüngliche SHA-256-Prüfsumme der Quelle und fand im Ziel genau ein abweichendes Bit am Offset 692.548.185. Im früheren Fehlversuch lag das abweichende Bit am Offset 959.784.142. Ziel und Journal wurden zur Diagnose belassen. Die erfolgreiche Wiederholung mit Build-110-Quellen und der erfolgreiche `dd`-Kontrolllauf bleiben separate Ergebnisse. Die fehlerauslösende Schicht ist noch offen. Nachweise sind `d2-large-r1941/failure-independent.json` und `d2-large-r1941/bit-difference.json`. Der gemischte Auftrag läuft unabhängig weiter.

Ein separater Kontrolllauf auf derselben Freigabe kopierte je 64 MiB aus den zwei betroffenen Quellbereichen in neu angelegte Testdateien. Er verwendete wie die App `pread`, `pwrite` und `fsync` nach jedem 1-MiB-Block. Beide Ziele enthielten nach erneutem Öffnen exakt die eingelesenen Bytes. Damit liess sich die Abweichung mit dieser kleineren Kontrollprobe nicht auslösen. Nachweis ist `d2-smb-syscall-control-r1943.json`.

Der NAS-Kopierer vergleicht jetzt auch die SHA-256-Prüfsumme der tatsächlich zum Schreiben gelesenen Quellbytes mit der Planung. Bei Wiederaufnahme zählen bereits verglichene Blöcke zum selben Hash. Ein lokaler Test änderte ein Quellbyte nach der Vorprüfung und stellte es unmittelbar nach dem Schreiben wieder her. Die Engine meldete eine Quellabweichung, obwohl ein nachträgliches Lesen wieder die erwartete Datei ergeben hätte. Eine separat eingespeiste Zieländerung wurde weiterhin als Zielabweichung erkannt. Es gab keine Abschlussquittung für die veränderten Daten. Die Journalsuite meldete 59 PASS-Zeilen (`nas-copy-input-proof-r1944.log`). Ein neuer 2-GiB-Lauf auf der echten Freigabe prüft den Pfad mit der zusätzlichen Diagnose. Die Ursache der beiden früheren Bitabweichungen bleibt offen.

Der erste SMB-Regressionslauf verweigerte einmal die direkte Fortsetzung eines Verschiebeauftrags nach simuliertem Verlust der Antwort. Der Zielbaum und die gesicherte Quelle entsprachen unabhängig der gespeicherten Struktur- und Inhaltsprüfsumme. Ein neuer Prozess schloss denselben Auftrag ab und stellte mit Rückgängig die ursprünglichen Bytes wieder her. Die vollständige separate Wiederholung der SMB-Suite endete mit Status 0 und 21 PASS-Zeilen. Build 129 ist signiert und notarisiert. Seine Installation wartet auf die Abschlussquittung und den unabhängigen SHA-256-Nachweis des neuen 2-GiB-Laufs. Nachweise sind `nas-real-smb-r1944.log`, `nas-retained-proof-r1944.log`, `nas-real-smb-repeat-r1944.log` und `d2-large-r1944/queue.log`.

Der 2-GiB-Auftrag `7CBDBA92-3F12-4D1E-B31C-CE9C432486F3` mit dem Quellstand von Build 129 schloss mit bestätigtem Historieneintrag ab. Die Quelldatei und das neue SMB-Ziel stimmten unabhängig über alle 2.147.483.648 Byte mit dem ursprünglichen SHA-256-Manifest überein. Kopie, Abschlussprüfung und externer Abgleich dauerten zusammen 561,2 Sekunden. Die Ursachen der früheren sporadischen Bitabweichungen bleiben offen. Der separate Mixed-Auftrag läuft weiterhin im ursprünglichen Prozess.

Build 129 wurde nach dem geprüften Ergebnis installiert und gestartet. Der Paketcheck bestätigte Developer-ID-Signatur, Notarisierung, Gatekeeper und die schreibfähige FSKit-Erweiterung. Historie, Warteschlangen und die geprüften Fenstereinstellungen waren nach dem App-Neustart vorhanden. Die Boot-Sitzung von macOS blieb gleich. Nachweise sind `d2-large-r1944/result.json`, `postinstall-b129-r1944.json` und `installed-distribution-b129-r1944.log`.

Der NTFS↔exFAT-Test mit installierter Build-129-Erweiterung endete mit Status 0 und 25 PASS-Zeilen. Er prüfte Unicode-Namenskonflikte, exakte Kopien, Verschieben, Wiederaufnahme und Rückgängig nach erneutem Einhängen in beide Richtungen. Beide Testabbilder wurden ausgehängt. Elements war nicht angeschlossen. Nachweis ist `ntfs-exfat-b129-r1945.log`.

Ein zweites NTFS-Testabbild mit anderer NTFS-Seriennummer und identischen Journalpfaden wurde am selben Pfad eingehängt. Der installierte Build 129 verweigerte dort Fortsetzen und den vorgemerkten Abbruch. Nach Rückkehr des ursprünglichen Abbilds wurden Fortsetzen, Abbrechen und Rückgängig mit den exakten Testdaten bestätigt. 29 PASS-Meldungen und Aushängen beider Abbilder sind in `ntfs-wrong-volume-b129-r1946.log` belegt.

Der rclone-Test mit einem lokalen FTP-Backend, das Append ablehnt, bestätigte nach Prozessneustart einen vollständigen STOR nur für die unvollständige Datei, exakte Inhalte und Rückgängig. Ein zweiter Test bestätigte, dass die Warteschlange bei rein lokalem Cache-Inhalt die Synchronisation als unbestätigt meldet und diese Meldung beim erneuten Öffnen beibehält. Der Backend-Abgleich nach dem Writeback war bytegenau. Beide Test-Mounts wurden getrennt. Nachweis ist `nfs-append-writeback-b129-source-r1946.log`.

Beim ursprünglichen D2-Verzeichnisauftrag zeigte ein lesender Abgleich des SHA-256-verketteten Journals bereits 20.110 Einträge mit abgeschlossener Inhaltsprüfung und 3.775 Einträge mit angewendeten und geprüften Metadaten. Die zweite Zahl umfasst Dateien und Verzeichnisse. Der ursprüngliche Auftrag verwendet weiter sein bestehendes Binary. Nachweis ist `d2-queue-r1879/metadata-progress-r1946.jsonl`.

Die neue Anzeige zählt nach der Inhaltsprüfung geprüfte Metadateneinträge separat. Der Zähler steigt erst nach dauerhaftem Speichern des Fortschritts und wird in den Transferdetails ohne Byte-Einheit angezeigt. Ein Test erfasste die Folge 0, 1, 2, 3 für ein Verzeichnis mit zwei Dateien. Separate Testfälle bestätigten Pause, Abbruch und Wiederaufnahme während dieser Phase. Nachweise sind `nas-journal-metadata-r1947.log` (60 PASS-Meldungen) und `transfer-card-metadata-r1947.log` (15 Testgruppen).

Build 130 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper bestätigte die schreibfähige NTFS-Erweiterung. Historie, Warteschlangen und die geprüften Fensterpfade waren nach dem App-Neustart vorhanden. macOS behielt seine Boot-Sitzung. Die installierte Erweiterung bestand anschliessend 25 NTFS↔exFAT-Prüfungen mit Testabbildern. Beide Abbilder wurden getrennt. Nachweise sind `postinstall-b130-r1947.json`, `installed-distribution-b130-r1947.log` und `ntfs-exfat-b130-r1947.log`.

Während eines aktiven 2-GiB-SMB-Auftrags dauerte das Öffnen der Ortseinstellungen in Build 130 bei einer isolierten Accessibility-Messung 1.274 ms. Build 131 verwendet die bereits ermittelte Laufwerksliste der Ortsleiste. Die drei Messungen im signierten und notarisierten Build 131 lagen bei 632, 237 und 248 ms und umfassten die Beobachtung über die macOS-Accessibility-Schnittstelle. Die übrigen UI-Schritte und die Live-Cloud-Messung bleiben offen. Nachweise sind `ui-responsiveness-r1948.log` und `ui-responsiveness-b131-r1948.json`.

Build 131 wurde nach Ende des isolierten Build-130-Testauftrags installiert und gestartet. Die erste Installationsprüfung hatte zwei gleichzeitig laufende Instanzen derselben App erkannt. Der erfolgreiche zweite Wechsel bestätigte Gatekeeper, die schreibfähige NTFS-Erweiterung, die vorhandene Historie, Warteschlangen, Fensterpfade und dieselbe macOS-Boot-Sitzung. Nachweise sind `ui-install-retry-b131-r1948.log`, `postinstall-b131-r1948.json` und `installed-distribution-b131-r1948.log`.

Im installierten Build 131 wurden drei weitere Bedienungsschritte während aktiver isolierter 2-GiB-SMB-Aufträge gemessen. Ein macOS-Öffnen-Ereignis für einen eigenen lokalen Ordner erreichte den Dateibereich nach 210 ms. Die Fensterposition änderte sich über Accessibility in 1 ms und das Ablage-Menü zeigte sichtbare Einträge nach 52 ms. Der Test beobachtete aktive Warteschlangen vor und nach den Schritten. Die Fensterprüfung verwendete eine Positionsänderung über Accessibility. Zwei Verbindungsdialog-Aufrufe lieferten innerhalb von drei Sekunden kein verlässlich identifizierbares Anzeigeelement und bleiben ungeklärt. Prüfbelege sind `ui-local-window-b131-r1949.json`, `ui-menu-b131-r1949.json` und `ui-connections-retry-b131-r1949.log`. Tests während einer Live-Cloud-Kopie bleiben offen.

Im Vordergrund zeigte Build 131 die Statusmeldung des Verbindungsdialogs nach 455 ms. Die Bedienungshilfe bestätigte danach die Dialogliste, und der Dialog liess sich schliessen. Ein separater Maus-Ziehvorgang verschob das isolierte Fenster in 227 ms einschliesslich der gesendeten Ziehbewegung. Beide Tests beobachteten den jeweiligen 2-GiB-SMB-Auftrag vor und nach der Aktion im laufenden Zustand. Die vorherigen Versuche im Hintergrund blieben uneindeutig. Nachweise sind `ui-connections-foreground-b131-r1950.log` und `ui-pointer-window-b131-r1950.log`.

Die installierte NTFS-Erweiterung von Build 131 bestand den erneuten NTFS↔exFAT-Test mit 25 PASS-Meldungen. Beide Testabbilder wurden getrennt. Nachweis ist `ntfs-exfat-b131-r1950.log`.

Die Cloud-Warteschlange stellt bei einem nicht gespeicherten Fortsetzen oder Abbrechen die vorherigen Auftragsdaten wieder her. Zwei isolierte Tests blockierten das Schreiben des Queue-Index nach einem simulierten Verbindungsverlust. Die Fehlerdiagnose und die Pfadreservierung blieben erhalten, und es startete kein neuer Worker. Die Cloud-Queue-Suite meldete 62 bestandene Gruppen. Nachweis ist `cloud-queue-save-r1951.log`.

Build 132 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für die schreibfähige NTFS-Erweiterung bestanden. Historie, Warteschlangen und Fensterpfade wurden geprüft und die macOS-Boot-Sitzung blieb gleich. Nachweise sind `postinstall-b132-r1951.json` und `installed-distribution-b132-r1951.log`.

Der installierte Build 132 wies ein NTFS-Ersatzabbild mit anderer Seriennummer am selben Einhängepfad ab. Nach Rückkehr des ursprünglichen Abbilds bestätigten die Tests Wiederaufnahme, den vorgemerkten Abbruch und bytegenaues Rückgängig. Der Lauf meldete 29 PASS-Zeilen. Die Drag-and-drop-Komponentensuite meldete 19 PASS-Zeilen, darunter eine Gruppe mit 32 Kombinationen von Modifikatortasten und Transportregeln. Physische Laufwerke und externe App-Kombinationen benötigen eigene Nachweise. Prüfbelege sind `ntfs-wrong-volume-b132-r1952.log` und `file-drop-b132-r1952.log`.

Die erweiterte Cloud-Checkpoint-Suite aus dem Quellstand von Build 132 endete mit Status 0 und 501 PASS-Zeilen einschliesslich Gruppenzusammenfassungen. Sie prüfte unter anderem Wiederaufnahme nach Prozessverlust, Verschieben mit Ersetzen, verspätete Anbieterantworten, manipulierte Zielobjekte und Rückgängig auf beiden Seiten. Die Tests benutzten eigene Dateien und simulierte Anbieter. Nachweis ist `cloud-checkpoint-b132-source-r1951.log`.

Die NAS-Abschlussprüfung bindet Inhalt, Metadaten und den sichtbaren Pfad an dasselbe geöffnete Objekt. Ein isolierter Regressionstest ersetzte die öffentliche Testdatei nach der Inhaltsprüfung durch eine andere Datei mit gleicher Länge und kopierten Metadaten. Die alte Prüfung akzeptierte den Austausch. Die korrigierte Prüfung verweigerte ihn und erhielt Quelle, ursprüngliche Kopie und Ersatzdatei. Die NAS-Journal-Suite meldete 61 PASS-Zeilen. Ein weiterer Lauf mit korrigiertem Quellstand prüfte rekursive Kopien, Ersetzen, Verschieben, Rückgängig und Wiederaufnahme zwischen der echten SMB-Freigabe und einem schreibbaren FSKit-NTFS-Abbild. Das Abbild wurde ausgehängt. Prüfbelege sind `nas-publication-baseline-r1953.log`, `nas-publication-r1953.log` und `smb-ntfs-image-r1953.log`.

Mit demselben Quellstand bestanden 14 isolierte Prüfgruppen zur Abschlussverbuchung. Die Tests prüften unter anderem Wiederaufnahme desselben Auftrags nach einer unterbrochenen Veröffentlichung im Queue-Index, Zurückweisen veränderter Zieldateien sowie eine dauerhafte Historie und exaktes Rückgängig nach Verschieben mit Ersetzen. Nachweis ist `local-completion-r1953.log`.

Build 133 wurde signiert, notarisiert, installiert und gestartet. Beim ersten Installationsversuch verwies das Prüfsummen-Skript auf den falschen Beleg. Die Prüfung stoppte vor dem Austausch. Die Prüfsummen beider Builds wurden gegen die signierten Pakete und den Installationsbeleg von Build 132 abgeglichen. Beim erneuten Versuch bestätigten Gatekeeper und die Paketprüfung die schreibfähige NTFS-Erweiterung. Historie, Warteschlangen, Fensterpfade und dieselbe macOS-Boot-Sitzung wurden nach dem Start bestätigt. Nachweise sind `install-first-attempt-b133-r1953.log`, `postinstall-b133-r1953.json` und `installed-distribution-b133-r1953.log`.

Mit der installierten Erweiterung von Build 133 meldete der NTFS-Transfertest 27 PASS-Zeilen. Er bestätigte Ablehnung des Fortsetzens am leeren Einhängepfad, vorgemerkten Abbruch, exakte Wiederaufnahme einer Datei und eines Verzeichnisses nach erneutem Einhängen sowie Rückgängig. Das Testabbild wurde ausgehängt. `Elements` war nicht angeschlossen. Nachweis ist `ntfs-postinstall-b133-r1953.log`.

Der ursprüngliche D2-Auftrag und sein unabhängiger Beobachter liefen nach der Installation weiter. Das lesend geprüfte Journal zeigte 20.110 Einträge mit abgeschlossener Inhaltsprüfung und 19.051 mit geprüften Metadaten. Der Abschlussbeleg und die unabhängige Prüfung beider vollständigen Bäume standen bei dieser Messung noch aus. Nachweis ist `d2-queue-r1879/metadata-after-install-r1953.json`.

Beim ursprünglichen D2-Auftrag sind nun alle 20.110 Inhalts- und Metadateneinträge im SHA-256-verketteten Journal als geprüft bestätigt. Eine Stichprobe des laufenden Prozesses zeigt, dass OpenCommander die veröffentlichte Kopie für den Historienbeleg erneut liest. Auftragsabschluss und unabhängiger SHA-256-Abgleich standen bei dieser Messung aus. Prüfbelege sind `d2-queue-r1879/metadata-all-r1954.json` und `d2-queue-r1879/receipt-live-r1954.sample`.

Die aktuellen Swift-Sicherheits- und Transferkarten-Tests meldeten 50 PASS-Zeilen und 15 bestandene Testgruppen. Geprüft wurden die Zeitgrenzen 60 Sekunden, 60 Minuten und 24 Stunden in Deutsch und Englisch, die Neuberechnung der Restzeit nach Fortsetzen und die Anzeige eines unbekannten Wertes bei Stillstand. Die Zeitmessung der nativen Oberfläche unter der vollständigen D2-Last bleibt separat offen. Prüfbelege sind `swift-safety-b133-r1954.log` und `transfer-card-b133-r1954.log`.

Die aktuellen Komponentenprüfungen meldeten 16 bestandene Vorschaufälle und 14 bestandene Cloud-Gruppen. Sie bestätigten die Vorschaugrössen, getrenntes Abbrechen paralleler Downloads, eine einzige Listenanfrage für beide Fensterbereiche und unveränderte Wartefristen bei Anbieterlimits. Die Testanbieter lieferten kontrollierte Antworten. Die native XCTest-Vorprüfung verlangt weiterhin eine macOS-Benutzerauthentifizierung und endete vor dem Teststart mit Status 78. Prüfbelege sind `image-preview-b133-r1955.log`, `cloud-peer-b133-r1955.log` und `mac-ui-preflight-b133-r1955.log`.

Fünf Prüfabläufe mit lokalen rclone-NFS-Mounts bestanden. Der Abbruch eines offline befindlichen Ersatzauftrags liess den Einhängepfad leer und stellte nach erneutem Mounten die vorherige Version wieder her. Der FTP-Testserver verweigerte Append. Beim Fortsetzen wurde nur die unvollständige Datei per STOR neu übertragen. Ein unabhängiger FTP-Lesezugriff bestätigte Bytes und Rückgängig. Beim Writeback blieb die Synchronisierung als unbestätigt gekennzeichnet, bis die Zieldaten separat am Backend geprüft waren. Alle Test-Mounts wurden getrennt. Sechs getrennte Tests beendeten einen eigenen Papierkorb-Testprozess vor oder nach dem Beleg für Datei, Ordner und Symlink. Der neue Prozess stellte das Original wieder her und erhielt die zwischenzeitlich neu angelegte Datei am ursprünglichen Pfad. Nachweise sind `nfs-recovery-b133-r1956.log` und `deletion-crash-b133-r1956.log`.

Die Abschlussprüfung verwendet für den Fingerabdruck des NAS-Kopierplans das bereits validierte Journal. Dadurch entfallen erneute vollständige Journal-Lesevorgänge. Die unabhängige Prüfung der veröffentlichten Dateien, Metadaten und Objektidentität bleibt bestehen. Die NAS-Journalprüfung mit ausgetauschter Zieldatei und der SMB↔FSKit-NTFS-Lauf mit Ersetzen, Verschieben und Rückgängig bestanden. Daneben bestätigten 25 Warteschlangen-Testgruppen die Pfadreservierung pausierter Aufträge und ihre gezielte Freigabe nach Abbruch. Nachweise sind `nas-plan-read-r1957.log`, `smb-ntfs-image-r1957.log` und `coordinated-queue-b133-r1957.log`.

Build 134 wurde signiert, notarisiert, installiert und gestartet. Die installierte App bestand Gatekeeper und die Paketprüfung für die schreibfähige FSKit-Erweiterung. Historie, Warteschlangen und Fensterpfade wurden nach dem Start bestätigt. macOS behielt dieselbe Boot-Sitzung. Nachweise sind `postinstall-b134-r1957.json` und `installed-distribution-b134-r1957.log`.

Mit der installierten Erweiterung von Build 134 bestanden 25 NTFS↔exFAT-Prüfungen an Testabbildern. Dazu gehörten Unicode-Dateien, Verschieben in beide Richtungen, Fortsetzen im neuen Prozess nach erneutem Einhängen und exaktes Rückgängig. Beide Abbilder wurden getrennt. Nachweis ist `ntfs-exfat-postinstall-b134-r1958.log`.

Der ursprüngliche D2-Mixed-Auftrag stoppte nach dem Kopieren von 20.003 Dateien und 5.375.402.480 Byte in der abschliessenden Zielprüfung mit Fehler 3 aus `OpenCommander.NASExclusiveCopy`. Die Warteschlange meldet den Fehler. In der Historie wurde kein Abschluss gespeichert. Ziel und Journal blieben für die Diagnose erhalten. Der unabhängige Abschlussbeobachter endete folgerichtig ohne Erfolgsmeldung. Eine separate lesende Kontrolle der erhaltenen Dateien läuft. Prüfbelege sind `d2-queue-r1879/mixed-failed-receipt-r1958.json` und `d2-queue-r1879/resume-mixed-r1881.log`.

Ein unabhängiger SHA-256-Lesezugriff bestätigte die Abweichung in `Mixed/A/Chunk.bin`. Der anschliessende Vergleich aller 2.147.483.648 Byte fand genau ein abweichendes Bit im Ziel am Offset 332.300.889 (Quellbyte 190, Zielbyte 188). Die Quelle entspricht weiterhin dem ursprünglichen Manifest. Eine frühere unabhängige Prüfung derselben Zielkopie war noch bytegenau. Die Ursache der später beobachteten Abweichung ist ungeklärt. Prüfbelege sind `d2-queue-r1879/mixed-a-chunk-readback-r1958.log` und `d2-queue-r1879/mixed-a-chunk-diff-r1958.log`.

Ein weiterer gezielter Lesezugriff bestätigte das abweichende Zielbyte. Dateigrösse und Änderungszeit von Quelle und Ziel entsprachen dabei dem Journal. Ein vollständiger unabhängiger Vergleich, der nach einem Prüfsummenfehler mit den übrigen Dateien fortfährt, wurde gestartet. Die Tests zur Profilisolierung und zu Google-Drive-Objektidentitäten bestanden parallel. Prüfbelege sind `d2-queue-r1879/mixed-chunk-stat-r1959.json`, `profile-lease-b134-r1959.log` und `cloud-storage-identity-b134-r1959.log`.

Ein gezielter Regressionstest änderte genau ein Bit in einer eigenen Testkopie und stellte ihre Änderungszeit exakt wieder her. Dateigrösse und Inode blieben gleich. Die Abschlussprüfung und Rückgängig wiesen die veränderte Zieldatei jeweils als Integritätsfehler zurück und erhielten beide Dateien. Alle 14 Testgruppen bestanden. Nachweis ist `local-completion-same-mtime-b134-r1960.log`.

Das macOS-Werkzeug `dd` kopierte dieselbe 2-GiB-Datei `Mixed/A/Chunk.bin` in ein eigenes neues Verzeichnis auf derselben SMB-Freigabe. Nach `fsync` bestätigte ein vollständiges separates Zurücklesen die ursprüngliche SHA-256-Prüfsumme für Quelle und Systemkopie. Die erhaltene OpenCommander-Zieldatei zeigte weiterhin die bekannte Bitabweichung. Der einzelne Vergleich klärt die Ursache nicht. Eine neue Kopie derselben Datei mit dem Warteschlangencode aus Build 134 läuft. Nachweis ist `d2-queue-r1879/control-mixed-a-r1960.json`.

Die aktuellen OAuth- und Lokalisierungs-Suiten bestanden mit 12 beziehungsweise 62 PASS-Zeilen. Bei verweigerter, abgebrochener und abgelaufener Anmeldung lehnte der lokale Rückrufserver jeweils den alten Rückruf ab und akzeptierte nur den neuen. Die Historie übersetzte gespeicherte Fehler in 20 Sprachen und unterdrückte private Diagnosedaten. Die Teilnehmer waren lokale Testprozesse und kontrollierte HTTP-Antworten. Live-Anmeldung und native Screenshots blieben in diesem Lauf offen. Nachweise sind `cloud-oauth-b134-r1961.log` und `localized-history-b134-r1961.log`.

Der Veröffentlichungstest aus dem Linux-Referenzstand `4f8a05d` wurde auf die Mac-Engine übertragen. Ein simuliertes `EINVAL` liess den fertigen Ordner im privaten Prüfpunkt. Fortsetzen verwendete denselben Inode, meldete keine erneute Übertragung und bestätigte die exakten Daten in Quelle und Ziel. Die Drag-and-drop-Komponentensuite bestand 19 Gruppen, darunter 32 Kombinationen von Modifikatortasten. Die Remote-Suite prüfte unter anderem Anmeldekonfiguration, Host- und Schlüsselprüfungen. Diese Läufe benutzten eigene Testdaten. Nachweise sind `tree-publication-b134-r1962.log`, `file-drop-b134-r1962.log` und `remote-b134-r1962.log`.

Die Mac-Ordnerengine prüft jetzt während des Hashens nach der Veröffentlichung auf Pause und meldet geprüfte Byte. Der Test pausierte nach dem ersten gemeldeten Lesefortschritt. Der gespeicherte Zustand blieb «published». Fortsetzen prüfte dieselbe Zieldatei weiter, ohne sie erneut zu veröffentlichen. Quelle, Inhalt und Ziel-Inode wurden kontrolliert. Der Release-Build für die Änderung wurde gestartet. Nachweis ist `tree-publication-pause-r1963.log`.

Mit den Quellen für Build 135 bestanden nach der Änderung alle 14 lokalen Prüfgruppen zur Abschlussbuchung. Dazu gehörten Wiederaufnahme bei unterbrochener Veröffentlichung im Queue-Index, Ablehnung nachträglicher Zieländerungen und exaktes Rückgängig nach Ersetzen. Die separate 2-GiB-NAS-Kopie hatte die Quellprüfung beendet und kopierte weiter. Nachweis ist `local-completion-b135-r1964.log`.

Build 135 wurde signiert, notarisiert, installiert und gestartet. Der erste Versuch stoppte bei der Prüfung des Notarisierungstickets der bereitgestellten Kopie vor dem Austausch. Eine erneute Prüfung derselben Kopie und die anschliessende Installation bestanden. Gatekeeper bestätigte die schreibfähige NTFS-Erweiterung. Historie, Warteschlangen und Fensterpfade blieben erhalten. macOS behielt dieselbe Boot-Sitzung. Nachweise sind `stage-distribution-first-attempt-b135-r1963.log`, `stage-distribution-recheck-b135-r1965.log`, `postinstall-b135-r1963.json` und `installed-distribution-b135-r1963.log`.

Mit der installierten NTFS-Erweiterung von Build 135 bestanden 29 Prüfschritte. Ein anderes NTFS-Abbild am gleichen Einhängepfad wurde abgewiesen. Nach Rückkehr des ursprünglichen Abbilds funktionierten Fortsetzen, vorgemerkter Abbruch und Rückgängig. Beide Testabbilder wurden getrennt. Die drei NTFS-Zugriffstests und die zwei Prüfgruppen des Offline-Handbuchs bestanden ebenfalls. Prüfbelege sind `ntfs-postinstall-b135-r1964.log`, `ntfs-access-source-b135-r1965.log` und `handbook-source-b135-r1965.log`.

Die unabhängige Prüfung des ursprünglichen Mixed-Quellbaums bestätigte alle 20.003 Dateien per SHA-256 und die vollständige Ordnerstruktur. Der erste Zielprüfer bestätigte die bekannte Abweichung in `A/Chunk.bin`; ein weiterer Prüfer kontrolliert alle Zieldateien auch nach Fehlern. Parallel bestanden 114 CloudClient-Prüfschritte mit kontrolliertem Transport und 28 Historien-Prüfgruppen. Letztere beendeten eigene Testprozesse an drei Speichergrenzen und bestätigten nach Wiederaufnahme genau einen Beleg. Prüfbelege sind `d2-queue-r1879/mixed-failure-readback-r1958.json`, `cloud-client-b135-r1966.log` und `history-store-b135-r1966.log`.

Der vollständige SHA-256-Vergleich des ursprünglichen Ziels ist durch. 20.002 Dateien stimmen überein. Die einzige erkannte Dateiab­weichung ist das bereits bestätigte Bit in `A/Chunk.bin`. Die unabhängige Prüfung aller 20.003 Quelldateien war zuvor erfolgreich. Der durchgehende Prüfer kontrolliert die Quelle zur gemeinsamen Abschlussdokumentation erneut. Der ursprüngliche Auftrag bleibt mit Integritätsfehler in der Warteschlange. Nachweis ist `d2-queue-r1879/mixed-full-forensic-r1959.log`.

Build 135 zeigte in sechs isolierten pausierten Aufträgen die Zeitgrenzen 59 s, 1 min 0 s, 59 min 59 s, 1 h 0 min 0 s, 23 h 59 min 59 s und 1 Tag 0 h 0 min 0 s. Die Werte wurden über die Bedienungshilfe direkt aus der nativen Oberfläche gelesen. Der erste Versuch im Hintergrund fand das gesuchte Fortschrittselement nicht; der erneute Lauf im Vordergrund bestand. Die Zeitwerte wurden gezielt vorgegeben. Die vollständige D2-Last und ein realer Stillstand wurden in diesem UI-Test nicht ausgeführt. Nachweis ist `native-duration-b135-r1967.log`.

Der isolierte Wiederholungslauf für `A/Chunk.bin` mit den Quellen von Build 134 endete erneut mit Integritätsfehler 3. Der Auftrag hatte alle 2.147.483.648 Byte geschrieben und für die erste Zielprüfung gelesen. Er meldete null vollständig geprüfte Dateien. Es entstand kein erfolgreicher Historieneintrag; Zieldatei und Journal sind erhalten. Ein unabhängiger Bytevergleich und eine Systemkontrolle mit `pread`, `pwrite` und `fsync` nach jedem 1-MiB-Block laufen. Nachweis ist `d2-large-a-b134-r1961/failure-receipt-r1968.json`.

Der vollständige Bytevergleich der Wiederholung bestätigte erneut genau ein abweichendes Bit. Diesmal lag es am Offset 1.701.728.857 (Quellbyte 87, Zielbyte 85). Bei beiden Kopien wurde an unterschiedlichen Stellen das Bit mit der Maske `0x02` gelöscht. Die Quelle entspricht weiterhin dem ursprünglichen SHA-256-Manifest. Die Ursache lässt sich aus dem Muster allein nicht bestimmen. Nachweis ist `d2-large-a-b134-r1961/failure-diff-r1968.json`.

Der Vergleich mit den früheren Fehlerbelegen zeigte eine weitere Gemeinsamkeit. Drei unabhängige Einbitabweichungen mit Maske `0x02` liegen jeweils 601 Byte nach einer 4.096-Byte-Grenze. Ihre Positionen relativ zur 16-KiB-Speicherseite des Macs unterscheiden sich. Der vierte dokumentierte Fehler hat eine andere Maske und Position. Das Muster grenzt die Diagnose ein; es belegt noch keine fehlerhafte Komponente. Nachweis ist `d2-large-a-b134-r1961/failure-position-pattern-r1968.json`.

Die getrennte Prüfung der Cloud-Kontobindungen bestand mit 17 PASS-Zeilen. Sie prüfte gültige Token-Erneuerung, lesende Vorschau und Abbruch der Neubindung, Ablehnung veralteter Bestätigungen und genau einen kontrollierten Wiederholungsversuch nach HTTP 401. Nach einer bestätigten Neubindung konnte ein Auftrag mit der früheren Kontoidentität nicht zugreifen. Der Test verwendete eigene Konfigurationen. Live-Anmeldung und echte Online-Freigaben waren nicht Teil des Laufs. Nachweis ist `cloud-lease-b135-r1969.log`.

Der zweite System-Kontrolllauf las und schrieb dieselbe 2-GiB-Datei mit `pread` und `pwrite` in 1-MiB-Blöcken und führte nach jedem Block `fsync` aus. Der gelesene Quellstrom, der Ziel-Handle direkt nach dem Schreiben und das erneut geöffnete Ziel entsprachen vollständig der ursprünglichen SHA-256-Prüfsumme. Der Kontrolllauf schrieb weder ein OpenCommander-Journal noch Dateiattribute. Er reproduzierte die Bitabweichung nicht. Nachweis ist `d2-large-a-b134-r1961/pwrite-control-r1968.json`.

Ein überschrittenes Dateisystemkontingent meldet jetzt auch bei POSIX-Fehler `EDQUOT` den verfügbaren Speicher als Ursache. Die Historie erhält den ursprünglichen Fehlercode und zeigt die lokalisierte Speicherdiagnose. Die Suite prüfte dies in allen 20 Sprachen mit gezielt eingespeistem Fehler. Die native Hell-/Dunkel-Prüfung mit einem echten Serverlimit bleibt offen. Der signierte Release-Build 136 wird vorbereitet. Nachweis ist `localized-quota-r1970.log`.

Der erweiterte System-Kontrolllauf prüfte zusätzlich vor jedem Schreibblock das Eigentümerattribut und speicherte nach jedem Block einen synchronisierten, SHA-256-verketteten Eintrag in einem separaten Testjournal. Über die vollständigen 2 GiB stimmten Quellstrom, offenes Ziel und erneut geöffnetes Ziel mit dem ursprünglichen Manifest überein. Die Testjournalstruktur bildet den Zugriff nach. Die Ursache der früheren App-Abweichung bleibt offen. Nachweis ist `d2-large-a-b134-r1961/pwrite-journal-control-r1970.json`.

Mit den Quellen von Build 136 bestanden 58 Warteschlangen-Prüfschritte und drei Tests zur NTFS-Registrierung. Die Warteschlangenprüfung umfasste 1.000 Transferkarten, den Schutz pausierter Aufträge und das Entfernen abgeschlossener Karten unter Erhalt der Dateien. Die NTFS-Tests bestätigten die Registrierung nur für das installierte Paket und einen neuen Versuch nach einer fehlgeschlagenen Registrierung. Diese Tests verwendeten eigene Aufträge und kontrollierte Registrierungsaufrufe. Prüfbelege sind `transfer-queue-b136-r1972.log` und `ntfs-registration-b136-r1972.log`.

Build 136 wurde signiert, notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung für die schreibfähige FSKit-Erweiterung bestanden. Historie, Warteschlangen und Fensterpfade blieben erhalten. Der Mac wurde nicht neu gestartet. Die native Transferanzeige meldete in zwei getrennten Profilen mit hellem und dunklem Design jeweils eine konkrete Ursache für ein überschrittenes Kontingent, fehlende Rechte und eine unterbrochene Verbindung. Die Befunde stammen aus eingespeisten Fehlercodes und wurden über die Bedienungshilfe gelesen. Prüfbelege sind `postinstall-b136-r1970.json`, `installed-distribution-b136-r1970.log`, `native-errors-light-b136-r1971.log` und `native-errors-dark-b136-r1971.log`.

Der unabhängige gemeinsame Prüfbeleg für den fehlerhaften Mixed-Auftrag liegt vor. Alle 20.003 Quelldateien stimmen mit dem ursprünglichen Manifest überein. 20.002 Zieldateien stimmen überein, und `A/Chunk.bin` ist die einzige Abweichung. Beide Bäume enthalten genau die erwarteten Dateien und Ordner. Der Integritätsfehler des ursprünglichen Auftrags bleibt bestehen. Der NTFS↔exFAT-Lauf mit der installierten Erweiterung von Build 136 bestand 25 Prüfschritte, darunter Fortsetzen eines unterbrochenen Verschiebens nach erneutem Einhängen und bytegenaues Rückgängig in beide Richtungen. Beide Testabbilder wurden getrennt. Prüfbelege sind `d2-queue-r1879/mixed-full-forensic-r1959.json` und `ntfs-exfat-postinstall-b136-r1973.log`.

Ein eigenständiger optimierter Swift-Kontrolllauf verwendete denselben Puffertyp und CryptoKit-Aufruf wie der NAS-Kopierer, prüfte das Eigentümerattribut und synchronisierte jeden geschriebenen Block. Über die vollständigen 2 GiB entsprachen Quellstrom, offenes Ziel und erneut geöffnetes Ziel dem Manifest. Dieser Lauf verwendete kein App-Journal. Die Ursache der früheren Bitabweichungen bleibt offen. Die aktuelle CloudCheckpoint-Suite endete mit Status 0 und meldete 501 PASS-Zeilen einschliesslich Teilgruppen und Kindprozessen. Geprüft wurden mit kontrollierten Anbieterantworten unter anderem Prozessabbruch vor Bestätigungen, Wiederaufnahme nach Ersetzen, Historie und beidseitiges Rückgängig. Prüfbelege sind `d2-large-a-b134-r1961/swift-buffer-control-r1974.log` und `cloud-checkpoint-b136-r1973.log`.

Ein zweiter eigenständiger Swift-Lauf auf derselben echten SMB-Freigabe ergänzte die Schreibfolge um ein separat synchronisiertes, SHA-256-verkettetes Testjournal. Der Quellstrom über 2.147.483.648 Byte entsprach dem ursprünglichen Manifest. Das Ziel lieferte am offenen und am erneut geöffneten Deskriptor dieselbe abweichende SHA-256-Prüfsumme. Damit trat der Integritätsfehler auch ohne OpenCommander und dessen Warteschlange auf. Die drei früheren XOR-2-Abweichungen hatten denselben Versatz innerhalb von 4 KiB, aber unterschiedliche Positionen im wiederholten 1-MiB-Datenblock und unterschiedliche umgebende Bytes. Die genaue Ursache und die vollständige D2-Abnahme bleiben offen. Prüfbelege sind `d2-large-a-b134-r1961/swift-journal-control-r1975.log` und `d2-large-a-b134-r1961/fixture-offset-analysis-r1975.json`.

Der unabhängige Python-Vergleich fand über die vollständigen 2.147.483.648 Byte exakt einen Unterschied bei Offset 1.034.752.601. Das Quellbyte war 187, das Zielbyte 185. Der Versatz innerhalb von 4 KiB war erneut 601. Ein weiterer gezielter Lesezugriff mit gesetztem Darwin-Flag `F_NOCACHE` lieferte denselben abweichenden Zielblock. Diese Prüfung belegt die Abweichung über den vorhandenen SMB-Einhängepfad. Sie trennt den macOS-SMB-Client, den Server und dessen Speicher noch nicht voneinander. Prüfbelege sind `d2-large-a-b134-r1961/swift-journal-independent-r1976.log` und `d2-large-a-b134-r1961/uncached-position-r1976.log`.

Der nächste eigenständige Swift-Lauf verglich jeden synchronisierten 1-MiB-Zielblock sofort mit dem Quellpuffer. Alle 2.048 Vergleiche bestanden. Der vollständige Quellstrom, das noch geöffnete Ziel und das nach dem Schliessen erneut geöffnete Ziel entsprachen dem Manifest. Das zusätzliche Lesen änderte den Ablauf und die Dauer. Ein einzelner erfolgreicher Lauf zeigt deshalb noch nicht, ob blockweises Rücklesen den sporadischen Fehler zuverlässig erkennt oder vermeidet. Prüfbeleg ist `d2-large-a-b134-r1961/swift-journal-block-r1976.log`.

Die aktuellen Komponentenprüfungen zum Handbuch und zu externen Mounts endeten mit Status 0. Vier isolierte rclone-Loopback-NFS-Mounts lieferten ihre eigenen Testdaten und Anbieterbezeichnungen. Eine Konfiguration auf einem dieser Mounts wurde in allen vier Fällen als Quelle der Anbieteridentität abgewiesen. Alle Mounts wurden getrennt. Die Handbuch-Suite bestätigte 18 Themen in Deutsch und Englisch sowie lokale Navigation und Ressourcenschutz. Prüfbelege sind `storage-mount-trust-b136-r1977.log` und `handbook-b136-r1977.log`.

Im eigenständigen Swift-Vergleichslauf war `F_NOCACHE` vor dem ersten Zugriff auf Quell- und Zieldeskriptor sowie nach dem erneuten Öffnen des Ziels gesetzt. Das synthetische Journal wurde wie im fehlerhaften Vergleichslauf nach jedem Block synchronisiert. Quellstrom, offenes und erneut geöffnetes 2-GiB-Ziel entsprachen dem Manifest. Der Lauf liefert eine erfolgreiche Gegenprobe mit geänderter Cache- und IO-Sequenz. Die Stichprobe genügt noch nicht, um den Cache als Ursache oder das Flag als Korrektur zu belegen. Prüfbelege sind `d2-large-a-b134-r1961/swift-nocache-r1977.log` und `d2-large-a-b134-r1961/swift-nocache-r1977.swift`.

Vor dem Wegverschieben der Quelle prüft die NAS-Verschieberoutine Quell- und Ziellaufwerk sowie beide Inhaltsnachweise jetzt auch im normalen SMB-Pfad nach dem letzten Abbruchpunkt. Ein falscher Zielnachweis ergibt `changedTarget`. Der Regressionstest setzte an genau diesem Punkt in der eigenen Zieldatei das Bit an Position 601 um. Die Verschiebung stoppte, Quelle und abweichendes Ziel blieben bytegenau erhalten, und der erneut geöffnete Auftrag verweigerte die Fortsetzung. Die NAS-Journal-Suite meldete 62 PASS-Zeilen. Auf der echten SMB-Freigabe bestanden 21 Prüfzeilen, darunter Wiederaufnahme nach Prozessabbruch, Verschieben mit Rückgängig und die getrennte Erkennung geänderter Quellattribute. Die Freigabe konnte eine explizite ACL nicht übernehmen. In diesem Fall blieb die Quelle erhalten. Die Korrektur härtet das Verschieben ab. Der sporadische Bitfehler im SMB-Pfad und der vollständige D2-Lauf bleiben offen. Prüfbelege sind `nas-late-move-r1978.log` und `smb-late-move-r1978.log`.

Build 137 wurde signiert, von Apple notarisiert, installiert und gestartet. Die Paketprüfung bestätigte Gatekeeper und die schreibfähige NTFS-Erweiterung. Historie, Warteschlangen und Fensterpfade wurden vor und nach dem Wechsel verglichen. Die macOS-Boot-Sitzung blieb gleich. Anschliessend bestand die installierte Erweiterung 25 Prüfschritte mit NTFS- und exFAT-Abbildern, einschliesslich Wiederaufnahme nach erneutem Einhängen und bytegenauem Rückgängig in beide Richtungen. Beide Abbilder wurden getrennt. Prüfbelege sind `postinstall-b137-r1978.json`, `installed-distribution-b137-r1978.log` und `ntfs-exfat-postinstall-b137-r1978.log`.

Die Wiederaufnahmeprüfung aus dem Quellstand von Build 137 bestand 17 Prüfschritte in vier isolierten NFS-/FTP-Szenarien. Der FTP-Testserver verweigerte Append tatsächlich. Nach Prozesswechsel lud OpenCommander die begonnene Datei vollständig per STOR und liess die bereits geprüfte Datei unverändert. Ein separater Lesezugriff auf den FTP-Datenspeicher bestätigte die Bytes und Rückgängig. Beim offline abgebrochenen Ersatzauftrag blieb der leere Mountpunkt unbeschrieben. Nach dem Einhängen wurden die frühere Zielversion und fremde Dateien geprüft. Die beiden NFS-Verschiebefälle prüften ausserdem spätes Abbrechen, einen belegten ursprünglichen Namen und die Ablehnung einer veränderten zurückbehaltenen Quelle. Die vier Testmounts wurden getrennt. Der Lauf verwendete kleine Testdaten auf dem Mac. D2 und die ursprüngliche Test-VM stehen weiter aus. Nachweis ist `nfs-recovery-b137-r1979.log`.

Die erneute reine Leseprüfung der vorhandenen direkten Cloud-Verbindungen endete mit Status 3. Google Drive und Dropbox verweigerten die vorhandenen Kontobindungen mit `cloud_config_changed`. Für direktes iCloud war keine Verbindung konfiguriert. Die Prüfung startete keine Anmeldung oder Schreiboperation. Der Referenzbranch stand auf GitHub weiterhin bei `4f8a05db4085697646bb1a543f1fc9591d18f62e`. Nachweis für die Kontoprüfung ist `live-account-preflight-b137-r1979.log`.

Die lokale Warteschlange verwendet für die Ausführung und die Wartemeldung jetzt dieselbe bestehende Regel für Wiederherstellungspfade. Ein fehlgeschlagener Auftrag mit Wiederherstellungsanspruch reserviert wie ein pausierter Auftrag seine betroffenen Pfade. Der Regressionstest öffnete einen solchen Auftrag aus dem gespeicherten Index, stellte zwei Löschaufträge ein und prüfte den sichtbaren Blockiergrund samt Auftrags-ID. Die unabhängige Löschung wurde abgeschlossen. Erst der explizite Abbruch gab den blockierten Pfad frei, und auch dessen Löschung erhielt die originalen Bytes im Wiederherstellungsordner. Die Warteschlangensuite meldete 59 PASS-Zeilen. Die native D2-Messung von Bedienlatenz und Löschung bleibt offen. Nachweis ist `failed-reservation-r1980.log`.

Die koordinierte Warteschlangensuite bestand zusätzlich 25 Gruppen, darunter die Freigabe pausierter Pfadreservierungen und sicheres Wiederöffnen nach einem Speicherfehler. Build 138 wurde signiert, von Apple notarisiert, installiert und gestartet. Beim ersten Versuch stoppte das Installationsskript vor dem Pakettausch, weil der Prüfsummenbeleg einen falschen Dateinamen trug. Die Prüfsummen wurden gegen das signierte Paket bestätigt und der Dateiname korrigiert. Der zweite Versuch bestätigte Gatekeeper, das Paket mit schreibfähiger NTFS-Erweiterung, erhaltene Historie, Warteschlangen und Fensterpfade sowie dieselbe macOS-Boot-Sitzung. Prüfbelege sind `coordinated-queue-b138-r1980.log`, `install-first-b138-r1980.log`, `postinstall-b138-r1980.json` und `installed-distribution-b138-r1980.log`.

Die Inhaltsprüfung unmittelbar vor der Quellverschiebung wurde um einen erneuten Vergleich der aufgezeichneten Quell- und Zielattribute ergänzt. Zwei isolierte Tests änderten jeweils nur ein eigenes erweitertes Attribut nach dem letzten Prüfpunkt. Beide Aufträge stoppten vor dem Wegverschieben der Quelle, meldeten den betroffenen Pfadtyp und erhielten beide Dateien samt geändertem Attribut. Die NAS-Journal-Suite meldete 64 PASS-Zeilen. Auf der echten SMB-Freigabe meldete die Suite 21 PASS-Zeilen, darunter Wiederaufnahme, Rückgängig und die Übernahme von Finder-Attributen und Zeitstempeln. Eine von diesem NAS abgelehnte explizite ACL liess die Quelle intakt. Das ist eine strengere Prüfung vor dem Verschieben. Der vollständige Cloud-zu-SMB-Fall mit D1 und einer nicht unterstützten Kopiermetadaten-Operation bleibt offen. Prüfbelege sind `nas-late-attributes-r1981.log` und `smb-late-attributes-r1981.log`.

Build 139 wurde signiert, von Apple notarisiert, installiert und gestartet. Gatekeeper und die Paketprüfung bestätigten die integrierte schreibfähige FSKit-Erweiterung. Historie, Warteschlangen und Fensterpfade wurden vor und nach dem App-Wechsel verglichen. Die macOS-Boot-Sitzung blieb gleich. Prüfbelege sind `postinstall-b139-r1981.json` und `installed-distribution-b139-r1981.log`.

Mit Build 139 und der installierten FSKit-Erweiterung endeten die NTFS↔exFAT- und Ersatzmedium-Läufe jeweils mit Status 0 und zusammen 54 PASS-Zeilen. Die Warteschlange erkannte am selben Einhängepfad ein Abbild mit anderer NTFS-Seriennummer. Beim ursprünglichen Abbild führte sie Fortsetzen, ausstehenden Abbruch und bytegenaues Rückgängig aus. Ein weiterer Lauf zwischen einem schreibbaren NTFS-Abbild und der echten SMB-Freigabe meldete 39 PASS-Zeilen, darunter Verschieben in beide Richtungen und Erhalt der wiederherstellbaren Quelle. Beim erneuten Öffnen eines separat erzeugten Abbilds bestätigte Apples schreibgeschützter NTFS-Treiber Unicode, Gross-/Kleinschreibung, Zeitstempel und persistierte Änderungen. Eine neu ergänzte Schreibprobe erhielt `EROFS`. Alle Testabbilder wurden getrennt. Ein physischer USB-Datenträger war nicht angeschlossen. Der vollständige D1-/D2- und VM-Umfang bleibt separat offen. Prüfbelege sind `ntfs-recovery-postinstall-b139-r1982.log`, `smb-ntfs-image-postinstall-b139-r1982.log` und `fskit-write-refusal-b139-r1982.log`.

Eine neue Datei-Kopie auf SMB kann nach einem ausdrücklich als nicht unterstützt gemeldeten Zeitstempel-Schreibvorgang abgeschlossen werden. Dazu müssen der vollständige Inhalt, die Eigentümermarkierung und alle übrigen Attribute stimmen. Das Journal bindet die tatsächlich beobachteten Zeitstempel an Rückgängig. Auch ein Cloud-Download kann diesen Pfad nutzen und zeigt in der Warteschlange einen lokalisierten Hinweis. Verschieben und Ersetzen behalten die strenge Zeitstempelprüfung. Auf der echten SMB-Freigabe bestand die Suite 23 Prüfschritte. Am Zeitpunkt des Zeitstempelzugriffs eingespeistes `ENOTSUP` führte zur verifizierten Kopie mit gespeichertem Hinweis und exaktem Rückgängig. Eingespeistes `EACCES` blieb ein Fehler. Das NAS hat diese beiden Fehler im Versuch nicht selbst ausgelöst. Schreib- und Synchronisationsfehler ausserhalb der geprüften Zeitstempel-Operation werden weiterhin propagiert. Prüfbeleg ist `smb-date-fallback-r1983.log`.

Die Cloud-Warteschlange kopierte im aktuellen Quellstand ein synthetisch bereitgestelltes JPEG und WebP auf die echte SMB-Freigabe. Unabhängige Inhaltsprüfung und Bilddekodierung bestätigten beide Zieldateien. Historie und Rückgängig wurden für beide geprüft. Der Bildtest verwendete einen kontrollierten Anbieter und keinen eingespeisten Metadatenfehler. Build 140 wurde danach signiert, von Apple notarisiert, installiert und gestartet. Gatekeeper, schreibfähige FSKit-Paketprüfung, gespeicherte Historie, Warteschlangen und Fensterpfade sowie dieselbe Boot-Sitzung wurden bestätigt. Prüfbelege sind `cloud-smb-images-b140-r1983.log`, `postinstall-b140-r1983.json` und `installed-distribution-b140-r1983.log`.

Im selben Cloud-zu-SMB-Auftrag wurde nun am Zeitstempel-Schreibzugriff `ENOTSUP` eingespeist. Ein kontrollierter Cloud-Anbieter lieferte ein JPEG ohne Fehler und ein WebP mit dem eingespeisten Fehler. Auf der echten SMB-Freigabe waren beide Dateien bytegenau und dekodierbar. Der WebP-Auftrag speicherte den geprüften Bytezähler und den Zeitstempelhinweis im Abschlussbeleg sowie die tatsächlich gespeicherten Zeitstempel in der Historie. Aus dem gespeicherten Historieneintrag gelang Rückgängig für beide Kopien. Ein separater Kartentest bestätigte den lokalisierten Hinweis nach Dekodierung der Auftragsdaten. Ein früherer Testaufbau versuchte, die noch geöffnete Historie ein zweites Mal zu sperren. Der korrigierte Test prüfte den dekodierten gespeicherten Eintrag über das bestehende Store-Objekt. Der Code für das gezielte Einspeisen eines Fehlers wird im normalen Betrieb nicht aufgerufen. Die Tests ersetzen die noch offene Live-Abnahme mit einem angemeldeten Anbieter und einem Server, der selbst einen Metadatenzugriff ablehnt, nicht. Prüfbelege sind `cloud-smb-metadata-final-r1984.log` und `cloud-timestamp-card-r1984.log`.

Ein frischer SMB-Kopierauftrag behandelt `ENOTSUP`, `EOPNOTSUPP` oder `ENOSYS` beim Flush einer eigenen Zieldatei als fehlende Serverbestätigung. Das eigene Journal muss weiterhin synchronisiert werden. Nach einem abgelehnten Daten-Flush wird der betroffene Block sofort byteweise geprüft, und vor Abschluss bleiben die vollständigen Prüfungen von Quelle und Ziel bestehen. Der Hinweis zur unbestätigten Synchronisation bleibt über Pause und Fortsetzen erhalten. Verschieben, Ersetzen und echte I/O-Fehler behalten die strenge Fehlerbehandlung. Auf der echten Freigabe bestand die Suite 24 Prüfschritte. Der neue Test speiste `ENOTSUP` bzw. `EIO` direkt vor dem Flush ein. Er bestätigte Pause, Fortsetzen, gespeicherten Hinweis und Rückgängig für die Kopie sowie die Ablehnung von `EIO` und von `ENOTSUP` beim Verschieben. Die Cloud-Warteschlange bestand zusätzlich die JPEG-/WebP-Regression auf derselben Freigabe mit dem getrennt eingespeisten Zeitstempelfehler. Ein durch den Server selbst abgelehnter Daten-Flush und der vollständige Live-D1-Fall bleiben offen. Prüfbelege sind `smb-unsupported-flush-r1985.log` und `cloud-smb-images-b141-r1985.log`.

Build 141 wurde signiert, von Apple notarisiert, installiert und gestartet. Die erste Installationsprüfung stoppte vor dem Pakettausch bei der erneuten Prüfung des Notarisierungstickets. Eine direkte Prüfung mit `stapler` und die wiederholte vollständige Installationsprüfung bestätigten dasselbe Paket. Gatekeeper, schreibfähige FSKit-Erweiterung, Historie, Warteschlangen und Fensterpfade wurden geprüft. Die macOS-Boot-Sitzung blieb gleich. Prüfbelege sind `preinstall-first-b141-r1985.log`, `installed-distribution-b141-r1985.log` und `postinstall-b141-r1985.json`.

Die Cloud-zu-SMB-Verschiebung verlangt jetzt schon beim lokalen Kopierschritt eine bestätigte Synchronisation. Bei älteren Aufträgen wird der gespeicherte Hinweis zusätzlich gegen das SMB-Journal geprüft und blockiert die Entfernung der Cloud-Quelle. Auf der echten SMB-Freigabe bestätigte ein gesteuerter Anbieter alle drei Szenarien. Das JPEG wurde normal kopiert. Die WebP-Kopie blieb trotz eingespeister Zeitstempel- und Flush-Fehler lesbar, bytegenau und rückgängig zu machen. Beim Verschieben blieb der Cloud-Originaleintrag unverändert und es entstand kein Abschlussbeleg. Der erste Test-Build wurde verworfen, weil sich der Eingabecode während des Kompilierens änderte. Der vollständige Wiederholungslauf auf dem finalen Quellstand endete mit Status 0. Build 142 wurde signiert, von Apple notarisiert und installiert. Gatekeeper und die schreibfähige FSKit-Erweiterung wurden geprüft. Historie, Warteschlangen, Fensterpfade und dieselbe Boot-Sitzung wurden bestätigt. Prüfbelege sind `cloud-smb-move-flush-final-r1986.log`, `installed-distribution-b142-r1986.log` und `postinstall-b142-r1986.json`.

Auf dem Quellstand von Build 142 endete die vollständige Cloud-Checkpoint-Suite mit Status 0 und 501 PASS-Zeilen einschliesslich Teilgruppen. Darunter waren isolierte Prozessabbrüche nach Veröffentlichung, nach dem Verschieben der Quelle und beim Rückgängig, jeweils mit wieder geöffnetem Journal und kontrolliertem Anbieter. Der NTFS-Lauf meldete 29 PASS-Zeilen. Er verweigerte Fortsetzen und ausstehenden Abbruch auf einem Ersatzabbild mit anderer Seriennummer und führte beide nach Rückkehr des richtigen Abbilds aus. Die rclone-Prüfung meldete 11 PASS-Zeilen. Bei verzögertem Writeback zeigte die Warteschlange die unbestätigte Synchronisation, bis der unabhängige Backend-Lesezugriff die Bytes prüfen konnte. Der Hinweis blieb auch nach erneutem Öffnen der Warteschlange erhalten. Die Testmounts wurden getrennt. Prüfbelege sind `cloud-full-b142-r1987.log`, `ntfs-wrong-volume-b142-r1987.log` und `nfs-writeback-b142-r1987.log`.

Ein erneuter D2-Lauf verwendet denselben eigenen SMB-Quelldatensatz mit 20.004 Dateien und ein neu angelegtes leeres Ziel. Zwei Jobs laufen parallel aus einem separaten Profil. Der Prüfer startet erst nach dauerhaft gespeicherten Abschlussbelegen und prüft danach Inhalt und Inventar gegen das ursprüngliche Manifest. Bei dieser Zwischenmessung lief der Prozess in der Planungsphase. Der alte fehlerhafte Zielbaum blieb für den Vergleich erhalten. Prüfbeleg ist `d2-queue-r1987/run.log`.

Beim externen Drag-and-drop probiert OpenCommander den nächsten angebotenen Dateiexport, wenn eine gelieferte In-Place-URL beim Zugriff bereits abgelaufen ist. Nur eine tatsächlich lesbare Original-URL kann eine Verschiebung erlauben. Eine verworfene oder doppelte URL gibt ihren zusätzlichen Sicherheitszugriff sofort frei. Der isolierte Test mit einer fehlenden Originaldatei und einem gültigen zweiten Export stoppte mit dem alten Verhalten. Mit der Korrektur bestand er zusammen mit insgesamt 20 PASS-Zeilen. Die Prüfung nutzte reale NSItemProvider-Callbacks eines eigenen Testanbieters. Eine weitere echte Fremdprogramm-Geste wurde in diesem Lauf nicht ausgeführt. Prüfbelege sind `file-drop-baseline-r1988.log` und `file-drop-expired-r1988.log`.

Build 143 wurde nach dem Drag-and-drop-Regressionstest signiert, von Apple notarisiert, installiert und gestartet. Gatekeeper, die schreibfähige FSKit-Erweiterung sowie Historie, Warteschlangen und Fensterpfade wurden bestätigt. Beim Wechsel blieb die macOS-Boot-Sitzung gleich. Die isolierten D2-NAS-Aufträge liefen separat weiter. Prüfbelege sind `installed-distribution-b143-r1988.log` und `postinstall-b143-r1988.json`.

Mit dem installierten Build 143 wurde eine eigene Datei aus dem Finder in OpenCommander kopiert. Der Auftrag war nach längerer Wartezeit abgeschlossen, die Historie war bestätigt, und Quelle und Ziel hatten dieselbe SHA-256-Prüfsumme. Der Nutzer bestätigte, dass Drag-and-drop bei manueller Bedienung funktioniert. Die genaue App-Kombination und die Modifikatortasten seines Tests wurden nicht genannt. Die automatisierte Geste in Gegenrichtung erzeugte keine beobachtbare Kopie und ist für diese Richtung kein aussagekräftiger Funktionstest. Eine verdeckte Geste wurde vor der Eingabe abgewiesen. Prüfbeleg ist `drag-readback-b143-r1989.log`.

Beim laufenden D2-NAS-Test wurde der einzelne 2-GiB-Auftrag abgeschlossen. Quelle und Ziel lieferten beim unabhängigen Lesen dieselbe ursprüngliche SHA-256-Prüfsumme. Die Warteschlange bestätigte den Historieneintrag. Der separate Verzeichnisauftrag mit 20.003 Dateien lief zu diesem Zeitpunkt noch in der Planung. Prüfbelege sind `d2-queue-r1987/run.log` und `d2-queue-r1987/single-large-independent-r1989.log`.

Beim lokalen Verzeichnistransfer meldet die Warteschlange den Planungsfortschritt jetzt bereits während der ersten Inhalts- und Attributprüfung. Sie zählt reguläre Dateien und symbolische Links nach der Prüfung. Die Zieldateien entstehen weiterhin erst in der Kopierphase. Der Verzeichnistest beobachtete drei aufeinanderfolgende Zählerstände und prüfte anschliessend Pause, Fortsetzen und den Zielinhalt. Eine getrennte Stichprobe des weiterhin laufenden SMB-Auftrags zeigte einen geöffneten Deskriptor im Testverzeichnis `A/Batch-030`. Das ist ein Lebenszeichen der Planungsphase. Prüfbelege sind `durable-tree-planning-r1991.log` und `d2-queue-r1987/planning-open-file-r1991.json`.

Der Test mit der echten lokalen Warteschlange empfing mindestens einen positiven Dateizähler in der laufenden Planungsphase und prüfte anschliessend den kopierten Inhalt. Die Verzeichnis-, Koordinations- und Warteschlangensuiten endeten jeweils mit Status 0. Die Darstellung unter voller D2-Last bleibt separat zu prüfen. Weitere Prüfbelege sind `coordinated-queue-progress-r1991.log` und `transfer-queue-planning-r1991.log`.

Die native Test-App aus dem signierten Build 144 zeigte nach «Alle fortsetzen» den Planungswert «1 / —». Ihr einzelner Testauftrag kopierte anschliessend alle 3’600 eigenen Dateien und quittierte die Historie. Die unabhängige SHA-256-Inventur stimmte vollständig überein. Der erste Versuch, über den Knopf am einzelnen Auftrag zu starten, löste im Test keinen Transfer aus. Prüfbelege sind `native-planning-resumeall-b144-r1992.log` und `native-planning-b144-r1992.log`.

Build 144 wurde von Apple notarisiert, installiert und gestartet. Gatekeeper und das Paket der schreibfähigen NTFS-Erweiterung bestanden die Prüfung. Historie, Warteschlangen und Fensterpfade wurden über den Versionswechsel verglichen. Der Mac blieb in derselben Boot-Sitzung. Der erste Installationsversuch stoppte beim Abgleich eines veralteten Prüfsummenbelegs für Build 143. Der erneute Versuch prüfte die signierte Referenz und die installierte Kopie separat und verglich danach Programmdatei, Bridge und Signaturmanifest. Prüfbelege sind `postinstall-b144-r1991.json`, `installed-distribution-b144-r1991.log` und `install-b144-first-r1992.log`.

Nach der Installation bestand der NTFS-Lauf mit isolierten Abbildern 29 Prüfschritte. Er prüfte Kopieren, Ablehnung eines Ersatzabbilds mit anderer Seriennummer, Fortsetzen und ausstehenden Abbruch auf dem Originalabbild sowie rekursives Rückgängig. Die Testabbilder wurden ausgeworfen. Das physische Laufwerk war bei diesem Lauf nicht angeschlossen. Der separate SMB-Planungslauf war bei der erneuten Beobachtung bis in `B/Batch-023` fortgeschritten. Prüfbelege sind `ntfs-wrong-volume-installed-b144-r1992.log` und `d2-queue-r1987/planning-open-file-r1992.json`.

Beim Nachtest des einzelnen Fortsetzen-Knopfs traf der sichtbare Mausklick mit Panelhöhen 300 und 470 den geprüften Knopf. Beide Aufträge zeigten den Planungszähler, hatten einen quittierten Historieneintrag und bestanden den SHA-256-Abgleich für 350 bzw. 700 Dateien. Mit der bisherigen Standardhöhe 200 meldete die Bedienungshilfe eine Containergruppe unter dem Knopfmittelpunkt. Dort wurde kein Klick gesendet. Die Standardhöhe ist im Quellcode auf 300 erhöht. Bereits gespeicherte Höhen werden weiter verwendet. Prüfbelege sind `native-individual-click-layout-b144-r1993.log`, `native-individual-click-300-b144-r1993.log` und `native-individual-click-hid-b144-r1993.log`. Prüfung der neuen Standardhöhe im nächsten signierten Build steht aus.

Mit der Standardhöhe von Build 145 funktionierte der einzelne Fortsetzen-Knopf in einem frischen Testprofil. Ein separater Lauf nach der Installation bestätigte denselben Mausklick, den Planungszähler, die quittierte Historie und 500 identische SHA-256-Prüfsummen. Die Apple-notarisierte App ist installiert. Die Prüfung bestätigte Gatekeeper, das Paket der schreibfähigen NTFS-Erweiterung, Historie, Warteschlangen, Fensterpfade und dieselbe Boot-Sitzung. Der getrennte grosse SMB-Auftrag war bei der Stichprobe in `C/Batch-015` weiterhin in der Planung. Prüfbelege sind `native-individual-click-factory-b145-r1993.log`, `native-individual-click-installed-b145-r1994.log`, `postinstall-b145-r1993.json` und `d2-queue-r1987/planning-open-file-r1994.json`.

## 29. November 2026 – Integritätsprüfung des macOS-Testabbilds

Das vorige Restore-Abbild liess sich durch Apples Virtualization Framework als Build 24G90 erkennen. Die vollständige ZIP-Prüfung über das NFS-Mount endete mit einem Lesefehler. Die Testinstallation und der vollständige D2-Lauf waren damit noch nicht gestartet.

Die Vorbereitung liest die ZIP-Daten jetzt direkt vom lokalen, SHA-256-geprüften HTTP-Dienst. Sie verifiziert die CRC und Länge jedes Archivmitglieds. Eine lokale Testdatei über mehrere HTTP-Bereiche bestand. Beschädigte ZIP-Daten, ein falscher HTTP-Bereich und eine verkürzte Antwort wurden abgewiesen. Ein erfolgreicher Lauf gehört zum konkreten HTTP-Dienst, zur laufenden Kontrolle und zum genauen Mountpunkt. Die Installation benötigt zusätzlich Apples Prüfung auf dem Mount und einen bestätigten Schreibschutzversuch in diesem isolierten Test-Mount. Nachweis der lokalen Testfälle ist `http-zip-selftest-20261129.log` unter `macos-vm-preflight.o1n4Iq/restore-20261128/restore-storage-control`.

Der NAS-Server antwortete am SMB-Port. «Public» war nach beiden Verbindungsversuchen auf diesem Mac weiterhin nicht eingebunden. Bis die eigene Testfreigabe wieder erreichbar ist, fehlt die vollständige Prüfung des Apple-Abbilds und damit die D2-Abnahme.

## 29. November 2026 – D2 mit 500 MB

Das reduzierte Profil enthält genau 500’000’000 Nutzbytes in 20’004 Dateien
und 107 Ordnern. Die Vorprüfung verlangt rund 1,81 GB frei für Quelle, Ziel
und Reserve. Der erzeugte Datensatz und eine Kontrollkopie stimmten in
Dateinamen, Ordnern und SHA-256 überein. Eine gleich grosse Datei mit
einem veränderten Byte wurde erkannt. Beleg ist
`d2-500mb.cdnJj3/verification.json` im D2-Belegordner.

Ein getrennter Lauf nutzte die echte OpenCommander-Transferwarteschlange
und eine eigene Historie auf dem Mac. Beide Aufträge
(`Large200MB.bin` und `Mixed`) wurden abgeschlossen und in der Historie
quittiert. Der unabhängige Vergleich prüfte alle 20’004 Dateien und
107 Ordner in Quelle und Ziel gegen das ursprüngliche Manifest,
einschliesslich 500’000’000 Nutzbytes pro Baum. Die SHA-256-Werte
stimmten vollständig überein. Nachweise im Ordner
`d2-500mb-production.dpOqkp` sind `run.log`, `completed.json` und
`verification.log`. Der lokale Lauf prüfte reguläres Kopieren.

Die unabhängige Host-Prüfung vergleicht jetzt zusätzlich Geräte- und
Inode-Nummern von Quelle und Ziel. Der bisherige Prüfer akzeptierte eine
Datei mit identischen Bytes und identischer SHA-256-Prüfsumme auch dann,
wenn sie als Hardlink auf die Quelldatei zeigte. Der neue Prüfer bestätigte
alle 20’004 Dateien, 107 Ordner und 500’000’000 Bytes eines APFS-Klons
mit eigenen Inodes. Er wies einen Hardlink in jeder der drei Prüfvarianten
ab (ganzer Baum, `Large200MB.bin` und `Mixed`). Die getrennten
Dateien bestanden anschliessend auch in beiden Teilprüfungen.
Die Protokolle liegen in `d2-copy-independence.io93_ink`. Dieser Lauf
prüfte den Host-Prüfer mit Testdaten. Der Lauf im Gast ist weiterhin offen.

Die SMB-Freigabe ist wieder eingebunden. Die VM-Vorbereitung hat das
eigene Restore-Archiv schreibgeschützt eingebunden, den zuvor
fehlerhaften Abschnitt verifiziert und die Apple-Metadaten für Build
24G90 geprüft. Alle 1’685 ZIP-Einträge bestanden die Integritätsprüfung.
Die Installation des Gasts auf dem eigenen APFS-Abbild wurde gestartet.
Nachweise sind `resume-20261129-120630-mount.log` und
`resume-20261129-120630-install.log` im VM-Belegordner. Das Paket
`GuestInputs/REC-03-500MB-20261129` für den Prozessabbruchtest
hat die SHA-256-Paketprüfung bestanden. Die Prüfprogramme verweigerten
den Start des Prozessabbruchtests und der Bedienungshilfen auf dem Host.
Der Gastlauf und die Abnahmefälle REC-03 sowie SAFE-06 stehen aus.

Das Paket `GuestInputs/SAFE-06-500MB-20261129` enthält vier getrennte
NFS-Teststrecken für denselben 500-MB-Quellbaum. Das Testskript hält
die Anforderung von mindestens zwei Stunden, Pause und Fortsetzen,
Netzunterbruch und unabhängigem SHA-256-Abgleich aller Ziele bei.
Die Paketprüfsummen stimmen. Die Tests des Prüfers wiesen zu kurze,
unvollständige und falsch zugeordnete Belege ab. Der VM-Starter für
SAFE-06 sieht vier virtuelle 2-GiB-Zieldatenträger vor. Die Dauerprüfung
selbst hat noch nicht begonnen.

Die Wiederherstellung des macOS-Gasts (Build 24G90) ist abgeschlossen.
Der Installationsbeleg `guest-installed.json` bestätigt die
unveränderte, schreibgeschützte Restore-Quelle. Der Gast hat auch über
den signierten Fenster-Starter den Status «running» erreicht. Die
Computersteuerung konnte das Fenster auswählen und in den Vordergrund
holen. Der Gastbildschirm blieb bei der Beobachtung schwarz.
Startprotokoll ist `boot-verified-rec03-window.log`. Ein
Wiederaufnahmeauftrag im Gast wurde noch nicht gestartet.

Die Prozessprobe des ersten Gaststarts zeigte anhaltende direkte
Lesezugriffe auf das NAS-Abbild. Ein zweiter Start verwendet gepufferte
Zugriffe auf dasselbe geprüfte Abbild und behält synchrone Schreibzugriffe.
Der Gast erreichte das virtuelle Netzwerk und schrieb weiter auf seinen
Systemdatenträger. Die Fensteraufnahme blieb auch nach der
Grössenänderung schwarz. Belege sind
`guest-boot-io-sample-20261129.txt` und `boot-verified-rec03-cached.log`.

Nach rund 15 Minuten zeigte derselbe Gaststart den macOS-Willkommens-
und Sprachauswahldialog. Die Computersteuerung konnte innerhalb des
Gastfensters von der Begrüssung zur Sprachauswahl wechseln. Der
Assistent verarbeitete die Sprachwahl bei der letzten Beobachtung
noch. Ein Testauftrag wurde im Gast noch nicht gestartet.

Der Benutzer hat das lokale Testkonto im Assistenten angelegt. macOS
bestätigte den Übergang zur ersten Anmeldung und forderte das soeben
angelegte lokale Konto an. Die Test-VM wechselte in die Anmeldung,
zeigte bei der letzten Prüfung aber noch keine Eingabemaske. Der
Gastprozess blieb aktiv und sein Systemabbild wurde weiter beschrieben.
Der REC-03-Prüflauf hat noch keinen Beleg erzeugt.

Ein unabhängiger Nachtest auf dem Mac prüfte drei kontrollierte
NFS/FTP-Szenarien mit dem aktuellen Transferquellcode. Das FTP-Ziel
lehnte `APPE` ab. OpenCommander sendete die eigene Teildatei nach
erfolgreicher Identitätsprüfung vollständig per `STOR` und beliess die
bereits abgeschlossene Datei unverändert. Eine extern veränderte
Teildatei wurde abgewiesen. Nach Aushängen und erneutem Einhängen des
NFS-Exports setzte die Warteschlange denselben Auftrag fort. Der
separate Abbruch entfernte nur die eigene Teildatei. Alle 22 Prüfpunkte
bestanden, alle drei Test-Mounts wurden getrennt. Nachweis ist
`nfs-recovery-recheck.G2S9p0/run.log`. Der Gastlauf mit 500 MB und
Prozessabbruch bleibt offen.

Nach einem zwischenzeitlichen Neustart des Macs wurde die bestehende
SMB-Freigabe «Public» wieder verbunden. Das vorhandene Gastabbild und
das REC-03-Paket wurden erneut dem eindeutigen Testordner zugeordnet.
Alle Paketprüfsummen stimmten und der Gast meldete «running».
Bei der Beobachtung war die Anmeldemaske noch nicht sichtbar.
Nachweis ist `boot-rec03-after-host-reboot.k2bD5Y`.

Um 20:04 Uhr lief derselbe Gastprozess nach gut 77 Minuten weiterhin.
Der Bildinhalt blieb auch nach einer Änderung der Fenstergrösse
schwarz. Zwischen zwei unabhängigen Dateisystemabfragen stieg die
Anzahl belegter Sektoren des eigenen Gast-Systemabbilds von
46’910’784 auf 46’910’880 und der Änderungszeitpunkt von 20:04:05 auf
20:04:32 Uhr. Der Gast hatte noch keinen REC-03-Abschlussbeleg
exportiert. Beide 500-MB-Pakete bestanden erneut die vollständige
SHA-256-Prüfung und bestätigten 20’004 Dateien, 107 Ordner und
500’000’000 Nutzbytes. Die verwendeten Starter bestanden die
Signaturprüfung. Nachweis ist `verified-500mb-preflight.ZyG4sp` im
Verzeichnis `restore-storage-control`.

Um 20:27 Uhr zeigte derselbe Gast weiterhin einen schwarzen Bildschirm
und schrieb auf sein Systemabbild. Das Host-Protokoll des Fenster-Starters
enthält 51 Meldungen über negative Ansichtsdimensionen in acht kurzen
Zeitblöcken. Ein Block fiel mit der Aktivierung des Fensters zusammen.
Das Protokoll belegt einen Darstellungsfehler im Host-Prozess, erklärt
aber nicht, ob der Gast seinen Anmeldebildschirm erreicht hat. Es gibt
weiterhin keinen exportierten Gast-Testbeleg. Die VM blieb in Betrieb.
Nachweise sind `guest-runtime-geometry-history.hUPiaV` und
`guest-runtime-errors.k1Df7C`.

Beim weiteren REC-03-Versuch blieb das laufende Gastfenster nach
Mausklick und Escape schwarz. Unter `GuestEvidence` war kein
REC-03-Ergebnis vorhanden. Ein separater AppKit-Test bestätigte,
dass der Fenster-Starter die Virtualisierungsansicht ursprünglich
mit 0 × 0 Punkten erzeugte und ihr bereits vor dem Einbau ins
Fenster die virtuelle Maschine zuwies. Der vorbereitete Starter
beginnt bei 1200 × 760 Punkten und weist die Maschine erst nach dem
Einbau ins Fenster zu. Der Test bestätigte die Ansichtsgrösse bei
640 × 480, 1366 × 768 und 1920 × 1080 Punkten. Der Quellcode bestand
die macOS-Typprüfung. Der laufende Gast wurde nicht beendet.
Ob diese Korrektur auch den schwarzen Bildschirm behebt, ist erst
beim nächsten Gaststart prüfbar. Nachweise sind `typecheck.log`
und `geometry.log` in `guest-window-sized.q4kR3xES`.

Die weiterlaufende VM hatte eine gültige DHCP-Lease auf der
Virtualisierungsbrücke. Der Host verglich die MAC-Adresse aus
Gastkonfiguration, Lease und ARP-Eintrag. Der Gast lehnte TCP zu SSH und
Bildschirmfreigabe ab. Der Netzwerkbefund belegt somit eine erreichbare
virtuelle Netzwerkkarte. Im Evidenzordner lag weiterhin nur die
Besitzmarkierung.

Beim Prüfen des Ersatzstarters fiel ein weiterer Fehler auf. Bei einer
zusätzlichen Verzeichnisebene fand die bisherige feste Pfadauflösung die
beiden Gastfreigaben nicht und hätte den Gast ohne sie gestartet. Der
vorbereitete Starter sucht jetzt den Teststamm unabhängig von der
Installationspfadtiefe und verlangt beide Besitzmarkierungen. Eingaben sind
weiterhin schreibgeschützt, der Evidenzordner ist beschreibbar. Der Nachtest
bestätigte den regulären und den tieferen Pfad. Fehlende Freigaben,
Pfade ausserhalb des Teststamms und Symlinks wurden abgelehnt. Der gesamte
Starter bestand die Swift-Typprüfung. Nachweis ist
`guest-share-root.MUcEYIJC`. Die laufende VM verwendet weiterhin den
bisherigen Starter.

Der unabhängige D2-Prüfer liest den Verzeichnisbestand nach dem
Hashen erneut. Der Ausgangstest akzeptierte eine nachträglich
hinzugefügte Datei, einen zusätzlichen Ordner und eine gleich grosse
Ersatzdatei mit identischen Bytes und anderer Inode-Nummer. Alle drei
Fälle werden jetzt abgelehnt. Beim SMB-Nachtest änderte allein das
Öffnen einer Datei den vom Verzeichniscache gelieferten
Änderungszeitpunkt. Der Prüfer vergleicht Zeitstempel deshalb am
offenen Dateihandle und verwendet für den Bestandsvergleich
Gerät, Inode, Typ und Grösse. Der korrigierte Prüfer bestätigte den
gesamten 500-MB-APFS-Kontrollbaum mit 20’004 Dateien und 107
Ordnern, beide Einzelaufträge sowie zwei SMB-Dateien mit zusammen
100’000’512 Bytes. Die eigenen Testkopien wurden entfernt. Nachweise
sind `baseline.log`, `corrected.log`, `apfs-500mb.log`,
`smb-inventory-differences.log` und `smb.log` in
`d2-inventory-race.8h5RlaHO`. Der Prozessabbruch im Gast bleibt offen.

## 30. November 2026 – NAS-Wiederverbindung und erneuter Gaststart

Die bekannte Freigabe «Public» wurde mit dem macOS-NetFS-Aufruf ohne
Anmeldedialog eingebunden. Nach dem abgebrochenen Rückgängig und dem späteren
Fehler `unsupported` enthielt der beobachtete öffentliche Testordner weiterhin
alle 20’003 Dateien in 106 Unterordnern. Die SHA-256-Werte aller 300’000’000
Bytes stimmten mit dem vor dem Transfer erstellten Manifest überein. Der
gespeicherte Historienbeleg war vor und nach der Prüfung bytegleich. Die
lesende Metadatenprüfung meldete keine Systemaufruffehler für alle 107
Verzeichnisse einschliesslich Wurzel und 258 ausgewählte Dateien. Damit ist
der Erhalt von Ziel und Rückgängig-Beleg bestätigt. Die Fehlerursache und ein
erfolgreiches Rückgängig der gemischten Kopie bleiben offen. Nachweise sind
`post-remount-verify.husJV2qn`, `post-remount-metadata.TOYXayfj` und
`post-remount-leaf-xattrs.BFMrHub9` in `d2-smb-mixed-undo.ize5li8f`.

Eine anschliessende unabhängige Vollprüfung bestätigte für alle 20’110
Einträge einschliesslich Wurzel die Eigentumsmarkierung des Kopierauftrags,
die gespeicherten erweiterten Attribute und die ACL. Sie reproduzierte
keinen Fehler der lesenden SMB-Metadatenaufrufe. Zeitstempel und die
Rückgängig-Transaktion selbst waren nicht Teil dieses Nachtests. Das
Protokoll ist `post-remount-owners-full.WFvoez22` im selben Verzeichnis.

Der unveränderte Swift-Produktionspfad akzeptierte danach den originalen
Rückgängig-Beleg wieder. Der instrumentierte lesende Lauf prüfte die ganze
Veröffentlichung am erneut eingebundenen NAS und kontrollierte anschliessend,
dass Historie und öffentlicher Bestand unverändert blieben. Nachweis ist
`readonly-native-receipt.TvyqJPTN/run.log`. Der eigentliche Rückgängig-Lauf
wurde danach mit derselben Historie erfolgreich ausgeführt. Die unabhängige
Kontrolle bestätigte alle Namen im aufbewahrten Ordner, drei Dateihashes,
den unveränderten Hash des Quellarchivs und beide ursprünglichen
Auftragskennungen. Die erste Stichprobenprüfung verwendete einen normalisierten
Namen für den physischen SMB-Zugriff. Die korrigierte Prüfung liest den
tatsächlich aufgelisteten Pfad. Nachweise sind `run.log` und
`verification-sample-retry.log` in `retry-native-smb-undo.FxBgHLNo`.

Der anschliessende gezielte Funktionstest auf derselben echten SMB-Freigabe
verwendete drei Dateien mit zusammen 65’549 Bytes und einen leeren Ordner.
Kopieren, Abbruch von Rückgängig, Laden des gleichen Belegs und erneutes
Rückgängig bestanden. Die drei Quelldateien und die zurückbehaltenen Dateien
waren bytegleich. Nachweis ist `smb-copy-undo-three-files.cQ29txLB/run-second.log`.

Das geprüfte macOS-Gastabbild wurde mit dem vorhandenen signierten Starter
und dem 500-MB-Paket neu gestartet, nachdem der frühere Gastprozess beendet
war. Virtualization meldete `running`, und das eigene Gast-Systemabbild wurde
weiter beschrieben. Die Computersteuerung lieferte sowohl für den Gast als
auch für die installierte App `cgWindowNotFound`. Eine spätere Aufnahme
zeigte das Gastfenster mit schwarzem Bildschirminhalt. Im Gast-Evidenzordner
lag nur die Besitzmarkierung. Der Gastnachweis für REC-03 und der zweistündige
Vier-Aufträge-Lauf bleiben offen. Startprotokoll ist
`restore-storage-control/boot-rec03-deadline.Kspf9n9c`.

## 2. Dezember 2026 – Wiederherstellung des D2-Testaufbaus

Das gesicherte D2-Quellabbild wurde auf dem NAS-gestützten APFS-Volume
wiederhergestellt. Beim vollständigen Rücklesen stimmte seine SHA-256-Summe
mit dem ursprünglichen Abbild überein. Die native schreibgeschützte
Einbindung bestätigte das ursprüngliche Manifest, 20’004 Dateien,
107 Verzeichnisse und 500’000’000 Nutzbytes. Der Prüfer las und haschte
jede Datei. Anschliessend wurde das Quellabbild wieder ausgehängt.

Das frühere Zielabbild war gegenüber der archivierten Fassung verändert.
Beim schreibgeschützten Einbinden enthielt es zwölf Einträge ausserhalb
der bekannten macOS-Verwaltungsdateien. Es wurde unverändert ausgehängt.
Ein neu erzeugtes virtuelles APFS-Ziel auf dem NAS bestand die vollständige
SHA-256-Rückleseprüfung und die Prüfung auf einen leeren Nutzdatenbestand.

Der Startprüfer erkennt die wiederhergestellte Quelle und das frische Ziel.
Der Start wurde bei 1’319’968’768 freien Bytes auf dem physischen Startvolume
vor dem Erzeugen eines Gastprozesses beendet. Die letzte Gast-Sitzung war
bei vollem Startvolume ausgefallen. Der zweistündige Lauf mit vier Aufträgen
und Netzunterbrechungen bleibt offen. Die Nachweise liegen im Gast-Belegordner
unter `safe06-nas-source-readback-dec2.7iT83QMB`.

## 2. Dezember 2026 – verifizierte Auslagerung und Gaststart

Die NAS-Auslagerung umfasste 57 alte Paket-ZIPs, 598 ältere kompilierte
Testprogramme, acht alte signierte Test-Apps sowie 18 eigene Testabbilder
und ältere Paketkopien. Der zweite, schreibgeschützte SMB-Mount verifizierte
die archivierten Inhalte per SHA-256. Die Test-Apps bestanden zusätzlich
nach dem probeweisen Wiederherstellen die vollständige Signaturprüfung.
Erst danach wurden die jeweiligen lokalen Kopien entfernt. Die neueren
Kandidaten, die beiden lokalen Rückrollkopien, Quellen und Prüfprotokolle
blieben verfügbar. Der freie Platz stieg von 846’536’704 auf
3’231’342’592 Bytes.

Der Startprüfer akzeptierte beide vorbereiteten Abbilder und startete den
isolierten Tart-Gast. Tart meldete den Gast als laufend, das Gastfenster
war sichtbar und das virtuelle Systemabbild erhielt neue Schreibzugriffe.
Das Fenster zeigte während dieser Beobachtung einen schwarzen Inhalt.
Weder die ARP- und DHCP-Abfragen noch der vorhandene Gast-Agent meldeten
Bereitschaft. Das aktuelle D2-Protokoll enthielt noch keinen neuen
Dauerlaufeintrag. Die aktuell laufende Gast-Sitzung blieb zur weiteren
Beobachtung bestehen. Der physische Mac lief ohne Neustart weiter.

Beim Nachlauf erhielt derselbe Gast eine zum Testnetz und zur virtuellen
Netzwerkkarte passende IP-Adresse. Der SSH-Verbindungsaufbau erreichte
sein Zeitlimit vor der Protokollbegrüssung. Das separat erfasste
Gastfenster blieb schwarz. Der Vier-Aufträge-Lauf war weiterhin offen.

2. Dezember 2026. Derselbe Gast führte authentifizierte SSH-Befehle aus.
Modell und Start-ID stimmten in beiden Abfragen überein. Die APFS-Quelle
war schreibgeschützt und das isolierte Ziel schreibbar eingebunden.
WindowServer und loginwindow liefen. Die Konsole gehörte root, und für
das Testkonto liefen weder Finder noch eine Aqua-Sitzung. Das
Gastfenster blieb schwarz. Der Startprüfer für Build 568 ist bereit. Der
Dauerlauf wurde noch nicht gestartet.

VNC bestätigte unabhängig einen schwarzen Gastbildschirm mit 2560 × 1600
Pixeln. Die Prüfung von Arbeitsbereich, Warteschlange und Quellmanifest
bestand. Nach Ablauf der ersten SSH-Beobachtung bestätigte eine zweite
Gastabfrage den weiterlaufenden NFS-Server, Relay und Einhängevorgang
der ersten Strecke. Beide Ports antworteten. Eine vollständig
eingebundene Strecke und gestartete Daueraufträge waren zu diesem
Zeitpunkt noch nicht bestätigt.

Der ursprüngliche Einhängevorgang lief nach Ablauf der SSH-Beobachtung
weiter und endete mit Status 0. Das Gastprotokoll bestätigt vier
schreibbare NFS-Ziele mit korrekten Kontrollinhalten sowie dieselben
vier pausierten Aufträge bei null Bytes. Auch nach dem VNC-Wecksignal
erschien kein Anmeldefenster. Der Dauerlauf wartet auf den Desktop des
Testkontos.

Die Hochleistungs-Bildschirmfreigabe scheiterte im selben Gast. Im
Standardmodus wurde die Anmeldemaske sichtbar. Das Testkonto meldete
sich an und übernahm die Gastkonsole. In der ersten Startprüfung war
seine grafische Sitzung noch im Aufbau. launchctl meldete Status 125.
Die vier NFS-Ziele waren weiterhin eingebunden und der Dauerlauf hatte
zu diesem Zeitpunkt keinen Transfer gestartet.

Nach der Anmeldung erreichte die Prüfung des Gast-Desktops die Fünf-
Minuten-Frist. SSH und VNC nahmen TCP-Verbindungen an, lieferten aber
keine Protokollbegrüssung. Die Bildschirmfreigabe zeigte «Erneut
verbinden». Die VM-Prozesse liefen weiter und schrieben auf das
Gastabbild. Die neue Beobachtung setzt bei derselben VM-Sitzung an und
gibt die vier Aufträge erst nach vollständiger Startprüfung frei.

Während der erneuten Beobachtung lieferte derselbe Gast wieder eine SSH-
Begrüssung. Die Bildschirmfreigabe zeigte ausdrücklich das Testkonto
«OpenCommander QA» als aktuellen Benutzer des Gastbildschirms. Die
separate Startprüfung erreichte danach erneut die SSH-Frist vor der
Anmeldung. Ein Transferstart ist damit weiterhin unbelegt.
