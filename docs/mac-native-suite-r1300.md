# Vollständige aktuelle native Suite: Build erfolgreich, Automation-Start blockiert

Der vorhandene run-mac-ui-tests.sh wurde für den vollständigen MacDesktopParityTests-Typ mit43 aktuellen Methoden ausgeführt. Vorher keine eigene QA-/XCTest-Instanz aktiv. Neuer isolierter Build /tmp/OpenCommander-MacUITests.Ef1uFq, eigene MacUITests-Bundle-ID und je Test eigene UUID-Fixture. Build-für-Test erfolgreich. Die QA-FSKit-Erweiterung wurde vor dem Testlauf wie vorgesehen aus dem App-Bundle entfernt; die normale installierte NTFSModuleV2 wurde nicht verändert.

Der Runner meldete zunächst Runningtests, scheiterte jedoch terminal nach rund60s an der Initialisierung: Timedoutwhileenablingautomationmode. xcodebuildExit65. Der maschinenlesbare xcresult-Bericht zählt1Runner-Initialisierungsfehler,0bestandene und0ausgeführte eigentliche Funktionsmethoden. Es gibt damit keinen43-Fälle-Pass und keine neue manuelle Fallfreigabe. Der Build-Erfolg allein ist kein UI-Nachweis.

Read-only DevToolsSecurity-status meldet disabled. Das ist ein zusätzlicher Umgebungsbefund, keine bewiesene alleinige Ursache. Keine Änderungen an Entwickler-/Automationsrechten, keine Systemdialog-Übergehung, kein Computer-Neustart und kein identischer Blind-Retry. Beide eigentlichen Testprozesse sind terminal. Für weitere sichtbare Prüfungen bleibt die zuvor benutzte Computersteuerung eine getrennte vorhandene Möglichkeit; echte Provider-/Hardware-Voraussetzungen werden dadurch nicht ersetzt.

Prüfskript-Anpassung: ein Buildprozess, deaktivierter Index, einzelner Swift-Frontendprozess und keine parallelen UI-Test-Runner zur Reduktion von Ressourcen-/Fensterkonkurrenz. Produktionscode unverändert. InstallierteBuild32-Executable-SHA256 gegenüber dem Installationsbeleg identisch. Keine erneute Installation nötig, nur um einen blockierten Testläufer neu zu bauen.

Kompletter eigener xcresult als ZIP CRC-geprüft archiviert, SHA2569fb2df256faefe9998ff28bd2355abe3a1e5f098162de846fa116f6d6081715d. Evidenz unter ntfs/NTFS3G/.build-native/acceptance-20261030: full-native-ui-inputs-r1300.json, full-native-ui-r1300.log, full-native-ui-summary-r1300.json, full-native-ui-result-r1300.json und full-native-ui-result-r1300.zip. Der Testcode wurde während des Builds nicht verändert.

## Nachtrag 11. November: Bereitschaft vor dem Build prüfen

Der Runner liest jetzt vor dem Anlegen eines neuen Build-Verzeichnisses die tatsächliche Automation-Mode-Einstellung. Wenn der Modus aus ist und Benutzer-Authentifizierung verlangt wird, beendet ein unbeaufsichtigter Lauf mit Exit78 und „No build or functional test started“, statt erneut erst zu bauen und anschließend eine leere Funktionsabnahme scheitern zu lassen. `--check-only` prüft die Voraussetzungen lesend. Ein beaufsichtigter Lauf kann mit `OPENCOMMANDER_ALLOW_INTERACTIVE_UI_AUTH=1` weiterhin die normale macOS-Authentifizierungsabfrage zulassen. Das Skript schaltet keine Freigabe ein und entfernt keine Abfrage.

Shell-Syntaxprüfung erfolgreich. Sowohl `--check-only` als auch der normale unbeaufsichtigte Aufruf wurden auf dem aktuellen tatsächlichen Gerät geprüft: jeweils78, keine neue Build-Fixture, kein funktionaler Teststart und unveränderte Richtlinie. Dies ist ein erfolgreicher Bereitschafts-Check eines derzeit blockierten Systems, kein bestandener UI-Funktionstest. Evidenz: `native-ui-preflight-r1303.json` im bestehenden Acceptance-Verzeichnis. Ergänzende tatsächliche native Prüfungen über die getrennte vorhandene Computersteuerung sind in `mac-native-archive-followup-2026-11-11.md` und `mac-native-media-followup-2026-11-11.md` dokumentiert.

## Nachtrag 3. Dezember: Gesperrte macOS-Sitzung

Der Runner prüft vor Automation Mode und vor dem Build, ob der aktuelle Mac-Bildschirm als gesperrt gemeldet wird. Beide Aufrufarten beenden sich in diesem Fall mit Exitcode 78 und nennen die blockierte Sitzung. Prüfungen ohne Bedienoberfläche können weiterlaufen.
