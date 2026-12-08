# Native Dateiöffnung und sichere Mehrfachumbenennung, 4. November 2026

Isolierte QA-App 1.3 Build 53; die installierte Produktions-App bleibt Build 29. Ausschließlich eigene lokale Testdaten unter `/private/tmp/OpenCommander-MacUITest-A802354D-F678-49A8-8402-EC84C315C027/Live-r528`. Die ursprünglichen 158 Prüffälle bleiben maßgeblich; dies ist keine vollständige Linux-Abnahme.

## FILE-10: native_verified

`FileOpen-r597` enthält eine D1-Testmenge mit 33 regulären Dateien, Unicode, versteckten Dateien, Unterordnern und relativer Verknüpfung sowie leeren Zielen A/B und schreibgeschütztem R. Vollständige Pfad-, Typ-, Größen-, Modus-, Linkziel- und SHA-Prüfung vor/nach den Aktionen blieb unverändert.

- Enter auf eigener Textdatei öffnete TextEdit mit exakt dieser Datei und dem erwarteten Text.
- Enter auf eigener PNG öffnete die integrierte Bildvorschau; sichtbares blaues Motiv, 200 × 100 Pixel.
- Rechtsklick auf zuvor nicht ausgewählte PNG und Öffnen mit wählte die angeklickte Datei.
- Abbrechen änderte weder Datei noch Standardzuordnung. Der zunächst reproduzierte festhängende Status „Opening file…“ ist korrigiert; Build 53 zeigt unmittelbar „Ready“.
- Explizite Auswahl von Preview öffnete die genaue eigene PNG; Bild und Dateipfad sichtbar verifiziert.
- Explizite Auswahl von Chrome übergab die richtige Datei (Tab-Metadaten mit Namen und Abmessungen). Browser-Inhalte unter file:// wurden wegen der Richtlinienbeschränkung nicht geprüft; kein visueller Chrome-Pass.
- Standardzuordnungen vor/nach: TextEdit für Text, Preview für PNG. Keine dauerhafte Änderung durch Öffnen mit.

Belege in `ntfs/NTFS3G/.build-native/acceptance-20261030`: `desktop-open-result-r597.json`, `desktop-open-manifest-before-r597.json`, `desktop-associations-before-r597.log`, `desktop-associations-after-r597.log`, `desktop-associations-QA53-r600.log`. Help/Handbuch beschreiben interne Medienvorschau und explizite externe App-Auswahl korrekt; zwei Handbuch-Testgruppen erfolgreich.

## TOOLS-06: native_verified

`Rename-r602/D1` enthält die eigene D1-Kopie, darunter identische und unterschiedliche Inhalte. In `Rename` wurden vier tatsächlich erreichbare Vorschauen per nativer Oberfläche geprüft:

1. Zwei Quelldateien mit identischem Ziel `Same.txt`: verweigert, Ausführen deaktiviert.
2. Ungültiger Name `../OpenCommander-Invalid-r602.txt`: verweigert, Ausführen deaktiviert.
3. Einzeldatei `1.txt` nach bereits vorhandenem `2.txt`: verweigert, Ausführen deaktiviert.
4. Eigene versteckte Dateien `.a.b` und `.b.a`, Maske `[E][N]`: echter zyklischer Plan, verweigert, Ausführen deaktiviert.

Der Zählerplan aus absteigender Dateiansicht ist kein Zyklusbeleg, weil der Dialog die ausgewählten Dateien selbst aufsteigend sortiert. Deshalb wurde die vierte Variante ausdrücklich mit der erreichbaren Erweiterung/Stamm-Maske geprüft. Kein Ausführen ausgelöst. Vollständige Originaldaten nach beiden getrennten Testaufbauten unverändert. Anschließend Filter entfernt, versteckte Dateien ausgeblendet, Namenssortierung aufsteigend wiederhergestellt.

Belege: `rename-conflicts-before-r602.json`, `rename-conflicts-phase1-r602.json`, `rename-conflicts-cycle-before-r602.json`, `rename-conflicts-result-r602.json`. Dies bestätigt lokale sichere Ablehnung, keine providerübergreifende Zyklusauflösung.

## Separat gefundene Implementierungslücke

Der höhere Mehrfachumbenennungs-Planer verweigerte auf dem echten case-insensitiven Mac-Dateisystem auch zulässige reine Schreibweisenänderungen. Baseline `batch-case-r603.log` scheiterte unverändert an `tools_destination_exists`. Die anschließende Korrektur lässt nur den eigenen Namensalias zu und prüft die tatsächlich gespeicherte Schreibweise bei der Wiederherstellung des Journals. Der atomare, nicht überschreibende Rename bleibt unverändert. Diese neue Korrektur benötigt zusätzlich ihre eigenen Regressionen und die native positive Abnahme; sie wird aus den obigen Ablehnungsfällen nicht als geprüft abgeleitet.


## Positive Schreibweisenänderung und kalte Wiederherstellung bestätigt

Die separate signierte QA54 wurde erfolgreich gebaut und streng signaturgeprüft. In der nativen Mehrfachumbenennung zeigt die Vorschau `Mixed.txt → mixed.txt`; Ausführen ist aktiviert und meldet genau eine umbenannte Datei. Unabhängige Prüfung bestätigt den tatsächlich kleingeschriebenen Verzeichniseintrag bei identischem SHA. Nach vollständigem Beenden und erneutem Start der Test-App bleibt der Vorgang als History 34 mit Uhrzeit und aktivem Rückgängig erhalten. Rückgängig stellt den tatsächlich gespeicherten Originalnamen `Mixed.txt` und unveränderte Bytes wieder her. Kein Produktionsprofil oder persönlicher Inhalt wurde geändert.

`tests/run-commander-tools-tests.sh` bindet die neue Regression standardmäßig ein. Vollständiger Lauf `commander-tools-r611.log` endet mit Exit 0: normale Werkzeugtests, tatsächlicher SIGKILL nach atomarer Schreibweisenänderung vor dem Commit-Marker für Datei/Ordner/dangling Symlink, kalter Journalimport mit exaktem Undo, ignorierter unveränderter Intent, sichere Ablehnung nach externer Inhaltsänderung sowie unveränderte fremde Hardlinks. Frühere normale Rename-Abbruchfälle bleiben ebenfalls erfolgreich. Beleg: `batch-case-native-result-r613.json` mit Quellhashes. Keine Verallgemeinerung auf entfernte Provider oder alle Dateisystemtypen.
