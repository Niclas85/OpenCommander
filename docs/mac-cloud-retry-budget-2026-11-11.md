# Begrenzte Wiederholungen bei Cloud-Ordnern auf macOS

Der Linux-Referenzstand `4f8a05db4085697646bb1a543f1fc9591d18f62e` erlaubt je Ordnerabruf bis zu drei automatische Wiederholungen nach 10, 20 und 30 Sekunden. Die macOS-Ansicht konnte nach jedem vorübergehenden Fehler eine weitere automatische Wiederholung einplanen, solange der Ordner geöffnet blieb.

Die macOS-Ansicht begrenzt jetzt automatische Versuche pro Abruf und wartet mindestens so lange, wie der Anbieter es verlangt. Eine manuelle Aktualisierung beginnt eine neue Serie. Alte Timer sind an den jeweiligen Abruf gebunden und eine automatische Wiederholung lässt den gewählten Dateibereich aktiv. Bei einer längeren Anbieterwartezeit als einem Tag erfolgt die nächste Aktualisierung manuell. Die Ansicht zeigt den geplanten Wiederholungsversuch zusammen mit der Fehler- oder Cache-Meldung an.

Die vollständige OneDrive-Testsuite lief mit 96 erfolgreichen Prüfschritten durch. Ein anschließender gezielter Test verwendet simulierte Graph-Antworten und eine steuerbare monotone Uhr. Bei HTTP 503 mit `Retry-After: 47` liefert der Client die gekennzeichnete letzte Liste und sendet je erlaubtem Versuch eine Anfrage. Die vierte fehlgeschlagene Abfrage plant keine weitere Wiederholung. Eine manuelle Aktualisierung nach der Anbietersperre liefert die neue Liste. Nachweise sind `onedrive-retry-budget-r1406.log` und `onedrive-repeated-http503-r1408.log` im Verzeichnis `ntfs/NTFS3G/.build-native/acceptance-20261030`. Die übrigen Anbieter- und Kontofälle der ursprünglichen Abnahme bleiben offen.

## Installation und NTFS-Prüfung

Build 41 wurde mit Developer ID signiert, von Apple notarisiert und mit dem schreibfähigen NTFS-Modul in `/Applications/OpenCommander.app` installiert. Der installierte Build öffnete den vorherigen OneDrive-Ordner mit vier Einträgen ohne neue Anmeldung. Historie und Warteschlangen blieben inhaltlich identisch. Die NTFS-Prüfung auf einem separaten Abbild ergab 26 erfolgreiche Prüfschritte, darunter Schreiben, erneutes Einbinden, Wiederaufnahme und Rückgängig. Das Abbild wurde ausgeworfen und erst nach Prüfsummenvergleich archiviert. Nachweise sind `install-b41-r1410.json`, `installed-startup-b41-r1411.json` und `installed-ntfs-b41-r1411.json`.

Zwei ältere eigene Build-Verzeichnisse und zwei abgeschlossene eigene NTFS-Testabbilder wurden nach Archiv- und Prüfsummenprüfung entfernt. Es waren anschließend rund 224 MiB verfügbar. Der vollständige D2-Lauf benötigt 17,5 GiB für Testdaten, und es wurde kein physischer externer Datenträger erkannt. D2 und die physische NTFS-Prüfung blieben offen. WebDAV war ausgenommen und der Mac wurde nicht neu gestartet.


## Abnahme in der Mac-Oberfläche

Die separate Mac-Test-App Build 181 verwendete dieselben beiden Quellstände für Dateiansicht und Wiederholung wie der installierte Build 41. Sie nutzte einen isolierten HTTP-Adapter mit fiktiven Anmeldedaten. Der erste Build scheiterte an fehlendem Speicher. Nach Entfernen des eigenen Compiler-Caches gelang der Build. Eine zunächst falsch benannte Testumgebung wurde von der Schutzprüfung abgelehnt. Der erfolgreiche Lauf nutzte das vorgesehene private UUID-Verzeichnis.

Der Ordner zeigte bei HTTP 503 die zuletzt geladene Testdatei mit Zeitstempel und angekündigter Wartezeit. Der Adapter registrierte den ersten Fehler und genau drei weitere Abfragen im Abstand von 47,173, 49,352 und 49,354 Sekunden. Danach blieb die Liste sichtbar, der Hinweis auf einen weiteren Versuch verschwand und es folgte innerhalb von 49 Sekunden keine weitere Abfrage. Nach Entfernen der Teststörung lieferte eine manuelle Aktualisierung eine aktuelle Liste ohne Cache-Warnung.

Im zweiten Durchgang wurde während der angekündigten Wartezeit der lokale Ordner geöffnet. Die Anzahl der Testanfragen blieb über weitere 50,372 Sekunden bei sieben. Der lokale Ordner und seine Testdatei blieben unverändert. Die Test-App wurde beendet, die installierte App lief weiter. Nachweise sind `native-graph-retry-r1415.log`, `native-graph-source-r1415.json`, `native-graph-requests-r1416.jsonl` und `native-graph-navigation-r1416.json`. CLOUD-06 bleibt wegen der ausstehenden Anbieter- und Kontomatrix teilweise geprüft.

## Google-Drive-Adapter in der Mac-Oberfläche

Die separate Test-App Build 181 verwendete den Google-Drive-Client mit einem vollständig simulierten Listentransport. Der Adapter lieferte einen künstlichen Kontingentfehler mit verkürzter Anbieterwartezeit. Die Oberfläche behielt die letzte Liste mit Zeitstempel und kündigte die Wiederholung an. Auf den ersten Fehler folgten genau drei Anfragen nach 10,564, 20,900 und 31,233 Sekunden. Danach blieb die Anzahl für mindestens 32,064 Sekunden unverändert. Die manuelle Aktualisierung nach Entfernen der Störung lieferte eine aktuelle Liste. Ein zweiter Fehler mit Wechsel zum lokalen Ordner löste während 12,013 Sekunden keine weitere Anfrage aus.

Nach erneutem Öffnen des Testordners simulierte der Adapter eine abgelaufene Anmeldung. Die Ansicht entfernte die zuvor sichtbaren Einträge, zeigte eine Anmeldemeldung mit Wiederherstellungsoption und startete innerhalb von 12,037 Sekunden keine zusätzliche Anfrage. Die manuelle Wiederholung nach Freigabe des Adapters lud eine frische Liste. Die lokale Testdatei blieb unverändert. Es wurde kein echter Kontozugang widerrufen oder neu eingerichtet. Die Nachweise sind `native-drive-limit-r1417.json`, `native-drive-navigation-r1418.json` und `native-drive-expired-r1419.json`. Die Fälle CLOUD-05 und CLOUD-06 bleiben für die vollständige Anbieter- und Kontomatrix teilweise geprüft.

## Anbieterwartezeit bei Dropbox

Die allgemeine Wiederholungslogik kürzte eine numerische Anbietervorgabe oberhalb von 300 Sekunden. Bei einem kalten Listenabruf konnte sie eine kurze ausdrückliche Wartezeit außerdem mit dem allgemeinen Fehler-Standard verwechseln. Der Client bewahrt die vollständige Wartezeit unabhängig von der Lebensdauer der letzten Liste. Mit ausdrücklicher Vorgabe verwendet er keine internen Schnellversuche. Der Metadatenadapter übernimmt numerische Wartezeiten sowohl bei HTTP 429 als auch bei vorübergehenden Serverfehlern wie HTTP 503.

Lauf r1542 verwendete kontrollierte HTTP-Antworten und eine steuerbare Uhr. Der Dropbox-Metadatenadapter meldete die 600 Sekunden bei HTTP 429 und 503 vollständig zurück. Der Browser-Client zeigte die noch gültige letzte Liste mit Wartehinweis. Nach 301 Sekunden war die Liste abgelaufen, eine manuelle Aktualisierung löste aber bis zum Ende der 600 Sekunden keine weitere Anbieteranfrage aus. Ein separater kalter Abruf mit einer ausdrücklichen Vorgabe von sieben Sekunden prüfte die minimale Wartezeit von zehn Sekunden. Danach konnten beide Abrufe erfolgreich fortgesetzt werden.

Die Prüfläufe `cloud-storage-retry-r1542.log`, `cloud-peer-retry-r1542.log` und `cloud-runtime-retry-r1542.log` endeten erfolgreich. Es gab keine echten Dropbox-Kontoanfragen. Der Anbieter- und Oberflächentest bleibt in CLOUD-06 offen. Die Änderung entstand nach dem notarisierten Build 48.
