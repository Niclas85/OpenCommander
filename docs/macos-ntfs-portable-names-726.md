# macOS 726 – Ordnerkopien von APFS auf NTFS

## Fehler aus dem Kopierprotokoll

Build 725 meldete beim Vorbereiten einer Ordnerkopie auf ein beschreibbares NTFS-Laufwerk `OpenCommander.NASExclusiveCopy` mit Code 5. Der Code steht für nicht unterstützte Einträge oder Metadaten. Das Protokoll enthält keinen einzelnen Fehlerpfad. Die angezeigten Bytes stammen aus dem frühen Schreibvorgang und belegen keine abgeschlossene Kopie.

## Kompatible Namen am Ziel

Bei neuen einfachen Ordnerkopien von APFS auf OpenCommander-NTFS werden reservierte Zeichen im Zielnamen als Prozentcode dargestellt. Diese Regel gilt für Einträge im Ordner. Die Quelle bleibt unverändert. Für Verschieben, Ersetzen oder bereits vorhandene Wiederaufnahmejournale wird keine solche Umbenennung vorgenommen.

| Quelle | NTFS-Kopie |
| --- | --- |
| `._Bild` | `%2E_Bild` |
| `a?` | `a%3F` |
| `a%3F` | `a%253F` |
| `Text"` | `Text%22` |
| `Ende.` | `Ende%2E` |

macOS reserviert auf NTFS die Namen mit dem Präfix `._` für Begleitdateien. Die Kopie einer vorhandenen APFS-Begleitdatei bleibt als eigene Datei mit ihrem ursprünglichen Inhalt erhalten. Beim Zurückkopieren wird der Prozentcode im Namen nicht automatisch entfernt. Die Kopierlogik speichert das Attribut „versteckt“ bei diesem Treiber als zusätzliche Dateiinformation. Andere Programme können solche Dateien sichtbar anzeigen.

## Nachstellen

- Auf APFS einen Ordner mit Fragezeichen und abschliessendem Leerzeichen anlegen. Die oben gezeigten Dateinamen zusammen mit der Basisdatei in diesem Ordner anlegen. Jede Datei erhält ein eigenes Byte-Muster. Die Begleitdatei als versteckt markieren.
- Den übergeordneten Ordner auf ein leeres NTFS-Testabbild kopieren. Pausieren und fortsetzen. Alle Zielnamen und Nutzbytes sowie die unveränderte Quelle prüfen.
- Die kodierte Begleitdatei über OpenCommander auf APFS zurückkopieren und Inhalt sowie verstecktes Attribut prüfen.
- Unter Windows und Linux für den Vergleich eine Quelle mit den entsprechenden Namensmöglichkeiten verwenden. Auch bei Namenskonflikten darf keine bestehende Datei überschrieben werden.

## Prüfung am 25. Dezember 2026

- Der reine Namensabgleich aller 4’359 Einträge des gemeldeten Quellordners ergab 70 anzupassende Namen, darunter 64 Begleitdateien. Keine verbliebenen ungültigen Namen oder Kollisionen im Abgleich. Nutzdaten des Ordners wurden nicht auf das fast volle USB-Laufwerk kopiert.
- Die erste Namenskorrektur allein reichte nicht aus. Das Attribut `UF_HIDDEN` reproduzierte Code 5 auf einem frischen NTFS-Abbild. Mit der zusätzlichen Speicherung des Attributs bestand auch der Rückweg nach APFS inklusive Bytevergleich.
- Mit dem korrigierten Kopiercode und dem installierten FSKit-Modul 725 bestanden die Testläufe `sh tests/run-ntfs-transfer-tests.sh --fskit-publication`, `sh tests/run-ntfs-transfer-tests.sh --fskit-resume` und `sh tests/run-transfer-queue-tests.sh` mit 35, 9 und 86 PASS-Meldungen. Die Zahlen zählen auch wiederholte Treiberprüfungen.
- Build 726 wurde mit Developer ID signiert, von Apple notarisiert, vor und nach der Installation geprüft und unter Programme gestartet. Das physische Laufwerk blieb mit dem vorhandenen Treiber eingebunden. Der alte Auftrag blieb unverändert im Fehlerzustand, kein sichtbarer Zielordner wurde angelegt. Kein vollständiger Kopiertest mit den Originaldaten.

## Nachtest am physischen NTFS-Datenträger am 25. Dezember 2026

- Der erneute F5-Auftrag in der installierten App 726 stoppte bei 208 Dateien mit NASExclusiveCopy 7. Bei einer leeren Datei fehlte nach Veröffentlichung über den privaten Hardlink die Eigentumsmarkierung. Die geprüfte Teilkopie wurde separat auf demselben Volume aufbewahrt.
- Mit dem separat kompilierten OpenCommander-Kopiermodul und exklusiver Zielerstellung wurden 4’196 Dateien in 163 Unterordnern vollständig geschrieben. Die erste Attributprüfung meldete Code 5. Das System hatte ein zusätzliches Herkunftsattribut am Ziel angelegt. Der korrigierte Kopierweg speichert das tatsächlich beobachtete zusätzliche Attribut für die weitere Prüfung. Bereits vorhandene Quellattribute werden weiterhin verglichen.
- Fortsetzung desselben Modulauftrags bis zum Status completed. Zwei unabhängige SHA-256-Vergleiche vor und nach Abschluss der Attributprüfung ergaben jeweils 4’196 identische Dateien mit 1’950’161’326 Bytes, 163 Unterordner, keine fehlenden Einträge und keine unerwarteten Zusätze ausser den macOS-Metadatendateien.
- Die F5-Fehlermeldung blieb in der App bestehen. Die nachträglichen Änderungen wurden für diesen Kopiervorgang separat kompiliert und noch nicht installiert. Die Testsequenz für verkettetes Rückgängigmachen auf einem separaten Testabbild meldete changedTarget bzw. changedSource. Eine Release-Abnahme steht aus.
