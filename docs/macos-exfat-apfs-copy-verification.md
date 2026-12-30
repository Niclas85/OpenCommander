# Kopie von exFAT nach APFS bei vollständig übertragenen Dateien

## Befund

Der Auftrag erfasste 13’729 Dateien und 1’513 Ordner. Der SHA-256-Vergleich aller Zieldateien mit dem ursprünglichen Quellinventar bestätigte 689’914’767 Bytes. Vor dem ersten bestätigten Metadatenschritt brach die Prüfung mit OpenCommander.NASExclusiveCopy, Code 5 ab. Das letzte Element in der Liste wird zuerst geprüft. Bei diesem Element stimmten nach Berücksichtigung der lokalen Zusatzattribute auch Zeitstempel und Modus. Die übrigen Einträge warteten noch auf ihre Metadaten.

Der APFS-Datenträger enthielt zusätzlich com.apple.provenance bei allen 15’242 Einträgen und com.apple.macl beim obersten Ordner. Nach Einbezug dieser lokalen Attribute blieb im lesenden Abgleich keine ungeklärte Abweichung der erweiterten Attribute. Das bestätigt den Inhalt, aber noch keinen erfolgreich abgeschlossenen Auftrag.

## Korrektur und Nachtest

1. Von einem exFAT-Testabbild einen neuen Ordner mit Unterordner und Dateien nach APFS kopieren. Nur Testdaten verwenden.
2. Bei einem eigenen, vollständigen Zieleintrag zusätzlich vorhandene lokale Kennzeichnungen vor der Metadatenprüfung erfassen. Sie dürfen weder auf die Quelle übertragen noch am Ziel entfernt werden. Quellattribute, ACL, Zeitstempel und Nutzdaten bleiben prüfpflichtig.
3. Nach einer Pause denselben Auftrag fortsetzen. Gespeicherte Kennzeichnungen nach erneutem Laden genau vergleichen. Geänderte oder fremde Attribute dürfen die Prüfung nicht bestehen. Ein bereits inventarisierter Auftrag beginnt mit der Prüfung.
4. Bei Verschieben und Ersetzen muss weiterhin der strengere bisherige Vergleich greifen.

Automatisierte Tests mit `sh tests/run-exfat-transfer-tests.sh` und `sh tests/run-transfer-queue-tests.sh`. Zusätzlich bestand ein isolierter Durchlauf mit simulierten Attributnamen auf einem exFAT-Testabbild, Pause, Fortsetzung, Inhaltsvergleich und erneutem Laden des Fortschritts. Der ursprüngliche Auftrag wurde durch diese Tests weder fortgesetzt noch beendet.

## Wiederaufnahme bei vollständig gespeicherten Dateien

Beim Wiederholen eines exFAT-Ordnerauftrags mit mehreren Dateien verglich der bisherige Ablauf Quelle und Ziel blockweise und las direkt danach beide Dateien nochmals. Für vollständige, unveränderte Einträge einer neuen Kopie auf APFS reicht der Vergleich mit gleichzeitigem SHA-256-Abgleich der gelesenen Quelldaten. Die Prüfung des geöffneten Quellpfads und die abschliessende unabhängige Prüfung des neu geöffneten Ziels bleiben bestehen. Unvollständige Dateien, Verschieben, Ersetzen und Netzlaufwerke verwenden weiterhin die bisherigen Prüfungen.

Drei zusätzliche Tests pausieren nach dem letzten Dateiblock und vor der Metadatenphase. Die unveränderte Kopie muss wiederaufgenommen werden. Eine geänderte Quelldatei gleicher Länge und eine Zieländerung nach dem Blockvergleich müssen jeweils den Abschluss verhindern. Alle drei Varianten bestanden im exFAT-Testlauf mit insgesamt 52 bestandenen Prüfungen. Eine Zeitersparnis auf dem physischen Laufwerk wurde bisher nicht gemessen.
