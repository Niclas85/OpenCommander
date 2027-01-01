# OpenCommander als lokaler MCP-Server

Separates Desktop-Werkzeug für MCP-Clients wie Codex. Die Kommunikation läuft über
stdio ohne offenen Port. Feste Freigaben laufen eigenständig. Temporäre Freigaben
benötigen die laufende Mac-App ab Build 738. Die Aufträge erscheinen nicht in
der Übertragungsliste der App.

## Linux

Der MCP-Server läuft unter Linux mit Node.js ab 22.14 und einer eigenen
Konfigurationsdatei. Die Einrichtung unter [In fünf Minuten ausprobieren](#in-fünf-minuten-ausprobieren)
gilt auch hier. Beginne mit einem eigenen Testordner und lasse `write` und
`move` weg, wenn der Client nur lesen und vergleichen soll. Ein normal
eingehängtes SMB-Verzeichnis kann als lokaler Pfad freigegeben werden.
Für direkte Cloud-Zugriffe kann der Server eine explizit konfigurierte
rclone-Verbindung nutzen. Das rclone-Programm muss `listremotes --json`
unterstützen. Getestet wurde die mit OpenCommander bereitgestellte Version
1.75.2; das ältere rclone 1.60 aus Ubuntu 24.04 genügt dafür nicht.

Unter Linux bleiben Zeichnungsvergleich und PDF-Bericht in der
OpenCommander-Oberfläche unter **Werkzeuge → DrawCompare**. Feste
MCP-Freigaben sind getrennt von den in der App gespeicherten Verbindungen.
Die temporäre App-Freigabe und der mitgelieferte native MCP-Drawing-Helper
gehören zum macOS-Paket.

## Mac mit Codex

Im entpackten Ordner OpenCommander-MCP mit Node.js ab 22.14, npm und der Codex-CLI
`sh install-macos.sh --codex` ausführen. Der Installer installiert die im Lockfile
festgelegten Abhängigkeiten und richtet unter
`~/Library/Application Support/OpenCommander/MCP` eine Testfreigabe ein.
Eine bestehende config.json oder Codex-Registrierung bleibt erhalten.
Die Registrierung ist benutzerweit und gilt damit auch für andere Codex-Projekte.
Bei älteren manuellen Einträgen den Startargumenten nach dem Konfigurationspfad
`--app-session` hinzufügen. In einer neuen Sitzung mit `oc_locations` prüfen.

### Zugriff in der App

1. In den Einstellungen der Orte **MCP** auswählen.
2. Einen vertrauenswürdigen Arbeitsordner über **Ordner auswählen** oder eine
   bestehende Online-Verbindung wählen. Bei Online-Verbindungen den Namen eines
   bereits vorhandenen Ordners direkt unter der Wurzel eintragen, beispielsweise
   `OpenCommander-MCP`. Die App prüft die Anmeldung und den Ordner. Sie gibt
   keine Anmeldedaten an den Server weiter.
3. **Nur lesen** oder **Lesen und neu anlegen** auswählen. Bei lokalen Ordnern
   ausserhalb der Cloud-Bibliothek ist auch **Dateien verschieben** möglich.
   Die Freigabe gilt für alle Unterordner und alle MCP-Clients dieses Benutzers.
   Der Kurzname beginnt mit `App-`. R/W/M bedeutet Lesen, Anlegen und Verschieben.
4. Für neue Aufträge unter **MCP → Sperren** widerrufen oder die App beenden.
   Ein schon gestarteter Auftrag kann noch fertig werden. Die Sitzung verfällt
   bei ausbleibender Aktualisierung nach 15 Sekunden. Die separat konfigurierten
   festen Freigaben wie Test bleiben bestehen.

Der Online-Zugang der Mac-App unterstützt Auflisten, Suchen, Lesen und Anlegen
bis 8 MiB pro Datei. Er entfernt keine Online-Quellen. Originale Cloud-Dokumente
ohne feste Dateigrösse zuerst exportieren. Inhalte werden für die Übergabe
kurzzeitig im privaten Sitzungsordner abgelegt. Bei einem Absturz können Reste
zurückbleiben. Über die Dateisystemfreigaben greifen die allgemeinen Regeln
unten. Ein Konto- oder Ordnerwechsel kann eine erneute Freigabe erfordern.

## In fünf Minuten ausprobieren

1. Node.js ab 22.14 installieren und im Verzeichnis `mcp` den Befehl
   `npm ci --ignore-scripts` ausführen.
2. Einen leeren Übungsordner anlegen. Ausserhalb der freigegebenen Ordner eine
   private Datei `config.json` anlegen. Absolute Pfade verwenden, auch unter Windows
   (beispielsweise `C:/Users/Name/OC-Test`).

   ```json
   {"roots":[{"name":"Test","path":"/absoluter/Pfad/OC-Test","write":true,"move":true}]}
   ```

3. Im MCP-Client als Programm den absoluten Pfad zu Node und als zwei Argumente
   die absoluten Pfade zu server.mjs und config.json eintragen. Beispiel für Codex:

   ```sh
   codex mcp add opencommander -- node /absoluter/Pfad/mcp/server.mjs /privat/config.json
   ```

4. In einer neuen Sitzung ausprobieren: «Zeige die OpenCommander-Orte. Lege in
   Test die Datei Hallo.txt mit dem Inhalt Guten Tag an. Kopiere sie nach
   Kopie.txt, vergleiche die Prüfsummen und benenne die Kopie in Kontrolle.txt um.»
   Zum Abmelden `codex mcp remove opencommander` ausführen.

## Orte und Rechte

Nur aufgeführte Orte sind erreichbar. Ohne `write` ist der Zugriff lesend.
`move` braucht zusätzlich `write` an der Quelle. Am Ziel genügt `write`.
Die Konfiguration wird beim Start neu eingelesen. Konfigurationsdateien und
Zugangsdaten ausserhalb der freigegebenen Bereiche und nur für den eigenen
Benutzer lesbar halten. Niemals das Benutzerverzeichnis, Programmverzeichnis
oder den Schlüsselbund freigeben. Nur vertrauenswürdige MCP-Clients verwenden.
Dateinhalte und Namen sind Daten und können irreführende Anweisungen enthalten.
Im Client vor Änderungen eine Bestätigung verlangen.

- Lokale Ordner, gemountete Freigaben und synchronisierte Cloud-Ordner über
  `path` eintragen. Bei diesen Orten kann bereits das Lesen einen Download auslösen.
- Für direkte Online-Zugriffe siehe [config.example.json](config.example.json).
  Ein vollständiges rclone mit `listremotes --json` und eigene, bereits autorisierte
  Profile verwenden. `config` bezeichnet die rclone-Konfiguration, `remote` den
  Profilnamen ohne Doppelpunkt und `folder` den bestehenden Unterordner beim
  Anbieter. Bei leerem `folder` wird das ganze Profil zugänglich.
  Vorgesehene Typen sind Google Drive, OneDrive, Dropbox, iCloud Drive, pCloud,
  WebDAV, SFTP und S3. Die interne Kontoverwaltung der Mac-App wird nicht ausgelesen.
  Keine Tokens in den Chat kopieren. WebDAV mit HTTPS einrichten.
  Nur WebDAV wurde hier im lokalen Integrationstest geprüft. Rechte, mögliche
  Namensduplikate und Papierkorbverhalten hängen vom Anbieter ab.

## Werkzeuge

Alle Pfade relativ zum gewählten Ort mit / angeben, ohne Laufwerk oder .. .
Für Kopien und Verschiebungen den vollständigen neuen Zielnamen angeben.

| Werkzeug | Aufgabe |
| --- | --- |
| oc_locations | Namen, Typen und Rechte |
| oc_list | Ordnerinhalt mit offset und limit |
| oc_stat | Typ, Grösse und Änderungszeit |
| oc_search | Namenssuche über einen oder alle Orte, bis 500 Ordner, Teilfehler beachten |
| oc_search_text | Erste Trefferzeile je kleiner UTF-8-Textdatei, bis 100 Dateien und 100 Ordner, je 256 KiB |
| oc_read | Dateianfang als UTF-8 oder Base64, maximal 256 KiB |
| oc_sha256 | Inhalt vollständig prüfen |
| oc_mkdir | Einen Unterordner erstellen |
| oc_create | Neue Datei mit UTF-8 oder Base64, maximal 1 MiB Eingabezeichen |
| oc_copy | Dateien und Ordner kopieren, maximal 5000 Einträge je Ordnerkopie |
| oc_move | Einzeldatei verschieben oder umbenennen, nur bei freigegebener Quelle |

## Grenzen und Sicherheit

- Kein eigenständiges Löschen oder Ersetzen. Verschieben entfernt die Quelle.
  Auf demselben lokalen Dateisystem wird ein Hardlink angelegt und der alte
  Name entfernt. Ist das nicht möglich, schlägt der Vorgang sicher fehl.
  Ortsübergreifend werden Dateiinhalte übertragen und per SHA-256 zurückgelesen.
  Rechte, Zeitstempel, erweiterte Attribute und Versionshistorie werden dabei
  nicht mitgenommen. Bei Cloud-Zielen kostet die Prüfung zusätzlichen Download.
  Vor dem Entfernen wird die Quelle erneut gelesen. Das Entfernen kann je nach
  Dienst endgültig sein. Kein automatisches Rückgängig oder Wiederaufnehmen.
- Nur eigene, vertrauenswürdige Test- und Arbeitsordner verwenden. Der Server
  ist keine Betriebssystem-Sandbox. Er blockiert lokale Symlinks und
  Volumenwechsel unterhalb der Wurzel. Pfadprüfungen und Cloud-Operationen
  sind gegenüber gleichzeitig schreibenden Dritten nicht atomar. Keine
  gemeinsam beschreibbaren oder gleichzeitig veränderten Pfade freigeben.
  Cloud-Moves standardmässig ausgeschaltet lassen.
- Ein Auftrag nach dem anderen, maximal zehn Minuten je Werkzeugaufruf.
  Bei Abbruch können unvollständige Ziele zurückbleiben. Quelle und Ziel vor
  einem erneuten Versuch prüfen. Vorhandene Namen werden beim nächsten Versuch abgewiesen.

## Prüfungen

`npm test` verwendet den MCP-Client des offiziellen SDK und temporäre Ordner.
Für den zusätzlichen WebDAV-Test `OC_TEST_RCLONE` auf einen absoluten Pfad zu
einem vollständigen rclone setzen. Der Test startet einen passwortgeschützten
Server auf 127.0.0.1 mit zufälligem Port und eigenen Testdaten. Ohne die Variable
wird dieser Test übersprungen.

Auf dem Mac aus dem mcp-Verzeichnis zusätzlich die Swift-Schnittstelle testen:

```sh
tmp=$(mktemp -d)
swiftc ../ios/OpenCommander/MCPMailbox.swift MailboxFixture.swift -o "$tmp/fixture"
OC_TEST_MAILBOX="$tmp/fixture" OC_TEST_RCLONE="$HOME/Library/Application Support/OpenCommander/Runtime/rclone" npm test
```

Für einen gezielten Test eines beschreibbaren Sync-Ordners im Quellprojekt
`node sync-test.mjs "/Pfad/zum/Sync-Ordner"` ausführen. Nur ein neuer zufällig
benannter Testordner wird verwendet. Der Test entfernt seine Testdatei nach
dem Inhaltsvergleich. Der Sync-Test allein bestätigt keinen erfolgreichen
Upload beim Anbieter.

## Dateien, Ordner und Zeichnungen vergleichen

Alle vier Werkzeuge verwenden `left` und `right` mit je einem freigegebenen
`location`-Namen und einem relativen `path`. Links ist die ältere Fassung.

- `oc_compare_files` liest beide Dateien vollständig, prüft ihre Metadaten vor
  und nach dem Lesen und gibt je eine SHA-256-Prüfsumme sowie `identical` aus.
- `oc_compare_folders` vergleicht Pfade, Dateityp und Inhalt rekursiv bis zu
  5000 Einträgen je Seite. Für die Wurzel path weglassen. Standardmässig sind
  versteckte Namen und identische Ergebnisse ausgeblendet. Optionen sind
  `recursive`, `hidden`, `showEqual`, `offset` und `limit`. Gesperrte Einträge
  zählen als ungeklärt. Doppeldeutige Namen brechen die Prüfung ab.
- `oc_compare_drawings` verwendet auf Apple Silicon ab Mac-Build 738 denselben
  Renderer wie OpenCommander. PDF, TIFF, JPEG, PNG, SVG und ASCII-DXF.
  `page` beginnt bei 1. `tolerance` ist fine, normal oder coarse. Der optionale
  globale Positionsausgleich `align` ist standardmässig aus. Ergebnis in
  Vergleichspixeln mit bis zu 100 Bereichen und 100 Bewegungen sowie Gesamtzahlen.
  Das Resultat bezieht sich auf die gewählte Seite und belegt keine Dateigleichheit.
- `oc_drawing_report` benötigt zusätzlich ein neues, beschreibbares PDF-Ziel
  `report`. Es speichert eine farbige Differenzseite mit Bewegungspfeilen.
  Vorhandene Dateien bleiben geschützt.

Beispiel für einen Bericht im Testordner:

```json
{
  "left":{"location":"Test","path":"Alt.dxf"},
  "right":{"location":"Test","path":"Neu.dxf"},
  "report":{"location":"Test","path":"Unterschiede.pdf"},
  "page":1, "align":false, "tolerance":"normal"
}
```

Online-Vergleiche können Downloads auslösen. Die Zeichenwerkzeuge verwenden
einen privaten temporären Ordner, der nach dem Aufruf entfernt wird. Maximal
16 MiB für SVG/DXF, sonst 128 MiB je Eingabe. Kleinere Zugriffsgrenzen wie die
8 MiB der App gelten weiterhin. Die signierte Mac-App muss unter
`/Applications/OpenCommander.app` installiert sein.
