# Gemischter echter Finder-Export

Signierte QA170 mit eigener r1277-Auswahl-Fixture: Folder mit Child.txt und Selection-02.txt gemeinsam markiert. Neuer zunächst leerer Finder-Testordner über eigenen neuen Tab geöffnet. QA und Finder mittels eigener Fenstermenüs links/rechts angeordnet. Vorhandener erlaubter Maus-Treiber führte mit exakter Finder-Testfenster-Namensprüfung einen tatsächlichen Pointer-Drag aus (r1282, Exit0).

Finder zeigte Folder und Selection-02.txt. Unabhängige rekursive Kontrolle bestätigte genau Folder, Folder/Child.txt und Selection-02.txt, alle Bytes und SHA256 identisch zu den weiterhin vorhandenen Quellen. Finder-eigene .DS_Store wurde separat als Metadatei berücksichtigt. Keine unbekannte persönliche Datei übertragen.

Anschließend wurden beide Fenster über „Zur vorherigen Größe wechseln“ zurückgestellt, nur der neue Finder-Testtab geschlossen (ursprünglicher Zuletzt-benutzt-Tab wieder aktiv) und QA regulär beendet. Der anfängliche Versuch einer Fensterbewegung über den Maus-Treiber lieferte keinen belegten Positionswechsel; erst die tatsächlichen Fenstermenü-Anordnungen wurden für die beobachteten Koordinaten verwendet. Ein anderer zwischenzeitlich vorderster Prozess wurde nicht bedient. Die normale installierte App blieb unverändert. Kein Cloud-/externer-Move-/Moving-Ghost-Vollnachweis durch diesen lokalen Export.

Evidenz unter ntfs/NTFS3G/.build-native/acceptance-20261030: finder-mixed-fixture-r1281.json, finder-mixed-drag-r1282.log, finder-mixed-verified-r1282.json und natives Steuerungsprotokoll. Eigener Finder-Testordner zur Nachprüfung erhalten.


## ZIP-Datei und Ordner gemeinsam in Finder ziehen

Am 11. November wurde in einer separaten Test-App Build 181 ein eigenes ZIP geöffnet. Es enthielt eine Datei ohne Endung und den Ordner `Ordner 日本語` mit `Grüße.txt`. Die App stand auf Verschieben. Ein echter Mauszug exportierte zuerst die endungslose Datei in ein leeres, eindeutig benanntes Finder-Ziel. Ein weiterer Mauszug exportierte Datei und Ordner gemeinsam in ein zweites leeres Ziel. Finder zeigte beide Einträge. Das AppKit-Protokoll verzeichnete zwei Dateiversprechen beim gemeinsamen Export. Die Namen und SHA-256-Werte stimmten mit dem ZIP-Manifest überein. Die Prüfsumme des ZIP-Archivs blieb gleich.

Die ersten Versuche mit verdeckten Fenstern wurden vor der Mausaktion verweigert. Ein früher ausgeführter Mauszug lieferte keine der erwarteten Dateien. Im Ziel erschienen zwei ältere Testdateien, deren Herkunft dieser Versuch nicht belegt. Dieser Versuch zählt nicht als bestanden. Die erfolgreichen Wiederholungen verwendeten neue leere Zielordner und prüften den exakten Fensternamen.

Das eigene Finder-Fenster wurde geschlossen, der Kopiermodus zurückgesetzt und die Test-App beendet. Build 44 lief weiter. Nachweise sind `native-archive-finder-single-r1442.json`, `native-archive-finder-mixed-r1444.json` und die separaten Mausprotokolle. Das bewegte Ziehbild und weitere Fremdprogramm-Kombinationen bleiben offen.

## Signierter Build 68

Ein gewöhnlicher Klick markierte die Testdateien. Erst beim Ziehen bereitete die App das Dateiversprechen vor. In einem nativen Mauszug gingen eine endungslose ZIP-Datei und ein Ordner mit Unicode-Namen gemeinsam in einen leeren Finder-Testordner. Beide Prüfsummen entsprachen dem ZIP-Manifest. Die Prüfsumme des Archivs blieb gleich.

Mit demselben Build wurde die eigene 59-Byte-Datei `CrossMove.txt` aus Dropbox Online in einen anderen leeren Finder-Testordner gezogen. Finder zeigte die Datei, und ihr SHA-256 entsprach dem unabhängig frisch von Dropbox gelesenen Inhalt. Das Dropbox-Original behielt seine ID. Der unabhängige Google-Drive-Lesezugriff bestätigte auch die beim früheren Rückgängig wiederhergestellte Zielversion. Verdeckt liegende Fenster führten vor dem erfolgreichen Versuch zur Verweigerung der Testeingabe. Das bewegte Ziehbild wurde nicht während des Gestenvorgangs aufgezeichnet.

Nachweise im Abnahmeverzeichnis sind `drag-promise-defer-r1755.log`, `native-drag-promise-b68-zip-r1758.json` und `native-drag-promise-b68-cloud-r1759.json`.

Build 68 wurde nach der Finder-Prüfung installiert und gestartet. Signatur, Notarisierung und FSKit-Erweiterung wurden vor und nach der Installation geprüft. Historie, Warteschlangen und gespeicherter Online-Fensterzustand waren nach dem Start identisch. Die macOS-Boot-ID blieb gleich. Die installierte Erweiterung bestand 25 Prüfungen mit NTFS- und exFAT-Abbildern, einschließlich Namenskonflikten und Wiederaufnahme in beiden Richtungen. Beide Abbilder wurden ausgehängt. Nachweise sind `postinstall-b68-r1760.json` und `installed-ntfs-exfat-b68-r1761.log`.
