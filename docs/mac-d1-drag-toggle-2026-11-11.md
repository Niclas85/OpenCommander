# Ziehen mit Kopieren- und Verschieben-Schalter

Für FILE-03 wurde im signierten Testbuild 174 ein eigener D1-Testordner mit Unicode-Namen, versteckter Datei, langem Namen, Link, leeren und befüllten Ordnern und unterschiedlich großen Dateien vorbereitet. Zwei separate Zielordner waren leer. Für das dritte Ziel war Schreibzugriff durch die Berechtigungen `0555` verweigert. Das Vorabmanifest enthält Dateigrößen, SHA-256-Werte, Ordner und Linkziele.

Mit „Kopieren“ legte ein echter Ziehvorgang `00 Kopieren Grüße.txt` im ersten Ziel ab und erhielt die Quelle. Mit „Verschieben“ legte ein eigener Ziehvorgang `01 Verschieben 日本語.txt` im zweiten Ziel ab und entfernte den bisherigen Quellnamen. Beide Aufträge erreichten direkt nach dem Loslassen den Abschluss. Der Vergleich aller öffentlichen Pfade und Hashes ergab genau diese Änderungen. Der Versuch auf das schreibgeschützte Ziel und ein per Escape abgebrochener Ziehvorgang erzeugten keinen zusätzlichen Auftrag und keine weitere Zieldatei.

Das während des gehaltenen Ziehens erfasste Fensterbild zeigt die abgehobene, ausgegraute Quellzeile und die blaue Zielumrandung. Das mit dem Zeiger bewegte Objekt erscheint im Fensterbild nicht. Seine Darstellung ist daher weiterhin nicht visuell abgenommen. Der erste Kopierversuch wurde vom Testtreiber wegen Überdeckung durch Chrome vor jeder Mausaktion verweigert. Nach dem Aktivieren des Testfensters gelang die Kopie.

Zwei native Rücknahmen stellten das gesamte öffentliche Vorabmanifest wieder her. Die Historie war anschließend leer und der Testprozess wurde regulär beendet. Der erste Vergleich nach der Rücknahme zählte die privaten Rücknahmekopien mit. Die abschließende Prüfung validierte für beide genau das gespeicherte Objekt und seinen SHA-256, bevor sie die öffentlichen Pfade verglich. Die Rücknahmekopien wurden aufbewahrt.

Die Nachweise stehen in `native-d1-drag-fixture-r1361.json`, `native-d1-drag-result-r1365.json`, den Treiberprotokollen r1362–r1365 und der Fensteraufnahme im Steuerungsprotokoll. Die Dateien liegen unter `ntfs/NTFS3G/.build-native/acceptance-20261030`. FILE-03 bleibt wegen des ausstehenden Nachweises des bewegten Ziehobjekts teilweise geprüft. Der Produktionscode wurde in dieser Runde nicht geändert. Build 37 ist installiert.

## Vollständige FILE-03-Abnahme mit Build 92

Die signierte Test-App mit demselben Programmstand wie die installierte Version erhielt eine neue Kopie des D1-Datensatzes. Die Ausgangsliste umfasste 44 öffentliche Pfade einschliesslich der leeren Ziele, des schreibgeschützten Ziels und des symbolischen Links. Beim Kopieren blieb die Quelle erhalten. Beim Verschieben verschwand der bisherige Quellname. Beide Aufträge schlossen nach dem Loslassen ab. Der Vergleich der 45 öffentlichen Pfade und Prüfsummen bestätigte ausschliesslich die vorgesehenen Änderungen. Das schreibgeschützte Ziel und der mit Escape beendete Ziehvorgang blieben leer und erzeugten keinen Auftrag.

Zwei Aufnahmen desselben Bildschirmausschnitts zeigen das benannte Ziehobjekt beim Verschieben an verschiedenen Positionen und zugleich die blaue Zielumrandung. Beim Kopieren war das benannte Ziehobjekt ebenfalls sichtbar. Nach zwei nativen Rücknahmen entsprachen die öffentlichen Pfade und Inhalte wieder exakt dem Ausgangszustand. Die privaten Rücknahmekopien wurden anhand ihres einzigen Dateinamens und ihrer Prüfsumme geprüft. Damit ist FILE-03 nativ abgenommen.

Ein weiterer Ziehvorgang exportierte die eigene Unicode-Datei in ein separates Finder-Fenster. Von dort kopierte die Wahltaste die Datei in den leeren rechten App-Bereich, während «Verschieben» ausgewählt war. Drei unabhängige Datei-Lesezugriffe lieferten identische Bytes. «Rückgängig» nahm den Import zurück und erhielt Original und Finder-Kopie. Der isolierte App-Prozess wurde beendet. Die macOS-Boot-Sitzung blieb dieselbe.

Nachweise sind `native-d1-b92-summary-r1846.json`, `native-d1-copy-b92-r1846-held-a.png`, `native-d1-move-b92-r1846-held-a.png`, `native-d1-move-b92-r1846-held-b.png` und `native-d1-b92-finder-r1846.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`.
