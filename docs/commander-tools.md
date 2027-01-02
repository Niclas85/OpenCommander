# Commander-Werkzeuge (Mac)

Erster Ausbau der Commander-Funktionen, eigenständig implementiert. Kein Code aus
Total Commander wird übernommen. Dessen [Funktionsübersicht](https://www.ghisler.com/featurel.htm)
dient nur als Orientierung, nicht als Zusage vollständiger Funktionsgleichheit.

Die Suche hat oben eine eigene **Suchen**-Schaltfläche, die den Suchdialog
öffnet; alternativ öffnet ihn ⌘F. Eine zusätzliche Suchleiste entfällt.
Der Suchpfad wird bei jedem Öffnen aus der aktiven Dateiseite übernommen und
kann im Dialog geändert werden (vollständiger Pfad oder `~/…`). Änderungen des
Suchpfads verändern die angezeigten Dateiseiten nicht. **Werkzeuge** enthält
die Spaltenkonfiguration, die Duplikatsuche, den Vergleich und das Mehrfach-Umbenennen.
Treffer zeigen den Dateinamen und darunter den vollständigen Pfad. Lange Pfade
werden mehrzeilig umgebrochen, statt abgeschnitten zu werden.
Die Checkbox **Groß-/Kleinschreibung beachten** ist bei jedem Öffnen abgewählt.
Aktiviert unterscheidet sie Groß- und Kleinbuchstaben, sowohl bei Teilnamen
als auch bei Suchmustern mit `*` und `?`.

| Aktion | Tastatur | Verhalten |
| --- | --- | --- |
| Dateien suchen (eigener Button) | ⌘F | Rekursive Namenssuche mit editierbarem Suchpfad, Teilnamen oder `*`/`?`, Treffer mit vollständigem Pfad; Klick öffnet den zugehörigen Ordner |
| Duplikate suchen | Werkzeuge | Kopien einer Datei oder alle inhaltsgleichen Dateien über mehrere Orte finden |
| Ordner vergleichen | ⌥⌘C | Vergleicht die beiden angezeigten Ordner rekursiv, einschließlich Dateiinhalten per SHA-256; gleich, unterschiedlich, nur links/rechts oder nicht lesbar |
| Mehrfach umbenennen | ⇧⌘M | Aktive Auswahl nach Namen sortiert, Vorschau, Muster `[N]`/`[E]`/`[C]`, wörtliches Suchen/Ersetzen, Startzähler und Stellenzahl; Rücknahme über Historie |

`[N]` ist der Name ohne Erweiterung, `[E]` die Erweiterung einschließlich Punkt
(bei Ordnern leer), `[C]` der Zähler. Beispiel: `Foto-[C]-[N][E]`.
Suchen/Ersetzen ist wörtlich und unterscheidet Groß-/Kleinschreibung.

Lokale Laufwerke, Netzwerk-Mounts und eingebundene iCloud-/Google-Drive-/OneDrive-
Ordner werden über dasselbe Dateisystem verarbeitet. Der separate **OneDrive-Online**-
Bereich sowie FTP/FTPS/SFTP werden ebenfalls unterstützt; ZIP-Inhalte nicht.
Die Werkzeuge sind derzeit in der Mac-Oberfläche erreichbar, nicht in Linux/Android.

## Duplikate suchen

1. Markiere eine einzelne Datei und öffne **Werkzeuge → Duplikate suchen**.
   Mit **Kopien von …** suchst du nach dieser Datei, auch wenn die Kopie anders
   heisst. Ohne Markierung durchsucht **Alle Duplikate** die gewählten Orte
   nach allen Gruppen mit identischem Inhalt.
2. Der aktive Ordner ist vorausgewählt. Setze Häkchen für weitere Orte. Über
   **＋ Ordner oder Laufwerk** kannst du mehrere lokale Ordner, externe
   Datenträger und eingebundene Freigaben hinzufügen. Für einen bestimmten
   Online-Unterordner öffne ihn vorab in einem der beiden Dateibereiche.
3. Starte die Suche. Ein Klick auf einen Treffer öffnet seinen Ordner. Über
   **Orte ändern** kannst du die Suche mit anderer Auswahl wiederholen.
   Die Suche verändert oder löscht keine Originale.

Die Suche berücksichtigt Unterordner und die Einstellung für versteckte
Dateien. Sie vergleicht Dateiinhalte über SHA-256 und fasst lokale Hardlinks
zusammen. Namen, Zeitstempel und erweiterte Attribute sind kein Vergleichskriterium.
Online-Dateien mit passender oder unbekannter Grösse werden einzeln für
den Vergleich heruntergeladen. Unbekannte Dateigrössen können zusätzliche
Downloads erforderlich machen. Synchronisationsdienste können lokal
geöffnete Dateien zwischenspeichern. Bei **Suche unvollständig** stehen die
nicht geprüften Orte oder Dateien unter den Ergebnissen. Pro Suchort gilt
die Grenze von 100 000 Einträgen.

### Prüffälle für die Übernahme unter Windows und Linux

- Lege in zwei Testordnern gleich grosse Dateien mit den Inhalten `abcd`, `abcd`
  und `abce` unter verschiedenen Namen an. Ergänze zwei leere Dateien.
  Die Gesamtsuche muss zwei Gruppen mit je zwei Treffern zeigen. Die Suche
  mit der ersten Datei als Referenz darf nur die Gruppe mit `abcd` zeigen.
- Wähle zusätzlich einen überlappenden Unterordner. Derselbe Treffer darf
  nur einmal erscheinen. Verwende für Hardlinks die Datei-ID zusammen mit
  der Volume-ID unter Windows bzw. Gerät und Inode unter Linux.
- Vergleiche eine lokale Referenz mit einer umbenannten Online-Kopie.
  Prüfe die Version vor und nach dem Download. Ein Kandidat mit bekannter
  abweichender Grösse darf keinen Download auslösen. Entferne nur die
  temporäre Testkopie. Prüfe, dass beide Originale unverändert sind.
- Simuliere einen gesperrten Ordner und eine während der Suche ersetzte Datei.
  Zeige die betroffenen Pfade als ungeprüft an. Teste Abbrechen, erneute
  Suche und das Öffnen des richtigen Ordners über einen Treffer.

Die automatisierten Referenztests auf dem Mac laufen mit
`sh tests/run-duplicate-search-tests.sh` und
`sh tests/run-cloud-client-tests.sh --file-proof-only`. Der Cloud-Test
verwendet einen simulierten Anbieter.

## Spalten konfigurieren

1. Öffne **Werkzeuge → Spalten konfigurieren**. Klicke auf eine Zeile, um die Spalte ein- oder auszublenden. Der Name bleibt links sichtbar.
2. Verschiebe die Zeilen mit den Pfeilen in die gewünschte Reihenfolge. Die Reihenfolge von oben nach unten entspricht der Anzeige von links nach rechts.
3. Mit **Fertig** speicherst du die Ansicht für beide Dateifenster und alle Tabs. Sie bleibt beim nächsten Start erhalten. **Abbrechen** verwirft die Änderungen.

**Auf Standard zurücksetzen** und danach **Fertig** stellt Name, Grösse, Typ und Änderungsdatum in der ursprünglichen Reihenfolge wieder her. Über diese vier Spaltentitel kannst du weiterhin sortieren.

Zusätzlich stehen der vollständige Pfad, Besitzer und Gruppe zur Wahl. Bei direkten Online-Verbindungen zeigt der Pfad den Online-Ort. Ein Strich bei Besitzer oder Gruppe bedeutet, dass diese Angabe nicht verfügbar ist. Bei vielen Spalten kannst du die Dateiliste horizontal scrollen.

## Sicherheit und Grenzen

- Suche/Vergleich im Hintergrund, Abbrechen, keine Verfolgung symbolischer Links.
- Maximal 100.000 Einträge pro Ordnerbaum. Versteckte Dateien folgen der
  Haupteinstellung. Lesefehler werden als unvollständiges Ergebnis angezeigt.
- Inhaltsvergleich verändert nichts und synchronisiert nicht. Er kann das
  Herunterladen ausgelagerter Cloud-Dateien auslösen. Große Dateien werden
  blockweise gelesen; Änderungen während des Vergleichs werden gemeldet.
- Mehrfach-Umbenennen maximal 10.000 Einträge, keine vorhandenen Ziele ersetzen,
  keine doppelten Zielnamen, keine ungültigen Pfade. Vorschau muss vor Anwenden
  erstellt werden; Quellen und Zielbelegung werden danach erneut geprüft.
- Lokal bereits ausgeführte Umbenennungen werden bei Fehler/Abbruch zurückgenommen.
  Ist eine sichere Rücknahme wegen zwischenzeitlicher externer Änderungen nicht
  mehr möglich, wird der verbleibende Pfad ausdrücklich gemeldet.
- Online werden abgeschlossene Umbenennungen einzeln protokolliert; bei Fehler
  oder Abbruch bleiben sie erhalten. Rückgängig über den Hauptknopf, schrittweise
  und nur solange der jeweilige Browser geöffnet ist. Kein atomarer Batch-Rename.
- Namenstausch und reine Groß-/Kleinschreibungsänderungen auf
  nicht-case-sensitiven Laufwerken werden vorsichtshalber abgelehnt.
- Kein Text-Diff-Editor, keine automatische Verzeichnissynchronisierung und
  keine Volltextsuche innerhalb von Dateien/Archiven in diesem ersten Ausbau.

## Weitere Total-Commander-artige Ausbaustufen (noch offen)

Inhalts-/Größen-/Datumsfilter,
Text-Diff, geprüfte Synchronisationsvorschau, FTP/FTPS-Client mit Warteschlange,
weitere Archivformate, Datei-Aufteilen/Zusammenfügen, Prüfsummenexport,
konfigurierbare Spalten/Benutzerbefehle und Plugin-Schnittstellen.
Bestehende Commander-Funktionen (zwei Seiten, ZIP, Vorschau, Kopieren/Verschieben,
Historie, Laufwerke und Verbindungen) bleiben erhalten.

## Prüfung 2026-10-07

`sh tests/run-commander-tools-tests.sh` prüft Suche/Unicode/Platzhalter/Hidden/
Symlink-/Limit-/Abbruchfälle, Inhaltsvergleich gleich großer unterschiedlicher
Dateien, Umbenennungs-Vorschau, Zähler, Rückgängig, Kollisions- und Namensschutz,
veraltete Vorschau, Überlauf und Rücknahme nach Teilfehler/Abbruch.
Der Mac-Catalyst-Build und die bestehenden Sicherheits-/Historientests bestehen.
Ein sichtbarer UI-Test war zunächst durch den gesperrten Mac blockiert;
die neuen Dialoge sind deshalb noch nicht live bestätigt.

Die anschließend ergänzte Suchleiste wurde im Testbuild live geprüft:
Suchen öffnet den Dialog; der Suchpfad wird sowohl aus der aktiven rechten als
auch aus der aktiven linken Seite korrekt übernommen. Ein geänderter Dialogpfad
lieferte den passenden Treffer im anderen Testordner, ohne die beiden
Dateiansichten umzuschalten. Build und Suchtests einschließlich Pfadwechsel,
absoluter Pfade, Home-Abkürzung und Ablehnung relativer Pfade bestehen.
