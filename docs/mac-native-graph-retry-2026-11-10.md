# Native Microsoft-Graph-Wiederholung im isolierten Test

Die separate signierte QA-App Build169 verwendet eine ausschließlich im DEBUG-Build erreichbare URLProtocol-Fixture. Alle Anfragen dieser eigenen Sitzung werden abgefangen; unbekannte Pfade scheitern geschlossen. Die Fixture verwendet ausschließlich fiktive Zugangsdaten im Arbeitsspeicher. Die installierte reguläre Build31-App, reale Konten und laufende Übertragungen werden nicht verändert.

Der erste native Aufruf zeigte Proof.txt. Anschließend lieferte der eigene Testadapter HTTP503 mit Retry-After47. Die native Ansicht behielt Proof.txt und zeigte den tatsächlichen HTTP503-Status mit datiertem Cache-Warnhinweis. Zwei manuelle Aktualisierungen innerhalb der Sperrzeit verursachten keine weitere Graph-Anfrage. Nach Entfernen des eigenen Fehlermarkers lud die Ansicht automatisch nach48,954 Sekunden erneut; Proof.txt war wieder ohne Cache-Warnhinweis sichtbar. Das ist eine eingehaltene Mindestwartezeit, keine Zusage zur Oberflächenlatenz.

In einer zweiten Runde erschien erneut die datierte HTTP503-Warnung. Danach wurde nativ zum ursprünglichen lokalen Ordner zurückgewechselt. Während50,413 Sekunden erfolgte keine zusätzliche Anfrage (vorher/nachher5 insgesamt). Beide lokalen Pfade und die eigene LocalProof.txt blieben erhalten; die separate Test-App wurde anschließend regulär beendet. native-graph-navigation-r1263.json dokumentiert diese abgeschlossene Beobachtung.

Die Fixture ergänzt den noch offenen nativen Nachweis der am6.November korrigierten HTTP503-/Restwartezeit-Behandlung. Echte Microsoft-Drosselung wird nicht provoziert. Die vollständigen ursprünglichen C1-Voraussetzungen je Testdienst werden hiermit nicht als vollständig bestanden erklärt; CLOUD-06 bleibt partial.

Evidenz unter ntfs/NTFS3G/.build-native/acceptance-20261030: build-native-graph-r1261.log, sign-native-graph-r1261.log, native-graph-fixture-source-r1261.json, native-graph-fixture-r1262.json, native-graph-retry-r1262.json und natives Computersteuerungsprotokoll. Die Fixture liegt unter dem ausschließlich eigenen temporären MacUITest-Verzeichnis; ihre Trace enthält nur Pfade, Statuscodes und monotone Zeitpunkte, keine realen Token.
