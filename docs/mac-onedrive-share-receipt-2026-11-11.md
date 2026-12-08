# Freigabelinks in der Mac-Version

Der direkte OneDrive-Client prüfte bisher in der Freigabeantwort lediglich, ob die Adresse HTTPS verwendet. Er konnte dadurch eine fremde Adresse oder einen Link mit anderen Rechten als die angeforderte Freigabe anzeigen.

OpenCommander prüft jetzt auch den Anbieter der Adresse und die Antwortfelder für einen öffentlichen Leselink. Der direkte OneDrive-Zugriff akzeptiert dieselben Anbieteradressen wie die konfigurierte Cloud-Verbindung. Eine Antwort mit Passwortschutz passt nicht zur angebotenen Freigabe ohne Anmeldung. Bei ungültiger Antwort weist die App darauf hin, dass beim Anbieter bereits ein Link existieren kann. Sie wiederholt den Schreibaufruf dabei nicht. Vor dem Schreibaufruf muss zudem weiterhin dieselbe OneDrive-Sitzung wie bei der Prüfung des ausgewählten Objekts aktiv sein.

Die Microsoft-Graph-Dokumentation beschreibt die Rückgabe vorhandener Links und die Felder `type`, `scope` und `webUrl` für diese Freigaben. [Microsoft Graph: Freigabelink erstellen](https://learn.microsoft.com/en-us/graph/api/driveitem-createlink?view=graph-rest-1.0)

Die kontrollierten Antworten deckten einen neuen OneDrive-Link und einen vorhandenen SharePoint-Link ab. Zehn unzulässige Antworten wurden verworfen, darunter fremde HTTPS-Adressen, falsche Rechte, falscher Geltungsbereich, Passwortschutz und ungültiges JSON. Je bestätigter Aktion gab es genau einen Schreibaufruf. Wurzel, Verknüpfung und ein inzwischen geändertes Objekt führten zu keinem Schreibaufruf. Die vollständigen lokalen Suiten meldeten 97 erfolgreiche OneDrive-Prüfschritte und 100 erfolgreiche Prüfschritte des Cloud-Clients. Nachweise sind `share-receipt-onedrive-r1430.log` und `share-receipt-cloud-client-r1430.log`.

Die Freigaben wurden mit simulierten Antworten geprüft. Die anonyme Browser-Prüfung eines tatsächlichen Testlinks sowie die vollständige Anbieter- und Kontomatrix der Fälle CLOUD-09 und CLOUD-10 bleiben offen.

Build 43 wurde mit schreibfähigem NTFS-Modul signiert, von Apple notarisiert und installiert. Beim Start öffnete OneDrive den bisherigen Ordner ohne neue Anmeldung. Die Historie und die gespeicherten Aufträge waren inhaltlich unverändert. Das separate NTFS-Abbild bestand 26 Prüfschritte einschließlich Schreiben, erneutes Einbinden, Wiederaufnahme und Rückgängig. Der Mac wurde nicht neu gestartet. Nachweise sind `install-b43-r1433.json`, `installed-startup-b43-r1434.json` und `installed-ntfs-b43-r1434.json`.


## Kontowechsel während einer Freigabe

Beim Abruf des Microsoft-Gerätecodes konnte eine parallele OneDrive-Ansicht noch eine Dateiabfrage mit dem vorherigen Konto starten. Der Schutz beginnt jetzt mit dem Gerätecode-Abruf. Bei einem Fehler oder Abbruch in diesem Schritt wird die bestehende Anmeldung wieder nutzbar. Ein erfolgreich abgeschlossener Wechsel entwertet den benutzten Gerätecode und lässt die parallel geöffneten Ansichten erst mit der neuen Anmeldung wieder auf Dateien zugreifen.

Der Regressionstest verwendet zwei Clients mit gemeinsamem Anmeldestatus und simulierte Antworten für zwei Konten. Mit dem per SHA-256 identifizierten Build-43-Quellstand erreichte eine Dateiabfrage den alten Account während der Gerätecode-Anfrage. Mit der Korrektur waren es null Abfragen und null Freigabeaufrufe in diesem Zeitfenster. Der Test bestätigte zusätzlich die Ablehnung des verbrauchten Codes und der alten Auswahl, eine ausdrücklich ausgelöste Freigabe der neuen Auswahl sowie die erneute Nutzbarkeit der aktuellen Anmeldung nach einem fehlgeschlagenen Gerätecode-Abruf. Die vollständige OneDrive-Suite bestand 98 Prüfschritte. Nachweise sind `onedrive-share-account-baseline-r1435.log` und `onedrive-share-account-change-r1435.log`. Der Kontowechsel verwendete simulierte Daten.

Build 44 wurde von Apple notarisiert und mit NTFS-Schreibunterstützung installiert. Beim Start öffnete sich der bisherige OneDrive-Ordner ohne erneute Anmeldung. Die Historie und die gespeicherten Aufträge blieben inhaltlich gleich. Das separate NTFS-Abbild bestand erneut 26 Prüfschritte und wurde nach dem Auswerfen archiviert. Auch zwei eigene ältere Build-Verzeichnisse wurden nach Prüfsummenvergleich archiviert, was rund 134 MiB freigab. Ein physischer externer Datenträger stand weiterhin nicht zur Verfügung. Der Mac wurde nicht neu gestartet. Nachweise sind `install-b44-r1438.json`, `installed-startup-b44-r1439.json` und `installed-ntfs-b44-r1439.json`.

## Kontobindung bis zum Freigabeaufruf

Bei Freigaben über den Cloud-Adapter liegt zwischen der letzten Kontoprüfung und dem Start des nativen Befehls ein asynchroner Übergang. Der Client übergibt jetzt die zuvor geprüfte Konfigurationsidentität. Der native Adapter vergleicht sie mit der Identität seiner privaten Konfigurationskopie und prüft den Originalstand erneut. Bei einer Abweichung wird kein Freigabebefehl vorbereitet. Die Identität wird nicht an rclone weitergereicht.

Eine eigene Dropbox-Konfiguration wurde während einer bestehenden Lease geändert und anschließend ausdrücklich neu gebunden. Die Prüfungen verweigerten eine fehlende Identität, die zwischenzeitlich geänderte Konfiguration und die alte Identität nach dem Kontowechsel. Nur die neu bestätigte Identität erlaubte die Vorbereitung des Befehls. Die Metadaten- und Cloud-Client-Suiten meldeten 48 beziehungsweise 100 erfolgreiche Prüfungen. Nachweise: `cloud-sharing-rebind-r1561.log` und `cloud-client-sharing-rebind-r1560.log`.

Die Fälle verwendeten isolierte Konfigurationen und kontrollierte Antworten. Es wurde keine echte Freigabe erstellt. Die abgemeldete Browserprüfung und die Wiederentfernung einer Testfreigabe bleiben in CLOUD-09 und CLOUD-10 offen. Die Korrektur entstand nach Build 49.

### Konto beim Öffnen des Dialogs

OpenCommander ermittelt die Kontobindung vor dem Öffnen des Freigabedialogs. Nach „Erstellen“ vergleichen der direkte OneDrive-Client und der Cloud-Adapter sie erneut. Stimmen die Konten nicht überein, wird die Freigabe abgewiesen. Die Prüfung vor dem Dialog ist lesend.

Im simulierten OneDrive-Kontowechsel verwendete der Test nach der Anmeldung absichtlich gültige Metadaten des aktuellen Kontos zusammen mit der Bestätigung des früheren Kontos. Es gab keinen Freigabe-POST. Die neue ausdrückliche Bestätigung erzeugte genau einen POST. Der Cloud-Client-Test verweigerte ebenfalls die alte Bestätigung vor dem Dateiaufruf. Beide Suiten bestanden. Nachweise: `onedrive-share-confirmed-account-r1562.log` und `cloud-share-confirmed-account-r1562.log`. Die echte Browserprüfung und der Widerruf einer Testfreigabe bleiben offen.

### Build 50

Der Mac-Catalyst-Release mit den Freigabe- und Drag-and-drop-Änderungen wurde mit Developer ID signiert und von Apple notarisiert. Die Paketprüfung bestätigte Gatekeeper, das angeheftete Ticket, beide Verteilungsprofile und das schreibfähige FSKit-NTFS-Modul. Der signierte Build startete in einem eigenen Testprofil und initialisierte seine Historie. Der Mac war für die sichtbare Dialog- und Finder-Prüfung gesperrt. Build 45 blieb installiert. Nachweise: `production-b50-r1563.log`, `distribution-b50-r1564.log` und `signed-b50-startup-r1565.json`.

### Ungültige Antwort und Abbruch in Build 60

Nach einer bestätigten Google-Drive- oder Dropbox-Aktion mit ungültiger Link-Antwort weist OpenCommander jetzt darauf hin, dass eine Freigabe bereits aktiv sein kann. Bei einem frühen Abbruch sendet der Client keinen Freigabeaufruf. Bei einem späten Abbruch verwirft er den Link und wiederholt die Aktion nicht. Das OneDrive-Kontextmenü bietet die Freigabe nur an, wenn die tatsächliche Auswahl genau der angeklickten Datei oder dem Ordner entspricht.

Fünf Prüfungen mit kontrollierten Anbieterantworten und 98 OneDrive-Prüfungen bestanden. Der Quellstand ist im installierten Build 60 enthalten. Die Prüfungen erzeugten keine echte Freigabe. Die vollständige sichtbare Menü- und Browserprüfung einschließlich Widerruf bleibt offen. Nachweise sind `cloud-share-receipt-baseline-r1680.log`, `cloud-share-all-receipts-r1683.log`, `onedrive-share-regression-r1682.log` und `postinstall-b60-r1694.json`.


## Echter Google-Drive-Test mit Build 86

OpenCommander bot die Freigabe für genau eine eigene synthetische Datei an. Das Öffnen des Menüs und der Abbruch der Bestätigung liessen die vollständige Berechtigungsliste beim Anbieter unverändert. Das Kontextmenü der Mehrfachauswahl und das Menü am Wurzelknoten boten keine Freigabe an. Der Bestätigungsdialog erklärte das Leserecht und die mögliche Wirkung eines späten Abbruchs.

Nach der ausdrücklichen Bestätigung zeigte OpenCommander einen Google-Drive-Link. Die Dateivorschau im Browser zeigte den erwarteten Inhalt bei bestehender Anmeldung. Ein separater HTTP-Abruf ohne Konto, Cookies oder Authorization-Header lieferte exakt dieselben Bytes. Der Anbieter meldete genau eine zusätzliche, nicht auffindbare anonyme Leseberechtigung. Nach Widerruf dieser Testberechtigung war die ursprüngliche Berechtigungsliste wiederhergestellt, und der anonyme Abruf erhielt den Dateiinhalt nicht mehr. Die lokale Kopie der Testkonfiguration wurde entfernt.

Nachweis ist `native-drive-share-summary-r1838.json`. Die vollständige Dropbox- und OneDrive-Freigabematrix, die Prüfung in einer abgemeldeten grafischen Browser-Sitzung und der native Symlink-Fall bleiben offen.
