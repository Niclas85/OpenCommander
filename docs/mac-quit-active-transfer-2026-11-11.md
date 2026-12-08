# OpenCommander während laufender Übertragungen beenden

In der separat signierten Mac-Test-App auf Basis von Build 174 beendete ⌘Q den Prozess während einer eigenen lokalen Kopie. Der Auftrag blieb als `running` und das Dateijournal als `copying` gespeichert. 7.340.032 Byte des Zwischenstands stimmten mit dem Anfang der Quelle überein. Der endgültige Zielname war noch unveröffentlicht.

Die App fragt jetzt auch beim regulären Beenden dieselbe Pausenroutine ab, die bereits beim Schließen des Hauptfensters verwendet wird. AppKit erhält nach bestätigtem Speichern die Beenden-Anfrage erneut. Der bisherige Catalyst-Delegate entscheidet weiterhin über die reguläre Beendigung. Ein Fehler beim Speichern einer aktiven Warteschlange blockiert die Beendigung über denselben Fehlerpfad wie beim Fensterschließen.

Im nativen Wiederholungstest speicherte ⌘Q Auftrag und Dateijournal als `paused`. Der Zwischenstand enthielt genau 3.145.728 Quellbytes. Ein neuer App-Prozess zeigte dieselbe Auftrags-ID weiterhin pausiert und setzte sie erst nach „Resume“ fort. Quelle und Ziel enthielten danach jeweils 234.881.024 Byte mit demselben SHA-256. Die fertige Datei behielt den Inode des Zwischenstands. Für diese Kopie blieb genau ein bestätigter Historieneintrag erhalten. Anschließendes ⌘Q beendete die Test-App auch im Leerlauf.

Ein weiterer nativer Test nutzte das App-Menü „Quit OpenCommander“ während zweier laufender und eines wartenden Cloud-Auftrags. Alle drei IDs wurden vor dem Prozessende als pausiert gespeichert. Ein neuer Prozess zeigte sie ohne automatische Fortsetzung. Erst „Resume all“ führte zu drei Abschlüssen und drei gespeicherten Historienquittungen. Dieser Ablauf nutzte einen kontrollierten Cloud-Transport.

Der vollständige D2-Datensatz, „Beenden“ über das Dock und Wiederholung dieses Ablaufs mit echten Cloud-Anbietern bleiben offen. Die Testdatei wurde nach Prüfung der SHA-256-Werte in ein separat verifiziertes Archiv übernommen. Persönliche Dateien waren an den Tests nicht beteiligt.

Nachweise unter `ntfs/NTFS3G/.build-native/acceptance-20261030` in `native-quit-active-baseline-r1374.json`, `native-quit-active-paused-r1375.json`, `native-quit-active-result-r1375.json`, `native-quit-cloud-paused-r1377.json` und `native-quit-cloud-result-r1377.json`.

## Installation und Prüfung

Build 38 wurde als OpenCommander 1.3 gebaut, mit Developer ID signiert und von Apple unter der ID `adebf046-fc68-4760-aaaa-2c56d4b1ff55` akzeptiert. Das notarierte Paket samt schreibfähiger FSKit-Erweiterung wurde vor und nach dem Austausch geprüft. Die vorherige App, ihre Historie, Einstellungen und Warteschlangen wurden gesichert. Build 38 läuft unter `/Applications/OpenCommander.app`.

Beim ersten Start öffnete OneDrive erneut den bisherigen Ordner „Dokumente“ mit vier Einträgen und ohne neue Anmeldung. Historie und lokale Warteschlange waren byteidentisch. Die Cloud-Warteschlange und der OneDrive-Sitzungseintrag wurden mit denselben JSON-Werten neu gespeichert. Die NTFS-Registrierung speicherte die neue Build-Nummer.

Der nachfolgende NTFS-Transferlauf endete mit Status 0. Ein eigenes 64-MiB-NTFS-Abbild bestand Lesen, Schreiben, Datei- und Ordnerkopie von APFS, Wiederaufnahme nach Auswerfen und erneutem Einhängen sowie Rückgängig. Das Testabbild wurde danach ausgeworfen. Es war keine physische NTFS-Festplatte beteiligt. Der Mac wurde nicht neu gestartet.

Installationsnachweise sind `install-b38-r1379.json`, `installed-distribution-b38-r1379.log` und `installed-ntfs-b38-r1380.log`.

## Wiederholung mit der Fensterschaltfläche

Nach der Korrektur beendete die Schließen-Schaltfläche die separate Test-App mit Status 0. Zwei laufende und ein wartender Auftrag des kontrollierten Cloud-Transports waren danach als pausiert gespeichert. Der Zugriff auf das Dock über die Computersteuerung lief in eine Zeitüberschreitung. Der Dock-Fall bleibt offen. Nachweis ist `native-window-close-regression-r1381.json`.
