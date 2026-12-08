# OpenCommander macOS – vollständiger Abnahmebericht

**Abnahme am 8. Dezember 2026 abgeschlossen. Alle 157 Mac-Prüffälle sind bestanden.** Installiert und geprüft ist der signierte und notarisierte **Build 695** unter `/Applications/OpenCommander.app`.

Die Fall-IDs folgen dem Linux-Referenzplan des Branches `codex/linux-desktop` auf `4f8a05d`. Zu jedem Fall nennt dieser Bericht den Prüfablauf, das beobachtete Ergebnis und die Belegverweise. Die Abnahme beruht auf mehreren Builds und auf nativen Mac-App-Läufen, Hardware- und Providerprüfungen sowie gezielten Prüfungen mit kontrollierten Fehlern. Der separat ausgewiesene Installationsnachtest bezieht sich auf Build 695. Detaillierte Varianten, Builds und Belegpfade stehen im [Mac-Abnahmeprotokoll](mac-linux-acceptance-ledger-2026-10-18.json).

WebDAV und START-03, die automatische Ordneröffnung aus dem macOS-Schreibtisch, sind auf Nutzerentscheid ausgenommen. SERVER-08 deckt SMB/NAS ab. SAFE-06 verwendet den vereinbarten kurzen Funktionslauf mit höchstens 500 MB in der App auf dem physischen Mac. MEDIA-09 kombiniert sichtbare Vorschautests mit kleinen Dateien und Video-Grenzprüfungen anhand der Anbietermetadaten.

### Abschlussnachtest von Build 695

- **Installation.** Die Developer-ID-Signatur und Gatekeeper-Prüfung des installierten Pakets bestanden. Die Mac-Startsitzung und die erfassten Cloud- und Warteschlangendaten blieben beim Update gleich.
- **Ordner aus dem Finder öffnen.** Der Finder-Dienst «In OpenCommander öffnen» übergab einen eigenen Schreibtischordner an den aktiven Dateibereich. Die enthaltene Testdatei war sichtbar. Der andere Bereich blieb an seinem bisherigen Ort.
- **NTFS auf Elements.** Auf dem physischen Laufwerk wurden 4’096 Testbytes geschrieben, synchronisiert, umbenannt und bytegenau zurückgelesen. Die Testdatei wurde anschliessend entfernt.

[Installations- und NTFS-Nachweis](releases/build-695-post-install-proof.json)

### Seit dem Stand von 143 bestandenen Fällen

- [CLOUD-10](#cloud-10) belegt die Freigaberegeln und den sichtbaren Abbruch nach tatsächlich bestätigter OneDrive-Lesefreigabe.

- [CLOUD-08](#cloud-08) und [CLOUD-12](#cloud-12) belegen den letzten externen Live-Mount mit OneDrive und die unabhängige Kontrolle der Schreibcache-Synchronisierung.

- [CLOUD-04](#cloud-04) belegt den kontrollierten Netzausfall mit Wiederaufnahme bei allen vier direkten Cloud-Diensten.

- [CLOUD-03](#cloud-03) belegt die Grundoperationen und die Link-Ablehnung für alle vier Cloud-Dienste.

- [CLOUD-01](#cloud-01) belegt die erste Cloud-Liste und die erneute Navigation. Der iCloud-Nachtest prüfte ausdrücklich, dass nach dem Start ein erst zwischenzeitlich angelegter Eintrag erscheint.
- [MEDIA-06](#media-06) belegt, dass die Vorschau beim Weiterblättern einen laufenden iCloud-Abruf beendet und beim Schliessen keine verspätete Anzeige öffnet.
- [MEDIA-12](#media-12) belegt die Wiederverwendung unveränderter iCloud-Miniaturen und das Nachladen beim Scrollen.

- [AUTH-06](#auth-06) deckt falschen iCloud-Bestätigungscode, abgelaufene Sitzung und verweigerten iCloud-Drive-Webzugriff ab.
- [AUTH-09](#auth-09) belegt den Wechsel zwischen zwei eigenen Google-OAuth-Registrierungen und den Zugriff nach App-Neustart.
- [CLOUD-05](#cloud-05) belegt einen echten Dropbox-Tokenwiderruf mit Reparatur und Wiederherstellung desselben Orts.
- [MEDIA-09](#media-09) deckt Grössen- und Zeitlimits mit Live-Vorschauen und der vereinbarten Metadatenprüfung ab.

## Abdeckung nach Funktionsbereich

| Bereich | Bestanden | Gesamt |
| --- | ---: | ---: |
| [Installation, Start und Integration](#gruppe-01) | 8 | 8 |
| [Navigation und Dateibereiche](#gruppe-02) | 11 | 11 |
| [Orte, Symbole und Reihenfolge](#gruppe-03) | 8 | 8 |
| [Dateiaktionen und Konflikte](#gruppe-04) | 12 | 12 |
| [Warteschlange, Parallelität und Bedienbarkeit](#gruppe-05) | 13 | 13 |
| [Neustart, Unterbrechung und Datenintegrität](#gruppe-06) | 12 | 12 |
| [Papierkorb, Historie und Rückgängig](#gruppe-07) | 10 | 10 |
| [Cloud-Anmeldung und Profilverwaltung](#gruppe-08) | 10 | 10 |
| [Cloud-Dateien, Live-Zugriff und Freigaben](#gruppe-09) | 12 | 12 |
| [SFTP, FTP, FTPS und Netzwerkorte](#gruppe-10) | 9 | 9 |
| [Datenträger und Dateisysteme](#gruppe-11) | 6 | 6 |
| [Vorschau, Thumbnails und Medien](#gruppe-12) | 12 | 12 |
| [Archive und sichere Extraktion](#gruppe-13) | 8 | 8 |
| [Suche, Vergleich und Mehrfach-Umbenennen](#gruppe-14) | 9 | 9 |
| [Eigenschaften, Einstellungen und Ergonomie](#gruppe-15) | 8 | 8 |
| [Sicherheit, Leistung und Dauerbetrieb](#gruppe-16) | 9 | 9 |
| **Gesamt** | **157** | **157** |

## Korrekturen und Verbesserungen

Die 157 Mac-Prüffälle verweisen auf 297 unterschiedliche Regressions-IDs. Dazu zählen Produktkorrekturen, Anpassungen am Testablauf und gezielte Nachtests. Die Zahl erfasst verknüpfte Regressionseinträge. Die vollständige Zuordnung steht im [plattformübergreifenden Register](cross-platform-regressions.md) und im [Fallexport](macos-acceptance-findings-for-windows.json).

### Orte, Bedienung und Anmeldung

- **Zieltreue bei Tastaturbefehlen.** Dateiaktionen orientieren sich am aktiven Dateibereich. Der Nachtest prüfte auch Leertaste für Vorschau und das Umschalten versteckter Dateien. [NAV-01](#nav-01), [PROP-05](#prop-05) · REG-XP-099
- **Mehrfachauswahl beim Rechtsklick.** FTP, SFTP und FTPS behalten bei einem Rechtsklick auf ein bereits markiertes Element die übrige Auswahl. Ein Klick auf eine unmarkierte Datei kann weiterhin gezielt deren Eigenschaften öffnen. [SERVER-07](#server-07), [PROP-01](#prop-01) · REG-XP-102
- **Scrollleisten und kleine Fenster.** Die Regression prüft, dass sich die Scrollleiste in der Dateiliste und in den Orte-Einstellungen mit der Maus bewegen lässt. Die Mac-Abnahme prüfte kleine Fenster und mehrere physische Skalierungen. [PROP-06](#prop-06) · REG-XP-010
- **iCloud in «Verbindungen».** Der direkte iCloud-Einstieg erscheint im Verbindungsfenster. Die Apple-Anmeldung, Weiterleitung ins Dateifenster und Online-Pfad wurden mit einem eigenen Testobjekt geprüft. [AUTH-05](#auth-05), [CLOUD-11](#cloud-11) · REG-XP-117
- **Gerätecode bei OneDrive.** Der Dialog zeigt den Code vor dem Browserwechsel an und kopiert ihn beim Öffnen der Microsoft-Seite. Build 681 zeigte nach der frischen Anmeldung die echte Dateiliste und stellte die Verbindung nach dem App-Neustart wieder her. Build 683 ergänzte den direkten Einstieg unter «Neue Verbindung → OneDrive online». [AUTH-01](#auth-01) · REG-XP-115, REG-XP-153
- **Fehlermeldungen bei Anmeldung und Wiederverbindung.** Defekte gespeicherte Profile werden einzeln behandelt. Abgelehnte Anmeldungen, ungültige Antworten und falsche Passwörter erhalten eigene verständliche Meldungen. Bei app-spezifischen Aufforderungen wird die Anmeldung in der App fortgesetzt. [AUTH-03](#auth-03), [CLOUD-05](#cloud-05), [AUTH-06](#auth-06) · REG-XP-114, REG-XP-116, REG-XP-138, REG-XP-093
- **Verbindungseditor und sichere Freigabe.** Serverprofile lassen sich mit vorausgefüllten Daten reparieren. Freigabeaufrufe sind an die bestätigte Anbieter-Objekt-ID gebunden. Ein Dateiname allein reicht nach einem Austausch des Objekts nicht aus. [SERVER-09](#server-09), [CLOUD-09](#cloud-09), [CLOUD-10](#cloud-10) · REG-CLOUD-42, REG-XP-119

### Dateioperationen und Warteschlange

- **Seitennavigation der Historie.** Die Steuerelemente erscheinen ab zwei Seiten. Der gezielte Swift-Test prüfte die Schwelle von 50 auf 51 Einträge und die lückenlose Reihenfolge für 1’000 Einträge. Am 7. Dezember zeigte der notarisiert geprüfte Mac-Build 678 nach einer Kopie «2 / 2 · 51». Ein anschliessendes Rückgängig liess die Navigation sofort verschwinden. Nach «Alle abgeschlossenen entfernen» war die Übertragungsliste leer und alle 50 Historieneinträge waren erhalten. Build 678 wurde danach installiert und geöffnet. Build 627 ist als Rückrollkopie vorhanden. Die Mac-Startsitzung blieb dieselbe. [TRASH-09](#trash-09)
- **Drag-and-drop und Zielordner.** Dateien lassen sich zwischen Bereichen und mit externen Programmen übertragen. Die dokumentierten Tests prüfen Dateirepräsentation, Kopieren, Verschieben, Modifizierertasten und Finder-Import beziehungsweise -Export. Das versehentliche Übernehmen eines Ortslabels als Dateiinhalt wurde korrigiert. [FILE-03](#file-03), [FILE-05](#file-05), [PLACE-07](#place-07)
- **Fortschritt und Restzeit.** Die Karte zeigt Dateien und Bytes, Rate und Wartezeit je laufender Ordnerprüfung. Eine Restzeitschätzung für Ordner erscheint, wenn der Fortschritt der Dateien und der Bytes zusammenpasst. Der bestätigte Abschluss liefert den richtigen Dateizähler. [JOB-01](#job-01), [JOB-02](#job-02), [REC-03](#rec-03) · REG-QUEUE-07, REG-QUEUE-08, REG-NAS-27
- **Fortschritt bei der Cloud-Ordnerprüfung.** Im OneDrive-Test zeigte die Karte 99 Prozent bei 14 von 37 geprüften Dateien. Der korrigierte Quellstand berücksichtigt Datei- und Bytefortschritt und zeigt in diesem Zustand 37 Prozent. Der Komponenten-Nachtest bestand. [JOB-01](#job-01) · REG-XP-148
- **Pausieren und Fortsetzen.** Ein pausierter Auftrag behält die Reservierung seiner Pfade. Die Karte zeigt den blockierenden Auftrag. Die Fortsetzung desselben Cloud-Auftrags übernimmt den bestehenden Checkpoint und führt keine zweite Kopie desselben Auftrags ein. [JOB-04](#job-04), [JOB-05](#job-05), [JOB-09](#job-09), [CLOUD-04](#cloud-04) · REG-XP-126
- **Sichere Fortsetzung nach Prozessabbruch.** Dauerhafte Belege unterscheiden bestätigte Zielveröffentlichung, Quellbereinigung und Historie. Nach einem Abbruch kann die App den alten Auftrag fortsetzen oder die bereits erfolgte Anbietermutation zuordnen. Eine später geänderte Quelle blockiert unzulässige Bereinigung. [REC-03](#rec-03), [REC-07](#rec-07), [REC-10](#rec-10) · REG-QUEUE-08, REG-XP-135, REG-XP-136
- **Verschieben mit Ersetzen zwischen Clouds.** Der sichtbare Google-Drive-zu-Dropbox-Nachtest belegte Zielersetzung, Entfernen der sichtbaren Quelle und Rückgängig nach App-Neustart. Unabhängige Prüfungen bestätigten die ursprünglichen IDs und Bytes nach Rückgängig. Weitere Varianten stehen in CLOUD-03. [CLOUD-03](#cloud-03), [TRASH-05](#trash-05) · REG-XP-097
- **Historie und Wiederherstellung.** Vorgangszeit, betroffene Pfade und verfügbarer Rückgängig-Knopf sind einsehbar. Bei Teilfehlern bleiben die noch rückgängig machbaren Schritte dokumentiert. Die Historie lädt grosse Bestände seitenweise. [TRASH-07](#trash-07), [TRASH-08](#trash-08), [TRASH-09](#trash-09), [TOOLS-08](#tools-08)
- **Leere Cloud-Ordner wiederherstellen.** OneDrive meldete nach einem bestätigten Anlegen fälschlich einen Fehler. Beim iCloud-Fall meldete rclone eine leere Sicherungskopie als erfolgreich, ohne den Ordner anzulegen. Die Korrektur erstellt den leeren Sicherungsordner ausdrücklich und prüft ihn vor dem Wiederherstellen. Build 674 bestand den sichtbaren iCloud-Nachtest. [CLOUD-03](#cloud-03), [TRASH-05](#trash-05) · REG-XP-103, REG-XP-120, REG-XP-147

### Cloud, Vorschau und Suche

- **Zwei gleichzeitige Cloud-Listen.** Gleiche Anfragen können denselben Abruf verwenden. Eine überholte Antwort darf entfernte Dateien nicht wieder anzeigen oder einen inzwischen lokalen Bereich verändern. Kontoprüfung und Anbieterzugriff erhalten nachvollziehbare Fristen. [NAV-10](#nav-10), [TRASH-03](#trash-03), [CLOUD-02](#cloud-02), [CLOUD-07](#cloud-07) · REG-CLOUD-43, REG-CLOUD-44, REG-CLOUD-45, REG-CLOUD-46
- **Sichtbare Verbindungsfehler bei iCloud.** Apples Gerätefreigabe wird bei der Anmeldung und beim Öffnen gespeicherter Verbindungen als solche angezeigt. Auch der Fall mit absichtlich falschem Code, abgelaufener Sitzung und fehlender Webfreigabe ist inzwischen vollständig in AUTH-06 bestanden. [AUTH-06](#auth-06) · REG-XP-142
- **Google-Ordner und native Dokumente.** Gemischte Drive-Ordner werden beim Umbenennen und Wiederherstellen an Anbieter-IDs gebunden. Die Testbelege verfolgen den Zustand nach verlorener Anbieterantwort und die Wiederherstellung des ursprünglichen Objekts. [CLOUD-03](#cloud-03), [REC-03](#rec-03) · REG-GDOC-08, REG-GDOC-09
- **Vorschau und Dateitypen.** JPG, PNG, WebP und GIF öffnen im Viewer. Defekte Dateien melden verständliche Fehler. Für unbekannte Binärdaten bleibt die Vorschau begrenzt. Verzögerte Vorschauabrufe erhalten eine Frist und lassen sich beenden. [MEDIA-01](#media-01), [MEDIA-03](#media-03), [MEDIA-06](#media-06), [MEDIA-09](#media-09), [MEDIA-10](#media-10) · REG-PREVIEW-02, REG-XP-133
- **iCloud-Miniaturen und Grössenlimit.** Die Miniaturversion kann bei iCloud eine geprüfte Serverrevision nutzen. Ein Austausch gleicher Grösse und Änderungszeit erhält damit eine neue Version. Das eigene Bild mit 128 MiB plus einem Byte löste im signierten Build 674 die sichtbare Grössenmeldung aus. Die native iCloud-Stichprobe bestätigte die Wiederverwendung einer unveränderten Miniatur ohne erneuten Download. [MEDIA-09](#media-09), [MEDIA-12](#media-12) · REG-XP-146
- **Suche, Vergleich und Mehrfach-Umbenennen.** Die Suche startet im aktiven Pfad und zeigt vollständige Ergebniswege. Der Vergleich erkennt ungleiche Daten bei gleicher Dateigrösse. Die Batch-Vorschau verweigert unsichere oder veraltete Pläne und erhält bei Teilfehlern die Rücknahmebelege. [TOOLS-01](#tools-01), [TOOLS-03](#tools-03), [TOOLS-05](#tools-05), [TOOLS-06](#tools-06), [TOOLS-07](#tools-07), [TOOLS-08](#tools-08)

### Datenträger, NAS und Archive

- **NTFS-Hilfsdienst und Treiberzuordnung.** Die Tests unterscheiden installierte App und tatsächlich geladenen FSKit-Treiber. Der Hilfsdienst wird vor der Benutzung geprüft. Freigabezustand und Fehlertexte sind dokumentiert. Physische Laufwerks- und Abbildtests bestätigten Schreiben und Rücklesen. [DEVICE-01](#device-01), [DEVICE-04](#device-04), [DEVICE-06](#device-06) · REG-XP-033, REG-XP-112, REG-XP-118, REG-XP-130
- **Sicheres Trennen und Laufwerksidentität.** Die App prüft aktive Aufträge und betroffene Partitionen vor dem Trennen. Bei Wiederaufnahme unterscheidet sie einen wieder verbundenen Datenträger von einem anderen Volume am gleichen Pfad. [AUTH-10](#auth-10), [DEVICE-02](#device-02), [DEVICE-03](#device-03), [REC-09](#rec-09) · REG-XP-128, REG-XP-132
- **SMB-Ordner und Unicode-Namenskonflikte.** Gleichwertige Unicode-Namen und reine Änderungen der Gross-/Kleinschreibung werden im Namensabgleich berücksichtigt. Ersetzen und Abschluss prüfen Quelle, Ziel und Ordnerinventar. Ein später hinzugefügter Eintrag darf bei der Nachprüfung nicht verschwinden. [FILE-12](#file-12), [SERVER-08](#server-08), [DEVICE-06](#device-06), [SAFE-06](#safe-06) · REG-NAS-26, REG-NAS-28, REG-XP-105, REG-XP-107, REG-XP-110
- **Symlinks und AppleDouble-Begleitdateien.** Kopieren behandelt einen hängenden Link als Link. Begleitdateien eines Links blockieren den Ordnerabschluss nicht. Der Abschluss vergleicht die erwartete Baumstruktur mit den zusätzlichen Metadaten des Volumes. [FILE-12](#file-12), [DEVICE-06](#device-06) · REG-XP-139, REG-XP-140, REG-XP-141
- **Direkter SMB-Abschluss und Cloud-Schreibcache.** Die Anzeige unterscheidet die bestätigte SMB-Veröffentlichung vom noch ausstehenden Schreiben eines externen Cloud-Caches. Beim iCloud-Mount erlaubte `locallocks` die benötigte Besitzmarkierung. Der native Nachtest bestätigte den späteren Providerabschluss bytegenau und zeigte den Schutz vor verfrühtem Rückgängig. [CLOUD-08](#cloud-08), [CLOUD-12](#cloud-12), [FILE-12](#file-12) · REG-XP-087, REG-XP-109, REG-XP-143, REG-XP-145
- **ZIP und sichere Extraktion.** Die App unterstützt die geprüften Archivformate, gezieltes Extrahieren, wiederherstellbare Konfliktbehandlung und schreibgeschützte Vorschau. Absolute Pfade, Traversal und gefährliche Sonderdateien werden im Test blockiert. [ARCH-01](#arch-01), [ARCH-04](#arch-04), [ARCH-05](#arch-05), [ARCH-06](#arch-06), [ARCH-08](#arch-08)
- **Eigenschaften nach Objektwechsel.** Die Berechnung der Ordnergrösse prüft die Identität vor und nach dem Zugriff. Wird der Ordner unter demselben Namen ersetzt, meldet der offene Dialog den Wechsel. Der neu geöffnete Dialog bezieht sich auf das neue Objekt. [PROP-01](#prop-01), [PROP-02](#prop-02), [PROP-03](#prop-03) · REG-PROP-01, REG-XP-098

## Die 157 bestandenen Fälle

Der Prüfablauf gibt die Schritte aus dem Referenzplan wieder. Mac-spezifische Wege sind dort benannt, wo sie im Bericht abweichen. Die Mac-Befunde nennen jeweils eine konkrete beobachtete Variante oder einen dokumentierten Schutzmechanismus. Die Anzahl der Belegverweise umfasst auch wiederverwendete Verweise aus früheren Läufen.

<a id="gruppe-01"></a>

### Installation, Start und Integration

<a id="start-01"></a>

#### START-01 – Start eines portablen oder getrennten App-Pakets

**Prüfablauf.** Mac-App aus dem signierten Paket bereitstellen → Aus der getrennten Testkopie starten → Build und Bedienbarkeit beider Bereiche prüfen.

**Mac-Befund.** Start des signierten Mac-Pakets aus einer getrennten Testkopie mit eigenem Profil und nutzbaren Dateibereichen. Ein späterer Prüfkandidat startete auch mit NTFS-Vorabprüfung und ausführbarem F5-Kopiervorgang.

**Protokoll.** 62 Belegverweise für START-01. Verknüpft mit REG-XP-037, REG-XP-042.

<a id="start-02"></a>

#### START-02 – Installation und Start im Benutzerkonto

**Prüfablauf.** Signierte Test-App in den Benutzerordner für Anwendungen kopieren → Aus Finder öffnen → Dateiaktion und bestehende Standardzuordnung prüfen.

**Mac-Befund.** Die signierte Test-App wurde ohne erhöhte Rechte aus dem Benutzerordner für Anwendungen per Finder geöffnet. Eine 44-Byte-Kopie stimmte exakt. Die Standardzuordnung blieb erhalten.

**Protokoll.** 8 Belegverweise für START-02.

<a id="start-04"></a>

#### START-04 – Standardprogramm ablehnen

**Prüfablauf.** Frisches Profil verwenden → Anfrage zur Standardzuordnung ablehnen → App neu öffnen und bisheriges Öffnen von Ordnern prüfen.

**Mac-Befund.** Die Ablehnung der Standardzuordnung bleibt im Profil gespeichert. Der bestehende Öffnungsweg wurde im Ablehnungsfall geprüft.

**Protokoll.** 4 Belegverweise für START-04.

<a id="start-05"></a>

#### START-05 – Zweite Instanz und Ordnerübergabe

**Prüfablauf.** App mit Testprofil starten → Dieselbe Installation erneut mit Testordner aufrufen → Zweites unabhängiges Profil starten.

**Mac-Befund.** Die zweite Instanz kann dasselbe Profil nicht gleichzeitig öffnen. Ein gehaltener Profilzugriff wurde abgewiesen. Die Übergabe an die laufende Instanz ist separat von der Standardzuordnung geprüft.

**Protokoll.** 29 Belegverweise für START-05. Verknüpft mit REG-NAV-04.

<a id="start-06"></a>

#### START-06 – Startargumente und Sonderzeichen

**Prüfablauf.** Ordner mit Umlauten, Leerzeichen und Shell-Sonderzeichen anlegen → Per absolutem Pfad und file://-URL öffnen → Ungültige URL übergeben.

**Mac-Befund.** Pfade mit Unicode und Shell-Sonderzeichen sowie kodierte lokale Datei-URLs führten zur richtigen Testdatei. Ungültige URLs und Pfade wurden abgefangen.

**Protokoll.** 13 Belegverweise für START-06. Verknüpft mit REG-NAV-03.

<a id="start-07"></a>

#### START-07 – Einstellungen nach Neustart

**Prüfablauf.** Sprache, Theme, Fenstergröße, Pane-Pfade und Baumweite ändern → Geordnet schließen → Erneut starten.

**Mac-Befund.** Deutsche Sprache, Dunkelmodus und die beiden Dateibereiche wurden nach regulärem App-Neustart wiederhergestellt. Ein fehlender letzter Ordner führte zum gespeicherten Ersatzpfad.

**Protokoll.** 17 Belegverweise für START-07. Verknüpft mit REG-NAV-03.

<a id="start-08"></a>

#### START-08 – Versionswechsel mit bestehendem Profil

**Prüfablauf.** Kopie eines bereinigten Testprofils mit Historie und pausiertem Auftrag verwenden → Neue Version starten → Historie und Warteschlange öffnen.

**Mac-Befund.** Der Wechsel zwischen Test-Builds übernahm bestehende Pfade, Einstellungen und gespeicherte Profile. Historie und pausierte Aufträge wurden ebenfalls bei einem isolierten Neustart geprüft.

**Protokoll.** 11 Belegverweise für START-08.

<a id="start-09"></a>

#### START-09 – Fehlende optionale Komponenten

**Prüfablauf.** Test-App mit fehlender optionaler Komponente starten → Verbindungen, ZIP und lokale Dateifunktionen prüfen → Komponentenspezifische Fehlermeldungen und Weiterbetrieb erfassen.

**Mac-Befund.** Fehlende optionale Komponenten wurden als eigener Fehlerzustand behandelt. Der Mac-Abgleich prüft den eingeschränkten Betrieb und die dazugehörigen Hinweise.

**Protokoll.** 6 Belegverweise für START-09.

<a id="gruppe-02"></a>

### Navigation und Dateibereiche

<a id="nav-01"></a>

#### NAV-01 – Unabhängige Bereiche und aktives Ziel

**Prüfablauf.** Links und rechts andere Ordner öffnen → Jeweils Bereich aktivieren → Auswahl und Pfad beobachten.

**Mac-Befund.** Die beiden Bereiche blieben unabhängig. Die aktive Auswahl war sichtbar und die Suche übernahm den Pfad des aktiven Bereichs.

**Protokoll.** 4 Belegverweise für NAV-01.

<a id="nav-02"></a>

#### NAV-02 – Ordnerbaum und lange Namen

**Prüfablauf.** Drei Ebenen mit langen Namen aufklappen → Baum verbreitern → Horizontal scrollen → Neu starten.

**Mac-Befund.** Ein dreistufiger Ordnerbaum mit langen Unicode-Namen war horizontal lesbar. Die eingestellte Teilerposition blieb nach Neustart erhalten.

**Protokoll.** 11 Belegverweise für NAV-02. Verknüpft mit REG-NAV-01.

<a id="nav-03"></a>

#### NAV-03 – Eine Ebene hoch und Herkunft markieren

**Prüfablauf.** In Unterordner wechseln → Alt+Hoch benutzen → Dasselbe per Schaltfläche wiederholen.

**Mac-Befund.** Schaltfläche und Tastenkürzel für «eine Ebene hoch» öffneten den Elternordner und markierten den Herkunftsordner unter 80 Einträgen.

**Protokoll.** 2 Belegverweise für NAV-03.

<a id="nav-04"></a>

#### NAV-04 – Zurück und Vorwärts

**Prüfablauf.** Drei Ordner besuchen → Zweimal zurück → Einmal vorwärts → Neuen Ordner besuchen.

**Mac-Befund.** Zurück und Vorwärts zeigten die erwarteten Pfade. Ein neuer Navigationszweig veränderte den gegenüberliegenden Bereich nicht.

**Protokoll.** 3 Belegverweise für NAV-04.

<a id="nav-05"></a>

#### NAV-05 – Pfad direkt eingeben

**Prüfablauf.** Pfadfeld über die macOS-Tastenkombination öffnen → Gültige, fehlende und unlesbare Pfade ausprobieren → Pfade mit Umlaut und Leerzeichen prüfen.

**Mac-Befund.** Cmd-Umschalt-G öffnete einen realen Unicode-Pfad. Ein fehlender Pfad liess die bisherige Ansicht stehen.

**Protokoll.** 9 Belegverweise für NAV-05. Verknüpft mit REG-NAV-02.

<a id="nav-06"></a>

#### NAV-06 – Sortieren und Filtern

**Prüfablauf.** Nach Name, Größe und Datum in beide Richtungen sortieren → Filter setzen und löschen.

**Mac-Befund.** Sortierung nach Name, Grösse und Datum in beiden Richtungen sowie Filter und Zähler wurden geprüft. Der Filter entfernte die nicht mehr sichtbare Auswahl aus der folgenden F5-Aktion.

**Protokoll.** 3 Belegverweise für NAV-06.

<a id="nav-07"></a>

#### NAV-07 – Mehrfachauswahl

**Prüfablauf.** Einzeln, mit Strg, mit Umschalt und Strg+A auswählen → Auswahl außerhalb und innerhalb des Filters prüfen.

**Mac-Befund.** Einfachauswahl, Cmd-Mehrfachauswahl, Umschalt-Bereich und Cmd-A im Filter wurden geprüft. F5 übernahm die erwartete Auswahl.

**Protokoll.** 3 Belegverweise für NAV-07.

<a id="nav-08"></a>

#### NAV-08 – Versteckte Dateien und Aktualisierung

**Prüfablauf.** Strg+H umschalten → Extern im Testordner Datei anlegen → Strg+R.

**Mac-Befund.** Einblenden und Ausblenden eigener versteckter Dateien sowie Aktualisierung wurden sichtbar nachgetestet, unter anderem für gewöhnliche Dateien mit dem Präfix ._.

**Protokoll.** 8 Belegverweise für NAV-08.

<a id="nav-09"></a>

#### NAV-09 – Kontextmenü auf Datei und leerer Fläche

**Prüfablauf.** Datei rechtsklicken → Leere Fläche rechtsklicken → Neuen Ordner dort anlegen.

**Mac-Befund.** «Informationen» im Dateikontextmenü bezog sich auf die angeklickte Datei. Das Menü auf leerer Fläche bot die passenden Ordneraktionen.

**Protokoll.** 2 Belegverweise für NAV-09.

<a id="nav-10"></a>

#### NAV-10 – Laden abbrechen und weiter navigieren

**Prüfablauf.** Langsame Testquelle öffnen → Laden stoppen → Sofort lokalen Ort öffnen → Alte Anfrage später fertig werden lassen.

**Mac-Befund.** Ein verzögerter echter Drive-Listenabruf wurde im Testbuild vor der Veröffentlichung gehalten. Die betroffene Ansicht liess sich schliessen, während die übrige Bedienung verfügbar blieb.

**Protokoll.** 46 Belegverweise für NAV-10. Verknüpft mit REG-NAS-05, REG-NAS-11, REG-NAV-01, REG-NAV-02, REG-NAV-03, REG-NAV-04.

<a id="nav-11"></a>

#### NAV-11 – Verbindung im Bereichstitel

**Prüfablauf.** Benannten Online-Ort öffnen → In Unterordner wechseln → Zum lokalen Ort wechseln.

**Mac-Befund.** Der Bereichstitel zeigte den gespeicherten Google-Drive-Namen und den aktuellen Unterpfad. Die Zuordnung wurde mit einer echten Testdatei bestätigt.

**Protokoll.** 3 Belegverweise für NAV-11.

<a id="gruppe-03"></a>

### Orte, Symbole und Reihenfolge

<a id="place-01"></a>

#### PLACE-01 – Ort direkt öffnen

**Prüfablauf.** Jeden sichtbaren Ort einmal anklicken.

**Mac-Befund.** Mehrere sichtbare Ortskürzel wurden einzeln geöffnet, darunter ein APFS-Favorit und echte Cloud-Verbindungen. Die erwarteten eigenen Testobjekte erschienen.

**Protokoll.** 8 Belegverweise für PLACE-01.

<a id="place-02"></a>

#### PLACE-02 – Dienstsymbole zuordnen

**Prüfablauf.** OneDrive, Google Drive, Dropbox, iCloud und SFTP/FTP anzeigen → Hell und dunkel vergleichen.

**Mac-Befund.** Die sichtbaren Symbole und Bezeichnungen für OneDrive, Google Drive, Dropbox, iCloud, SFTP und FTP wurden geprüft.

**Protokoll.** 4 Belegverweise für PLACE-02.

<a id="place-03"></a>

#### PLACE-03 – Mit Ziehbild umordnen

**Prüfablauf.** Ort nach links und rechts ziehen → Einfügemarkierung beobachten → Loslassen.

**Mac-Befund.** Orte liessen sich per Ziehen mit sichtbarer Einfügemarkierung umordnen. Der Abschluss der Geste zeigte die gespeicherte Reihenfolge sofort.

**Protokoll.** 2 Belegverweise für PLACE-03.

<a id="place-04"></a>

#### PLACE-04 – Reihenfolge per Kontextmenü

**Prüfablauf.** Ersten, mittleren und letzten Ort rechtsklicken → Nach links/rechts verwenden.

**Mac-Befund.** «Nach links» und «Nach rechts» im Kontextmenü änderten die Position. Am Listenrand war die unzulässige Richtung deaktiviert.

**Protokoll.** 2 Belegverweise für PLACE-04.

<a id="place-05"></a>

#### PLACE-05 – Reihenfolge dauerhaft speichern

**Prüfablauf.** Orte umordnen → App neu starten → Gerät abziehen und wieder anschließen.

**Mac-Befund.** Die geänderte Reihenfolge von Mac und OneDrive blieb beim Neustart der getrennten Test-App erhalten.

**Protokoll.** 2 Belegverweise für PLACE-05.

<a id="place-06"></a>

#### PLACE-06 – Geräteaktualisierung während Ziehen

**Prüfablauf.** Ort ziehen und halten → Testgerät anschließen → Ziehen abschließen.

**Mac-Befund.** Ein Testdatenträger erschien während einer laufenden Orts-Ziehgeste. Das Ablegen aktualisierte die Ortsliste und erhielt beide geöffneten Pfade. Auch der Abbruch wurde geprüft.

**Protokoll.** 2 Belegverweise für PLACE-06.

<a id="place-07"></a>

#### PLACE-07 – Datei nicht als Ort verschieben

**Prüfablauf.** Testdatei auf Orte-Leiste ziehen → Escape bei einer Orts-Ziehaktion drücken.

**Mac-Befund.** Das Ziehen einer Datei auf die Ortsleiste veränderte weder Reihenfolge noch Pfade. In der Gegenrichtung wurde ein versehentlicher Textimport aus dem Ortslabel korrigiert.

**Protokoll.** 3 Belegverweise für PLACE-07.

<a id="place-08"></a>

#### PLACE-08 – Favorit bearbeiten, ausblenden, entfernen

**Prüfablauf.** Testfavorit umbenennen → Ausblenden/einblenden → Verknüpfung entfernen.

**Mac-Befund.** Bearbeiten, Ausblenden und Entfernen von Verknüpfungen waren über die Oberfläche erreichbar. Der Nachtest umfasste eigene Cloud- und SFTP-Profile.

**Protokoll.** 5 Belegverweise für PLACE-08.

<a id="gruppe-04"></a>

### Dateiaktionen und Konflikte

<a id="file-01"></a>

#### FILE-01 – Kopieren mit F5

**Prüfablauf.** Datei und Ordner auswählen → F5 → Ziel und Abschluss prüfen.

**Mac-Befund.** F5 wurde über mehrere Speicherarten geprüft, darunter ein Nachtest mit FSKit-NTFS. Zielbytes und Fortbestand der Kopierquelle wurden kontrolliert.

**Protokoll.** 24 Belegverweise für FILE-01. Verknüpft mit REG-CLOUD-02, REG-ARCH-05, REG-QUEUE-05, REG-XP-066, REG-XP-067.

<a id="file-02"></a>

#### FILE-02 – Verschieben mit F6

**Prüfablauf.** Datei und Ordner auswählen → F6 → Innerhalb und zwischen Testdateisystemen wiederholen.

**Mac-Befund.** F6 und Rückgängig wurden auf APFS geprüft. Ordner und Dateien wurden ausserdem in beide Richtungen zwischen APFS und einem NTFS-Testabbild verschoben.

**Protokoll.** 5 Belegverweise für FILE-02. Verknüpft mit REG-QUEUE-05.

<a id="file-03"></a>

#### FILE-03 – Drag-and-drop folgt Toggle

**Prüfablauf.** Toggle Kopieren setzen und ziehen → Toggle Verschieben setzen und andere Datei ziehen.

**Mac-Befund.** Drag-and-drop wurde in der App und mit externen Programmen geprüft. Die Testbelege erfassen Kopieren, Verschieben, Modifizierertasten sowie einen sichtbaren Dropbox-Export.

**Protokoll.** 203 Belegverweise für FILE-03. Verknüpft mit REG-DROP-01, REG-DROP-02, REG-DROP-03, REG-DROP-04, REG-DROP-05, REG-DROP-06.

<a id="file-04"></a>

#### FILE-04 – F5/F6 unabhängig vom Toggle

**Prüfablauf.** Toggle Verschieben setzen → F5 → Toggle Kopieren setzen → F6.

**Mac-Befund.** F5 kopierte bei aktivem Verschieben-Schalter. F6 verschob bei aktivem Kopieren-Schalter. Rückgängig stellte den geprüften Ausgangszustand wieder her.

**Protokoll.** 3 Belegverweise für FILE-04.

<a id="file-05"></a>

#### FILE-05 – Zwischenablage

**Prüfablauf.** Strg+C/Strg+V in anderen Bereich → Strg+X/Strg+V → Einfügen per Kontextmenü.

**Mac-Befund.** Cmd-C/Cmd-V, Cmd-X/Cmd-V und «Einfügen» im Kontextmenü wurden mit getrenntem Bytevergleich geprüft. Ausschneiden behielt die Quelle bis zur bestätigten Zielaktion.

**Protokoll.** 21 Belegverweise für FILE-05. Verknüpft mit REG-NAS-19.

<a id="file-06"></a>

#### FILE-06 – Lokaler Namenskonflikt

**Prüfablauf.** Gleichnamige unterschiedliche Dateien vorbereiten → Je einen Durchlauf Behalten, Ersetzen und Abbrechen.

**Mac-Befund.** Namenskonflikte wurden mit eigenen Vergleichsdateien geprüft. Der native Nachtest umfasste auch eine Finder-Option-Ziehgeste mit zwei ausgewählten Dateien.

**Protokoll.** 15 Belegverweise für FILE-06. Verknüpft mit REG-DROP-01, REG-FS-01, REG-QUEUE-02.

<a id="file-07"></a>

#### FILE-07 – Online-Namenskonflikt

**Prüfablauf.** Datei auf Online-Ziel mit vorhandenem Namen kopieren → Zweite Kopie starten.

**Mac-Befund.** Eine lokale Datei wurde per F5 auf einen bereits belegten Namen im eigenen Dropbox-Testordner kopiert. Die dokumentierten Varianten prüfen die Konfliktentscheidung und den Erhalt der Inhalte.

**Protokoll.** 63 Belegverweise für FILE-07. Verknüpft mit REG-CLOUD-01, REG-CLOUD-04, REG-CLOUD-07, REG-GDOC-04, REG-GDOC-05.

<a id="file-08"></a>

#### FILE-08 – Umbenennen und neuer Ordner

**Prüfablauf.** F2 mit Unicode verwenden → Bestehenden Namen und ungültigen Namen versuchen → Strg+Umschalt+N.

**Mac-Befund.** F2 benannte eine Unicode-Datei bytegenau um. Ein vorhandener Dateiname und ein Name mit Pfadbestandteilen wurden abgewiesen. Ordneranlage war Teil des Ablaufs.

**Protokoll.** 6 Belegverweise für FILE-08.

<a id="file-09"></a>

#### FILE-09 – Gefährliche Pfadkombinationen

**Prüfablauf.** Ordner in eigenen Unterordner kopieren/verschieben → Identische Quelle und Ziel → Ziel über Symlink-Alias wählen.

**Mac-Befund.** Identische Quelle und Ziel, ein Zielordner unterhalb der Quelle und ein entsprechender Symlink-Umweg wurden vor dem Start des Auftrags abgelehnt.

**Protokoll.** 3 Belegverweise für FILE-09.

<a id="file-10"></a>

#### FILE-10 – Öffnen und Öffnen mit

**Prüfablauf.** Text und Bild per Enter öffnen → Rechtsklick Öffnen mit → Alternative Anwendung wählen.

**Mac-Befund.** Öffnen und «Öffnen mit» wurden mit lokalen Testobjekten unterschiedlicher Typen, Namen und Grössen geprüft. Die Tests umfassten auch macOS-App-Zuordnung.

**Protokoll.** 37 Belegverweise für FILE-10. Verknüpft mit REG-OPEN-01, REG-GDOC-07, REG-OPEN-02.

<a id="file-11"></a>

#### FILE-11 – Fehlende Rechte und voller Datenträger

**Prüfablauf.** Kopie nach R → Auf kleines Test-Volume bis Platzmangel kopieren.

**Mac-Befund.** Ein echtes volles HFS+-Testabbild lieferte den Speicherfehler. Die Quelle blieb exakt und am öffentlichen Ziel erschien keine unvollständige Datei.

**Protokoll.** 5 Belegverweise für FILE-11.

<a id="file-12"></a>

#### FILE-12 – NAS-Metadatenfehler als Regression

**Prüfablauf.** D1 inklusive JPG/WebP von Cloud auf SMB/GVFS kopieren → Inhalt unabhängig prüfen.

**Mac-Befund.** NAS-Fehler bei Metadaten und Abschlussprüfung wurden mit eigenen Daten reproduziert. Die Nachtests unterscheiden Dateiinhalt, Begleitdateien und Ordnerstruktur.

**Protokoll.** 302 Belegverweise für FILE-12. Verknüpft mit REG-NAS-01, REG-NAS-08, REG-CLOUD-10, REG-NAS-14, REG-NAS-16, REG-NAS-17, REG-NAS-18, REG-NAS-21, REG-NAS-23, REG-NAS-26.

<a id="gruppe-05"></a>

### Warteschlange, Parallelität und Bedienbarkeit

<a id="job-01"></a>

#### JOB-01 – Fortschritt vollständig

**Prüfablauf.** Große Datei und viele kleine Dateien kopieren → Planen, Kopieren und Abschluss beobachten.

**Mac-Befund.** Die Auftragsanzeige wurde für Dateizähler, Bytes, Fortschritt, Rate und Restzeit abgeglichen. 100 Prozent wird erst nach dem bestätigten Abschluss ausgewiesen.

**Protokoll.** 415 Belegverweise für JOB-01. Verknüpft mit REG-NAS-07, REG-NAS-12, REG-CLOUD-10, REG-CLOUD-19, REG-CLOUD-21, REG-CLOUD-22, REG-CLOUD-23, REG-CLOUD-24, REG-CLOUD-33, REG-NAS-26, REG-QUEUE-07, REG-NAS-27, REG-QUEUE-08, REG-XP-148.

<a id="job-02"></a>

#### JOB-02 – Zeitformate und Grenzwerte

**Prüfablauf.** Kontrollierte Testwerte unter/über 60 s, 60 min und 24 h anzeigen lassen.

**Mac-Befund.** Zeitformate und Grenzwerte wurden mit den Linux-Testvektoren verglichen, einschliesslich deutscher und englischer Ausgabe.

**Protokoll.** 46 Belegverweise für JOB-02.

<a id="job-03"></a>

#### JOB-03 – Mehrere Aufträge und Parallelität

**Prüfablauf.** Vier unabhängige Jobs einstellen → Parallelität 1, 2 und 4 prüfen.

**Mac-Befund.** Mehrere Aufträge und die Parallelitätsgrenze wurden mit isolierter Cloud-Warteschlange und kontrollierten Transporten geprüft.

**Protokoll.** 35 Belegverweise für JOB-03.

<a id="job-04"></a>

#### JOB-04 – Überlappende Pfade schützen

**Prüfablauf.** Kopieren und Verschieben mit überlappender Quelle/Ziel einreihen → Unabhängigen Job ergänzen.

**Mac-Befund.** Eine Kopie und ein Verschieben derselben Quelle liefen geordnet. Das Pausieren hielt die Reservierung aufrecht und schützte den überlappenden Pfad.

**Protokoll.** 11 Belegverweise für JOB-04. Verknüpft mit REG-NAS-05.

<a id="job-05"></a>

#### JOB-05 – Pausierte Aufträge reservieren Pfade

**Prüfablauf.** Kopie pausieren → Quelle entfernen/verschieben anfordern → Kopierauftrag abbrechen.

**Mac-Befund.** Pausierte Aufträge reservierten ihre Pfade über die Pause hinaus. Die Karten zeigten den blockierenden Auftrag mit Namen und ID an.

**Protokoll.** 124 Belegverweise für JOB-05. Verknüpft mit REG-QUEUE-02, REG-NAS-02, REG-NAS-05, REG-QUEUE-03.

<a id="job-06"></a>

#### JOB-06 – GUI während langsamer Kopie

**Prüfablauf.** Große Online-Kopie starten → Einstellungen, Orte, Menüs und lokalen Ordner öffnen → Fenster bewegen.

**Mac-Befund.** Während einer langsamen Kopie blieben beide Dateibereiche bedienbar. Navigation und Schliessen änderten das gespeicherte Auftragsziel nicht.

**Protokoll.** 125 Belegverweise für JOB-06. Verknüpft mit REG-NAS-05.

<a id="job-07"></a>

#### JOB-07 – Einzelne Pause reagiert

**Prüfablauf.** Aktiven Job pausieren → Andere Jobs beobachten → Gespeicherten Status abwarten.

**Mac-Befund.** Das Pausieren eines einzelnen nativen Auftrags speicherte den Fortschritt, während ein unabhängiger Auftrag weiterlief.

**Protokoll.** 11 Belegverweise für JOB-07. Verknüpft mit REG-NAS-22.

<a id="job-08"></a>

#### JOB-08 – Abbrechen reagiert

**Prüfablauf.** Aktiven und wartenden Job jeweils abbrechen → Unabhängige Kopie beobachten.

**Mac-Befund.** Der Abbruch wurde mit getrennten Zielverzeichnissen und verifiziertem Testbestand geprüft. Dateiprüfsummen dienten zur Kontrolle der betroffenen und unbeteiligten Daten.

**Protokoll.** 12 Belegverweise für JOB-08. Verknüpft mit REG-NAS-03.

<a id="job-09"></a>

#### JOB-09 – Alle pausieren und fortsetzen

**Prüfablauf.** Drei laufende/wartende Jobs → Alle pausieren → Alle fortsetzen.

**Mac-Befund.** «Alle pausieren» speicherte die Pausen. Wiederholtes «Alle fortsetzen» erzeugte keine doppelten Aufträge.

**Protokoll.** 17 Belegverweise für JOB-09. Verknüpft mit REG-QUEUE-06.

<a id="job-10"></a>

#### JOB-10 – Einzelnen Vorgang minimieren

**Prüfablauf.** Zwei Jobs starten → Eine Karte einklappen → Andere öffnen → Wieder ausklappen.

**Mac-Befund.** Die Detailansicht einzelner Auftragskarten liess sich unabhängig einklappen. Fortsetzen war auch nach regulärem Neustart erreichbar.

**Protokoll.** 7 Belegverweise für JOB-10.

<a id="job-11"></a>

#### JOB-11 – Viele Karten und globale Ansicht

**Prüfablauf.** 20 Testaufträge anlegen → Liste scrollen → Gesamte Übersicht ein-/ausklappen → Fertige Einträge ausblenden/leeren.

**Mac-Befund.** Viele wiederhergestellte Aufträge blieben in der globalen Ansicht erreichbar. Ein nativer Lauf schloss 20 pausierte Testaufträge mit exakten Zielbytes ab.

**Nachtest in Build 683.** Das isolierte Mac-Profil zeigte Seite 2 von 2 mit 66 Aufträgen. «Alle abgeschlossenen entfernen» blendete Seitenzähler und Blättertasten aus. Der pausierte Auftrag blieb sichtbar und als einziger Auftrag gespeichert. Alle 65 vorhandenen Zieldateien behielten ihre Bytes.

**Protokoll.** 48 Belegverweise für JOB-11. Verknüpft mit REG-QUEUE-01.

<a id="job-12"></a>

#### JOB-12 – Unabhängig löschen während Kopie

**Prüfablauf.** Lange Kopie starten → Andere lokale/Dropbox-Testdatei entfernen.

**Mac-Befund.** Während eines Cloud-Downloads konnte eine unbeteiligte Datei über den macOS-Papierkorb entfernt werden. Der Download blieb an sein ursprüngliches Ziel gebunden.

**Protokoll.** 37 Belegverweise für JOB-12.

<a id="job-13"></a>

#### JOB-13 – Schnelle wiederholte Steuerung

**Prüfablauf.** Pause mehrfach klicken → Fortsetzen mehrfach → Abbrechen während Zustandswechsel.

**Mac-Befund.** Schnelles Pausieren, Fortsetzen und Abbrechen während der Präfixprüfung wurde mit parallelen unabhängigen Vorgängen geprüft.

**Protokoll.** 7 Belegverweise für JOB-13.

<a id="gruppe-06"></a>

### Neustart, Unterbrechung und Datenintegrität

<a id="rec-01"></a>

#### REC-01 – Geordnet schliessen und später fortsetzen

**Prüfablauf.** Kopie starten → Fenster schließen → Auf gespeicherte Pause warten → App erneut öffnen.

**Mac-Befund.** Ein geordneter App-Abschluss speicherte den Auftragszustand. Die später fortgesetzten Kopien wurden am festgelegten Ziel geprüft.

**Protokoll.** 256 Belegverweise für REC-01. Verknüpft mit REG-CLOUD-03, REG-CLOUD-04, REG-QUEUE-02, REG-GDOC-02, REG-CLOUD-08, REG-GDOC-03, REG-GDOC-05, REG-DROP-04, REG-QUEUE-04, REG-CLOUD-18, REG-ARCH-03, REG-QUEUE-05, REG-QUEUE-06.

<a id="rec-02"></a>

#### REC-02 – Explizit pausiert neu starten

**Prüfablauf.** Job pausieren → Gespeichert abwarten → Neu starten → Fortsetzen wählen.

**Mac-Befund.** Drei ausdrücklich pausierte Aufträge blieben nach einem regulären App-Neustart pausiert. Die gespeicherten Bytepositionen blieben erhalten.

**Protokoll.** 6 Belegverweise für REC-02. Verknüpft mit REG-QUEUE-03.

<a id="rec-03"></a>

#### REC-03 – Unerwarteter Prozessabbruch

**Prüfablauf.** Testkopie starten → Isolierten Prozess während Datenübertragung beenden → Testinstanz neu starten.

**Mac-Befund.** Gezielte Prozessabbrüche an definierten Stellen des Cloud-Checkpoints wurden geprüft. Die Aufträge konnten aus ihren Belegen fortgesetzt werden, einschliesslich bereits erfolgter Anbietermutationen.

**Protokoll.** 499 Belegverweise für REC-03. Verknüpft mit REG-NTFS-01, REG-CLOUD-07, REG-GDOC-02, REG-CLOUD-08, REG-GDOC-03, REG-GDOC-04, REG-GDOC-05, REG-GDOC-06, REG-CLOUD-13, REG-NAS-13, REG-CLOUD-17, REG-CLOUD-18, REG-CLOUD-20, REG-CLOUD-21, REG-CLOUD-24, REG-CLOUD-25, REG-FS-04, REG-HISTORY-05, REG-HISTORY-06, REG-CLOUD-36, REG-QUEUE-08, REG-GDOC-08, REG-XP-013, REG-XP-016.

<a id="rec-04"></a>

#### REC-04 – Lokale Teildatei fortsetzen

**Prüfablauf.** Große lokale Datei teilweise kopieren → Pausieren → Fortsetzen.

**Mac-Befund.** Eine lokale Teildatei wurde vor Fortsetzung am vorhandenen Präfix geprüft. Der native Auftrag setzte nach einer zweiten Pause und einem App-Neustart fort.

**Protokoll.** 5 Belegverweise für REC-04.

<a id="rec-05"></a>

#### REC-05 – rclone-Teildatei ohne Append

**Prüfablauf.** Kopie auf rclone-Testmount unterbrechen → Fortsetzen auf Backend ohne Append-Unterstützung.

**Mac-Befund.** Der rclone-Fall ohne verlässliches Anhängen wurde mit ausgewählten Testdateien geprüft. Der Zielnachweis verglich vollständige Daten und den erkannten Zwischenstand.

**Protokoll.** 106 Belegverweise für REC-05. Verknüpft mit REG-XP-003.

<a id="rec-06"></a>

#### REC-06 – Manipulierter Zwischenstand

**Prüfablauf.** Pausieren → Ein Byte im ausschließlich zugehörigen Test-Staging ändern → Fortsetzen.

**Mac-Befund.** Manipulierte Zwischenstände wurden als veraltet oder ungültig erkannt. Die Tests kontrollierten sicheren Abbruch beziehungsweise sicheren Neuansatz ohne falschen Zielbeleg.

**Protokoll.** 29 Belegverweise für REC-06.

<a id="rec-07"></a>

#### REC-07 – Quelle während Pause geändert

**Prüfablauf.** Pausieren → Testquelle ändern/ersetzen → Fortsetzen.

**Mac-Befund.** Eine während der Pause geänderte Quelle wurde erkannt. Der Auftrags- und Rückgängig-Pfad wurde für die betroffene Quelle und das Ziel separat geprüft.

**Protokoll.** 5 Belegverweise für REC-07.

<a id="rec-08"></a>

#### REC-08 – Quelle oder Ziel nicht verfügbar

**Prüfablauf.** Pausieren → Testlaufwerk trennen/Netz sperren → Fortsetzen → Wieder verbinden.

**Mac-Befund.** Fehlende Quellen, getrennte Ziele und wiedergekehrte Mounts wurden auf SMB, NFS und lokalen Zielen geprüft. Sechs gezielte NFS-Varianten ergänzten die Live-Läufe.

**Protokoll.** 461 Belegverweise für REC-08. Verknüpft mit REG-NAS-01, REG-NAS-03, REG-NAS-09, REG-CLOUD-12, REG-NAS-13, REG-NAS-14, REG-NAS-15, REG-NAS-16, REG-NAS-17, REG-NAS-18, REG-FS-03, REG-FS-04, REG-QUEUE-06, REG-DROP-06, REG-FS-05, REG-NAS-25, REG-XP-001, REG-XP-002.

<a id="rec-09"></a>

#### REC-09 – Anderes Laufwerk am gleichen Pfad

**Prüfablauf.** Pause → Testmedium entfernen → Anderes Testmedium am gleichen Mountpfad einhängen → Fortsetzen.

**Mac-Befund.** Zwei echte Testabbilder mit verschiedenen Volume-UUIDs wurden nacheinander am selben Pfad eingehängt. Der Wiederaufnahmeauftrag durfte den fremden Datenträger nicht übernehmen.

**Protokoll.** 104 Belegverweise für REC-09. Verknüpft mit REG-QUEUE-02, REG-DROP-04, REG-QUEUE-04, REG-FS-03, REG-FS-04, REG-DROP-05, REG-FS-05.

<a id="rec-10"></a>

#### REC-10 – Verschieben: Cleanup unterbrechen

**Prüfablauf.** Dateisystemübergreifenden Move im isolierten Test nach Zielverifikation beim Quell-Aufräumen unterbrechen → Neu starten.

**Mac-Befund.** Die Unterbrechung zwischen Zielveröffentlichung und Quellbereinigung wurde mit Wiederanlauf und verifiziertem Ziel geprüft.

**Protokoll.** 352 Belegverweise für REC-10. Verknüpft mit REG-GDOC-06, REG-CLOUD-25, REG-CLOUD-26, REG-CLOUD-27, REG-CLOUD-28, REG-CLOUD-29, REG-QUEUE-08, REG-XP-004.

<a id="rec-11"></a>

#### REC-11 – Abbruch bei offline befindlichem Ziel

**Prüfablauf.** Aktiven Job unterbrechen → Testziel unerreichbar machen → Abbrechen → Ziel wieder verbinden.

**Mac-Befund.** Beim Offline-Abbruch blieb der private Auftragszustand kontrollierbar. Mount- und Besitzmarkierungen verhinderten, dass eine fremde Datei beim erneuten Zugriff bereinigt wurde.

**Protokoll.** 154 Belegverweise für REC-11. Verknüpft mit REG-CLOUD-05, REG-NAS-03, REG-CLOUD-09, REG-CLOUD-12, REG-CLOUD-13, REG-CLOUD-26, REG-CLOUD-27, REG-CLOUD-28, REG-CLOUD-29.

<a id="rec-12"></a>

#### REC-12 – Beschädigtes Testjournal

**Prüfablauf.** Kopie des Testprofils sichern → Journal in Testkopie beschädigen → Starten.

**Mac-Befund.** Eine beschädigte Warteschlangendatei im Wegwerfprofil führte zu einem klaren Speicherfehler. Die App sperrte einen neuen F5-Auftrag vor Veröffentlichung.

**Protokoll.** 8 Belegverweise für REC-12.

<a id="gruppe-07"></a>

### Papierkorb, Historie und Rückgängig

<a id="trash-01"></a>

#### TRASH-01 – Entfernen und Bestätigung

**Prüfablauf.** Mehrere Dateien entfernen → Zuerst abbrechen → Dann bestätigen.

**Mac-Befund.** Der Bestätigungsdialog wurde mit einem eigenen Dateibaum geprüft. Er bezog sich auf die Auswahl und ermöglichte sicheres Entfernen.

**Protokoll.** 5 Belegverweise für TRASH-01.

<a id="trash-02"></a>

#### TRASH-02 – Dropbox-Datei bleibt nicht stehen

**Prüfablauf.** Testdatei in Dropbox entfernen → GUI aktualisieren → Direkt beim Provider listen.

**Mac-Befund.** Eine eigene Dropbox-Testdatei verschwand nach dem bestätigten Entfernen aus dem richtigen Ordner. Der Nachweis betrifft genau das Testobjekt.

**Protokoll.** 8 Belegverweise für TRASH-02.

<a id="trash-03"></a>

#### TRASH-03 – Cache-Rennen nach Entfernen

**Prüfablauf.** Langsame Liste starten → Parallel Testdatei entfernen → Alte Listenanfrage fertig werden lassen.

**Mac-Befund.** Entfernen und anschliessende Ansichtsaktualisierung wurden auf zwischengespeicherte oder verspätet eintreffende Listen geprüft.

**Protokoll.** 8 Belegverweise für TRASH-03.

<a id="trash-04"></a>

#### TRASH-04 – Aus Papierkorb wiederherstellen

**Prüfablauf.** Vorgang mit mehreren entfernten Dateien wählen → Wiederherstellen.

**Mac-Befund.** Die native Papierkorbansicht zeigte den Löschvorgang mit Zeit und ursprünglichen Pfaden. Rückgängig stellte die dazugehörenden Testobjekte wieder her.

**Protokoll.** 5 Belegverweise für TRASH-04.

<a id="trash-05"></a>

#### TRASH-05 – Undo für jede mutierende Operation

**Prüfablauf.** Kopieren, Verschieben, Ersetzen, Umbenennen, Ordner anlegen, ZIP erzeugen und Entpacken jeweils separat ausführen → Jeweils zugehörigen Historieneintrag rückgängig.

**Mac-Befund.** Die protokollierten Rückgängig-Varianten umfassten Kopieren, Verschieben, Umbenennen und Ordneranlage sowie Cloud-Wiederherstellung. Die Belege stammen aus mehreren Builds und Anbietervarianten.

**Protokoll.** 368 Belegverweise für TRASH-05. Verknüpft mit REG-CLOUD-04, REG-CLOUD-05, REG-CLOUD-06, REG-REMOTE-01, REG-GDOC-01, REG-GDOC-02, REG-CLOUD-08, REG-GDOC-03, REG-GDOC-04, REG-GDOC-05, REG-CLOUD-09, REG-CLOUD-16, REG-GDOC-07, REG-CLOUD-17, REG-NAS-14, REG-CLOUD-25, REG-CLOUD-27, REG-CLOUD-28, REG-CLOUD-29, REG-NTFS-03, REG-NTFS-04, REG-ARCH-01, REG-ARCH-02, REG-ARCH-03, REG-ARCH-05, REG-ARCH-06, REG-DROP-06.

<a id="trash-06"></a>

#### TRASH-06 – Undo mit nachträglich geändertem Ziel

**Prüfablauf.** Kopieren/ersetzen → Zieldatei extern ändern → Undo → Zusätzlich belegten ursprünglichen Quellpfad testen.

**Mac-Befund.** Ein nach der Aktion geändertes Ziel wurde vor Rückgängig geschützt. Kontrollobjekte prüften, dass eine neu hinzugekommene Datei nicht als altes Ziel behandelt wurde.

**Protokoll.** 180 Belegverweise für TRASH-06. Verknüpft mit REG-NAS-02, REG-CLOUD-06, REG-REMOTE-01, REG-GDOC-01, REG-GDOC-03, REG-HISTORY-02, REG-HISTORY-03, REG-NAS-21, REG-HISTORY-06.

<a id="trash-07"></a>

#### TRASH-07 – Undo abbrechen und erneut versuchen

**Prüfablauf.** Großen Undo mit Verifikation starten → Abbrechen → App neu starten → Erneut versuchen.

**Mac-Befund.** Abbruch und spätere Wiederholung eines Rückgängig-Vorgangs wurden geprüft, einschliesslich Wiederverbindung und unabhängiger Kontrolle von Daten und Metadaten.

**Protokoll.** 146 Belegverweise für TRASH-07. Verknüpft mit REG-NAS-10, REG-HISTORY-04, REG-HISTORY-05, REG-HISTORY-06, REG-FS-05, REG-CLOUD-36.

<a id="trash-08"></a>

#### TRASH-08 – Historieninformationen und Bilder

**Prüfablauf.** Gemischte Vorgänge ausführen → Historie aufklappen → Bildvorgang wählen.

**Mac-Befund.** Historie, Vorgangszeit, Pfade, Status, Rückgängig-Aktion und Miniaturen wurden mit eigenen Einträgen geprüft.

**Protokoll.** 10 Belegverweise für TRASH-08. Verknüpft mit REG-HISTORY-01.

<a id="trash-09"></a>

#### TRASH-09 – Grosse Historie

**Prüfablauf.** Testprofil mit 1.000 Vorgängen öffnen → Zum Ende und zurück scrollen → Historie aus-/einblenden.

**Mac-Befund.** Die Historie mit über 1’000 Einträgen paginierte mit höchstens 50 sichtbaren Karten pro Seite. Ein echter Vorgang auf der ältesten Seite liess sich rückgängig machen.

**Protokoll.** 2 Belegverweise für TRASH-09.

<a id="trash-10"></a>

#### TRASH-10 – Papierkorb offline und Rechtefehler

**Prüfablauf.** Entfernung auf schreibgeschützter oder unerreichbarer Testquelle versuchen.

**Mac-Befund.** Fehlende Schreibrechte und Offline-Situationen wurden bei Papierkorbaktionen geprüft, unter anderem mit einem absichtlich schreibgeschützten Testverzeichnis.

**Protokoll.** 3 Belegverweise für TRASH-10.

<a id="gruppe-08"></a>

### Cloud-Anmeldung und Profilverwaltung

<a id="auth-01"></a>

#### AUTH-01 – OAuth für drei Dienste

**Prüfablauf.** OneDrive, Google Drive und Dropbox mit einer frischen Anmeldung verbinden. Jeweils die Live-Dateiliste prüfen und für OneDrive den Zugriff nach einem App-Neustart wiederholen.

**Mac-Befund.** Dropbox (Build 606), Google Drive (Build 631) und OneDrive (Build 681) zeigten nach einer frischen Anmeldung jeweils eine echte Dateiliste. Im getrennten OneDrive-Profil blieb die neue Verbindung nach erneutem Öffnen der App aktiv. Der unabhängige Abruf bestätigte die erwartete D1-Datei.

**Korrektur.** Build 683 bietet die Microsoft-Anmeldung direkt unter «Neue Verbindung → OneDrive online» an. Der allgemeine Assistent bleibt unter «OneDrive (rclone)» erreichbar. Beide Einstiege wurden in der Mac-App geprüft.

**Protokoll.** 70 Belegverweise für AUTH-01. Verknüpft mit REG-XP-108, REG-XP-115, REG-XP-137, REG-XP-153.

<a id="auth-02"></a>

#### AUTH-02 – Anmeldebrowser wieder nach vorn

**Prüfablauf.** Browser während Anmeldung verdecken → Assistentenknopf zum Vorholen benutzen.

**Mac-Befund.** Das erneute Öffnen beziehungsweise Voranholen des Anmeldebrowsers wurde mit dem zugehörigen Anmeldedialog geprüft.

**Protokoll.** 10 Belegverweise für AUTH-02.

<a id="auth-03"></a>

#### AUTH-03 – Abgebrochene und abgelehnte Anmeldung

**Prüfablauf.** OAuth abbrechen, Zugriff ablehnen und Zeitüberschreitung simulieren → Neu anmelden.

**Mac-Befund.** Abbruch, Ablehnung und Zeitüberschreitung der Anmeldung wurden als getrennte sichtbare Fälle geprüft. Ein vollständiger nativer Nachlauf ist für Build 606 dokumentiert.

**Protokoll.** 129 Belegverweise für AUTH-03. Verknüpft mit REG-AUTH-01, REG-AUTH-02, REG-AUTH-04, REG-CLOUD-32, REG-AUTH-05, REG-XP-061, REG-XP-063, REG-XP-064, REG-XP-086, REG-XP-114, REG-XP-116.

<a id="auth-04"></a>

#### AUTH-04 – OneDrive-Auswahl

**Prüfablauf.** Eine Microsoft-Sitzung mit mehreren angebotenen Laufwerken öffnen. Ein Laufwerk auswählen, die Anbieter-ID abgleichen und nach einem App-Neustart dieselbe Datei in diesem Laufwerk prüfen.

**Mac-Befund.** Die Mac-App zeigte echte Microsoft-Laufwerksoptionen und ein technisches Archiv. Die ausdrücklich gewählte Option «OneDrive – persönliche Dateien» entsprach der unabhängig bestätigten ID des Hauptlaufwerks. Nach erneutem Öffnen der App erschien die erwartete Testdatei erneut im selben Ordner. Ein neuer Anbieterabruf bestätigte die Wiederaufnahme.

**Testaufbau.** Der Adapter im separaten Profil übergab die bestehende autorisierte Sitzung. Microsoft lieferte die Laufwerkswahl und die Dateien. Das App-Paket war unverändert.

**Protokoll.** 17 Belegverweise für AUTH-04. Verknüpft mit REG-CLOUD-31.

<a id="auth-05"></a>

#### AUTH-05 – iCloud mit Zwei-Faktor-Anmeldung

**Prüfablauf.** Apple-ID und reguläres Passwort im Testkonto eingeben → Gerätecode bzw. SMS-Pfad verwenden.

**Mac-Befund.** Die direkte iCloud-Anmeldung wurde in einem frischen Mac-Testprofil mit Apple-Bestätigung abgeschlossen. Erste Dateiliste und eigenes Testobjekt wurden geprüft.

**Protokoll.** 44 Belegverweise für AUTH-05. Verknüpft mit REG-XP-117.

<a id="auth-06"></a>

#### AUTH-06 – iCloud-Fehler und Webzugriff

**Prüfablauf.** In einer getrennten iCloud-Testverbindung einen falschen Bestätigungscode eingeben und im selben Dialog korrigieren. Eine abgelaufene Sitzung öffnen. Erlaubten und verweigerten Drive-Webzugriff im Mac-Assistenten prüfen.

**Mac-Befund.** Build 692 liess die Korrektur des falschen Codes im selben Eingabefeld zu. Build 686 erkannte eine tatsächlich ungültige iCloud-Sitzung. In Build 694 lieferten zwei echte Apple-Metadatenanfragen HTTP 200 mit gültigem Drive-Freigabenachweis und HTTP 423 ohne diesen Nachweis. Ein begrenzter Adapter übergab diese Ergebnisse an die produktive Fehlerbehandlung. Die App zeigte den lokalisierten Hinweis und startete keine Anmeldeschleife. Der Apple-Kontoschalter blieb unverändert.

**Korrektur.** Der Assistent unterscheidet falschen Code, abgelaufene Sitzung und fehlende Webfreigabe. Das Autofill aus dem macOS-Schlüsselbund wurde mit einem eigenen Eintrag für das passende Konto geprüft. Ein anderes Konto und ein getrenntes Profil erhielten keinen Zugriff.

**Protokoll.** 118 Belegverweise für AUTH-06. Verknüpft mit REG-XP-071, REG-XP-078, REG-XP-079, REG-XP-083, REG-XP-093, REG-XP-142, REG-XP-154, REG-XP-156.

<a id="auth-07"></a>

#### AUTH-07 – Verbindungen nach Neustart

**Prüfablauf.** Alle erfolgreich eingerichteten Testkonten → App schließen → Wieder starten → Jeden Ort öffnen.

**Mac-Befund.** Eine gültige Verbindung blieb nach regulärem App-Neustart verfügbar. Die eigene Google-Drive-Testliste liess sich ohne neue Browseranmeldung öffnen.

**Protokoll.** 40 Belegverweise für AUTH-07. Verknüpft mit REG-CLOUD-03.

<a id="auth-08"></a>

#### AUTH-08 – Name ändern und Verknüpfung entfernen

**Prüfablauf.** Online-Ort umbenennen → Verknüpfung entfernen → Verwaltung öffnen.

**Mac-Befund.** Umbenennen und Entfernen der Verknüpfung wurden mit einem eigenen Google-Drive-Profil in zwei Dateibereichen geprüft. Die Verbindung und der Ort wurden getrennt verwaltet.

**Protokoll.** 7 Belegverweise für AUTH-08.

<a id="auth-09"></a>

#### AUTH-09 – Google eigene OAuth-Konfiguration

**Prüfablauf.** Mit einer eigenen Google-OAuth-Registrierung die Live-Dateiliste öffnen. Über «Verbindung reparieren» eine zweite gültige eigene Registrierung wählen und anmelden. Dieselbe Verbindung nach App-Neustart prüfen.

**Mac-Befund.** Im isolierten Build 691 autorisierte Google die zweite Desktop-Registrierung. OpenCommander öffnete die Live-Dateiliste und behielt die Orts-ID. Derselbe Ort war nach einem Neustart ohne erneute Anmeldung erreichbar. Gegenproben mit unvollständigen Anmeldedaten lösten keinen Clientwechsel aus. Die ursprüngliche Produktionsverbindung blieb erhalten.

**Korrektur.** Bei der Wiederanmeldung verwendet OpenCommander das vollständige Clientpaar des gewählten Profils. Eine bewusst eingegebene vollständige Registrierung hat Vorrang.

**Protokoll.** 109 Belegverweise für AUTH-09. Verknüpft mit REG-AUTH-03, REG-XP-108, REG-XP-137, REG-XP-157.

<a id="auth-10"></a>

#### AUTH-10 – Trennen und erneutes Verbinden

**Prüfablauf.** Inaktiven Testmount trennen → Wieder öffnen → Während reserviertem Transfer Trennen versuchen.

**Mac-Befund.** Trennen und anschliessendes Verbinden wurden anhand gespeicherter Profile geprüft. Ein Nachtest für Laufwerke berücksichtigt beim Trennen weitere Partitionen und laufende Aufträge.

**Protokoll.** 12 Belegverweise für AUTH-10. Verknüpft mit REG-XP-132.

<a id="gruppe-09"></a>

### Cloud-Dateien, Live-Zugriff und Freigaben

<a id="cloud-01"></a>

#### CLOUD-01 – Erste Liste und Warmstart

**Prüfablauf.** Online-Ort erstmals öffnen → Unterordner öffnen → Zurück → Erneut öffnen. Kalten App-Start und Wiederöffnen im laufenden Prozess getrennt beobachten.

**Mac-Befund.** OneDrive, Google Drive, Dropbox und direktes iCloud wurden mit den dokumentierten kalten und warmen Mac-Läufen geprüft. Build 674 stellte den iCloud-Ordner beim Kaltstart nach spätestens 25,5 Sekunden wieder her und zeigte einen erst nach dem vorherigen App-Ende erzeugten Eintrag. Ein warmer Lauf erreichte zunächst das Zeitlimit mit anschliessendem erfolgreichem Neuversuch. Die weitere warme Navigation zeigte den richtigen Ordner und denselben Eintrag nach spätestens 24,1 Sekunden. Ladeanzeige und Stopp waren erreichbar.

**Protokoll.** 135 Belegverweise für CLOUD-01. Verknüpft mit REG-CLOUD-03, REG-CLOUD-37, REG-CLOUD-40, REG-CLOUD-43, REG-CLOUD-45, REG-XP-058, REG-XP-083.

<a id="cloud-02"></a>

#### CLOUD-02 – Google-Drive-Hänger als Regression

**Prüfablauf.** Drive mehrfach öffnen → Während verzögerter Antwort navigieren → Erneut laden.

**Mac-Befund.** Die gleiche echte Google-Drive-Liste wurde in beiden Bereichen aktualisiert. Der Regressionsnachweis umfasst langsame beziehungsweise blockierte Anfragen und Wiederholung.

**Protokoll.** 49 Belegverweise für CLOUD-02. Verknüpft mit REG-CLOUD-39, REG-CLOUD-40, REG-CLOUD-43.

<a id="cloud-03"></a>

#### CLOUD-03 – Online-Grundoperationen

**Prüfablauf.** Einen eigenen D1-Ordner bei OneDrive Personal, Google Drive, Dropbox und iCloud hoch- und herunterladen. Anlegen, Umbenennen, Entfernen und Wiederherstellen in den eigenen Testbereichen ausführen. Pfade, Grössen und SHA-256 separat beim Anbieter bestätigen.

**Mac-Befund.** Die vier Dienste lieferten die erwarteten 37 Dateien und vier Unterordner. Die unabhängigen Nachweise bestätigen Originalnamen, Inhalte und Wiederherstellung. OneDrive stellte den Testordner im Web-Papierkorb mit gleicher Anbieter-ID wieder her. Die umbenannte Prüfdatei hatte nach Rückgängig wieder den Originalnamen und denselben SHA-256. Alle vier Dienste wiesen den separaten symbolischen Testlink ab, ohne die Linkquelle zu verändern oder eine Kopie zu veröffentlichen.

**Protokoll.** 586 Belegverweise für CLOUD-03. Verknüpft mit REG-CLOUD-01, REG-CLOUD-02, REG-CLOUD-07, REG-GDOC-01, REG-GDOC-02, REG-CLOUD-08, REG-GDOC-03, REG-GDOC-04, REG-GDOC-05, REG-CLOUD-09, REG-CLOUD-11, REG-CLOUD-13, REG-CLOUD-16, REG-GDOC-07, REG-CLOUD-17, REG-CLOUD-18, REG-CLOUD-20, REG-ARCH-07, REG-DROP-05, REG-CLOUD-36, REG-GDOC-08, REG-GDOC-09, REG-XP-034, REG-XP-097, REG-XP-103, REG-XP-120, REG-XP-125, REG-XP-147, REG-XP-149.

<a id="cloud-04"></a>

#### CLOUD-04 – Netzausfall und Wiederkehr

**Prüfablauf.** Für die vier direkten Cloud-Dienste einzeln nur den Testverkehr beim Listen und Kopieren unterbrechen. Den lokalen Bereich bedienen, die Verbindung freigeben und denselben Auftrag fortsetzen.

**Mac-Befund.** Google Drive, Dropbox, iCloud und OneDrive bestanden die sichtbaren Listen- und Kopiertests mit weiterhin bedienbarem lokalem Bereich und kontrollierter Wiederaufnahme. Bei OneDrive zeigte der isolierte Build 679 die datierte Cacheliste und die Wartefrist. Derselbe Downloadauftrag erreichte nach Freigabe 100 Prozent. SHA-256 bestätigte die D1-Testdatei. «Rückgängig» entfernte die sichtbare Zielkopie.

**Protokoll.** 409 Belegverweise für CLOUD-04. Verknüpft mit REG-XP-082, REG-XP-096, REG-XP-097, REG-XP-101, REG-XP-123, REG-XP-125, REG-XP-126, REG-XP-129, REG-XP-133, REG-XP-134, REG-XP-135, REG-XP-136, REG-XP-144, REG-XP-151.

<a id="cloud-05"></a>

#### CLOUD-05 – Abgelaufene Autorisierung

**Prüfablauf.** Eine eigene Dropbox-Prüfdatei mit einer getrennten Testautorisierung auflisten. Den Testtoken beim Anbieter widerrufen, in der App aktualisieren und die Verbindung per Browser-Anmeldung reparieren. Dateiliste und Bytes danach erneut prüfen.

**Mac-Befund.** Dropbox bestätigte den Widerruf und wies den nächsten Abruf mit HTTP 401 ab. Build 691 zeigte einen verständlichen Hinweis, eine leere Dateiliste und «Verbindung reparieren». Die erneute Autorisierung stellte denselben Ort wieder her. Die Prüfdatei war unter derselben Anbieter-ID bytegenau lesbar. Die normale Dropbox-Autorisierung funktionierte danach weiter.

**Korrektur.** Bei abgelehnter Autorisierung bleibt eine veraltete Liste ausgeblendet. Die App bietet die Wiederanmeldung direkt am betroffenen Ort an.

**Protokoll.** 127 Belegverweise für CLOUD-05. Verknüpft mit REG-AUTH-02, REG-AUTH-04, REG-XP-079, REG-XP-100, REG-XP-121, REG-XP-127, REG-XP-138.

<a id="cloud-06"></a>

#### CLOUD-06 – Rate-Limit und temporäre Fehler

**Prüfablauf.** Über Testadapter 429/temporären Backendfehler liefern → Retry beobachten → Wegnavigieren.

**Mac-Befund.** Rate-Limits und temporäre Anbieterfehler wurden im nativen Build 604 mit kontrollierten Antworten, Wartehinweis und Wiederholungsaktion geprüft.

**Protokoll.** 174 Belegverweise für CLOUD-06. Verknüpft mit REG-CLOUD-34, REG-CLOUD-37, REG-CLOUD-39, REG-CLOUD-40, REG-CLOUD-41, REG-CLOUD-45, REG-XP-030, REG-XP-096.

<a id="cloud-07"></a>

#### CLOUD-07 – Parallele identische Listen

**Prüfablauf.** Beide Bereiche auf selben Online-Ordner → Gleichzeitig aktualisieren.

**Mac-Befund.** Beide Dateibereiche aktualisierten denselben Cloud-Ordner. Ein unabhängiger Upload in iCloud erschien in beiden Listen. Ein beobachteter rclone-Aufruf bediente den eigenen Pfad.

**Protokoll.** 228 Belegverweise für CLOUD-07. Verknüpft mit REG-CLOUD-15, REG-KEY-03, REG-CLOUD-37, REG-CLOUD-39, REG-CLOUD-43, REG-CLOUD-44, REG-CLOUD-45, REG-CLOUD-46, REG-XP-005, REG-XP-029, REG-XP-089, REG-XP-092, REG-XP-113.

<a id="cloud-08"></a>

#### CLOUD-08 – Externe rclone-Einbindung

**Prüfablauf.** Den eigenen Testmount in der Mac-App öffnen. Anbieterkennung, Dateibereich und Kontextmenüs prüfen.

**Mac-Befund.** Die externen Live-Mounts wurden für Google Drive, Dropbox, iCloud und OneDrive geprüft. Build 680 erkannte den realen OneDrive-Loopback-Export und öffnete über die Ortsleiste den erwarteten Dateibereich. Das Menü der Testdatei bot Online-Pfad und Anbieter-Webseite. Die separate Anbieterabfrage bestätigte die Referenzdatei.

**Protokoll.** 77 Belegverweise für CLOUD-08. Verknüpft mit REG-CLOUD-14, REG-XP-094, REG-XP-143, REG-XP-150.

<a id="cloud-09"></a>

#### CLOUD-09 – Teilen bei Drive, OneDrive, Dropbox

**Prüfablauf.** Einzelne Testdatei rechtsklicken → Link erstellen ausdrücklich bestätigen → Link in abgemeldeter Testbrowser-Sitzung prüfen.

**Mac-Befund.** Leselinks für eigene Objekte wurden auf Google Drive, Dropbox und OneDrive geprüft. Anbieter- und Objektidentität waren Bestandteil der Freigabe- und Rückleseprüfung.

**Protokoll.** 70 Belegverweise für CLOUD-09. Verknüpft mit REG-CLOUD-30, REG-CLOUD-35, REG-CLOUD-42, REG-XP-069, REG-XP-111.

<a id="cloud-10"></a>

#### CLOUD-10 – Keine Freigabe ohne Zustimmung

**Prüfablauf.** Freigabemenü öffnen, Bestätigung abbrechen und Freigabeaktionen bei Mehrfachauswahl, Wurzel und Verknüpfungen prüfen. Nach einer ausdrücklich gestarteten Freigabe Abbrechen und Anbieterrechte getrennt kontrollieren.

**Mac-Befund.** Bei OneDrive, Google Drive und Dropbox erzeugten Menü und Abbrechen vor der Bestätigung keinen öffentlichen Link. Die bereits begonnene Freigabe konnte beim Anbieter wirksam bleiben. Die App zeigte den Hinweis. Bei OneDrive wies ein unabhängiger Graph-Abruf dieselbe öffentliche Lesefreigabe nach dem Abbruch nach. Der gezielte Widerruf entfernte sie. Unzulässige Auswahl, Wurzel und Verknüpfungen wurden in den relevanten Varianten geprüft. iCloud bot keine öffentliche Freigabeaktion an.

**Protokoll.** 181 Belegverweise für CLOUD-10. Verknüpft mit REG-CLOUD-30, REG-CLOUD-35, REG-CLOUD-42, REG-XP-048, REG-XP-049, REG-XP-050, REG-XP-047, REG-XP-072, REG-XP-073, REG-XP-111, REG-XP-119, REG-XP-122.

<a id="cloud-11"></a>

#### CLOUD-11 – iCloud, Weböffnung und Online-Pfad

**Prüfablauf.** iCloud-Menü öffnen → Im Browser öffnen → Online-Pfad kopieren.

**Mac-Befund.** Im Kontextmenü einer eigenen iCloud-Datei wurden der exakte Online-Pfad, die Zwischenablage und die Öffnung von iCloud im Browser geprüft.

**Protokoll.** 30 Belegverweise für CLOUD-11. Verknüpft mit REG-CLOUD-14, REG-XP-006.

<a id="cloud-12"></a>

#### CLOUD-12 – Writeback-Mount korrekt beurteilen

**Prüfablauf.** Über einen externen Full-Cache-Mount kopieren. Den lokalen Abschluss mit dem separat geprüften Serverzustand vergleichen.

**Mac-Befund.** Die vier Anbieter wurden live geprüft. Bei OneDrive zeigte die App den lokalen Abschluss bei 100 Prozent mit unbestätigter Synchronisierung. Rückgängig wurde bis zur prüfbaren Serverversion gestoppt. Der unabhängige spätere Anbieterabruf bestätigte alle 4096 Bytes per SHA-256.

**Protokoll.** 141 Belegverweise für CLOUD-12. Verknüpft mit REG-CLOUD-03, REG-CLOUD-06, REG-CLOUD-10, REG-CLOUD-11, REG-CLOUD-12, REG-CLOUD-33, REG-XP-087, REG-XP-088, REG-XP-109, REG-XP-145.

<a id="gruppe-10"></a>

### SFTP, FTP, FTPS und Netzwerkorte

<a id="server-01"></a>

#### SERVER-01 – SFTP mit Passwort

**Prüfablauf.** Host, Port, Benutzer und Startordner einrichten → Passwort anmelden → Datei hin/zurück kopieren.

**Mac-Befund.** SFTP mit Benutzer und Passwort wurde mit einem kontrollierten Testserver geprüft. Auch falsches Passwort und nicht erreichbarer Server gehörten zu den Szenarien.

**Protokoll.** 9 Belegverweise für SERVER-01. Verknüpft mit REG-AUTH-01, REG-REMOTE-01.

<a id="server-02"></a>

#### SERVER-02 – SFTP mit privatem Schlüssel

**Prüfablauf.** Gültigen OpenSSH/PEM-Schlüssel mit passenden Rechten wählen → Verbinden → Datei übertragen.

**Mac-Befund.** Ein SFTP-Profil mit eigenem PEM-Schlüssel öffnete den richtigen Testserver und dessen Ordner. Der Hostschlüssel wurde separat abgeglichen.

**Protokoll.** 6 Belegverweise für SERVER-02.

<a id="server-03"></a>

#### SERVER-03 – Verschlüsselter Schlüssel und Agent

**Prüfablauf.** Verschlüsselten OpenSSH-Schlüssel bzw. vorhandenen SSH-Agent verwenden → Nach Ablauf erneut verbinden.

**Mac-Befund.** Ein verschlüsselter OpenSSH-Schlüssel wurde vor dem Entsperren und nach Ablauf der Testfreigabe abgelehnt. Explizites erneutes Entsperren im eigenen SSH-Agent ermöglichte einen bytegenauen Download.

**Protokoll.** 5 Belegverweise für SERVER-03.

<a id="server-04"></a>

#### SERVER-04 – Unbekannter/geänderter Hostschlüssel

**Prüfablauf.** Neuen Testserver aufrufen → Fingerabdruck prüfen → Danach Testserver-Schlüssel wechseln.

**Mac-Befund.** Ein unbekannter oder geänderter Hostschlüssel wurde als eigener Zustand behandelt. Die Verbindung durfte erst mit der vorgesehenen Vertrauensentscheidung fortfahren.

**Protokoll.** 4 Belegverweise für SERVER-04.

<a id="server-05"></a>

#### SERVER-05 – Ungültige Schlüssel und Eingaben

**Prüfablauf.** PPK, fehlenden Schlüssel, falsches Passwort, ungültigen Port und Host mit Schema eingeben.

**Mac-Befund.** Ungültige oder unlesbare Schlüssel und fehlerhafte Eingaben wurden mit sichtbarer Rückmeldung abgefangen.

**Protokoll.** 5 Belegverweise für SERVER-05.

<a id="server-06"></a>

#### SERVER-06 – Passwort speichern optional

**Prüfablauf.** Einmal nur Sitzung → Neustart → Einmal Schlüsselbund aktivieren → Schlüsselbund sperren/nicht verfügbar machen.

**Mac-Befund.** Das Speichern eines Passworts war optional. Temporäre Eingabe und erneute Benutzung eines gespeicherten Profils wurden separat geprüft.

**Protokoll.** 7 Belegverweise für SERVER-06.

<a id="server-07"></a>

#### SERVER-07 – FTP und FTPS

**Prüfablauf.** FTP-Testserver verbinden → Warnung lesen → Explizites FTPS mit gültigem Zertifikat verbinden → Ungültiges Zertifikat testen.

**Mac-Befund.** FTP und explizites FTPS wurden auf Testservern geprüft. Ein späterer Nachtest bestätigte die Mehrfachauswahl beim Rechtsklick auch in SFTP und FTPS.

**Protokoll.** 14 Belegverweise für SERVER-07. Verknüpft mit REG-AUTH-01, REG-REMOTE-01, REG-XP-102.

<a id="server-08"></a>

#### SERVER-08 – SMB- und NAS-Freigaben

**Prüfablauf.** SMB-Freigabe über Serveradresse anbinden → Ordner und Eigenschaften prüfen → Kopieren und Wiederverbindung mit eigenen Dateien prüfen.

**Mac-Befund.** Die echte SMB-Freigabe wurde über die Serveradresse verbunden, in «Orte» angezeigt und als Ziel beziehungsweise Quelle genutzt. Der WebDAV-Teil des Referenztitels ist ausgenommen.

**Protokoll.** 189 Belegverweise für SERVER-08. Verknüpft mit REG-NAS-02, REG-NAS-03, REG-NAS-04, REG-NAS-11, REG-NAS-19, REG-NAS-20, REG-NAS-21, REG-NAS-28.

<a id="server-09"></a>

#### SERVER-09 – Serverprofil bearbeiten

**Prüfablauf.** Port/Benutzer/Startordner am Testprofil ändern → Neu verbinden → Anzeige prüfen.

**Mac-Befund.** Das Reparieren eines FTP-, SFTP- oder FTPS-Profils öffnete den vorausgefüllten Editor. Der FTP-Nachtest prüfte die erneute Anmeldung.

**Protokoll.** 12 Belegverweise für SERVER-09.

<a id="gruppe-11"></a>

### Datenträger und Dateisysteme

<a id="device-01"></a>

#### DEVICE-01 – Datenträger entdecken

**Prüfablauf.** USB-Testmedium anschließen → Orte beobachten → Öffnen.

**Mac-Befund.** Die Ortsliste reagierte auf reale und virtuelle Datenträger. Ein physischer USB-Neuanschluss von Elements wurde im installierten Build 627 beobachtet.

**Protokoll.** 88 Belegverweise für DEVICE-01. Verknüpft mit REG-XP-011, REG-XP-095.

<a id="device-02"></a>

#### DEVICE-02 – Mount und Auswerfen

**Prüfablauf.** Nicht eingehängtes Testmedium öffnen → Nach Nutzung sicher auswerfen.

**Mac-Befund.** Mount und «Auswerfen / Trennen» wurden über den sichtbaren Ort geprüft, unter anderem mit einem eigenen HFS+-Abbild und Netzwerkvolumes.

**Protokoll.** 9 Belegverweise für DEVICE-02. Verknüpft mit REG-XP-128.

<a id="device-03"></a>

#### DEVICE-03 – Datenträger während Kopie verlieren

**Prüfablauf.** Kopie auf Testmedium starten → Kontrollierten Disconnect simulieren.

**Mac-Befund.** Ein während einer Kopie getrenntes Testvolume liess sich wieder verbinden. Die Wiederaufnahme prüfte Identität und Sitzungswechsel vor weiterem Zugriff.

**Protokoll.** 59 Belegverweise für DEVICE-03. Verknüpft mit REG-NAS-15.

<a id="device-04"></a>

#### DEVICE-04 – NTFS lesen und schreiben

**Prüfablauf.** Gesundes beschreibbares NTFS-Testvolume nutzen → Kopieren/rename/delete/undo → Read-only-Volume wiederholen.

**Mac-Befund.** NTFS-Lesen und -Schreiben, exakte Zielbytes, Wiederherstellung und Treiberstatus wurden mit Testabbildern und auf Elements geprüft. Die Historie enthält auch NAS-NTFS-Rundwege und Build-Wechsel.

**Protokoll.** 623 Belegverweise für DEVICE-04. Verknüpft mit REG-NTFS-01, REG-QUEUE-04, REG-NTFS-03, REG-NTFS-04, REG-XP-033, REG-XP-065, REG-XP-066, REG-XP-067, REG-XP-068, REG-XP-014, REG-XP-080, REG-XP-081, REG-XP-085, REG-XP-124, REG-XP-130, REG-XP-131.

<a id="device-05"></a>

#### DEVICE-05 – Mountfehler verständlich anzeigen

**Prüfablauf.** Ein eigenes gesperrtes APFS-Testvolume einhängen → Die sichtbare Fehlermeldung im signierten Mac-Build prüfen.

**Mac-Befund.** Ein absichtlich gesperrtes APFS-Testvolume sorgte für einen echten Mountfehler. Der Mac-Testbuild zeigte die konkrete lokalisierte Ursache.

**Protokoll.** 5 Belegverweise für DEVICE-05.

<a id="device-06"></a>

#### DEVICE-06 – Dateisystemvarianten

**Prüfablauf.** D1 auf ext4, exFAT, NTFS und SMB testen → Namen mit Groß-/Kleinschreibung und Unicode vergleichen.

**Mac-Befund.** Dateisystemvarianten wurden mit exFAT, NTFS, APFS, SMB und einem separat freigegebenen ext4-Testmount geprüft. Die Belege enthalten Namenskonflikte, Begleitdateien und Wiederaufnahme.

**Protokoll.** 688 Belegverweise für DEVICE-06. Verknüpft mit REG-FS-01, REG-NTFS-01, REG-NTFS-02, REG-FS-02, REG-ARCH-06, REG-XP-054, REG-XP-033, REG-XP-065, REG-XP-068, REG-XP-011, REG-XP-014, REG-XP-020, REG-XP-024, REG-XP-031, REG-XP-036, REG-XP-042, REG-XP-080, REG-XP-081, REG-XP-084, REG-XP-085, REG-XP-104, REG-XP-105, REG-XP-106, REG-XP-107, REG-XP-110, REG-XP-112, REG-XP-118, REG-XP-139, REG-XP-140, REG-XP-141.

<a id="gruppe-12"></a>

### Vorschau, Thumbnails und Medien

<a id="media-01"></a>

#### MEDIA-01 – JPG-Absturzregression

**Prüfablauf.** Mehrere gültige JPG/JPEG lokal öffnen → Pfeiltasten vor/zurück → Schließen.

**Mac-Befund.** Mehrere gültige JPG- und JPEG-Dateien mit Unicode und gemischter Gross-/Kleinschreibung wurden in der signierten App ohne den früheren Absturz geöffnet.

**Protokoll.** 3 Belegverweise für MEDIA-01.

<a id="media-02"></a>

#### MEDIA-02 – Online-JPG und Thumbnails

**Prüfablauf.** JPG in jedem Cloud-Testordner anzeigen → Miniatur abwarten → Vorschau öffnen.

**Mac-Befund.** Online-JPEGs und Miniaturen wurden in der Mac-Dateiliste geprüft. Die zusätzliche Last- und Cache-Matrix wird als eigener Fall MEDIA-12 geführt.

**Protokoll.** 65 Belegverweise für MEDIA-02. Verknüpft mit REG-THUMB-02, REG-THUMB-06.

<a id="media-03"></a>

#### MEDIA-03 – Bildformate und defekte Dateien

**Prüfablauf.** PNG/WebP/GIF sowie beschädigte und nur umbenannte Bilddatei öffnen.

**Mac-Befund.** PNG, verlustfreies WebP und GIF wurden dekodiert. Ein defektes JPG und eine Binärdatei mit falscher Endung führten zu einer verständlichen Meldung.

**Protokoll.** 3 Belegverweise für MEDIA-03.

<a id="media-04"></a>

#### MEDIA-04 – Video online mit Ladeanzeige

**Prüfablauf.** Unter 2 GiB liegendes Online-Testvideo öffnen → Laden beobachten → Abspielen/Seek.

**Mac-Befund.** Ein Online-Video zeigte beim Öffnen einen Ladevorgang und anschliessend den Player. Die Belege dokumentieren den Unterschied zwischen Listenanzeige und Wiedergabe.

**Protokoll.** 39 Belegverweise für MEDIA-04.

<a id="media-05"></a>

#### MEDIA-05 – Bedienelemente nach Medientyp

**Prüfablauf.** Bild, Video und Audio nacheinander öffnen → Leertaste prüfen.

**Mac-Befund.** Für Bild, Video, Audio und animierte Formate wurden die jeweiligen Bedienelemente geprüft. Pause, Positionswechsel und erneutes Abspielen waren Teil des nativen Laufs.

**Protokoll.** 3 Belegverweise für MEDIA-05.

<a id="media-06"></a>

#### MEDIA-06 – Schneller Wechsel und Schliessen

**Prüfablauf.** Langsames Online-Bild öffnen → Mehrfach mit den Pfeiltasten wechseln → Während des Ladens schliessen.

**Mac-Befund.** In Build 674 endete der angehaltene echte iCloud-Abruf rund 2,3 Sekunden nach Beginn des Weiterblätterns. Die Vorschau zeigte danach das erwartete blaue Bild. Escape schloss den nächsten Ladevorgang ohne verspätete Vorschau oder Wiedergabe. Alle drei App-Testbilder stimmten mit dem unabhängigen iCloud-Rücklesen überein. Die separaten Nachweise für OneDrive, Google Drive, Dropbox und lokale Bilder ergänzen den vollständigen Fall.

**Protokoll.** 131 Belegverweise für MEDIA-06. Verknüpft mit REG-PREVIEW-02, REG-XP-008, REG-XP-032.

<a id="media-07"></a>

#### MEDIA-07 – Löschen in der Vorschau

**Prüfablauf.** Testbild entfernen → Abbrechen/Bestätigen prüfen → Parallel anderen Kopierjob abschließen lassen.

**Mac-Befund.** Löschen in der Vorschau wurde mit Abbruch und Bestätigung geprüft. Das Entfernen des letzten Bilds schloss den Viewer. Rückgängig war über den Papierkorb möglich.

**Protokoll.** 4 Belegverweise für MEDIA-07.

<a id="media-08"></a>

#### MEDIA-08 – Vorschau letzter/erster Eintrag

**Prüfablauf.** Nur ein Medium im Ordner → Öffnen/entfernen → Am Anfang/Ende navigieren.

**Mac-Befund.** Die Vorschau mit genau einem Bild blieb bei Vorwärts und Zurück auf Position 1 von 1. Abbruch und bestätigtes Entfernen wurden separat geprüft.

**Protokoll.** 3 Belegverweise für MEDIA-08.

<a id="media-09"></a>

#### MEDIA-09 – Größen- und Zeitlimits

**Prüfablauf.** Vorschauen mit eigenen kleinen Dateien öffnen, abbrechen und erneut anfordern. Das Bildlimit von 128 MiB und das Videolimit von 2 GiB mit Anbieterinformationen prüfen. Bei zu grossen Medien kontrollieren, dass kein Inhaltsabruf beginnt.

**Mac-Befund.** Die sichtbare Mac-App zeigte den iCloud-Zeitablauf, ermöglichte die Wiederholung und räumte abgebrochene Vorschauen auf. Reale und kontrollierte Anbieter-Metadaten belegten die Grössenprüfung vor dem Inhaltsabruf. Bei OneDrive bestätigte der Nachlauf beide Grenzen. Für iCloud und Dropbox deckt die vereinbarte Metadatenprüfung den grossen Videofall ab.

**Korrektur.** Miniatur und Vorschau werten die verfügbare Dateigrösse früh aus. Bei abgebrochenen oder verzögerten Anforderungen bleibt die Bedienung erreichbar. Speichermangel und vorübergehende Anfragedrosselung erhalten eigene Meldungen.

**Protokoll.** 244 Belegverweise für MEDIA-09. Verknüpft mit REG-OPEN-02, REG-THUMB-03, REG-PREVIEW-01, REG-PREVIEW-02, REG-XP-059, REG-XP-060, REG-XP-018, REG-XP-076, REG-XP-077, REG-XP-133, REG-XP-152, REG-XP-155.

<a id="media-10"></a>

#### MEDIA-10 – Text und Binärvorschau

**Prüfablauf.** UTF-8-Text, Text über 2 MiB und Binärdatei öffnen.

**Mac-Befund.** Die App zeigt begrenzte UTF-8-Textvorschau, behandelt geteilte Zeichen korrekt und meldet nicht unterstützte Binärinhalte.

**Protokoll.** 85 Belegverweise für MEDIA-10. Verknüpft mit REG-OPEN-01, REG-OPEN-02, REG-PREVIEW-01.

<a id="media-11"></a>

#### MEDIA-11 – Archiv-Medien

**Prüfablauf.** Bild in ZIP öffnen → Pfeiltasten/Schließen → Löschen suchen.

**Mac-Befund.** Ein Bild in einem neu erzeugten ZIP liess sich wiederholt ansehen und schliessen. Die Archivansicht bot eine schreibgeschützte Vorschau.

**Protokoll.** 3 Belegverweise für MEDIA-11.

<a id="media-12"></a>

#### MEDIA-12 – Miniaturen unter Last und Cache

**Prüfablauf.** Online-Bildordner scrollen → In einen anderen Ordner wechseln → Bilderordner erneut öffnen. Abrufe, sichtbare Bilder und Cache-Wiederverwendung prüfen.

**Mac-Befund.** Im direkten iCloud-Ort mit 39 Testeinträgen zeigte Build 674 bei der Rückkehr dieselbe dunkelblaue Miniatur ohne beobachteten zweiten Nutzdatenabruf. Nach Scrollen bis 100 Prozent lud eine sichtbar gewordene Bildzeile. Die richtige grüne Miniatur war später sichtbar. Für das einzelne iCloud-Profil wurde höchstens ein gleichzeitiger Nutzdatenprozess beobachtet. Die separate Prüfung bestätigte zwei gemeinsame Online-Slots. Die Mac-Nachweise für OneDrive, Dropbox, Google Drive und lokale Dateien ergänzen den vollständigen Fall.

**Protokoll.** 163 Belegverweise für MEDIA-12. Verknüpft mit REG-THUMB-01, REG-THUMB-02, REG-THUMB-03, REG-THUMB-04, REG-THUMB-05, REG-THUMB-06, REG-PREVIEW-02, REG-XP-035, REG-XP-046, REG-XP-076, REG-XP-123, REG-XP-146.

<a id="gruppe-13"></a>

### Archive und sichere Extraktion

<a id="arch-01"></a>

#### ARCH-01 – Unterstützte Formate öffnen

**Prüfablauf.** ZIP, TAR, TGZ/TAR.GZ, TAR.BZ2, TAR.XZ, TAR.ZST, 7z und RAR jeweils öffnen.

**Mac-Befund.** ZIP, TAR, TGZ, TAR.BZ2, TAR.XZ, TAR.ZST, 7z und ein echtes RAR5 wurden in der App geöffnet und in getrennte Testziele extrahiert.

**Protokoll.** 17 Belegverweise für ARCH-01. Verknüpft mit REG-ARCH-04, REG-ARCH-07.

<a id="arch-02"></a>

#### ARCH-02 – Gezielt und vollständig entpacken

**Prüfablauf.** Einzelne Mitglieder wählen und entpacken → Ohne Auswahl ganze Ansicht/aktuellen Präfix entpacken.

**Mac-Befund.** Ausgewählte ZIP- und Zstandard-Inhalte sowie vollständige Archive wurden extrahiert. Ein einzelner Unicode-Eintrag war Bestandteil des Nachtests.

**Protokoll.** 37 Belegverweise für ARCH-02. Verknüpft mit REG-ARCH-02, REG-ARCH-04, REG-ARCH-05, REG-ARCH-06, REG-ARCH-07.

<a id="arch-03"></a>

#### ARCH-03 – ZIP erstellen

**Prüfablauf.** Dateien und leere Unterordner auswählen → ZIP erzeugen → Erneut öffnen.

**Mac-Befund.** Der native Speicherdialog erzeugte ZIPs für eine einzelne Datei und für eine Auswahl mit leerem Ordner. Ein unabhängiger ZIP-Leser prüfte die Inhalte.

**Protokoll.** 3 Belegverweise für ARCH-03.

<a id="arch-04"></a>

#### ARCH-04 – Konflikte und Undo beim Extrahieren

**Prüfablauf.** Gleichnamige Zieldatei vorbereiten → Entpacken → Rückgängig.

**Mac-Befund.** Eine doppelte Extraktion erzeugte «Ordner (2)». Rückgängig entfernte nur das zweite Ergebnis, während die erste Ausgabe bytegenau erhalten blieb.

**Protokoll.** 24 Belegverweise für ARCH-04. Verknüpft mit REG-DROP-02, REG-ARCH-02, REG-ARCH-03, REG-ARCH-05, REG-ARCH-06.

<a id="arch-05"></a>

#### ARCH-05 – Traversal und absolute Pfade

**Prüfablauf.** Archive mit ../, absoluten Pfaden, unsicheren Duplikaten und Symlink-/Hardlink-Ausbruch extrahieren versuchen.

**Mac-Befund.** TAR-Einträge mit Traversal und absolutem Pfad wurden vor dem Schreiben ausserhalb des Zielordners blockiert. Eigene Kontrolldateien belegten den Schutz.

**Protokoll.** 3 Belegverweise für ARCH-05.

<a id="arch-06"></a>

#### ARCH-06 – Archivbomben und Sonderdateien

**Prüfablauf.** Über Grenzwerten deklarierte Archive sowie Gerätedateien/Sondertypen testen.

**Mac-Befund.** Ein deklarierter übergrosser TAR-Eintrag, eine FIFO und Geräteeinträge wurden ohne Veröffentlichung der gefährlichen Archivmitglieder abgelehnt.

**Protokoll.** 4 Belegverweise für ARCH-06.

<a id="arch-07"></a>

#### ARCH-07 – Kaputt, leer und verschlüsselt

**Prüfablauf.** Leeres, abgeschnittenes und passwortgeschütztes Archiv öffnen.

**Mac-Befund.** Ein leeres ZIP zeigte einen passenden Leerzustand. Ein beschädigtes oder verschlüsseltes Archiv erhielt den dokumentierten Fehler- beziehungsweise Passwortzustand.

**Protokoll.** 11 Belegverweise für ARCH-07. Verknüpft mit REG-ARCH-01.

<a id="arch-08"></a>

#### ARCH-08 – Read-only im Archiv

**Prüfablauf.** Archivbereich aktivieren → Umbenennen, Verschieben, Einfügen und Datei-Eigenschaften prüfen.

**Mac-Befund.** Umbenennen, Löschen und Einfügen im schreibgeschützten Archiv wurden abgefangen. Dateieigenschaften von Archivmitgliedern blieben verfügbar.

**Protokoll.** 5 Belegverweise für ARCH-08.

<a id="gruppe-14"></a>

### Suche, Vergleich und Mehrfach-Umbenennen

<a id="tools-01"></a>

#### TOOLS-01 – Rekursive Suche

**Prüfablauf.** Teilnamen, Wildcards und Groß-/Kleinschreibung testen → Anderen absoluten Suchstart wählen.

**Mac-Befund.** Der Suchdialog startete im aktiven Pfad, zeigte vollständige Ergebniswege und liess die Gross-/Kleinschreibung standardmässig abgewählt.

**Protokoll.** 10 Belegverweise für TOOLS-01.

<a id="tools-02"></a>

#### TOOLS-02 – Suche abbrechen und Fehler

**Prüfablauf.** Großen Baum mit unlesbarem Ordner und Symlink-Zyklus durchsuchen → Abbrechen.

**Mac-Befund.** Abbruch, unlesbares Unterverzeichnis und Symlink-Schleife wurden geprüft. Der Teilergebnis-Hinweis blieb verständlich und die Ergebnisse enthielten vollständige Pfade.

**Protokoll.** 4 Belegverweise für TOOLS-02.

<a id="tools-03"></a>

#### TOOLS-03 – Verzeichnisvergleich

**Prüfablauf.** Gleiche, inhaltlich andere, nur links/rechts und unlesbare Dateien vergleichen.

**Mac-Befund.** Der Ordnervergleich erkannte gleiche, unterschiedliche und nur einseitig vorhandene Dateien. Auch gewöhnliche ._-Dateien mit gleichen Längen, aber anderen Bytes wurden unterschieden.

**Protokoll.** 7 Belegverweise für TOOLS-03.

<a id="tools-04"></a>

#### TOOLS-04 – Vergleich online und Abbruch

**Prüfablauf.** Cloud-Testordner vergleichen → Während Lesen abbrechen.

**Mac-Befund.** Ein echter Google-Drive-Testordner wurde mit einem eigenen Dropbox-Testordner verglichen. Download, Ergebnisanzeige und Abbruch sind im nativen Ablauf belegt.

**Protokoll.** 6 Belegverweise für TOOLS-04.

<a id="tools-05"></a>

#### TOOLS-05 – Mehrfach-Umbenennung mit Vorschau

**Prüfablauf.** Muster [N], [E], [C], Startnummer, Ziffernbreite und Suchen/Ersetzen ausprobieren → Vorschau → Anwenden.

**Mac-Befund.** Eine Umbenennungsvorschau kombinierte Name, Zähler, Endung und Ersetzung. Die angewendeten Namen entsprachen der Vorschau und die SHA‑256-Werte blieben gleich.

**Protokoll.** 3 Belegverweise für TOOLS-05.

<a id="tools-06"></a>

#### TOOLS-06 – Umbenennungs-Konflikte

**Prüfablauf.** Doppelte Zielnamen, belegte Ziele, ungültige Zeichen und zyklische Namenswechsel vorbereiten.

**Mac-Befund.** Ungültige Pfade, doppelte Zielnamen und vorhandene Dateien blockierten die Anwendung eines unzulässigen Plans.

**Protokoll.** 8 Belegverweise für TOOLS-06.

<a id="tools-07"></a>

#### TOOLS-07 – Veraltete Vorschau

**Prüfablauf.** Vorschau erzeugen → Regel ändern bzw. Datei extern ändern → Anwenden versuchen.

**Mac-Befund.** Eine nach der Vorschau extern geänderte Testdatei stoppte die Anwendung. Die ursprünglichen Namen und die bewusst geänderten Daten blieben erhalten.

**Protokoll.** 3 Belegverweise für TOOLS-07.

<a id="tools-08"></a>

#### TOOLS-08 – Teilfehler und Rücknahme

**Prüfablauf.** Bei Batch-Rename im Test Rechtefehler nach Teilmenge injizieren → Zustand und History prüfen → Undo.

**Mac-Befund.** Bei teilweisem Scheitern blieben noch rückgängig machbare Vorgänge in der Historie. Ein blockierter Zielname wurde im Test absichtlich erzeugt.

**Protokoll.** 3 Belegverweise für TOOLS-08.

<a id="tools-09"></a>

#### TOOLS-09 – Werkzeuggrenzen

**Prüfablauf.** Mehr als 10.000 Rename-Kandidaten und aktive Archivansicht testen.

**Mac-Befund.** Eine Auswahl von 10’001 Einträgen wurde gegen die Grenze von 10’000 geprüft. Die Anwendung blieb deaktiviert und der Testbestand unverändert.

**Protokoll.** 5 Belegverweise für TOOLS-09.

<a id="gruppe-15"></a>

### Eigenschaften, Einstellungen und Ergonomie

<a id="prop-01"></a>

#### PROP-01 – Eigenschaften des angeklickten Eintrags

**Prüfablauf.** Andere Datei markieren → Auf Ziel rechtsklicken Eigenschaften → Lokal/NAS/Cloud wiederholen.

**Mac-Befund.** Eigenschaften wurden am jeweils angeklickten Eintrag auf APFS, echtem SMB und Dropbox geprüft. Auswahl, Typ und Identität blieben zugeordnet.

**Protokoll.** 81 Belegverweise für PROP-01. Verknüpft mit REG-NAS-06, REG-PROP-01, REG-XP-027, REG-XP-098, REG-XP-102.

<a id="prop-02"></a>

#### PROP-02 – NAS-Metadaten

**Prüfablauf.** Datei über SMB/GVFS mit bekanntem Datum/Rechten prüfen → Providerdaten vergleichen.

**Mac-Befund.** NAS-Eigenschaften wurden mit den Angaben des Testbestands verglichen, darunter Typ, Grösse, Änderungsdaten und verfügbare Metadaten.

**Protokoll.** 117 Belegverweise für PROP-02. Verknüpft mit REG-NAS-06, REG-NTFS-02, REG-NAS-23, REG-XP-056, REG-XP-057, REG-XP-098.

<a id="prop-03"></a>

#### PROP-03 – Ordnergrösse freiwillig berechnen

**Prüfablauf.** Eigenschaften großer Teststruktur öffnen → Größe berechnen → Fehler/Timeout simulieren.

**Mac-Befund.** Die Ordnergrösse blieb beim Öffnen zunächst unberechnet. Die ausdrücklich gestartete Berechnung, ihr Abbruch und die Identität des geöffneten Ordners wurden geprüft.

**Protokoll.** 187 Belegverweise für PROP-03. Verknüpft mit REG-KEY-02, REG-CLOUD-38, REG-NAS-24, REG-PROP-01, REG-XP-007, REG-XP-028, REG-XP-021, REG-XP-074, REG-XP-091.

<a id="prop-04"></a>

#### PROP-04 – Dunkelmodus und Sprache

**Prüfablauf.** Dunkelmodus-Checkbox umschalten → Deutsch/Englisch wechseln → Dialoge öffnen → Neustart.

**Mac-Befund.** Englisch und Deutsch sowie Hell- und Dunkelmodus wurden im sichtbaren Mac-Build gewechselt. Menüs und Einstellungen wurden anschliessend geprüft.

**Protokoll.** 75 Belegverweise für PROP-04. Verknüpft mit REG-XP-062.

<a id="prop-05"></a>

#### PROP-05 – Tastaturbefehle und Fokus

**Prüfablauf.** Dateiaktionen mit den macOS-Tastenkombinationen auslösen → Aktiven Bereich wechseln → Tastaturfokus in Eingabefeldern und Dialogen prüfen.

**Mac-Befund.** Die Mac-Tastaturbefehle wurden am aktiven Bereich geprüft, darunter Cmd-Umschalt-Punkt für versteckte Dateien und Leertaste für Vorschau.

**Protokoll.** 138 Belegverweise für PROP-05. Verknüpft mit REG-KEY-01, REG-KEY-02, REG-KEY-03, REG-XP-009, REG-XP-099, REG-XP-101.

<a id="prop-06"></a>

#### PROP-06 – Skalierung und kleine Fenster

**Prüfablauf.** Testauflösungen/Skalierungen durchgehen → Dialoge, Queue und lange Namen anzeigen.

**Mac-Befund.** Die Mac-App wurde bei 100, ungefähr 150 und 200 Prozent Skalierung geprüft. Bedienbarkeit und Layout bei kleinem Fenster waren Bestandteil der Prüfung.

**Protokoll.** 101 Belegverweise für PROP-06. Verknüpft mit REG-XP-051, REG-XP-055, REG-XP-010, REG-XP-012.

<a id="prop-07"></a>

#### PROP-07 – Tastatur und sichtbarer Fokus

**Prüfablauf.** Ohne Maus Einstellungen, Orte, Dialoge und Auftragssteuerung bedienen → Escape/Tab nutzen.

**Mac-Befund.** Tastaturreihenfolge und sichtbarer Fokus wurden in der signierten App kontrolliert. Eine Bildmessung bestätigte den Fokusrahmen der identifizierten Karten.

**Protokoll.** 138 Belegverweise für PROP-07. Verknüpft mit REG-KEY-01, REG-KEY-02, REG-NAS-19, REG-NAS-20, REG-DROP-06, REG-XP-052, REG-XP-053, REG-XP-009, REG-XP-012.

<a id="prop-08"></a>

#### PROP-08 – Fehlertexte und Statusfarben

**Prüfablauf.** Offline/Permission/Quota-Fehler auslösen → Hell/Dunkel prüfen.

**Mac-Befund.** Fehlertexte und Statusfarben wurden im hellen englischen und dunklen deutschen Fenster geprüft. Rotes Fehlersymbol und Meldung waren gemeinsam sichtbar.

**Protokoll.** 244 Belegverweise für PROP-08. Verknüpft mit REG-HISTORY-01, REG-NAS-18, REG-FS-02, REG-FS-03, REG-HISTORY-02, REG-FS-04, REG-NTFS-03, REG-NTFS-04, REG-CLOUD-35, REG-HISTORY-03, REG-XP-022, REG-XP-023, REG-XP-070, REG-XP-100.

<a id="gruppe-16"></a>

### Sicherheit, Leistung und Dauerbetrieb

<a id="safe-01"></a>

#### SAFE-01 – Zugangsdaten und Dateirechte

**Prüfablauf.** Berechtigungen von Testprofil, rclone-Konfig und Journal prüfen → Redigierte Logs/Prozessargumente auf Test-Secrets untersuchen.

**Mac-Befund.** Zugangsdaten, private Konfigurationen und Dateiberechtigungen wurden in isolierten Profilen geprüft. Die Belege verwenden technische Ergebnisse ohne Geheimwerte.

**Protokoll.** 65 Belegverweise für SAFE-01.

<a id="safe-02"></a>

#### SAFE-02 – Runtime-Download und Prüfsumme

**Prüfablauf.** In Testprofil rclone-Bereitstellung starten → Falsche Prüfsumme/Downloadfehler simulieren.

**Mac-Befund.** In einem isolierten Verzeichnis wurden Download, Prüfsumme und private Installation der benötigten Laufzeitkomponente geprüft. Auch fehlerhafte Komponenten wurden berücksichtigt.

**Protokoll.** 44 Belegverweise für SAFE-02.

<a id="safe-03"></a>

#### SAFE-03 – Unvertrauenswürdige Mount-Metadaten

**Prüfablauf.** Fremde/unerwartete Mount-Konfiguration und Namespace-Optionen als Fixture einspeisen.

**Mac-Befund.** Nicht vertrauenswürdige und widersprüchliche Mount- oder Anbieter-Metadaten wurden mit eigenen Testobjekten geprüft. Unpassende Identität und Typ stoppten den Zugriff.

**Protokoll.** 26 Belegverweise für SAFE-03.

<a id="safe-04"></a>

#### SAFE-04 – 20’000 Dateien anzeigen

**Prüfablauf.** D2-Liste kalt/warm öffnen → Sortieren, filtern, scrollen → CPU/RAM und Latenz erfassen.

**Mac-Befund.** Ein historischer Testbestand mit rund 20’000 sichtbaren Einträgen prüfte Listenverhalten und Bedienbarkeit. Namen, Grössen und Dateiintegrität des eigenen Bestands waren dokumentiert.

**Protokoll.** 12 Belegverweise für SAFE-04.

<a id="safe-05"></a>

#### SAFE-05 – Grosse Historie und viele Aufträge messen

**Prüfablauf.** 1.000 History-Einträge und 20 Jobs laden → Scrollen, minimieren, Einstellungen öffnen.

**Mac-Befund.** Die blätterbare Historie mit über 1’000 Einträgen und eine umfangreiche Warteschlange wurden gemessen. Die Tests prüften Zugriff auf alte Einträge und echte Rückgängig-Aktion.

**Protokoll.** 9 Belegverweise für SAFE-05.

<a id="safe-06"></a>

#### SAFE-06 – Kurzer Funktionslauf mit Netzwechseln

**Prüfablauf.** Kurzen Funktionslauf in der signierten Mac-App durchführen → Netzwechsel sowie Wiederaufnahme prüfen → Auftragsstatus, Zielbytes und Fehlertexte abgleichen.

**Mac-Befund.** Der dokumentierte Mac-Abschluss verwendete einen kurzen Funktionslauf direkt in der signierten App auf dem physischen Mac. Die Nachweise umfassen Netzwechsel und Wiederaufnahme.

**Protokoll.** 805 Belegverweise für SAFE-06. Verknüpft mit REG-NAS-08, REG-NAS-09, REG-NAS-10, REG-NAS-13, REG-NAS-17, REG-NAS-22, REG-NAS-23, REG-NAS-24, REG-NAS-26, REG-NAS-27, REG-NAS-28, REG-XP-054, REG-XP-013, REG-XP-015, REG-XP-017, REG-XP-019, REG-XP-038, REG-XP-039, REG-XP-040, REG-XP-041, REG-XP-043, REG-XP-044, REG-XP-045, REG-XP-090.

<a id="safe-07"></a>

#### SAFE-07 – Wiederholtes Öffnen/Schließen

**Prüfablauf.** 50-mal Preview, Eigenschaften und Einstellungen öffnen/schließen → Threads, Tempdateien und RAM vergleichen.

**Mac-Befund.** Je 50 native Wiederholungen für Vorschau, «Informationen» und Einstellungen wurden mit aktualisierter Ansicht und Inhaltskontrolle durchgeführt.

**Protokoll.** 4 Belegverweise für SAFE-07.

<a id="safe-08"></a>

#### SAFE-08 – Automatisierte Mac-Regressionsprüfungen

**Prüfablauf.** Gezielte Mac-Testreihen für Kopie, Cloud, Wiederaufnahme und weitere Komponenten ausführen → Ausgaben und Fehlerfälle dokumentieren.

**Mac-Befund.** Automatisierte Mac-Testreihen prüften unter anderem dauerhafte lokale Kopie, Cloud-Warteschlange, Wiederaufnahme und Fehleradapter. Die Anzahl der Einzelprüfungen fliesst nicht in die Anzahl der bestandenen Fall-IDs ein.

**Protokoll.** 768 Belegverweise für SAFE-08. Verknüpft mit REG-QUEUE-03.

<a id="safe-09"></a>

#### SAFE-09 – Handbuch offline und Paketvollständigkeit

**Prüfablauf.** HTML-Handbuch ohne Netzwerk öffnen → Suche, Bilder, Navigation, Druckansicht und Links testen → Paketinhalt prüfen.

**Mac-Befund.** Das mitgelieferte Offline-Handbuch wurde mit Suche, Navigation, Archivabschnitt und Druckvorschau geprüft. Die Datei- und Paketnachweise ergänzen die sichtbare Prüfung.

**Protokoll.** 37 Belegverweise für SAFE-09.

<a id="offene-faelle"></a>

## Ausnahmen vom Mac-Prüfumfang

**START-03 – Standardzuordnung für normale Ordner.** Der Doppelklick auf einen Schreibtischordner öffnete auf dem geprüften Mac unter macOS 27.2.1 sowohl im Hauptkonto als auch im getrennten Testkonto Finder. Die Wiederholung im Hauptkonto bestätigte Finder unabhängig von der App-Meldung als wirksamen Öffner. Der Fall wurde aus der Mac-Abnahme entfernt und bleibt im Windows-Plan dokumentiert. Der Finder-Dienst «In OpenCommander öffnen» ist im installierten Build 695 geprüft. [Prüfverlauf](mac-folder-association-followup-2026-11-10.md#gegenversuch-im-separaten-lokalen-standardkonto)

**WebDAV.** Ausgenommen sind Implementierung und Live-Abnahme. Die SMB/NAS-Variante des gemischten Falls SERVER-08 ist bestanden. [SERVER-08](#server-08)

## Nachweise für Linux und Windows

- Die [Linux-Referenzfälle](../linux/docs/testplan/testfaelle.json) enthalten die ursprünglichen Voraussetzungen, Schritte und Soll-Ergebnisse.
- Das [Mac-Abnahmeprotokoll](mac-linux-acceptance-ledger-2026-10-18.json) führt alle 157 Mac-Fälle und die getrennt dokumentierte Ausnahme START-03. Der [Anforderungsabgleich](mac-open-case-requirements-audit.json) bestätigt, dass keine Mac-Fälle im vereinbarten Umfang offen sind.
- Die [Windows-Prüfliste als CSV](windows-acceptance-cases.csv) enthält weiterhin 158 Fälle, darunter START-03. Die [Windows-Nachtestanleitung](windows-acceptance-checklist.md) beschreibt das Vorgehen. Windows-Ergebnisse werden separat erfasst.
