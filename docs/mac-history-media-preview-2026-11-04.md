# Medienvorschau in der Mac-Historie

Linux-Referenz: `history_ui.py::HistoryCard.request_preview`, aktuell erneut abgeholter Branch `codex/linux-desktop` bei `4f8a05db4085697646bb1a543f1fc9591d18f62e`.

Die Mac-Historie hatte bisher ausschließlich Textdetails. Die neue Implementierung ergänzt76×54-Punkt-Medienvorschauen in sichtbaren Karten. Sie versucht bei der ersten lokalen Bild-/Videooperation zuerst das Ziel und dann die Quelle. Online-URLs und Cloud-History-Einträge lösen keinen automatischen Providerdownload aus. Quell-/Zielpfade werden nur im Hintergrund auf reguläre, materialisierte Dateien und die vorhandene32MiB-Eingabegrenze geprüft; Symlinks, Verzeichnisse, FIFOs und dataless Platzhalter werden abgelehnt.

Die vorhandene50-Karten-Paginierung, Uhrzeit, Details und Undo bleiben erhalten. Nur sichtbare Karten fragen QuickLook an; Ausblenden, Wegscrollen und Neuaufbau brechen ausstehende Anfragen ab. Veraltete Antworten können durch Generationskennungen keine andere Karte überschreiben. Langsame NAS-Metadaten laufen auf maximal zwei Hintergrundarbeitern.

r668 Bild-/Vorschau-Suite endet mit Exit0, einschließlich neuer echter eigener Dateifixtures für Ziel-/Quellreihenfolge, Online-URL-Ausschluss, fehlende Datei, Verzeichnis, Symlink, FIFO und32MiB-Grenze. Dies bestätigt Eingabepolitik und übrige Decoderregressionen. Der native Buildr669 und die sichtbare History-/Scroll-/Fallback-Abnahme sind gesondert zu prüfen; TRASH-08 bleibt bis dahin partial. Keine neue Produktionsinstallation aus einem reinen Quelltest ableiten.

Der finale Mac-Catalyst-Build r671 endet mit Exit0, anschließend besteht die bestehende isolierte QA-Signierung r672 einschließlich tiefer strenger Prüfung. QA57 wurde vorbereitet, aber noch nicht gestartet: Derselbe echte5GiB-NAS-Auftrag läuft weiterhin in QA56. Dies ist bewusst kein sichtbarer History-Vorschau-Pass.

Als native Vorbedingung wurde in der laufenden QA56 ein eigens erzeugtes421-Byte-PNG (blau/gold,152×108Pixel) mit F5 über den normalen Kopierweg übertragen: Auftrag E66A6B35-8CC1-4BEA-AADC-92ABF016240D,421/421Bytes,1/1Dateien. Quelle und Ziel sind unabhängig SHA-identisch, History34 von35 zeigt Zeitpunkt und aktiviertes Undo. Dies ist ein wirklicher lokaler Kopier-/History-Pass in QA56, weiterhin kein Vorschau-Pass der erst vorbereiteten QA57. Der zugehörige neue native Vorschaulauf darf erst mit klarer Trennung vom noch laufenden NAS-Auftrag gestartet werden.


## Native Abnahme am5. November

QA59 wurde mit exakt demselben privaten Testprofil normal gestartet. Frische eigene, unabhängige Umbenennungs- und Verschiebevorgänge ergänzten die zuvor tatsächlich kopierte eigene PNG-Datei. Die Karten zeigten passende Aktionen, verschiedene Quell-/Zielpfade, genaue Uhrzeiten, Details und jeweils ihren eigenen Undo-Button. Beim Scrollen erschien sichtbar das passende blau/goldene Schachbrett als echte76×54-Punkt-Vorschau. Der Detaildialog enthielt genau Zeit und Pfade des Bildvorgangs.

Gezieltes Undo entfernte nur diese Bildkopie und ihren lokalen History-Eintrag; die unabhängigen Umbenennungs-/Verschiebedateien blieben bytegenau erhalten. Die Entfernung erfolgreicher lokaler Undo-Einträge entspricht dem Linux-Referenzverhalten und ist kein verlorener Eintrag.

Eine frische zweite Bildkopie wurde vor dem Öffnen der Historie vorübergehend außerhalb der App in einen ausschließlich eigenen Stash verschoben. Bei tatsächlich fehlendem Ziel lud die neue Karte die Vorschau von der unveränderten Quelle. Nach normalem Beenden und kaltem Wiederöffnen waren deutsche Sprache,37 History-Einträge, Originalzeit und passende Quellenvorschau erhalten. Undo bei fehlendem Ziel wurde mit verständlicher deutscher Warnung verweigert. Nach exakter Wiederherstellung desselben Testziels gelang der ausdrückliche Undo-Versuch; Quelle und unabhängige Vorgänge blieben korrekt. History zeigte danach36 Einträge.

Eine CUA-Beobachtung meldete nach diesem bereits ausgeführten Undo vorübergehend noWindowsAvailable. Der Prozess lief unverändert weiter, unabhängige Dateiwerte und der nächste erfolgreiche Abruf desselben Handles bestätigten den Erfolg. Weitere Beobachtungs-Timeouts während des folgenden Ordnerwechsels wurden mit Screenshot und erneuter Erfassung desselben laufenden Fensters aufgelöst. Ein einsekündiger Sample zeigte die Hauptschleife im normalen Event-Warten; kein Absturz, kein App-Zwangsneustart und kein ungesicherter zweiter Undo-Versuch wurde daraus abgeleitet.

Diese Schritte schließen den ursprünglichen Fall TRASH-08 für frische gemischte lokale Vorgänge, Bildvorschau, Warnung, Details und korrekt zugeordnetes Undo ab. Große History-Leistungsmessung und weitere Provider-/Medienfälle bleiben eigene Abnahmefälle. Evidenz: history-native-fixture-r675.json, history-native-mixed-r695.json, history-fallback-fixture-r696.json und die tatsächlich beobachteten CUA-Bilder. Kein Produktions-Build wurde dafür ersetzt.
