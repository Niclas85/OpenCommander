# OpenCommander

Kostenloser Open-Source-Dateimanager fuer Android, iPhone, iPad, macOS und Linux: zwei Seiten, lokale Dateien, ZIP, Drag & Drop und Rueckgaengig. Keine Werbung, kein Tracking, kein Konto.

OpenCommander ist ein lokaler Dateimanager fuer Android, iOS, macOS und Linux im Stil eines zweigeteilten Commanders. Die App ist fuer Nutzer gedacht, die Dateien schnell zwischen zwei Seiten organisieren wollen und dabei eine transparente, kostenlose und quelloffene App bevorzugen.

## Funktionen

- Zwei Commander-Seiten wie beim Total Commander
- Querformat: Baum 1, Dateien 1, Baum 2, Dateien 2 nebeneinander
- Hochformat: beide Commander-Seiten untereinander
- Jede Seite hat einen eigenen aufklappbaren Ordnerbaum und eine eigene Dateiliste
- Mehrfachauswahl per Antippen
- Einzelne Dateien und Ordner koennen direkt umbenannt werden
- Sichtbarer Hinweis mit direktem Einstellungslink, wenn Android den Dateizugriff noch nicht erlaubt hat
- Hilfe-Dialog beim ersten erfolgreichen Start und dauerhaft ueber die Schaltflaeche `Hilfe` erreichbar
- Doppeltipp zum Öffnen von Dateien oder Ordnern
- Langes Drücken auf eine ausgewählte Datei startet Drag-and-drop
- Drop auf die andere Dateiliste kopiert oder verschiebt in deren aktuellen Ordner
- Drop auf einen Ordnerbaum kopiert oder verschiebt direkt in diesen Ordner
- Oben waehlt `Aktion: Kopieren` oder `Aktion: Verschieben` eindeutig die Drag-and-drop-Aktion
- Fortschrittsanzeige beim Kopieren und Verschieben
- Bei groesseren Kopier-/Verschiebeaktionen zeigt der Fortschritt Prozent, kopierte Bytes und Gesamtgroesse
- ZIP-Dateien koennen wie Ordner geoeffnet und durchsucht werden
- Markierte Dateien und Ordner koennen als ZIP-Archiv verpackt werden
- Vorhandene APK-Dateien koennen per Doppeltipp im Android-Paketinstaller geoeffnet werden; Android verlangt weiterhin eine ausdrueckliche Installationsbestaetigung
- Android-TV-Unterstuetzung mit Leanback-Launcher, TV-Banner und Fernbedienungsnavigation
- `Rueckgaengig` macht die neueste Kopier- oder Verschiebeaktion zurueck
- `Historie +` klappt mehrere Rueckgaengig-Aktionen auf, damit auch aeltere Aktionen zurueckgenommen werden koennen
- `Dunkel` schaltet zwischen hellem und dunklem Design und wird gespeichert
- Ueberarbeitete helle und dunkle Oberflaeche mit klareren Panels, Buttons und Dateizeilen
- Kleiner `AGB`-Button zeigt AGB-/Impressum-Informationen
- macOS: direkte Cloud- und Serververbindungen (Google Drive, OneDrive, Dropbox, iCloud Drive, pCloud sowie SMB, SFTP, FTP, FTPS), lokal eingebundene Cloud-Ordner, Tabs pro Dateibereich, Finder-Dienst «In OpenCommander öffnen» und optionales NTFS-Schreiben ab macOS 15.4
- Mehrsprachige Oberflaeche mit 20 Sprachen: Deutsch, Englisch, Franzoesisch, Spanisch, Italienisch, Portugiesisch, Niederlaendisch, Chinesisch, Japanisch, Koreanisch, Arabisch, Hindi, Russisch, Tuerkisch, Polnisch, Indonesisch, Vietnamesisch, Thai, Ukrainisch und Schwedisch

## MCP-Server für Desktop-Clients

[Einrichtung, Freigaben und Tests](mcp/README.md) für die lokale Datei- und Cloud-Suche, das Anlegen, Kopieren und Verschieben über MCP. Dateien und Ordner lassen sich per SHA-256 vergleichen. Auf dem Mac kann DrawCompare auch Zeichnungen vergleichen und Änderungen als PDF ausgeben. Der optionale Server verwendet eigene Freigaben und startet nur über den konfigurierten Client.

## Warum OpenCommander?

- Kostenlos und Open Source
- Keine Werbung
- Kein Tracking
- Kein Benutzerkonto
- Lokale Dateiverwaltung statt Cloud-Zwang
- Zwei-Seiten-Workflow fuer schnelleres Kopieren und Verschieben

## Repository

Quellcode: https://github.com/Niclas85/OpenCommander

## Rechtliches

Vorlagen und Prueflisten liegen unter `legal/`:

- `privacy-policy-de.md`
- `terms-de.md`
- `impressum-template-de.md`
- `play-console-checklist-de.md`

Die Angaben muessen vor einer Veroeffentlichung mit echten Anbieter- und Kontaktdaten finalisiert werden.

## Marketing und Store

Store-Texte, Screenshot-Copy und Launch-Checklisten liegen unter `playstore/`:

- `listing-de.md`
- `listing-en.md`
- `screenshot-copy.md`
- `launch-checklist.md`

Der Marketing-Plan liegt in `MARKETING.md`.

## Lizenz

OpenCommander steht unter der MIT-Lizenz. Details siehe `LICENSE`.

## Sicherheit

Security-Hinweise und Release-Pruefpunkte stehen in `SECURITY.md` und `legal/legal-security-review-2026-06-13.md`.

## Bedienung und Speicherzugriff

Beim ersten erfolgreichen Start erklaert ein Hilfe-Dialog Auswahl, Doppeltipp und Drag-and-drop. Die Hilfe bleibt ueber `Hilfe` erreichbar. `Aktion: Kopieren` beziehungsweise `Aktion: Verschieben` bestimmt, was beim Ziehen markierter Elemente in die andere Seite passiert.

Auf Android 11 und neuer muss fuer den vollen Dateimanagerbetrieb der spezielle Zugriff auf alle Dateien in den Systemeinstellungen aktiviert werden. OpenCommander zeigt dafuer dauerhaft einen Hinweis mit direkter Schaltflaeche an, solange die Freigabe fehlt. Android 10 verwendet stattdessen den System-Ordnerdialog (Storage Access Framework): Der dort ausgewaehlte Ordner und seine Unterordner bleiben nach der Freigabe sichtbar und koennen mit den Commander-Funktionen verwaltet werden. Ueber `Details` kann jederzeit ein anderer Ordner ausgewaehlt werden.

## Build

```powershell
.\gradlew.bat :app:assembleDebug --no-daemon
```

Die Debug-APK liegt danach hier:

```text
app/build/outputs/apk/debug/app-debug.apk
```

Beim ersten Start muss Android den benoetigten Dateizugriff erlauben. Unter Android 10 wird dafuer ein Ordner im Systemdialog ausgewaehlt; unter Android 11 und neuer wird der spezielle Zugriff auf alle Dateien verwendet.

### Linux

Die native Qt-Desktop-Version unter `linux/` orientiert sich an der Mac-Version:
zwei Bereiche mit je Ordnerbaum und Dateiliste, Kopieren/Verschieben, sichere
Ruecknahme, ZIP, Drag-and-drop, Desktop-Zwischenablage, Vorschau sowie Deutsch/Englisch.

```bash
./linux/run.sh
```

Mit `./linux/build.sh` entsteht ein eigenstaendig startbares Linux-Paket unter
`linux/artifacts/`. Das x86_64-Paket wird auf Ubuntu 24.04 gebaut. Es verwendet
vorhandene Linux-Laufwerke und Treiber, keine macOS-NTFS-Erweiterung.
Der Dialog **Verbindungen** integriert USB-Einbinden/Auswerfen, SMB/SFTP/WebDAV
sowie Google Drive und OneDrive über GNOME/GVFS. Bereits vorhandene rclone-Mounts
werden automatisch erkannt. Voraussetzungen und Provider-Grenzen stehen in der Linux-Anleitung.
Installationshinweise, Tests und Unterschiede zur Mac-Version stehen in
[linux/README.md](linux/README.md). Der dokumentierte Linux-Stand ist **0.2.4**;
Details zu Änderungen und Prüfungen stehen im [Linux-Änderungsprotokoll](linux/CHANGELOG.md).

### macOS

**[macOS 1.3 · Build 732 herunterladen](https://github.com/Niclas85/OpenCommander/releases/tag/macos-v1.3-build732)** · Apple Silicon ab macOS 13 · signiert und notarisiert · [Versionshinweise](docs/releases/macos-ntfs-2026-12-30.md)

- **Kopieren** – Ziehe die Auswahl auf die freie Fläche des anderen Bereichs, um in den geöffneten Ordner zu kopieren. Für einen Unterordner ziehe sie direkt auf dessen Namen. Prüfe vorher den Modus Kopieren/Verschieben. Bei unterstützten Ordnerkopien kann die Übertragung bereits während der Bestandsaufnahme beginnen. Erst «Abgeschlossen» bestätigt den Erfolg.
- **Löschen** – Wähle den angebotenen Papierkorb oder bestätige «Endgültig löschen». Letzteres lässt sich nicht rückgängig machen. Unter **Orte › Papierkorb** kannst du erreichbare Einträge aus der Historie wiederherstellen. Bei Online-Orten erfolgt die Wiederherstellung beim Anbieter. [Anleitung und Prüfergebnisse](docs/macos-trash-731.md)
- **Externe NTFS-Laufwerke** – Öffne ab macOS 15.4 **Verbindungen › NTFS-Schreiben einrichten**. Aktiviere «OpenCommander NTFS 2» und bestätige den Hilfsdienst, falls macOS danach fragt. Bleibt ein Laufwerk schreibgeschützt, prüfe den gemeldeten Grund. Die App repariert keine Dateisysteme automatisch. Vor dem Abziehen **Auswerfen / Trennen** verwenden.
- **Plattformabgleich** – [Linux-Prüfplan für Build 732](docs/linux-abgleich-macos-732.md)

**Historische Abnahme (8. Dezember 2026):** Der signierte und notarisierte Apple-Silicon-Build **695** (Tag `macos-v1.3-build695`) hat alle **157 von 157 Mac-Prüffällen** bestanden. WebDAV und die automatische Ordneröffnung aus dem macOS-Schreibtisch (`START-03`) waren von dieser Abnahme ausgenommen. Der Finder-Dienst «In OpenCommander öffnen» wurde geprüft. Details stehen im [Abnahmebericht](docs/opencommander-macos-abnahmebericht-2026-12-06.md) und in den [Release-Hinweisen](docs/releases/macos-ntfs-2026-12-08.md).

Die Swift-App unter `ios/` wird zugleich als native Mac-Catalyst-App in 20 Sprachen gebaut. Sie bietet:

- **Zwei Dateibereiche mit Tabs pro Seite** (`⌘T` neuer Tab, `⌘W` schließen, `⇧⌘[` / `⇧⌘]` wechseln) und `Tab` zum Seitenwechsel
- **Direkte Cloud- & Serververbindungen** unter **Verbindungen**: Google Drive, OneDrive, Dropbox, iCloud Drive, pCloud sowie SMB, SFTP, FTP und FTPS (inkl. SSH-Schlüsseldatei, macOS-Schlüsselbund, Suchfilter `⌘F` und Kontextmenüs)
- **pCloud** unter **Verbindungen › Neue Verbindung › pCloud online** hinzufügen. Die Anmeldung erfolgt bei pCloud im Browser. Die Region des Kontos (EU oder US) wird bei der Anmeldung übernommen.
- **Überarbeitete Orte-Leiste**: aktive Ortshervorhebung, `+`-Schaltfläche zum Anheften des aktuellen Ordners sowie Rechtsklick-Aktionen (*Im anderen Bereich öffnen*, *In neuem Tab öffnen*, *Aus Leiste ausblenden*)
- **Werkzeuge**: rekursive Dateisuche (`⌘F`), Duplikatsuche über lokale Ordner und Cloud-Orte, Ordner-Inhaltsvergleich (`⌥⌘C`) und Mehrfach-Umbenennen mit Vorschau (`⇧⌘M`) — Details und Sicherheitsgrenzen stehen in [docs/commander-tools.md](docs/commander-tools.md)

Wichtige Mac-Tastaturbefehle:

- `Command-C`, `Command-X`, `Command-V`: Dateien kopieren, ausschneiden und einfügen
- `F5` / `F6` / `F2`: in den anderen Bereich kopieren / verschieben / umbenennen
- `Tab`: zwischen linkem und rechtem Bereich wechseln
- `Command-T` / `Command-W` / `Command-Shift-[` / `Command-Shift-]`: Tab öffnen, schließen und wechseln
- `Command-F` / `Option-Command-C` / `Command-Shift-M`: Dateisuche, Ordnervergleich und Mehrfach-Umbenennen
- `Command-K` / `Command-L` (oder `Command-Shift-G`): Mit Server verbinden / Gehe zu Ordner
- `Command-A`, `Command-Z`, `Command-D`, `Command-I`: alles auswählen, rückgängig, duplizieren, Informationen
- `Command-O` oder `Return`: ausgewählte Datei oder Ordner öffnen
- `Command-R`: aktive Seite aktualisieren
- `Command-Shift-N` / `Option-Command-N`: neuen Ordner / neue Datei erstellen
- `Command-Shift-.`: versteckte Dateien ein- oder ausblenden
- `Leertaste` oder `Command-Y`: Quick-Look-Vorschau
- `Command-Shift-T` / `Command-,`: Übertragungswarteschlange / Einstellungen & Orte
- `Rückschritt` öffnet die Löschauswahl. `Umschalt-Rückschritt` fragt bei unterstützten lokalen Einträgen direkt nach endgültigem Löschen.

```bash
xcodegen generate --spec ios/project.yml --project ios
xcodebuild -project ios/OpenCommander.xcodeproj -scheme OpenCommander \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

Die direkte macOS-Version ist als Finder-Ersatz ohne App-Sandbox ausgelegt. Die linke Commander-Seite startet beim Macintosh-Stammordner `/`, die rechte bei `~/Downloads`. `Computer / Laufwerke` bietet Schnellzugriffe auf Root, Benutzerordner, Downloads, Schreibtisch und alle unter `/Volumes` eingebundenen externen Datentraeger.

Ein per USB angeschlossenes iPhone erscheint automatisch in der Leiste **Orte** und unter **Verbindungen → Laufwerke**. Unter **Einstellungen / Orte** lässt sich der Eintrag umbenennen, verschieben oder ausblenden. Über den Eintrag öffnet sich die macOS-App **Digitale Bilder** für den Import von Fotos und Videos. Falls macOS danach fragt, entsperre das iPhone und bestätige **Diesem Computer vertrauen?** auf dem Gerät. Freigegebene Dokumente einzelner iPhone-Apps lassen sich über **Finder → iPhone → Dateien** verwalten.

Zum sicheren Entfernen eines Laufwerks klicke unter **Orte** auf das Auswurfsymbol direkt neben dem Laufwerk. Im Kontextmenü des Laufwerks findest du dieselbe Aktion unter **Auswerfen / Trennen**. Alternativ findest du unter **Verbindungen → Laufwerke** das Auswurfsymbol. Eingebundene SMB- und NFS-Freigaben findest du unter **Verbindungen → Server**. Dort kannst du sie über das Auswurfsymbol trennen. Warte mit dem Abziehen eines externen Laufwerks, bis OpenCommander den erfolgreichen Abschluss meldet. Falls ein laufender oder pausierter Auftrag den Ort noch verwendet, schliesse den Auftrag zuerst ab oder brich ihn ab.

Unter **Verbindungen → Mit Server verbinden** wählst du das Protokoll und gibst eine IP-Adresse, einen Hostnamen oder eine Server-URL ein. Für ein NAS wähle **SMB**. Eine Adresse wie `192.168.0.22` öffnet die Freigabeauswahl. `192.168.0.22/Public` öffnet die Freigabe direkt. SFTP unterstützt Passwort und SSH-Schlüssel oder Agent, FTP und FTPS verwenden Benutzername und Passwort. Bei Cloud-Anbietern erfolgt die Autorisierung über den jeweiligen Anmeldeassistenten.

Für **WebDAV** gibst du die HTTPS-Adresse der Freigabe und die Zugangsdaten direkt in OpenCommander ein. Für pCloud Europa verwendest du `https://ewebdav.pcloud.com` sowie deine pCloud-E-Mail-Adresse und dein Passwort. Falls pCloud eine Bestätigungs-E-Mail sendet, bestätige die Anmeldung dort und versuche es erneut. Nach erfolgreichem Einbinden öffnet OpenCommander den Ordner im aktiven Dateifenster und zeigt ihn unter **Verbindungen → Server**. Dort kannst du die Freigabe über das Auswurfsymbol trennen.

Für gewöhnliche WebDAV-Freigaben verschiebt **OpenCommander-Papierkorb** den ausgewählten Eintrag in einen Wiederherstellungsordner auf derselben Freigabe. Bei pCloud verwendest du den direkten Online-Ort oder die Anbieter-Website, damit der Eintrag im Papierkorb des Anbieters landet.

Die Verbindungsliste prüft gespeicherte Online-Konten und direkte Server beim Öffnen. **Aktiv** bedeutet, dass die App beim letzten Check auf die Verbindung zugreifen konnte. **Aktualisieren** startet einen neuen Check. Bei SMB bezeichnet **Eingebunden** den Mountstatus in macOS.

Für ein separates Profil kann OpenCommander wie unter Linux mit `--state-dir` gestartet werden. Der Ordner wird bei Bedarf angelegt. Ein bereits vorhandener Profilordner muss dem eigenen Benutzer gehören und privat sein (Modus 700).

```bash
open -na /Applications/OpenCommander.app --args --state-dir "$HOME/OpenCommander-Testprofil"
```

Ein erneuter Start mit demselben Profil und einem zusätzlichen Ordnerpfad öffnet den Ordner in der laufenden Instanz. Einstellungen und Schlüsselbund-Einträge sind an den aufgelösten Profilpfad gebunden. Verlauf, Transferaufträge und die von OpenCommander angelegten Cloud-Konfigurationen liegen im Profilordner. macOS-Berechtigungen, eingebundene Laufwerke und der SSH-Agent gelten für das Benutzerkonto. Externe rclone-Konfigurationen bleiben an ihrem gewählten Speicherort.

Wähle in Finder oder in seiner Schreibtisch-Ansicht einen Ordner und öffne **Dienste → In OpenCommander öffnen**. Der Ordner erscheint im aktiven Dateibereich. Der Dienst funktioniert auch, wenn Finder die macOS-Standard-App für Ordner ist.

Beim ersten Mac-Start erklaert OpenCommander den Festplattenvollzugriff und oeffnet auf Wunsch direkt die passende Seite der Systemeinstellungen. Diese Freigabe muss aus Sicherheitsgruenden einmal vom Nutzer erteilt werden; eine App darf sie sich unter macOS nicht selbst geben. OpenCommander prueft den Status nach der Rueckkehr asynchron, zeigt unter `Computer / Laufwerke` dauerhaft `Festplattenvollzugriff aktiv ✓` und aktualisiert beide Dateiseiten automatisch. Bereits ueber den Ordnerdialog erteilte Rechte werden zusaetzlich als Security-Scoped-Bookmarks gespeichert und nach einem Neustart wiederverwendet.

Fuer den Betrieb als primaerer Finder-Ersatz ist die direkt vertriebene, signierte macOS-Version ohne App-Sandbox vorgesehen. Eine Mac-App-Store-Version bleibt an Apples Sandbox und Ordnerauswahl gebunden. Auch die direkte Version kann die einmalige Bestaetigung unter `Datenschutz & Sicherheit > Festplattenvollzugriff` nicht automatisieren und Finder nicht als geschuetzte Systemkomponente deinstallieren; danach kann sie aber als alltaeglicher Dateimanager fuer Root, Benutzerordner und externe Laufwerke verwendet werden.

### NTFS-Schreiben einrichten

Die signierte Mac-Version mit NTFS-3G unterstützt Schreiben auf geeigneten externen USB-NTFS-Laufwerken. Klicke unter **Verbindungen → NTFS** auf **NTFS-Schreiben einrichten**. Ein Klick startet die Einrichtung und öffnet die benötigten macOS-Einstellungen. Die einmaligen Systemfreigaben und die Anzeige für ein schreibbar eingebundenes Laufwerk erklärt die [NTFS-Einrichtungsanleitung](ntfs/NTFS3G/AUTOMATIC-WRITE.md).

### NTFS-Komponenten

Der unabhaengige Swift-Kern unter `ntfs/OpenCommanderNTFS/` ist MIT-lizenziert.
Daneben liegt unter `ntfs/NTFS3G/` ein separater experimenteller NTFS-3G-/FSKit-Prototyp
mit GPL-2.0-or-later-Komponenten. Herkunft, Lizenztexte und der aktuelle Teststand
stehen in `ntfs/NTFS3G/THIRD-PARTY.md` und `ntfs/NTFS3G/README.md`.
Die schreibfähige Ausgabe wird mit `OPENCOMMANDER_NTFS3G_EXPERIMENTAL` gebaut.
Bei anderen Ausgaben richtet macOS den NTFS-Zugriff ein, in der Regel nur lesend.

### Unabhaengiger NTFS-Kern

Unter `ntfs/OpenCommanderNTFS/` entsteht eine eigenstaendige MIT-lizenzierte NTFS-Implementierung. Sie uebernimmt keinen Code aus NTFS-3G, macFUSE, Tuxera oder einem anderen NTFS-Treiber. Bereits implementiert und durch Unit-Tests abgedeckt sind:

- Bootsektor- und Geometriepruefung
- MFT-`FILE`-Datensaetze mit Update-Sequence-Fixups
- residente und nichtresidente Attributkoepfe
- Runlist-Dekodierung einschliesslich negativer LCN-Deltas und Sparse Runs
- begrenzter Blockzugriff sowie sektorausgerichtete Schreibtransaktionen mit Rollback
- verifizierte Read-Modify-Write-Transaktionen und groessengleiche residente Dateiaktualisierungen auf Test-Images
- residente und allocation-basierte `$I30`-Verzeichnisindizes
- automatische Pruefung von NTFS-Version, Volume-Flags, Backup-Bootsektor, `$MFTMirr` und `hiberfil.sys`
- standardmaessig geschlossene Schreibfreigabe fuer ungepruefte, verschmutzte, hibernierte oder nicht unterstuetzte Volumes

Tests des portablen Kerns:

```bash
cd ntfs/OpenCommanderNTFS
swift test
```

## Dateisicherheit und Wiederherstellung

Kopier-, Verschiebe- und ZIP-Aktionen speichern fuer Rueckgaengig einen Inhaltspruefwert
sowie Dateimetadaten. Wurden Dateien inzwischen bearbeitet, ersetzt oder um weitere
Unterdateien ergaenzt, wird die betreffende Ruecknahme gestoppt. Bereits belegte
urspruengliche Dateipfade werden nicht ueberschrieben. Nach einem Teilfehler bleiben
noch nicht abgeschlossene Ruecknahmen in der Historie; erfolgreich abgeschlossene
Eintraege werden nicht nochmals ausgefuehrt.

Scheitert auf Android nach einer vollstaendigen Kopie das anschliessende Loeschen
der Quelle, bleibt die Zielkopie erhalten. Der Fehlerhinweis nennt ihren Ort.
Beim Ersetzen auf iOS/macOS wird die Kopie zuerst vollstaendig in einem temporaeren
Ordner auf dem Ziellaufwerk vorbereitet. Erst danach wird die vorhandene Datei
zur Wiederherstellung gesichert und die neue Kopie veroeffentlicht.

Rueckgaengig bewahrt entfernte lokale Kopien in versteckten
`.OpenCommanderUndo-*`-Ordnern neben dem bisherigen Ziel auf. Beim Ersetzen koennen
auch `.OpenCommanderTransfer-*`-Ordner eine vorherige Version enthalten.
Androids Dokumentanbieter-Zugriffe sichern Daten im privaten App-Cache. Diese
Sicherungen verbrauchen Speicherplatz und werden nicht automatisch geloescht;
Android darf Cache-Inhalte jedoch selbst entfernen. Die Historie gilt fuer die
laufende App-Sitzung und ersetzt kein dauerhaftes Backup. Fehlende oder nicht
pruefbare Dateien erlauben keine destruktive Ruecknahme. Inhaltspruefungen lesen
die betroffenen Dateien erneut, was bei grossen Dateien und Cloud-Inhalten dauern kann.

## Automatische Pruefungen

```bash
python3 ios/localization_parity_test.py
tests/run-java-safety.sh
ANDROID_HOME="$HOME/Android/Sdk" ./gradlew :app:assembleDebug :app:lintDebug --no-daemon
```

Auf macOS mit Swift/Xcode:

```bash
tests/run-swift-safety.sh
swift test --package-path ntfs/OpenCommanderNTFS
```

Die GitHub-Actions-Pipeline prueft Android-Build, Lint, Sprachschluessel und
Dateisicherheitsregressionen sowie auf macOS die Swift-Dateioperationen,
den portablen NTFS-Kern und den iOS-Simulator-Build. Geraetetests fuer Androids
Storage Access Framework, Cloud-Anbieter und Mac Catalyst bleiben erforderlich.
