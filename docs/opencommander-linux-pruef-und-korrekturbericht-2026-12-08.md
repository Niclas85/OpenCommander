# OpenCommander Linux – Prüf- und Korrekturbericht

Für den aktuellen Abgleich mit macOS Build 709 gelten die [Linux-Übergabe](opencommander-linux-codex-uebergabe-2026-12-08.md) und die [191 Abnahmefälle](linux-abnahmefaelle.csv). Darin sind WebDAV und pCloud enthalten. Die folgenden Befunde beziehen sich auf den Stand vom 8. Dezember.

**Stand 8. Dezember 2026.** Der Linux-Job für `4f8a05d` auf `codex/linux-desktop` bestand **433 automatisierte Tests** und erzeugte `OpenCommander-linux-x86_64.zip`. Die neue manuelle Abnahme umfasst **158 Fälle**. Der Referenzplan enthält für diese Zählung 85 P0-, 72 P1- und 1 P2-Fall. Frühere Linux-Live-Prüfungen und CI-Belege sind vorhanden. Für diesen Bericht wurde die installierte Linux-App nicht erneut live geprüft. [Linux-CI-Job](https://github.com/Niclas85/OpenCommander/actions/runs/40656986305/job/122710317083)

## Dokumentierte Linux-Korrekturen

| Beobachtetes Problem | Korrektur und vorhandener Nachweis | Nachtest im aktuellen Paket |
| --- | --- | --- |
| Eine Kopie auf NTFS-3G war vollständig vorbereitet, blieb aber nach einem Fehler bei der abschliessenden Umbenennung unveröffentlicht. | Linux rc12 prüft das Ziel vor einem unterstützten Wechsel der Umbenennungsmethode. Ein vollständiger, eindeutiger Zwischenstand konnte ohne erneutes Kopieren übernommen werden. Der dokumentierte Lauf verglich Quelle und endgültiges Ziel. | Einen kleinen Auftrag auf physischem NTFS bis zur Zielübernahme prüfen. Bei einem belegten Ziel oder defekten Symlink darf keine fremde Datei überschrieben werden. **FILE-06, FILE-09, REC-04, DEVICE-04** |
| Erneutes Auslösen derselben Kopie konnte einen zweiten Auftrag erzeugen, der auf den ersten wartete. Der Abschluss konnte zu lange auf 99 Prozent stehen. | Linux rc13 verwendet denselben gespeicherten Auftrag weiter. Der dokumentierte sichtbare Kopierlauf endete mit derselben Auftrags-ID, geprüften Daten, leerer Warteschlange und 100 Prozent. | F5 während eines laufenden oder pausierten Auftrags erneut auslösen. Kopieren nach einer unterbrochenen Zielübernahme fortsetzen und den Abstand zwischen übertragen und abgeschlossen beobachten. **JOB-01, JOB-04, JOB-05, REC-01, REC-03** |
| Bei einem erneuten Klick nach erfolgreicher Cloud-Anmeldung konnte eine weitere Anmeldung oder Verknüpfung entstehen. | Linux rc11 wählt den gerade gespeicherten Ort und öffnet ihn bei einem erneuten Klick. Die gezielten GUI-Prüfungen verwendeten teilweise kontrollierte Mount-Antworten. | Frische Anbieter-Anmeldung und den gespeicherten Ort aus der installierten App öffnen. Nach Neustart denselben Ort und dieselbe Dateiliste prüfen. **AUTH-01, AUTH-07, CLOUD-01** |
| Apple-Anmelde- und SMS-Schritte konnten schwer erreichbar sein oder Antworten falsch zuordnen. | Linux rc9/rc10 ergänzt eindeutige Pflichtfelder, SMS anfordern und erneut senden. Gezielte GUI-Prüfungen decken die Anforderungs- und Wiederholungszustände ab. | Mit einem getrennten iCloud-Testprofil falsches Passwort, falschen Code, Wiederholung und echte Dateiliste prüfen. Vorhandene normale Anmeldung bei der Fehlerprüfung erhalten. **AUTH-05, AUTH-06, CLOUD-11** |
| Ein visueller Drag-Start allein belegte noch keinen vollständigen Dateitransfer. | Neuere Qt-Prüfungen führen die Mausgeste bis zum Loslassen über Datei-, Listen- und Baumziele. Das Ergebnis externer Programme braucht einen eigenen sichtbaren Nachweis. | Aus dem Linux-Dateimanager in beide App-Bereiche und zurück ziehen. Kopieren, Verschieben und mehrere Dateien prüfen. Vorab den gezielten Testordner und danach Ergebnis und Inhalt festhalten. **FILE-03, FILE-05, PLACE-06, PLACE-07** |

[Linux-Testprotokoll](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/linux/TESTING.md) · [Linux-Änderungsprotokoll](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/linux/CHANGELOG.md)

## Priorisierte Nachtests und Korrekturziele

| Bereich | In der Linux-App nachstellen | Soll für eine nötige Korrektur |
| --- | --- | --- |
| **Paket und Ordnerzuordnung** · START-01 bis START-09 | Portable Ausgabe und Benutzerinstallation öffnen. Zweiten App-Aufruf, frisches und bestehendes Profil, Sonderzeichen und `inode/directory` prüfen. Normalen Ordner über den Linux-Schreibtisch öffnen und Zuordnung wiederherstellen. | Richtiger aktiver Bereich, vollständige Paketressourcen und exakter Rückbau der vorhandenen Zuordnung. START-03 bleibt auf Linux prüfpflichtig. |
| **Desktop, Orte und Dateieingabe** · NAV-01 bis NAV-11, PLACE-01 bis PLACE-08, FILE-03 bis FILE-05 | Drag-and-drop und Zwischenablage mit Nautilus oder dem vorhandenen Dateimanager in beiden Richtungen. Dateibaum, Hover, Scrollen, Modifizierertasten, Mehrfachauswahl und Login-Mounts prüfen. Direktverbindungen, lokale Sync-Ordner und externe Mounts getrennt erkennen. | Das gewählte Ziel erhält die richtigen Dateien. Der Quellzustand entspricht Kopier- oder Verschiebemodus. Ortseinträge lassen sich umbenennen und dauerhaft ausblenden. |
| **Konflikte, Kopieren und Wiederaufnahme** · FILE-01 bis FILE-12, JOB-01 bis JOB-13, REC-01 bis REC-12 | Lokaler Auftrag, SMB und Cloud mit gleichem Namen, abgelehnter Zielübernahme, Prozessabbruch oder Netzausfall kombinieren. Ein anderes Volume mit gleichem Mountpfad und eine geänderte Quelle prüfen. | Originale bleiben bei unklarem Abschluss erhalten. Derselbe Auftrag setzt am geprüften Zustand fort, ohne zweite Kopie. Zieldateien und Rücknahmedaten bleiben prüfbar. |
| **Historie und Rückgängig** · TRASH-01 bis TRASH-10 | Ersetzen und Verschieben mit Neustart und anschliessendem Rückgängig. Die zuletzt hinzugefügte Datei extern ändern. Abgeschlossene Vorgänge ausblenden und bei paginierten Ansichten 0, 1, 50 und 51 Einträge vergleichen. | Geschützte Ziele bleiben erhalten. Die Anzeige aktualisiert Karten und Seitenzahl. Offene Aufträge und Rückgängig-Belege bleiben nutzbar. |
| **Cloud und Anmeldung** · AUTH-01 bis AUTH-10, CLOUD-01 bis CLOUD-12 | OneDrive, Google Drive, Dropbox und iCloud direkt verbinden. Browserabbruch und Browser-Fallback, zweiten Google-Client, Apple-2FA und getrennten Tokenwiderruf prüfen. Cloud↔Cloud mit Ersetzen, Wiederaufnahme, Freigabe und Rückgängig prüfen. Für Freigaben danach die Anbieter-ID verifizieren. | Klare und lokalisierte Meldung, Wiederanmeldung am betroffenen Ort, keine ungewollte Abmeldung. Eine nur lokal vorhandene Schreibcache-Datei gilt erst nach Anbieterbeleg als veröffentlicht. |
| **SMB/NAS und Server** · SERVER-01 bis SERVER-09 | SMB über IP oder Hostname verbinden. Freigaben anzeigen und konfigurieren. NTFS/exFAT↔NAS kopieren und verschieben, einschliesslich Unicode-Namen, Netzunterbrechung und Zugriffsfehler. SFTP-Hostschlüssel, Schlüssel und Agent sowie FTPS-Zertifikatsfehler prüfen. | Kein Erfolg ohne bestätigten Zielinhalt. Unbekannter oder geänderter Hostschlüssel wird erklärt. Ersatz und Fortsetzung bleiben sicher. WebDAV ist ausgenommen. |
| **NTFS und Geräte** · DEVICE-01 bis DEVICE-06 | Physisches NTFS und exFAT, von Linux erkannte USB-Geräte und bei Verfügbarkeit angeschlossene Mobilgeräte mit kleinem Roundtrip prüfen. Sicheres Trennen aus OpenCommander und Datenträgerverlust während eines Testauftrags ausüben. | Aufnahme in «Orte», korrekter Zugriff und überprüfbarer Zustand nach Trennung. Treiber und Mounttyp protokollieren. Gerätespezifische Einschränkungen genau benennen. |
| **Vorschau, Archive und Werkzeuge** · MEDIA-01 bis MEDIA-12, ARCH-01 bis ARCH-08, TOOLS-01 bis TOOLS-09 | Lokale und Cloud-Medien, Vorschauabbruch, Cache, Grössenlimit und defekte Dateien prüfen. Archivpfade und symbolische Links schützen. Suche im aktiven Pfad, Ergebniswege, Vergleich nach Inhalt und Vorschau beim Mehrfachumbenennen prüfen. | Keine verspätete Vorschau für eine bereits verlassene Datei. Keine Extraktion ausserhalb des Ziels. Fehlerhafte Umbenennungspläne bleiben ohne Datenänderung. |
| **Schutz und Belastung** · PROP-01 bis PROP-08, SAFE-01 bis SAFE-09 | Datei- und Verzeichnisrechte, optionale Schlüsselbundspeicherung, Paketprüfsumme, viele Einträge und einen kurzen realen Netzwechsel testen. Verlauf und sichtbare Bedienbarkeit protokollieren. | Zugangsdaten bleiben geschützt. Grosse Listen blockieren die Bedienung nicht. Tests messen den jeweils betroffenen Ablauf. SAFE-06 läuft mit höchstens 500 MB in der physischen App. |

## Sichtbare Lücken und abweichende Systemwege

- **Link auf haenggi.vip.** Im geprüften Qt-Anwendungscode des Referenzstands wurde der gewünschte Link nicht gefunden. Im aktuellen Linux-Paket nachsehen und ihn bei Bedarf in Hilfe oder Info ergänzen. **SAFE-09**
- **Cloud-Dienste auf Linux.** GNOME Online Accounts/GVFS und die direkte `rclone`-Verbindung haben unterschiedliche Einrichtungswege. Beide prüfen, soweit die Desktop-Sitzung den jeweiligen Weg anbietet. Die aktive Ortsidentität und die Möglichkeit zur Wiederanmeldung getrennt erfassen. Eine frühere Anbieterfreigabe gilt für den damals geprüften OAuth-Client. **AUTH-01, AUTH-07, AUTH-09, CLOUD-08**
- **Linux-Unterstützung nach Umgebung.** Der dokumentierte x86_64-Build verwendet die Ubuntu-24.04-Basis mit glibc 2.39. Halte Desktop-Sitzung, Dateimanager, NTFS-Treiber und Gerätetypen fest. Andere Distributionen, Architekturen oder Treiber nur mit eigenem Nachweis als geprüft ausweisen. [Linux-Paketdokumentation](https://github.com/Niclas85/OpenCommander/blob/4f8a05db4085697646bb1a543f1fc9591d18f62e/linux/README.md)

## Vollständiger Linux-Fallindex

Der Index folgt dem unveränderten Linux-Referenzplan im Paket. [Linux-Abnahme-CSV](linux-abnahmefaelle.csv) enthält die ausführlichen, zur Abnahme vorgesehenen Schritte und Felder für das tatsächliche Ergebnis. Der aktuelle Linux-Status wird erst nach Prüfung eingetragen.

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
| SERVER-08 | P0 | SMB/NAS auf Linux |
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
| SAFE-06 | P0 | Kurzer Funktionslauf mit Netzwechsel |
| SAFE-07 | P1 | Wiederholtes Öffnen/Schließen |
| SAFE-08 | P0 | Automatisierte Regression |
| SAFE-09 | P1 | Handbuch offline und Paketvollständigkeit |
