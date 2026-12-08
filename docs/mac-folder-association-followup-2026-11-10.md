# Erststart: Ablehnung, Zustimmung und ursprüngliche Ordnerzuordnung

Diese Runde ergänzt `mac-first-run-decline-2026-11-10.md`. Der native Ablehnungs-/Neustartnachweis stammt aus der separaten signierten QA168-App; das Profil blieb nach „Later“ ohne wiederholten Dialog und die vorbestehende Ordnerzuordnung unverändert.

## Normale Ordneröffnung nach Ablehnung

Ein neues Finder-Testfenster wurde geöffnet und ausschließlich zum eigenen Testpfad `/private/tmp/OpenCommander-MacUITest-3703AEE6-3976-4A04-B5FF-67A1F3FEDBA7` navigiert. Der eigene leere Ordner LaunchTarget wurde tatsächlich doppelt angeklickt. Finder zeigte danach exakt diesen Unterordner; das Testfenster wurde geschlossen und das ursprüngliche AirDrop-Fenster war wieder sichtbar. Es wurden keine persönlichen Dateien geöffnet oder verändert.

Damit sind die Schritte von START-04 für die dokumentierte macOS-Sequenz belegt: frischer Erststart, Ablehnen, neuer App-Prozess, keine wiederholte Frage, unveränderte viewer/editor/all-Ordnerzuordnung und weiterhin funktionierende normale Ordneröffnung auf dem Desktop. Der Fall wird native_verified. Finder-interne Navigation respektiert auf macOS nicht zwangsläufig die allgemeine Ordner-Standard-App; genau diese Grenze erklärt der bestehende Dialog. Aus dem Finder-Doppelklick wird kein LaunchServices-Handoff an OpenCommander abgeleitet.

## Ausdrückliche Zustimmung und Rückbau

Für START-03 wurde ein weiteres frisches eigenes UUID-Profil verwendet: `/private/tmp/OpenCommander-MacUITest-62FE7B4F-86DD-4302-9DDA-99A208871CDE`. Die echte Erststartfrage erschien erneut. „Use OpenCommander for folders“ wurde angeklickt; die App zeigte erst nach der Rückmeldung des macOS-API den Erfolgshinweis. Die unabhängige read-only LaunchServices-Abfrage bestätigte anschließend für public.folder und alle drei Rollen viewer/editor/all die tatsächliche Kennung `com.github.niklaus85.OpenCommander.MacUITests`. Der passende eigene Preference-Datensatz bestätigt die gespeicherte Wahl.

Ein Versuch, den vollständigen System-Handoff über Spotlight anzustoßen, lieferte bei der Computersteuerung einen Timeout und keinen beobachtbaren Öffnungsvorgang. Daraus wird weder ein App-Fehler noch eine erfolgreiche Ordnerübergabe behauptet. START-03 bleibt partial: Bestätigung und tatsächlicher System-Zuordnungswechsel sind belegt, die Desktop-Übergabe an die QA-App noch nicht.

Danach wurde in der installierten Produktions-App ausschließlich Einstellungen → Standard-App für Ordner → OpenCommander für Ordner verwenden gewählt. Die native Erfolgsmeldung erschien. Die anschließende unabhängige read-only Abfrage stimmt für viewer/editor/all exakt mit dem vor Testbeginn gesicherten Zustand überein: `com.github.niklaus85.OpenCommander`. Die vorhandenen Pane-Pfade `/Users/niklaus/Desktop` und `OneDrive online:/Dokumente` blieben erhalten. Keine Cloud-Datei, Übertragung, Dokument-App-Zuordnung oder Sicherheitsfreigabe wurde verändert.

Der QA-Erststarttest wurde durch die ausdrücklich testgebundene DEBUG-Option ermöglicht. Die installierte notarisiert signierte Build30-Version mit NTFS blieb unverändert. Ein vollständiger Linux-/Cloud-/Geräte-Abnahmestatus wird nicht behauptet.

Evidenz unter `ntfs/NTFS3G/.build-native/acceptance-20261030`: die r1246-Ablehnungsbelege sowie `folder-accept-fixture-r1247.json`, `folder-accept-qa-r1247.log`, `folder-default-after-accept-r1247.json`, `folder-default-restored-r1247.json`, `folder-accept-result-r1247.json`. Die tatsächlichen nativen Dialoge, Finder-Öffnung, Rückbau und unveränderten Pane-Pfade sind außerdem im Computersteuerungsprotokoll dieser Runde enthalten.

## Übergabe durch macOS an Build 128

Am 14. November öffnete `NSWorkspace` einen eigenen leeren Ordner über die bestehende Standardzuordnung. Die Anfrage benannte keine Ziel-App. LaunchServices startete die installierte, signierte Build-128-App mit einem isolierten Testprofil. In diesem Profil wurde exakt der übergebene Ordner als Pfad eines Dateibereichs gespeichert. Die Standardzuordnung zeigte vor und nach dem Test auf dieselbe installierte App. Der Testprozess wurde separat beendet.

Die ersten Prüfskripte berechneten für dasselbe macOS-Profil mit `/private/tmp` und `/tmp` unterschiedliche Namensräume. Die App hatte den Pfad in den tatsächlichen Profilen gespeichert. Der Wiederholungstest verwendete die produktive `CommanderProfile`-Auflösung und bestand. Nachweis ist `folder-handoff-r1942.log`. Die Zustimmung aus dem Erststartdialog und die anschliessende Ordnerübergabe sind damit auf zwei Builds belegt. Die durchgehende Sequenz in einem frischen Profil des gleichen Builds mit einem sichtbaren Desktop-Aufruf steht noch aus.

## Einordnung der Befunde am 7. Dezember 2026

Die erfolgreichen Einzelbelege vom 10. und 14. November stammen aus der Zeit vor der Installation von macOS 27.2.1 auf diesem Mac. Das lokale Installationsprotokoll datiert diese Installation auf den 22. November. Unter dem aktuell laufenden Build 26B131 ergibt die öffentliche Anfrage für einen normalen Testordner `kLSUnknownTypeErr (-10815)`. macOS löst den Ordner weiterhin mit Finder auf. Die zeitliche Abfolge erklärt, warum die früheren Einzeltests den gegenwärtigen Systemzustand nicht bestätigen können. Die Ursache der veränderten Rückmeldung ist damit noch offen. [Prüfbeleg](../ntfs/NTFS3G/.build-native/acceptance-20261030/first-run-folder-continuation-688/os-version-history-proof.json)

## Finder-Informationsfenster unter macOS 27.2.1

5. Dezember 2026, macOS 27.2.1. Bei einem gewöhnlichen eigenen Ordner vom Typ public.folder öffnete der native Finder mit ⌘I das Informationsfenster. Es zeigte «Allgemein», «Weitere Informationen», «Name & Suffix», «Kommentare», «Vorschau» und «Teilen & Zugriffsrechte». Es gab keinen Abschnitt «Öffnen mit» und keinen Knopf «Alle ändern». Die wirksame Zuordnung blieb Finder. Beide eigenen Fenster wurden geschlossen und der leere Testordner entfernt. Im Vorlauf erreichte Finder den Vordergrund für den Tastendruck noch nicht. Der Nachlauf bestätigte vor ⌘I sowohl Vordergrund als auch die Auswahl des eigenen Ordners. Dieser Nachweis schliesst den Finder-Informationsdialog als Zuordnungsweg für diesen Ordner auf diesem Mac aus. Die erfolgreiche Umstellung und anschliessende Desktop-Übergabe bleiben offen.

[Lokales Prüfprotokoll](../ntfs/NTFS3G/.build-native/acceptance-20261030/finder-get-info-folder-route.Y3jtY2P5/proof.json)

## Gegenprobe mit einer Apple-App am 8. Dezember 2026

Unter macOS 27.2.1 (26B131) führte `NSWorkspace` das Apple-Archivierungsprogramm als möglichen Öffner für einen neu angelegten normalen Ordner auf. `setDefaultApplication(at:toOpenFileAt:)` lehnte die Zuordnung dieses einzelnen Ordners auch für die Apple-App mit `NSCocoaErrorDomain 513` ab. Finder blieb für den Testordner und einen unabhängigen Kontrollordner zuständig. Die systemweiten Rollen waren vor und nach der Prüfung identisch. Beide Ordner wurden entfernt. Damit ist die beobachtete Ablehnung der Einzelzuordnung nicht auf OpenCommander beschränkt. Die vollständige Sequenz von START-03 bleibt ausstehend.

[Lokaler Prüfbeleg](../ntfs/NTFS3G/.build-native/acceptance-20261030/folder-handler-independent-control.KR9FVb/run.log)

## Gegenversuch im separaten lokalen Standardkonto

Am 8. Dezember 2026 war das eigens angelegte Standardkonto «OpenCommander Test» gleichzeitig mit dem Hauptkonto am selben physischen Mac angemeldet. Installiert war Build 695. Laut Benutzer erschien nach der Wahl von OpenCommander keine Fehlermeldung. Die Auswahl wirkte erfolgreich. Der anschliessende Doppelklick auf den Schreibtisch-Testordner öffnete Finder. Eine unabhängige Abfrage der wirksamen Zuordnung im Testkonto fehlt. START-03 bleibt `partial`.

Die letzte Wiederholung im Hauptkonto erfolgte mit installiertem Build 695 unter macOS 27.2.1. Nach «OpenCommander für Ordner verwenden» zeigte die App «macOS hat die gewählte App für normale Ordner nicht bestätigt.» Eine anschliessende, unabhängige `NSWorkspace`-Abfrage für einen neu erstellten normalen Testordner lieferte `/System/Library/CoreServices/Finder.app`. Der temporäre Ordner wurde entfernt. Die automatische Ordneröffnung bleibt als Einschränkung dieser Installation dokumentiert. Der geprüfte Finder-Dienst «In OpenCommander öffnen» steht zur Verfügung. Abnahmestand: 157 von 158 Fällen bestanden.

Am 8. Dezember 2026 wurde START-03 auf Nutzerentscheid aus der Mac-Abnahme genommen. Alle 157 verbleibenden Fälle sind nativ belegt. Der Windows-Prüffall und die historischen Mac-Beobachtungen bleiben dokumentiert.
