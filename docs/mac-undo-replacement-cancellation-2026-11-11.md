# Rückgängig nach Abbruch beim lokalen Ersetzen

Der macOS-Historientest verwendet zwei isolierte APFS-Testordner mit unterschiedlichen 3-MiB-Inhalten für Quelle und früheres Ziel. In beiden Fällen wurde eine echte Historienquittung für die Kopie mit Ersetzen gespeichert. Der Test unterbrach Rückgängig an zwei Stellen.

- Nach der Sicherung des neueren Zielinhalts und vor Veröffentlichung des wiederhergestellten Originals. Der Zielpfad blieb zunächst frei. Ein nachträglich dort angelegter Testinhalt führte beim erneuten Rückgängig zu einem Konflikt und blieb bytegenau erhalten. Nach Entfernung dieses eigenen Konfliktfixtures konnte Rückgängig sicher fortgesetzt werden.
- Nach Veröffentlichung des Originals und vor Abschluss der Inhaltsprüfung. Der ursprüngliche Inhalt war sichtbar, während der Vorgang in der Historie weiterhin als abgebrochen und unvollständig gespeichert blieb. Das erneute Öffnen des Historien-Speichers und der Wiederholungsversuch bestätigten den vorhandenen Inhalt und schlossen den Vorgang ab.

Ein separater Lesezugriff bestätigte anschließend SHA-256 und Größe aller vier Dateien je Variante. Quelle und gesicherter neuerer Zielinhalt enthielten exakt die neuen Bytes. Wiederhergestelltes Ziel und Sicherung enthielten exakt die ursprünglichen Bytes. Die sichtbaren abgeschlossenen Rückgängig-Einträge waren entfernt. Die ursprünglichen Kopierquittungen blieben gespeichert und erzeugten beim Wiederabspielen keinen zweiten Historieneintrag.

Der Historien-Testlauf endete mit Status 0 und 28 bestandenen Gruppen. Er prüft die produktive Rückgängig- und Historienlogik mit einem gezielten Abbruch und erneutem Öffnen des gespeicherten Zustands. Der sichtbare Abbruch über die macOS-Oberfläche, ein Neustart der App in diesem Ablauf sowie die übrigen Provider- und Lastvarianten bleiben offen. Der Test erforderte keine Änderung an der App oder Neuinstallation.

Nachweise unter `ntfs/NTFS3G/.build-native/acceptance-20261030` in `history-undo-partial-r1373.log` und `history-undo-partial-readback-r1373.json`.
