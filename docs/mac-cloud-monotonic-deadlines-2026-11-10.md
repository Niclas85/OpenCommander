# Cloud-Prozessgrenzen mit monotoner Uhr

Bei der Untersuchung tatsächlicher Drive-/Dropbox-Zeitüberschreitungen wurde ein unabhängiger Robustheitsfehler im Produktionscode gefunden: `RcloneProcessRunner` benutzte Date()/Kalenderfristen für den Prozesswächter und die Shutdown-Gnadenfrist; auch der zusätzliche Runtime-Download-Wächter war kalenderbasiert. Vor-/Rückstellen der Systemuhr konnte deshalb eine Frist verkürzen oder verlängern. Das ist ein nachweisbarer Quellcodefehler, aber keine nachträgliche Erklärung der beobachteten Live-Timeouts: Während r1248 wurde keine Uhrkorrektur aufgezeichnet.

Die drei Laufzeitfristen verwenden jetzt DispatchTime. Normale Dauergrenzen bleiben unverändert. Neue ungültige Prozessbudgets (null, negativ, unendlich, NaN, über24h) werden vor dem Prozessstart abgelehnt. Kalenderzeit bleibt für tatsächliche Zeitstempel geeignet; diese Änderung behauptet keine Umstellung sämtlicher App-Timer.

Der komplette aktuelle Runtime-Runner r1255 endete mit Exit0. Sein echter10s-Kindprozess wurde nach einem0,2s-Budget als cloud_timeout beendet; die monotone Beobachtung lag unter3s. Ein normaler kurzer Prozess schloss ab. Fünf ungültige Budgets konnten keinen mutierenden touch-Kindprozess starten; die eigene Prüfdatei blieb abwesend. Die bestehende reale Listener-/Port-Freigabe beim Shutdown, vorzeitiger Abbruch, Ausgabegrenzen, privates stdin, bereinigte Provider-Fehler und OAuth-Browser-Callbacks bestanden ebenfalls.

Ein weiterer vollständiger Lauf r1256 mit `--install --benchmark-runtime` endete mit Exit0. Dabei wurden die offizielle HTTPS-Runtime und ihre Prüfsumme validiert, tatsächliche rclone-Befehle für eigene Unicode-/Leerverzeichnis-Fixtures geprüft und die unveränderliche Überschreibung korrekt abgelehnt. Die Apple-Anmeldeschritte verwendeten ausschließlich synthetische Eingaben bis zur expliziten Benutzerfrage; keine persönliche Apple-Anmeldung wurde vorgenommen.

Die Systemuhr wurde für diese Tests nicht geändert und der Mac nicht neu gestartet. Die Zeitbasis ist durch den verwendeten monotonen API festgelegt; eine beobachtete echte Uhrkorrektur wird nicht behauptet. Die erfolgreiche Dropbox-Runde r1254 wurde noch gegen die frühere Runtime-Version gebaut und wird dieser späteren Korrektur nicht zugeschrieben.

Die vollständige Release-App Build31 wurde anschließend erfolgreich gebaut. Signierung, Notarisierung und Installationsprüfung sind separate Schritte; allein der Build ist kein Installations- oder vollständiger158-Fälle-Abnahmepass.

Evidenz: `ntfs/NTFS3G/.build-native/acceptance-20261030/runtime-monotonic-r1255.log`, `runtime-monotonic-official-r1256.log`, `runtime-monotonic-evidence-r1255.json`, `production-b31-source-r1257.json`, `production-b31-r1257.log`. Die relevanten Quellen sind RcloneRuntime.swift und CloudRuntimeTests/main.swift.

## Private rclone-Bereitstellung und signierter Helfer

Am 11. November prüfte Lauf r1509 den aktuellen macOS-Code mit dem echten HTTPS-Download von rclone in einem temporären Testordner. Die Anwendung prüfte die ZIP-Prüfsumme vor dem Entpacken und verglich den installierten Programmhash mit der gespeicherten Prüfsumme. Falsche Prüfsumme und simulierter Verbindungsabbruch stoppten beide vor dem Entpacken und hinterließen keine ausführbare Datei. Die Untersuchung der üblichen Installationspfade und des Suchpfads für Programme war vor und nach dem Lauf identisch. Der Testordner wurde automatisch bereinigt.

Der im notarisierten Build 46 enthaltene Cloud-Helfer wurde zusätzlich direkt ausgeführt. Er übergab Unicode in beiden getesteten Normalisierungsformen und Shell-Sonderzeichen bytegenau. Ein eingebettetes Nullzeichen und ein relativer Programmpfad wurden abgewiesen. Die Nachweise stehen in `runtime-actual-install-r1509.log`, `runtime-actual-install-r1509.json` und `signed-b46-cloud-helper-r1510.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`. Die Laufzeitsuite meldete 22 PASS-Zeilen. Die App-Oberfläche und der D2-Lauf waren daran nicht beteiligt.
