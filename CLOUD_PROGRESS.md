# OpenCommander Linux – Cloud-Fortschritt

Stand 13. Dezember 2026. Arbeitsbranch `codex/linux-macos-parity`. Veröffentlichter Ausgangscommit `4b57f23ce3c2e7bfd4b28ab968368ceea682ac08`. Der [neue Ubuntu-Lauf](https://github.com/Niclas85/OpenCommander/actions/runs/49125557834) prüft den Commit `7dcaf80e1a9d803703794e7696f8e94e28e273c6`. Der letzte lokal paketierte Quellstand ist `a17c92ba62696689ff12610292c28b714f27e004`. Das Debian-x86_64-Paket hat die SHA-256 `769ff94e73d7138fa4cb335c6ad8d032982fba8dcf90dcdb2ebc050daa2f3ad1`.

## Register

| Register | Gesamt | Bestanden oder nachgestellt ohne Fehler | Fehlgeschlagen | Offen | Blockiert |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux-Abnahme | 191 | 39 | 1 | 94 | 57 |
| Mac-Regressionsbefunde unter Linux | 300 | 3 | 0 | 172 | 125 |

Die Zahlen enthalten bestätigte frühere Ergebnisse. Für jeden Fall steht der tatsächlich geprüfte Build im [Abnahmeregister](docs/linux-abnahmefaelle.csv). Die [Regressionsliste](docs/linux-mac-regressions-nachtest.csv) übernimmt eine Blockade nur, wenn alle zugeordneten Linux-Fälle blockiert sind. Teilnachweise lassen die volle Abnahme offen.

## Wiederanlauf und Korrekturen

- Die wiederhergestellte Debian-13-Umgebung hat Python 3.12.14, Qt/PySide6 6.11.2, rclone 1.75.2 und den separaten AT-SPI-Treiber geladen. Paket-Neubau und Start unter X11 mit realer GUI-Kopie liefen erfolgreich.
- **SERVER-01**. In `238871e` wurde der relative Import bei direktem Start des GIO-Helfers korrigiert. 144 verwandte Tests bestanden. Der reproduzierte Fehler und der anschliessende freie und belegte Zielpfad sind als JSON belegt. Der native F5-Transfer benötigt FUSE und bestand im neueren Ubuntu-Lauf: korrekte Bytes in beide Richtungen, bestätigter Fingerabdruck und kein Klartext-Passwort im Profil.
- **Medien und Instanzweiterleitung**. In `61df823` wurden Linux-Instanz-Sockets vom tiefen temporären Verzeichnis entkoppelt. Sieben Desktop-Quelltests bestanden. MEDIA-03, MEDIA-08 und MEDIA-11 bestanden im lokalen X11-Paketlauf. Die Cloud-Varianten bleiben offen. START-05 bestand am selben Paket nach.
- **X11-Nachtests**. NAV-02, PLACE-07 und ARCH-09 bestanden am neuen Paket. Der Testtreiber misst bei NAV-02 die sichtbare horizontale Scrollbewegung. Bei PLACE-07 belegen zwei Screenshots das Verschwinden der nativen Vorschau nach Escape vor dem Loslassen. ARCH-09 ermittelt das Baumziel anhand des tatsächlichen Tree-Viewports nach Auswahl im Archiv. Die beiden lokalen Thunar-Hoverfälle aus FILE-13 bestanden ebenfalls; die Provider-Fälle bleiben offen.
- **Verbindungsdialog**. Ein verspäteter, älterer Hintergrundscan konnte die frisch geladene Liste der Einhängepunkte überschreiben. `a17c92b` verwirft das ältere Ergebnis. Der neu ergänzte Test scheiterte reproduzierbar vor der Korrektur. Danach bestanden 22 Verbindungs- und Aushängetests. Der vollständige Nachlauf meldet 1.219 bestanden, 0 fehlgeschlagen und 3 wegen fehlendem FUSE übersprungen. Vor der Korrektur meldete derselbe Cloud-Nachlauf 1.217 bestanden, 1 Fehler beim simulierten Aushängen und 3 FUSE-Ausnahmen.
- **Automatisierte Regression**. Der vollständige Wiederholungslauf mit der vorgesehenen Locale meldet 1.217 bestanden, 0 fehlgeschlagen und 3 wegen fehlendem FUSE übersprungen, insgesamt 1.220. Der erste Baseline-Lauf erbte `LC_ALL=C.UTF-8` und meldete 1.160 bestanden, 56 fehlgeschlagen und 3 übersprungen. Die Locale-Korrektur erfolgte durch `env -u LC_ALL -u LC_MESSAGES` im Testaufruf. Die korrigierte Instanzweiterleitung wurde zusätzlich separat mit langem TMPDIR und im X11-Paket getestet.

- **FILE-06**. Vier gruppierte Entscheidungen zu zwei belegten und einem freien Ziel bestanden, inklusive SHA-256-Vergleich sowie Rückgängig der ersetzten Originale. Der vollständige Fall enthält weitere Kollisions- und Unterbrechungsvarianten.

- **REC-02**. `9cc2065` speichert die ausdrückliche Pause getrennt vom automatisch fortsetzbaren Shutdown-Zwischenstand. Fünf gezielte Quelltests bestanden. Im Paket blieb der Job über Neustart pausiert und schloss nach «Fortsetzen» genau einmal ab. SHA-256 für 2.000 Testdateien mit insgesamt 32.768.000 Bytes stimmten überein. Der Gesamtlauf am korrigierten Quellstand meldet 1.217 bestanden, 1 fehlgeschlagen und 3 wegen fehlendem FUSE übersprungen. Der einmalige Timeout im Verbindungsdialog trat in drei isolierten Nachtests nicht auf.

- **REC-01 und JOB-05**. Automatische Fortsetzung eines beendeten Kopierauftrags mit Prüfung des gespeicherten Präfixes und zwei Aufträgen mit unabhängigen Reservierungen am finalen Paket nachgewiesen. FILE-05 hat einen lokalen Tastatur-Teilnachweis. FILE-06 besteht zusätzlich am 255-Byte-Namenslimit.

- **SAFE-02**. Isolierte Installation von rclone 1.75.2 und Abbruch bei falscher Prüfsumme oder fehlerhaftem Download geprüft. Die vorhandene geprüfte Laufzeit blieb bytegleich.

- **TOOLS-03 und TOOLS-09**. Am entpackten Paket bestanden der lokale Verzeichnisvergleich inklusive Rechtefehler und verworfenem Ergebnis nach Ordneraustausch sowie die Umbenennungsgrenze mit 10.001 Dateien und die Sperre im geöffneten ZIP.

- **START-08**. Ein mit Paket `9cc2065` erzeugtes Profil mit erledigter Kopie und ausdrücklich pausiertem Auftrag im Paket `a17c92b` geöffnet. History blieb bytegleich. Auftrags-ID und Pause blieben erhalten. Der zweite Prozess leitete an das einzige sichtbare Fenster weiter.

## Belege und CI

Die Cloud-Belege liegen in diesem Auftrag unter `/workspace/shared/downloads/opencommander-abnahme-2026-12-13`. Die weiteren Belege dieses Durchgangs liegen unter `/workspace/shared/downloads/opencommander-fortsetzung`. Beide Verzeichnisse enthalten Hashes, App-Screenshots und maschinenlesbare Testberichte. Der [vorhandene Ubuntu-Job am Ausgangscommit](https://github.com/Niclas85/OpenCommander/actions/runs/49121247739/job/151102832809) meldet den Paketbuild, Pytest und das separate Zielvolume als erfolgreich. SFTP, Orte-Drag und Installation enthielten Fehler. Der [ergänzende Ubuntu-Job](https://github.com/Niclas85/OpenCommander/actions/runs/49124443066/job/151112891211) bestätigt Build und X11-Start. Der End-to-End-SFTP-Schritt schlug in diesem Lauf fehl und bestand im neueren Job. Der neuere Ubuntu-Job bestätigt auch das separate Zielvolume, Medien und native Archiv-Drags. Er meldet weiterhin Fehler bei Orte-Drag und Benutzerinstallation. Der abschliessende Pytest-Schritt dieses Ubuntu-Laufs ist bestanden. GitHub leitet den Artefaktabruf an `productionresultssa1.blob.core.windows.net` weiter. Der Zugriff ist derzeit in der laufenden Umgebung blockiert und wurde als eng begrenzte Ergänzung im Entwurf gespeichert.

Der [aktuelle Ubuntu-Job](https://github.com/Niclas85/OpenCommander/actions/runs/49129443976/job/151128824453) prüft `cf2bee1`. Paketbau, X11-Start, lokale Dateioperationen, Archiv-Drags, Orte-Drag, Medien, Desktop-Integration und volles Testvolume bestanden. Der SFTP-Schritt meldet erneut einen Fehler, die abschliessende Ubuntu-Pytest-Suite läuft. Der jüngere Diagnose-Download und der Job-Log werden an `productionresultssa3.blob.core.windows.net` umgeleitet. Dieser genaue Host steht im Netzwerkentwurf und ist wie der bereits vorgeschlagene Host `productionresultssa1.blob.core.windows.net` in der laufenden Umgebung noch gesperrt.

## Nächster Arbeitsschritt

Den neuesten Ubuntu-Job zu den offenen X11- und privilegierten Dateisystemfällen auswerten. Den aktuellen SFTP-Fehler anhand des blockierten Artefakts mit dem erfolgreichen Lauf vergleichen, sobald die Artefaktfreigabe wirksam ist. Die auf Debian bestandenen X11-Korrekturen in Ubuntu nachprüfen. Parallel die restlichen unabhängigen P0-Fälle zu Namenskonflikten, Warteschlange und Wiederaufnahme am entpackten Paket prüfen. Dedizierte Testkonten und physische Geräte bleiben Voraussetzung für die ausdrücklich blockierten Fälle.
