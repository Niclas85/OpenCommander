# Windows 732 · Nachprüfung der offenen Varianten

30. Dezember 2026, Windows 11 x64, NTFS und SanDisk exFAT. Grundlage ist die [erste Prüfung](windows-732.md) mit sieben bestandenen, 13 teilweise geprüften und fünf blockierten Varianten. Die alten Belege bleiben erhalten. Die Nachtests verwenden getrennte Prüfprofile und eigene kleine Dateien. Keine System-Netzwerksperre, keine Rechteerhöhung, keine Änderung der Store-App.

## Blockierung des Fensters

In rc16 laufen die Prüfung des Anbieters, der Sync-Zuordnung, der Laufwerksart und der Dateiidentität in einem Hintergrundauftrag. Die Schnellprüfung wartet höchstens 20 ms je Aufruf auf das Ergebnis, danach zeigt die App einen abbrechbaren Wartedialog. Ein Abbruch verwirft das Ergebnis. Die Windows-Abfrage selbst darf noch auslaufen. Vor der Ausführung wird die Auswahl erneut geprüft. Ja und Nein sind nun in der deutschen Warnung übersetzt. Verzögerte Anbieter- und Datenträgerprüfungen wurden mit festgehaltener Antwort getestet. Der GUI-Timer lief weiter und Abbrechen liess alle Testdateien bestehen.

Der Zwischenstand rc16 reagierte dennoch zeitweise nicht, sogar bei bereits geöffnetem Dialog. Am 30.12. um 21:03:40 erfasste py-spy mit nativen Frames im Hauptthread der installierten Test-EXE folgende Aufrufkette (Auszug in Aufrufrichtung).

```
UIAutomationCore → qwindows → QHeaderView::visualRect
→ QItemSelectionModel::isSelected → QItemSelection::contains
→ QFileSystemModel::flags → QFileInfo::isDir
→ GetFileAttributesExW → ZwQueryFullAttributesFile
```

Das Laufwerk des einzelnen Systemaufrufs war aus dem Stack nicht erkennbar. Die getrennte NAS-Zuordnung allein wäre kein Beweis. Der nur lesende Windows-Ordnerbaum enthält ausschliesslich Verzeichnisse. rc17 liefert deshalb für gültige Indizes dieselben Auswahl-, Aktivierungs- und Ziehflags wie das native Modell ohne erneute Dateisystemabfrage. Ungültige Indizes bleiben ohne Flags. Der Regressionstest sperrt die nativen Methoden flags und isDir und vergleicht die Werte mit einem echten lokalen Verzeichnis.

## Nachweise pro Variante

- L01. In der installierten rc16 wurden West.txt und Ost.txt mit der Maus in entgegengesetzte Richtungen auf die freie Fläche kopiert. [Beide Hashpaare](../evidence/windows-732-rc16/cross.json) stimmen überein. Ergänzend prüften Qt-Mausereignisse beide Richtungen mit Umschalt auf einen Unterordner samt angezeigtem Ziel und unverändertem Original.
- L08. Die zusätzliche Kopie Ost.txt auf C: wurde nach ausdrücklicher Warnung im QA-Profil endgültig entfernt. Für West.txt auf E: wurde der private Papierkorb gewählt. Nach regulärem Prozessneustart zeigten [C:](../evidence/windows-732-rc16/C-neustart.jpg) und [E:](../evidence/windows-732-rc16/E-neustart.jpg) getrennte Vorauswahlen. Die [Warnung](../evidence/windows-732-rc16/C-neustart-schutz.jpg) erschien erneut und wurde abgebrochen. Die [E:-Quittung](../evidence/windows-732-rc16/E-recovery.jpg) überstand den Neustart. [Wiederhergestellte Datei](../evidence/windows-732-rc16/restore.json) identisch.
- L10 NTFS und exFAT. Weitere echte Kopien in beide Richtungen samt Hashvergleich und Rückholung. Sicheres physisches Trennen mit anschliessendem Wiederverbinden fehlt in diesem Lauf. C: enthält Windows. Der SanDisk zeigt weiterhin Warning und blieb angeschlossen. Keine Reparatur, kein Formatieren oder Auswurf. Kein FAT32-Volume vorhanden.
- L11 WebDAV. Lokaler HTTPS-WebDAV-Server auf 127.0.0.1 mit Testzertifikat nur im Prüfprozess. Echter WinFsp-Mount, eigener Server-Papierkorb, getrennt, neues FileEngine-Objekt und Rücknahme ohne Mount versucht. UndoConflict, Quittung blieb erhalten. Erneut verbunden, Rücknahme erfolgreich, [SHA-256 und Kontrolle](../evidence/windows-732-rc16/webdav.jsonl) korrekt. Ausgeführt über den Windows-Dateikern mit Paket-Backend. Kein Beleg für Microsoft WebClient oder pCloud. L11 SMB blieb unerreichbar, UNC-Lesetest negativ und keine lokale, nicht administrative Testfreigabe.
- L12 OneDrive. Zusätzlich zum Web-Papierkorb und der Wiederherstellung aus dem ersten Lauf wurden im tatsächlichen QA-Sync-Ordner drei Online-Platzhalter und ein Ordner geprüft. [Provider und Sperre](../evidence/windows-732-rc16/sync.jsonl) für alle vier über Windows Cloud Files und den Dateikern bestätigt. Keine Inhaltsanforderung für diese Prüfung. L12 Google Drive, Dropbox und iCloud haben direkte Live-Belege, jedoch keine laufenden Sync-Clients. L12 pCloud EU fehlt als App-Verbindung. Die kontrollierten Prüfungen für alle fünf Anbieter mit einer noch nicht hochgeladenen Datei in einem Unterordner ersetzen keine Live-Clients.
- L13 Google Drive, OneDrive, Dropbox und iCloud. Nach den Neustarts mit gespeicherten Verbindungen wurde für die Testprozesse ein unbelegter lokaler Proxy vorgegeben. Die [Offline- und Rückkehrmessungen](../evidence/windows-732-rc16/offline.jsonl) zeigen jeweils CloudError ohne Anmeldeaufforderung und anschliessend alle drei erwarteten Namen aus einem neuen Prozess ohne Proxy. Dadurch blieben Windows und die anderen Anwendungen online. L13 pCloud EU ohne App-Profil blockiert.

## Zweiter Blockierungspfad

Während der wiederholten Abfrage der Eingabehilfen in rc17 erwies sich die erste Änderung als unvollständig. Der zweite native Stack im laufenden QA-Prozess um 21:08:37 zeigte denselben Pfad von UIAutomationCore über QHeaderView und diesmal QFileSystemModel::hasChildren zu QFileInfo::isDir und GetFileAttributesExW. rc18 bestimmt die Aufklappbarkeit im Verzeichnisbaum direkt aus der Spalte. Für Laufwerkswurzeln verwendet das Modell vorbereitete Beschriftungen und ein Standardlaufwerkssymbol, bis der asynchrone Scan Daten liefert. Verzeichnisse können einen Aufklapppfeil zeigen, bis Windows deren Inhalt geladen hat.

## Prüfmethodik und Abweichungen

- Die [Testliste](../evidence/windows-732-rc16/cases.csv) zählt pro Testnamen und Parameter den letzten abgeschlossenen Lauf. Die ursprünglichen 780 bestandenen Tests werden nicht addiert. Die Testauswahl überprüft unter anderem Vorschau, Auswahl, Sicherheitsdialoge, Dateikonflikte, Verbindungen, Geräteidentität und Baumansicht.
- In einem ersten Lauf war die Zeilenauswahl im Test vor dem eigentlichen Aufruf leer. Auf Windows wird sie nun über die Qt-Auswahl explizit gesetzt. Beim pCloud-Aliastest wartete der Test einmal zu lange auf die vorherige Laufwerksabfrage. Die beiden Aliasvarianten und beide Auswahltests bestanden in der gezielten Wiederholung. Der pCloud-Test verwendete kontrollierte Antworten.
- Ein kombinierter rc17-Lauf mit mehreren nacheinander erzeugten und zerstörten Qt-Testfenstern brach während der Vorschautests mit einer Zugriffsverletzung in der nativen Datenabfrage des Qt-Ordnerbaums ab. Die 19 und 16 Tests in getrennten Prozessen bestanden. Der Fehler ist von den zwei gemessenen Wartezeiten zu unterscheiden.
- L02. Der echte Explorer zeigte zwei ausgewählte eigene Dateien mit zusammen 14 Byte. Die verfügbare Maussteuerung wies die Zielkoordinate ausserhalb des Explorer-Fensters zurück. Die separaten Qt-Drop-Tests sind kein Beleg einer fensterübergreifenden Explorer-Geste.

## Abschluss am 31. Dezember 2026

Windows 0.3.25rc18, [Paketprüfung](../evidence/windows-732-rc16/package18.json) und [Selbsttest](../evidence/windows-732-rc16/packaged18.json). Nach einer unterbrochenen Extraktion neu in ein separates Verzeichnis installiert und den Startmenüpfad kontrolliert. 789 von 789 Dateien, zehn eingebettete Module und ZIP-CRC geprüft. Die erste unvollständige Extraktion wurde nicht als Installation verwendet.

Löschwahl bei weiterhin getrennter NAS-Zuordnung mit C: und E: geöffnet, abgebrochen und wiederholt. Acht Zugriffe auf den Bedienungshilfenbaum bei offener Wahl in ms (480, 536, 46, 37, 34, 54, 36, 471). Nach Abbruch lief ein Steuerungsaufruf in ein Werkzeuglimit. Die App war ansprechbar, der native Thread im normalen Ereignisloop. Nach Rücksetzen der Steuerung zwei erfolgreiche Serien am Hauptfenster (1202, 68, 52, 49 und 1755, 85, 68, 66 ms). Die zuvor gemessenen Blockierungen über flags und hasChildren waren nicht mehr reproduzierbar. Dies ist kein Nachweis dauerhaft latenzfreier Fensterbedienung.

L11 zusätzlich in der installierten rc18. Testdatei über Entf im rechten WebDAV-Bereich entfernt, serverseitigen Hilfsordner geprüft, App geschlossen, Einbindung getrennt und zur Wiederherstellung in einem neuen Prozess erneut geöffnet. Der wiederhergestellte Inhalt und die Kontroll-Datei stimmten. Im Dialog erscheint beim WinFsp-Mount der lokale Laufwerksbuchstabe des Einhängepunkts und bei fehlendem Grössenbeleg ein Strich. Die Netzwerkbestätigung zeigte Yes/No.

69 unterschiedliche Tests über die Nachläufe rc16–rc18 mit jeweils letztem Befund bestanden. Keine Addition zum Vorgängerbericht. Der kombinierte rc18-Lauf endete mit 34 von 35 bestandenen Fällen. Die Diagnose protokollierte beim Shell-Aufruf InvokeVerb die COM-Codes 0x8001010d und 0x80010108. Die Vorschautests bestanden und der Prozess lief weiter. Beim Verschieben in einen Unterordner war nach einer Layoutänderung das Testziel nicht mehr unter dem Mauszeiger. Der Test ermittelt die Zeile nach der ersten Vorschau neu. Im anschliessenden Nachlauf bestanden alle sechs Gesten. Die übrigen Nachweise sind den jeweiligen Zwischenständen im CSV zugeordnet.

| Stand der 25 Varianten | Anzahl | Fälle |
|---|---:|---|
| Früher bestanden | 7 | L03–L07, L09, L14 |
| Neu bestanden | 8 | L01, L08, L11 WebDAV, L12 OneDrive, L13 Google Drive, OneDrive, Dropbox und iCloud |
| Teilgeprüft | 6 | L02, L10 NTFS und exFAT, L12 Google Drive, Dropbox und iCloud |
| Blockiert | 4 | L10 FAT32, L11 SMB, L12 und L13 pCloud |
| Fehlgeschlagen im letzten jeweiligen Nachtest | 0 | – |

Am 31. Dezember meldete Get-Volume Warning für C:, D: und E:. Keine Diagnose der Ursache, keine Reparatur, kein Auswerfen. Die Startmenüinstallation ist eine benutzerspezifische Desktop-Version. Keine Store-Veröffentlichung.
