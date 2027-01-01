# OpenCommander MCP · macOS 738 und 739 · 1. Januar 2027

Ausgangspunkt ist Build 737 (a8bbaa6d). Build 738 wurde zweimal mit Xcode
für Mac Catalyst arm64 als Debug-Build ohne Signatur kompiliert, zuletzt mit
den lokalen Ordnerfreigaben. Anschliessend wurden 738 und 739 mit Developer ID signiert, notarisiert und installiert.
Die Distributionsprüfung für 739 inklusive NTFS, FSKit, Hilfsdienst,
Zeichnungsvergleich, angehefteter Notarisierung und Gatekeeper bestand.
[Einrichtung und Grenzen](../mcp/README.md).

## Prüfungen

Acht Gruppen mit Node 22, dem MCP-SDK, Swift und rclone 1.75.2 bestanden.

1. stdio-Verbindung, Werkzeugliste, Datei anlegen, lesen, Metadaten, Listen,
   Text- und Namenssuche, Datei- und Ordnerkopie, Verschieben, SHA-256.
2. Relative Ausbrüche, Symlink, vorhandenes Ziel und schreibgeschützter Ort
   abgewiesen. Quelle unverändert.
3. Lokaler WebDAV-Server mit temporärer Anmeldung, Binärdaten hin und zurück,
   Namenskonflikt, Suche und Verschieben.
4. Bei geänderter Quelle nach der Kopie bleibt die Quelle erhalten.
5. Abbruch während des Schreibens meldet keinen Erfolg. Das Teilziel wird
   bei einem neuen Versuch nicht überschrieben.
6. Echter MCP-Client und Swift-Mailbox mit Testadapter. Leserechte,
   Schreiben, Rücklesen, Sperren, lokales Verschieben und ausgetauschter
   Ordner geprüft. Der erste Lauf mit lokaler Freigabe scheiterte an
   /var und /private/var. Der Server löst den Pfad jetzt vor der Prüfung
   von Datenträger und Inode auf. Wiederholung bestanden.

7. Datei- und rekursiver Ordnervergleich inklusive gleich grosser Dateien
   mit unterschiedlichem Inhalt.
8. Nativer Zeichnungsvergleich, PDF-Ausgabe und Schutz vorhandener Dateien.

Weitere Prüfungen bestanden für Zeichnungen (46 Fälle), koordinierte
Warteschlangen (33 Fälle), OneDrive und Cloud-Speicher.

Codex-Registrierung ausgelesen und über deren tatsächliche Startargumente
15 Werkzeuge und ausschliesslich den festen Übungsort Test festgestellt.
Der Paketierungsschritt für das optionale MCP-Verzeichnis wurde separat geprüft.
npm audit meldete für die installierten Produktionsabhängigkeiten keine bekannten Schwachstellen.

## Anbieter

In den vier synchronisierten Ordnern wurden mit dem Server jeweils zufällig
benannte Testdateien angelegt, per Textsuche gefunden, zurückkopiert und
inhaltlich sowie per SHA-256 verglichen. Die Dateien dieser ersten Prüfung wurden entfernt. Separate QA-Ordner bleiben für Nachprüfungen erhalten.

| Dienst | Sync-Ordner | Bestätigung beim Anbieter |
| --- | --- | --- |
| Google Drive | bestanden | 54 Bytes, SHA-256 beim Anbieter identisch, nach Aufräumen kein aktiver Treffer |
| iCloud Drive | bestanden | ausstehend |
| Dropbox | bestanden | ausstehend |
| OneDrive | bestanden | ausstehend |
| pCloud | kein Testort | ausstehend |

Die macOS-Statusabfrage bestätigte für die drei übrigen Sync-Ordner innerhalb
von 20 Sekunden keinen Upload. Das ist kein Nachweis eines Fehlers.

## Direkte App-Verbindungen

Build 738 blockierte das Anlegen eines neuen Online-Ordners wegen eines
unabhängigen pausierten Auftrags. Build 739 reserviert den geprüften Zielpfad.
Bei pCloud bleibt die Koordination mit den eingebundenen Laufwerken erhalten.

OneDrive online bestand in Build 739 mit einem bestehenden pausierten Auftrag.
Über die App wurde der Testordner OpenCommander-MCP-739-QA erstellt und für
Lesen und Neuanlegen freigegeben. Ein echter MCP-Client legte eine SVG-Datei
mit 173 Bytes an, prüfte Grösse und Inhalt, kopierte lokal und verglich
per SHA-256. Der Vergleich mit einer veränderten Zeichnung ergab sichtbare
Unterschiede und einen PDF-Bericht. Wiederholbar mit `node app-test.mjs`
im Verzeichnis mcp und dem Namen der ausdrücklich freigegebenen QA-Sitzung
als Argument. Ohne Argument werden nur temporäre Freigaben angezeigt.

Google Drive und Dropbox meldeten bei der direkten Verbindung eine geänderte
Kontobindung. Keine Neuzuordnung alter Aufträge. Die direkte Prüfung von
pCloud und iCloud sowie der Entzug der Testfreigabe in der Oberfläche
stehen beim Paketieren noch aus. Der Widerruf wurde im Swift-Test geprüft.

## Nachprüfung und Abschluss mit Build 740

- pCloud online bestand unter 739 mit einem eigenen neuen Ordner, SVG-Upload,
  Rücklesen, lokalem Download, SHA-256-Vergleich und PDF-Bericht.
- iCloud online las unter 739 die synchronisierte Testdatei mit 24 Bytes.
  Das Erstellen von Datei und Unterordner scheiterte. Der bisherige
  Nachweis verlangte eine bestehende Objekt-ID für einen neuen Namen.
  Build 740 verifiziert das Elternverzeichnis und reserviert darin den
  neuen Namen. Alle 37 Cloud-Speicherprüfungen inklusive des neuen Tests
  für die Pfadgrenze bestanden. Im echten iCloud-Testordner bestanden
  SVG-Upload (173 Bytes), Rücklesen, Download, SHA-256 und PDF-Vergleich.
  Auch das Anlegen eines Unterordners und das erneute Online-Auflisten
  seines leeren Inhalts bestanden. Anschliessend waren null Testfreigaben aktiv.
- Build 740 wurde signiert, von Apple akzeptiert, mit Notarisierungsticket
  installiert und per Gatekeeper geprüft. 8/8 MCP-Gruppen ohne Auslassung.
  OneDrive zeigte nach erneutem App-Start die Dateiliste ohne neue Anmeldung.
  Die bestehende pausierte Übertragung blieb pausiert. App-Neustart und
  manueller Widerruf entfernten die jeweiligen Freigaben. Die Testdateien
  verbleiben in den QA-Ordnern.
- Google Drive und Dropbox online verlangen auch unter 740 die Bestätigung
  der geänderten Kontobindung. Die Sync-Prüfung ersetzt diesen Test nicht.

## Online-Nachtest zu Build 740 und Windows-Abgleich

Beide Kontobindungen wurden nach Prüfung der synthetischen Testdatei über
OpenCommander bestätigt. Beide Online-Listen luden. Alte Aufträge wurden
nicht neu zugeordnet. Abschliessend wurden null temporäre Freigaben gemeldet.

- Dropbox über die Mac-App und MCP. Eine SVG-Datei mit 173 Bytes anlegen,
  Metadaten und Inhalt lesen und herunterladen gelang. Beim anschliessenden
  SHA-256-Vergleich trat ein Timeout auf. Der erneute Vergleich und der
  PDF-Bericht mit derselben Datei bestanden ohne erneuten Upload.
- Google Drive über den direkten rclone-Zugang des ausgelieferten MCP-Servers
  mit temporärer Konfiguration für den eindeutigen QA-Unterordner. Anlegen,
  Lesen, Download, SHA-256 und PDF-Bericht bestanden. Der lokale Sync-Zugriff
  meldete bei einer getrennten Prüfung einen Timeout.
- Einschränkung in 740. Der MCP-Dialog der App verweigerte den Google-Ordner.
  Für die Auswahl eines einzelnen Ordners prüft 740 den gesamten Inhalt der
  Wurzel auf Eindeutigkeit. Es gab 13 Gruppen mehrfach vorhandener Namen
  ausserhalb des Testordners. Die nachfolgende Quellcodeänderung verwendet
  nur zur Auflösung des expliziten Drive-Stammordners eine frische Liste
  ohne mehrdeutige Namen. Die Inhaltsprüfung bleibt strikt. Für die
  Dialogkorrektur steht der Live-Test in einem neuen Mac-Build aus.

### Windows rc22

Verglichen wurden der Nachweis 8770f6c0 und die Änderung 4c2362dd.
Der Windows-Host mit WinFsp und lwext4 ist kein Bestandteil des Mac-Pakets
740. Ein extern installierter ext-Treiber wurde nicht geprüft.

- Der parallele Test aus windows/native_ext/resilience.py bestand mit vier
  Workern und zwölf Ersetzungen im lokalen temporären Verzeichnis auf dem
  Mac. Das ist ein Dateisystemtest ausserhalb der App.
- Der Mac-NTFS-Test auf einem frischen 64-MiB-Abbild bestand mit 25 PASS-
  Meldungen. Der ergänzte Fall prüft alte Daten bei Offset 73728, Kürzen,
  Schreiben nach einer Lücke und Erhalt der Nachbarbytes. Die vorhandenen
  Prüfungen für explizite Flushes, simulierten Flush-Fehler, Wiederholung
  und erneutes Öffnen bestanden. Kein physischer Datenträger wurde verändert.
- Quellprüfung des Baums in Pane.swift und FileEntry.swift. Kinder werden
  im Hintergrund geladen und der Name des Startvolumes wird einmal ermittelt.
  Die konkrete Qt-Abfrage entfällt. Bei fehlenden Metadaten kann
  isPhysicalDirectory weiterhin synchron nachfragen. Kein Hängertest
  mit ausgefallenem Laufwerk. Die Windows-UAC-Abfrage entfällt auf macOS.

Der Swift-Test für die neue Drive-Ordnerauflösung bestand mit eindeutiger,
mehrdeutiger, falsch geschriebener, fehlender und nachträglich duplizierter
Auswahl. Die strikte Auflistung blieb gesperrt. Die Kapazitäts- und
Papierkorbtests für alle fünf Anbieter bestanden ebenfalls.
