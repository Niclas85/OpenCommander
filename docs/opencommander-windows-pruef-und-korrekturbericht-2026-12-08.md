# OpenCommander Windows – Prüf- und Korrekturbericht

**Stand 8. Dezember 2026.** Die Windows-Version ist im Referenzstand `4f8a05d` des Branches `codex/linux-desktop` enthalten. Der Windows-Job für diesen Commit hat **486 automatisierte Tests bestanden**, **40 übersprungen** und das x64-ZIP gebaut. In der manuellen Windows-Abnahmeliste stehen alle **158 Fälle** noch auf «Nicht ausgeführt». Das sind 85 P0-, 72 P1- und 1 P2-Fall. Die bereits dokumentierten Windows-Live-Tests stammen aus früheren Entwicklungsständen. Dieser Bericht ordnet sie dem Nachtest zu. Eine neue Windows-App-Abnahme wurde für diesen Bericht nicht ausgeführt. [Windows-CI-Job](https://github.com/Niclas85/OpenCommander/actions/runs/40656986305/job/122710316906) · [Manuelle Prüfliste](windows-acceptance-cases.csv)

## Welche Fehler sind auf Windows bereits korrigiert?

| Fehler im früheren Windows-Lauf | Korrektur im Referenzstand | Am aktuellen Windows-Paket nachprüfen |
| --- | --- | --- |
| Rückgängig konnte unveränderte Google-Drive-Dateien nach einer WinFsp-Listenaktualisierung fälschlich ablehnen. Virtuelle Inode-Werte hatten sich geändert. | Provider-Nachweise verwenden ein versioniertes Format. Inhalts- und Metadatenprüfung bleiben aktiv. | Upload → Umbenennen → Aktualisieren → Neustart der App → Rückgängig. Gegenprobe mit extern geänderten Bytes. **TRASH-05, TRASH-06, REC-10** |
| SFTP erhielt auf bestimmten Servern keine Hostschlüssel. Der Verbindungsdialog blieb teils nach Erfolg geöffnet. | Der paketierte Windows-Helfer ermittelt die öffentlichen Hostschlüssel. Bekannte und geänderte Schlüssel werden getrennt behandelt. Erfolgreiche Verbindungen schliessen die zugehörigen Dialoge. | Externer SFTP-Host, bestätigter Fingerabdruck, gespeichertes Kennwort, erneute Verbindung und Fehler bei geändertem Schlüssel. **SERVER-01, SERVER-04, SERVER-06, SERVER-09** |
| Beim sicheren USB-Auswurf erschien trotz erfolgreicher Trennung ein Zugriffsfehler. Ein leerer Laufwerksknopf oder ein doppelter MTP-Eintrag konnte stehen bleiben. | Die App prüft den nativen Entfernt- oder Kein-Medium-Status und blendet leere Laufwerke aus. WPD-Massenspeicher wird beim Erfassen der MTP-Orte gefiltert. | Physisches USB-Laufwerk sicher auswerfen und neu verbinden. Bei einer Kopie zusätzlich mit einem entbehrlichen Testlaufwerk den Fehlerpfad beim Abziehen prüfen. **DEVICE-01, DEVICE-02, DEVICE-03** |
| Auf einem Pixel 8 Pro scheiterten einzelne MTP-Umbenennungen, die Prüfung von Zwischenständen und die direkte ZIP-Ausgabe. | Der Adapter verwendet die unterstützte Dateinamen-Eigenschaft, aktualisiert Gerätemetadaten vor der Prüfung und schreibt ZIP fortlaufend. | Unicode-Datei vom Gerät und zurück, Ordner umbenennen, ZIP erstellen, Pause/Fortsetzen und Rückgängig nach Neueinbindung. Für iPhone und Kamera die angebotenen Fähigkeiten jeweils separat erfassen. **DEVICE-01, DEVICE-06, ARCH-01, REC-04** |
| Abgelaufene Cloud-Anmeldungen und manche Browserübergänge liessen den Assistenten in einem unklaren Zustand. | Die Windows-Prüfdokumentation belegt korrigierte Dialogabschlüsse, eine bereinigte Neuanmeldung und einen erfolgreichen Dropbox-Rundlauf. Der eigene Google-Client ist für den Herausgeber-Build vorgesehen. | Alle vier Cloud-Dienste aus dem installierten Paket verbinden, Browserabbruch und Wiederholung auslösen, dieselbe Verbindung nach App-Neustart öffnen. **AUTH-01, AUTH-03, AUTH-05, AUTH-07, CLOUD-05** |

[Windows-Testprotokoll](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/windows/TESTING.md) · [Windows-/Linux-Funktionsvergleich](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/windows/PARITY.md)

## Was muss geprüft und bei einem Fehler angepasst werden?

Die folgenden Punkte sind die wichtigsten Nachtests am installierten Windows-Paket. Die Soll-Ergebnisse beschreiben, was bei einem erneuten Auftreten korrigiert werden muss. Die Mac-Regressionsnummern liefern Reproduktionsschritte und Ausgangsdaten. Sie belegen für sich allein keinen Windows-Fehler. [Plattformübergreifendes Fehlerregister](cross-platform-regressions.md) · [Windows-Nachtestanleitung](windows-acceptance-checklist.md)

Der gemeinsame Qt-Kern enthält seit `db8de8f` Änderungen am Kopierabschluss und an der Wiederverwendung bestehender Aufträge. Im Windows-Nachtest zuerst F5 für dieselbe pausierte oder fehlgeschlagene Kopie erneut drücken. Danach die abschliessende Zielumbenennung in einem eigenen Testordner blockieren und die Kopie nach Freigabe fortsetzen. Auch den neuen Datei-Dialog und den Einstieg in einen gerade gespeicherten Cloud-Ort prüfen. Diese Änderungen wurden für Linux beschrieben. Der Windows-Job ist erfolgreich, eine aktuelle sichtbare Windows-Prüfung genau dieser Abläufe steht im Prüfblatt aus. [Gemeinsamer Commit](https://github.com/Niclas85/OpenCommander/commit/db8de8f)

| Reihenfolge und Prüffälle | Nachtest in Windows | Soll-Ergebnis für die Korrektur |
| --- | --- | --- |
| **1. Installation und Explorer** · START-01 bis START-09, FILE-10 | ZIP vollständig entpacken. Als Standardbenutzer aus einem Pfad mit Leerzeichen starten. Explorer-Kontextmenü, zweite Instanz, aktuelles Profil und Startargumente prüfen. START-03 in einem frischen Testprofil mit Zustimmung, normalem Öffnen vom Windows-Desktop und anschliessendem Rückbau prüfen. | Die Ordnerübergabe landet im aktiven Bereich. Nach Deinstallation der Integration ist die ursprüngliche Explorer-Zuordnung wiederhergestellt. START-03 bleibt ein Windows-Fall. Der frühere Windows-Nachweis betrifft das Öffnen über die Shell und die Rückstellung der Registry. |
| **2. Kopieren, Verschieben und Ersetzen** · FILE-01 bis FILE-12, TRASH-04 bis TRASH-07 | F5/F6, Zwischenablage und Drag-and-drop mit Explorer, zwischen Bereichen und zwischen Cloud-Orten. Konflikte mit «Überspringen», «Beide behalten» und «Ersetzen» prüfen. Zielinhalt nach Erfolg und nach Rückgängig per SHA-256 vergleichen. | Eine unbestätigte Zielveröffentlichung darf die Quelle nicht entfernen. Bei nachträglich geändertem Ziel bleiben Zieldatei und Rücknahmedaten geschützt. Explorer-Modifizierertasten und offene Dateihandles erhalten klare Rückmeldungen. |
| **3. Warteschlange, Fortschritt und Historie** · JOB-01 bis JOB-13, TRASH-07 bis TRASH-10 | Kleine Kopiervorgänge auf einen rückwirkenden Fehler beim Zielabschluss, Pause in der Fortschrittsanzeige und erneuten Start desselben Auftrags prüfen. Übertragungen und Historie mit 0, 1, 50 und 51 Einträgen prüfen, sofern die Ansicht seitenweise arbeitet. «Abgeschlossene ausblenden» betätigen. | Karte, Datei- und Bytezähler zeigen konsistenten Fortschritt. Ein Auftrag erreicht 100 Prozent erst nach geprüftem Abschluss. Seitennavigation folgt der Anzahl sichtbarer Seiten. Das Entfernen abgeschlossener Karten lässt laufende Aufträge und die Rückgängig-Historie bestehen. **REG-XP-148** |
| **4. Wiederaufnahme und unklare Abschlüsse** · REC-01 bis REC-12, CLOUD-04, CLOUD-12 | Je einen kleinen Auftrag mit lokalem, SMB- und Cloud-Ziel unterbrechen. App regulär schliessen, Verbindungsverlust simulieren und separat einen Prozessabbruch im Testprofil prüfen. Mit einer geänderten Quelle und einem anderen Volume am selben Buchstaben gegenprüfen. | Die App identifiziert denselben Auftrag und dasselbe Ziel. Bei einer Abweichung bleibt die Quelle erhalten. Es entstehen keine Duplikate. Der Abschluss unterscheidet lokale Cache-Daten von einer bestätigten Anbieter-Veröffentlichung. **REG-XP-144, REG-XP-145, REG-XP-149** |
| **5. Cloud-Anmeldung und Orte** · AUTH-01 bis AUTH-10, CLOUD-01, CLOUD-02, CLOUD-05 bis CLOUD-08, PLACE-02, PLACE-08 | OneDrive, Google Drive und Dropbox per Browser anmelden. iCloud mit Apple-ID und Bestätigungscode prüfen. Bei Google den mitgelieferten Client, Reparatur mit einer zweiten Testregistrierung und Browser-Fallback prüfen. Einmal den Test-Token widerrufen. Lokale Sync-Orte und direkte Verbindungen getrennt suchen, benennen und entfernen. | Gespeicherte Orte bleiben nach einem App-Neustart verwendbar. Ein ungültiger Zugang zeigt eine konkrete Meldung und bietet «Verbindung reparieren» oder «Erneut anmelden». Ein falscher Apple-Code lässt sich korrigieren. Ein Timeout lädt keine alte erfolgreiche Liste als aktuelles Ergebnis. **REG-XP-142, REG-XP-153, REG-XP-154, REG-XP-156, REG-XP-157** |
| **6. Cloud-Dateien und Freigaben** · CLOUD-03, CLOUD-04, CLOUD-09 bis CLOUD-12, REC-10 | Dropbox → Google Drive und OneDrive → lokal jeweils mit Ersetzen und Rückgängig prüfen. Leere iCloud-Ordner erstellen, entfernen und wiederherstellen. Bei Freigaben nach einer Namenskollision Anbieter-ID und Einwilligung prüfen. | Geprüfte Dateiidentität, korrekte Konfliktoptionen und wiederherstellbare Originale. Änderungen während einer Freigabe dürfen keine andere Datei freigeben. Zeigt Windows einen dauerhaften Cloud-Schreibabschluss, muss der Anbieter das Objekt bestätigen. **REG-CLOUD-42, REG-XP-147, REG-XP-151** |
| **7. SMB/NAS, SFTP, FTP und FTPS** · SERVER-01 bis SERVER-09, FILE-12 | SMB über Hostname oder IP versuchen. Freigaben anwählen, speichern, umbenennen und entfernen. NTFS/exFAT ↔ NAS in beide Richtungen kopieren und verschieben. Exklusive SMB-Dateisperre, Rechtefehler und Netzunterbrechung prüfen. SFTP mit Passwort, Schlüssel und Agent sowie FTPS mit gültigem und abgelehntem Zertifikat prüfen. | Ein Ordnerabschluss über SMB muss alle erwarteten Dateien enthalten. Gleichnamige Unicode-Varianten, verschobene Quellen und Windows-Dateiattribute werden nachvollziehbar behandelt. Verbindungsfehler benennen Server und Fehlerphase. |
| **8. Datenträger, Rechte und sichere Extraktion** · DEVICE-01 bis DEVICE-06, ARCH-01 bis ARCH-08, SAFE-01 bis SAFE-03 | USB-NAS-Rundlauf, NTFS/exFAT, Zugriffsfehler, Junctions, alternative NTFS-Datenströme und reservierte Windows-Namen prüfen. Archiv in einen entbehrlichen Testordner extrahieren. Bei WPD einen beschreibbaren und einen schreibgeschützten Testort prüfen. | Windows-eigene Schreibrechte und sichere Pfadauflösung verwenden. Keine Traversierung von Junctions oder unsicheren Archiven. Ein Fehler erhält Quelle, Zwischenstand und Wiederherstellungsmöglichkeiten. |
| **9. Medien, Bedienbarkeit und Werkzeuge** · NAV-01 bis NAV-11, MEDIA-01 bis MEDIA-12, TOOLS-01 bis TOOLS-09, PROP-01 bis PROP-08 | Vorschau für JPG/PNG, defekte Bilder, PDF soweit unterstützt, Audio, Video und Archive prüfen. Schnell wechseln und schliessen. Scrollleisten mit der Maus ziehen. Suche vom aktiven Pfad, Ergebniswege, Gross-/Kleinschreibung, Inhaltvergleich und Batch-Umbenennung prüfen. | Späte Vorschauantworten verändern den aktuellen Bereich nicht. Dateiaktionen erhalten die richtige Auswahl. Vorschaugrenzen werden anhand der Metadaten vor einem unnötigen Download geprüft. Falsche oder veraltete Umbenennungspläne sind gesperrt. **REG-XP-099, REG-XP-146, REG-XP-152, REG-XP-155** |
| **10. Belastung und Paketprüfung** · SAFE-04 bis SAFE-09 | Grosse Listen und Historie separat messen. SAFE-06 mit einem kurzen, realen Netzwechsel im installierten Paket beginnen und die tatsächlich verwendete Variante dokumentieren. Paket-Smoke und Dateibelege jeweils an Commit und ZIP-Prüfsumme binden. | Oberfläche, Abbruch und Wiederholung reagieren konsistent. Aufgeräumte temporäre Dateien und ein reproduzierbarer Abschluss müssen belegt sein. Die vereinbarte Kurzprüfung auf Mac gilt nur für Mac. |

## Festgestellte Produkt- und Prüflücken

- **Link auf haenggi.vip.** Im geprüften Windows-/Qt-Anwendungscode ist kein Link auf `haenggi.vip` vorhanden. Den ausdrücklich für alle Plattformen gewünschten Link im Hilfe- oder Info-Dialog ergänzen und im portablen sowie im installierten Paket öffnen. **SAFE-09**
- **Signatur für Windows-Verteilung.** Die Windows-Dokumentation bezeichnet die portable Ausgabe als unsigniert. Für eine signierte Herausgeber-Version braucht es eine Windows-Authenticode-Signatur und eine separate Prüfung des verteilten Pakets unter Windows. Die Mac-Notarisierung belegt nur die Mac-Ausgabe. **START-01, START-02, SAFE-09**. [Windows-Paketdokumentation](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/windows/README.md)
- **Google-Freigabe für Endnutzer.** Der Windows-Referenzstand dokumentiert einen eingereichten Antrag für den Drive-Scope. Der aktuelle Freigabestatus wurde für diesen Bericht nicht geprüft. Eine frische Anmeldung mit einem normalen Konto im tatsächlich verteilten Paket steht als Nachweis an. Erst der erfolgreiche Dateizugriff bestätigt die Anmeldung. **AUTH-01, AUTH-09**. [Herausgeberdokumentation](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/windows/PUBLISHER.md)
- **Hardware und Windows-Versionen.** Die dokumentierte Live-Abnahme gilt für Windows 11 Pro 25H2 x64 mit der verwendeten Hardware. Windows 10, ARM64, weitere USB-Controller sowie weitere Mobilgeräte und Kameras brauchen eigene Nachweise, falls sie zur vorgesehenen Auslieferung gehören. **START-01, DEVICE-01 bis DEVICE-06, MEDIA-04**. [Windows-Testprotokoll](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/windows/TESTING.md)

## Wie die Ergebnisse erfasst werden

Verwendet wird das entpackte oder installierte Paket aus dem zu prüfenden Commit. Für jeden Fall in der CSV stehen Voraussetzungen, Schritte und Soll bereit. Ein Windows-Ergebnis enthält Build, tatsächliches Verhalten, Beleg und gegebenenfalls Fehler-ID. Frühere Live-Nachweise ordnen sich dem damals geprüften Build zu. Die vorhandenen Windows-Tests sind dabei eine Grundlage für gezielte Nachtests. Bei Dateioperationen genügen kleine, eindeutig markierte Prüfdaten, sobald sich Zustand, Quelle und Ziel damit reproduzierbar belegen lassen.

Der [Funktionsabgleich mit macOS Build 708](opencommander-windows-codex-uebergabe-2026-12-08.md#funktionsabgleich-mit-macos-build-708) beschreibt die neueren Korrekturen und Separatprüfungen einschliesslich WebDAV. Frühere Windows-WebDAV-Tests bleiben im ursprünglichen Testprotokoll dokumentiert. Die macOS-Ausnahme START-03 gilt nur für die Mac-Abnahme.

## Vollständiger Windows-Fallindex

Die 158 Einträge unten entsprechen dem [Windows-Prüfblatt mit Voraussetzungen, Prüfschritten, Soll und Status](windows-acceptance-cases.csv). Die Priorität stammt aus dem Prüfblatt.

### Installation, Start und Integration (9)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| START-01 | P0 | Portables Paket starten |
| START-02 | P1 | Installation im Benutzerkonto |
| START-03 | P0 | Erster Start: Standardprogramm zustimmen |
| START-04 | P1 | Standardprogramm ablehnen |
| START-05 | P1 | Zweite Instanz und Ordnerübergabe |
| START-06 | P1 | Startargumente und Sonderzeichen |
| START-07 | P1 | Einstellungen nach Neustart |
| START-08 | P1 | Versionswechsel mit bestehendem Profil |
| START-09 | P2 | Fehlende optionale Komponenten |

### Navigation und Dateibereiche (11)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| NAV-01 | P0 | Unabhängige Bereiche und aktives Ziel |
| NAV-02 | P1 | Ordnerbaum und lange Namen |
| NAV-03 | P0 | Eine Ebene hoch und Herkunft markieren |
| NAV-04 | P1 | Zurück und Vorwärts |
| NAV-05 | P1 | Pfad direkt eingeben |
| NAV-06 | P1 | Sortieren und Filtern |
| NAV-07 | P1 | Mehrfachauswahl |
| NAV-08 | P1 | Versteckte Dateien und Aktualisierung |
| NAV-09 | P0 | Kontextmenü auf Datei und leerer Fläche |
| NAV-10 | P1 | Laden abbrechen und weiter navigieren |
| NAV-11 | P1 | Verbindung im Bereichstitel |

### Orte, Symbole und Reihenfolge (8)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| PLACE-01 | P0 | Ort direkt öffnen |
| PLACE-02 | P1 | Dienstsymbole zuordnen |
| PLACE-03 | P1 | Mit Ziehbild umordnen |
| PLACE-04 | P1 | Reihenfolge per Kontextmenü |
| PLACE-05 | P1 | Reihenfolge dauerhaft speichern |
| PLACE-06 | P1 | Geräteaktualisierung während Ziehen |
| PLACE-07 | P1 | Datei nicht als Ort verschieben |
| PLACE-08 | P1 | Favorit bearbeiten, ausblenden, entfernen |

### Dateiaktionen und Konflikte (12)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| FILE-01 | P0 | Kopieren mit F5 |
| FILE-02 | P0 | Verschieben mit F6 |
| FILE-03 | P0 | Drag-and-drop folgt Toggle |
| FILE-04 | P1 | F5/F6 unabhängig vom Toggle |
| FILE-05 | P1 | Zwischenablage |
| FILE-06 | P0 | Lokaler Namenskonflikt |
| FILE-07 | P0 | Online-Namenskonflikt |
| FILE-08 | P1 | Umbenennen und neuer Ordner |
| FILE-09 | P0 | Gefährliche Pfadkombinationen |
| FILE-10 | P1 | Öffnen und Öffnen mit |
| FILE-11 | P0 | Fehlende Rechte und voller Datenträger |
| FILE-12 | P0 | NAS-Metadatenfehler als Regression |

### Warteschlange, Parallelität und Bedienbarkeit (13)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| JOB-01 | P0 | Fortschritt vollständig |
| JOB-02 | P1 | Zeitformate und Grenzwerte |
| JOB-03 | P0 | Mehrere Aufträge und Parallelität |
| JOB-04 | P0 | Überlappende Pfade schützen |
| JOB-05 | P0 | Pausierte Aufträge reservieren Pfade |
| JOB-06 | P0 | GUI während langsamer Kopie |
| JOB-07 | P0 | Einzelne Pause reagiert |
| JOB-08 | P0 | Abbrechen reagiert |
| JOB-09 | P0 | Alle pausieren und fortsetzen |
| JOB-10 | P1 | Einzelnen Vorgang minimieren |
| JOB-11 | P1 | Viele Karten und globale Ansicht |
| JOB-12 | P0 | Unabhängig löschen während Kopie |
| JOB-13 | P0 | Schnelle wiederholte Steuerung |

### Neustart, Unterbrechung und Datenintegrität (12)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| REC-01 | P0 | Geordnet schließen und später fortsetzen |
| REC-02 | P0 | Explizit pausiert neu starten |
| REC-03 | P0 | Unerwarteter Prozessabbruch |
| REC-04 | P0 | Lokale Teildatei fortsetzen |
| REC-05 | P0 | rclone-Teildatei ohne Append |
| REC-06 | P0 | Manipulierter Zwischenstand |
| REC-07 | P0 | Quelle während Pause geändert |
| REC-08 | P0 | Quelle oder Ziel nicht verfügbar |
| REC-09 | P0 | Anderes Laufwerk am gleichen Pfad |
| REC-10 | P0 | Verschieben: Cleanup unterbrechen |
| REC-11 | P0 | Abbruch bei offline befindlichem Ziel |
| REC-12 | P1 | Beschädigtes Testjournal |

### Papierkorb, Historie und Rückgängig (10)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| TRASH-01 | P0 | Entfernen und Bestätigung |
| TRASH-02 | P0 | Dropbox-Datei bleibt nicht stehen |
| TRASH-03 | P0 | Cache-Rennen nach Entfernen |
| TRASH-04 | P0 | Aus Papierkorb wiederherstellen |
| TRASH-05 | P0 | Undo für jede mutierende Operation |
| TRASH-06 | P0 | Undo mit nachträglich geändertem Ziel |
| TRASH-07 | P0 | Undo abbrechen und erneut versuchen |
| TRASH-08 | P1 | Historieninformationen und Bilder |
| TRASH-09 | P1 | Große Historie |
| TRASH-10 | P1 | Papierkorb offline und Rechtefehler |

### Cloud-Anmeldung und Profilverwaltung (10)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| AUTH-01 | P0 | OAuth für drei Dienste |
| AUTH-02 | P1 | Anmeldebrowser wieder nach vorn |
| AUTH-03 | P0 | Abgebrochene und abgelehnte Anmeldung |
| AUTH-04 | P0 | OneDrive-Auswahl |
| AUTH-05 | P0 | iCloud mit Zwei-Faktor-Anmeldung |
| AUTH-06 | P1 | iCloud-Fehler und Webzugriff |
| AUTH-07 | P0 | Verbindungen nach Neustart |
| AUTH-08 | P1 | Name ändern und Verknüpfung entfernen |
| AUTH-09 | P1 | Google eigene OAuth-Konfiguration |
| AUTH-10 | P0 | Trennen und erneutes Verbinden |

### Cloud-Dateien, Live-Zugriff und Freigaben (12)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| CLOUD-01 | P0 | Erste Liste und Warmstart |
| CLOUD-02 | P0 | Google-Drive-Hänger als Regression |
| CLOUD-03 | P0 | Online-Grundoperationen |
| CLOUD-04 | P0 | Netzausfall und Wiederkehr |
| CLOUD-05 | P0 | Abgelaufene Autorisierung |
| CLOUD-06 | P1 | Rate-Limit und temporäre Fehler |
| CLOUD-07 | P1 | Parallele identische Listen |
| CLOUD-08 | P1 | Externe rclone-Einbindung |
| CLOUD-09 | P0 | Teilen bei Drive, OneDrive, Dropbox |
| CLOUD-10 | P0 | Keine Freigabe ohne Zustimmung |
| CLOUD-11 | P1 | iCloud, Weböffnung und Online-Pfad |
| CLOUD-12 | P0 | Writeback-Mount korrekt beurteilen |

### SFTP, FTP, FTPS und Netzwerkorte (9)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| SERVER-01 | P0 | SFTP mit Passwort |
| SERVER-02 | P0 | SFTP mit privatem Schlüssel |
| SERVER-03 | P1 | Verschlüsselter Schlüssel und Agent |
| SERVER-04 | P0 | Unbekannter/geänderter Hostschlüssel |
| SERVER-05 | P1 | Ungültige Schlüssel und Eingaben |
| SERVER-06 | P0 | Passwort speichern optional |
| SERVER-07 | P0 | FTP und FTPS |
| SERVER-08 | P0 | SMB/NAS |
| SERVER-09 | P1 | Serverprofil bearbeiten |

### Datenträger und Dateisysteme (6)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| DEVICE-01 | P0 | Datenträger entdecken |
| DEVICE-02 | P1 | Mount und Auswerfen |
| DEVICE-03 | P0 | Datenträger während Kopie verlieren |
| DEVICE-04 | P0 | NTFS lesen und schreiben |
| DEVICE-05 | P1 | Mountfehler verständlich anzeigen |
| DEVICE-06 | P1 | Dateisystemvarianten |

### Vorschau, Thumbnails und Medien (12)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| MEDIA-01 | P0 | JPG-Absturzregression |
| MEDIA-02 | P0 | Online-JPG und Thumbnails |
| MEDIA-03 | P1 | Bildformate und defekte Dateien |
| MEDIA-04 | P0 | Video online mit Ladeanzeige |
| MEDIA-05 | P1 | Bedienelemente nach Medientyp |
| MEDIA-06 | P0 | Schneller Wechsel und Schließen |
| MEDIA-07 | P0 | Löschen in der Vorschau |
| MEDIA-08 | P1 | Vorschau letzter/erster Eintrag |
| MEDIA-09 | P1 | Größen- und Zeitlimits |
| MEDIA-10 | P1 | Text und Binärvorschau |
| MEDIA-11 | P1 | Archiv-Medien |
| MEDIA-12 | P1 | Thumbnail-Last und Cache |

### Archive und sichere Extraktion (8)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| ARCH-01 | P0 | Unterstützte Formate öffnen |
| ARCH-02 | P0 | Gezielt und vollständig entpacken |
| ARCH-03 | P1 | ZIP erstellen |
| ARCH-04 | P1 | Konflikte und Undo beim Extrahieren |
| ARCH-05 | P0 | Traversal und absolute Pfade |
| ARCH-06 | P0 | Archivbomben und Sonderdateien |
| ARCH-07 | P1 | Kaputt, leer und verschlüsselt |
| ARCH-08 | P1 | Read-only im Archiv |

### Suche, Vergleich und Mehrfach-Umbenennen (9)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| TOOLS-01 | P1 | Rekursive Suche |
| TOOLS-02 | P1 | Suche abbrechen und Fehler |
| TOOLS-03 | P0 | Verzeichnisvergleich |
| TOOLS-04 | P1 | Vergleich online und Abbruch |
| TOOLS-05 | P0 | Mehrfach-Umbenennung mit Vorschau |
| TOOLS-06 | P0 | Umbenennungs-Konflikte |
| TOOLS-07 | P0 | Veraltete Vorschau |
| TOOLS-08 | P0 | Teilfehler und Rücknahme |
| TOOLS-09 | P1 | Werkzeuggrenzen |

### Eigenschaften, Einstellungen und Ergonomie (8)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| PROP-01 | P0 | Eigenschaften des angeklickten Eintrags |
| PROP-02 | P1 | NAS-Metadaten |
| PROP-03 | P1 | Ordnergröße freiwillig berechnen |
| PROP-04 | P1 | Dunkelmodus und Sprache |
| PROP-05 | P1 | Tastaturbefehle und Fokus |
| PROP-06 | P1 | Skalierung und kleine Fenster |
| PROP-07 | P1 | Tastatur und sichtbarer Fokus |
| PROP-08 | P1 | Fehlertexte und Statusfarben |

### Sicherheit, Leistung und Dauerbetrieb (9)

| ID | Priorität | Prüffall |
| --- | --- | --- |
| SAFE-01 | P0 | Zugangsdaten und Dateirechte |
| SAFE-02 | P0 | Runtime-Download und Prüfsumme |
| SAFE-03 | P0 | Unvertrauenswürdige Mount-Metadaten |
| SAFE-04 | P1 | 20.000 Dateien anzeigen |
| SAFE-05 | P1 | Große Historie und viele Aufträge messen |
| SAFE-06 | P0 | Dauerlauf mit Netzwechseln |
| SAFE-07 | P1 | Wiederholtes Öffnen/Schließen |
| SAFE-08 | P0 | Automatisierte Regression |
| SAFE-09 | P1 | Handbuch offline und Paketvollständigkeit |
