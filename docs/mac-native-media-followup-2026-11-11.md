# Native Vorschaulimits und Wiederholung

Signierte QA170, eigene neue UUID-Fixture, keine Kontoneuanmeldung und keine Änderung der installierten Version32. Eine eigene lokale SVG mit 128 MiB + 1 Byte wird in der tatsächlichen Vorschau mit dem 128-MiB-Limit abgewiesen. Während der Fehleransicht wird ausschließlich diese Testdatei durch eine kleine eigene gültige SVG ersetzt. „Try Again“ entfernt Fehler und Ladeanzeige; die native Bildschirmansicht zeigt das erwartete blaue Rechteck. Unabhängig sind die gültigen SVG-Bytes danach exakt erhalten.

Mit dem vorhandenen kontrollierten Online-Transport derselben Test-App werden `Huge.png` und `Huge.mp4` in der Dateiliste ausgewählt und mit dem tatsächlichen Vorschau-Button geöffnet. Die Oberfläche nennt korrekt 128 MiB beziehungsweise 2048 MiB, behält die Dateiliste und startet keinen Download. Der Transport legt bei jedem Downloadaufruf zwingend `PreviewAnyDownload.txt` an; diese Datei existiert nach beiden nativen Aktionen nicht. Das rechte Ziel und die übrigen eigenen Dateien sind unverändert, keine mutierende History wurde erzeugt.

Dies schließt zusätzliche native Szenarien aus dem bei r1300 nicht gestarteten 43-Methoden-Testlauf ab. Es ist keine vollständige Abnahme aller Methoden, echten Anbieter, Dateiformate, Zeitlimits oder Originalfälle. Produktionscode unverändert; kein neuer Installationsbedarf durch diesen Prüfbericht.

Evidenz unter `ntfs/NTFS3G/.build-native/acceptance-20261030`: `native-media-fixture-r1302.json`, `native-media-result-r1302.json` und das Computersteuerungsprotokoll einschließlich tatsächlicher SVG-Bildschirmansicht.
