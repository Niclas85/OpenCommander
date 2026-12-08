# Build31 mit NTFS installiert und geprüft

Die reguläre macOS-App unter `/Applications/OpenCommander.app` ist jetzt Build31. Sie enthält die vollständige NTFSModuleV2-Erweiterung mit derselben Bundle-/Team-Identität wie die vorherige Installation. Anlass dieser Aktualisierung ist die dokumentierte Korrektur der kalenderbasierten Prozess-/Shutdown-/Runtime-Download-Fristen auf DispatchTime, einschließlich Ablehnung ungültiger Budgets vor dem Prozessstart. Die vollständige Linux-Parität wird damit nicht erklärt.

## Build und Vertrauenskette

Release-Build31, Developer-ID-Signierung mit vorhandenen passenden Host-/Modul-Distributionsprofilen, Apple-Notarisierung Accepted, angeheftetes Ticket und vollständige Distribution-/Gatekeeper-Prüfung waren erfolgreich. Apple-Submission: `4e0a00e1-9112-46e7-a4f8-144a627e80b3`. Der Installationsschlüssel blieb im vorhandenen Schlüsselbund; keine Notarisierungs-Zugangsdaten wurden in die App aufgenommen. Die NTFS-Erweiterung wurde weder entfernt noch durch eine readonly-Fassung ersetzt.

Die Runtime-Komponentensuite r1255 und der zweite vollständige Lauf r1256 mit offiziellem prüfsummenvalidiertem Runtime-Download und echten rclone-Fixtures endeten mit Exit0.19 bzw.22 PASS-Ausgabegruppen überlappen und sind keine41 neuen manuellen Abnahmefälle. Der reale Timeout-Kindprozess, normaler Prozessabschluss, ungültige Budgets ohne mutierenden Kindprozess, vorzeitiger Abbruch, Listener-/Port-Freigabe, private stdin-Daten und bereinigte Fehlerausgaben sind abgedeckt. Die Systemuhr wurde nicht verändert; die ursprünglichen Live-Timeouts wurden nicht abschließend einer Uhrkorrektur zugeordnet.

## Sicherung und Austausch

Vor dem Update zeigten sowohl die maßgeblichen Queue-Dateien als auch die native Ansicht keine laufenden persönlichen Übertragungen. Die App wurde regulär beendet. Die vorige Build30-App, ihr vollständiges App-Datenverzeichnis und ihre Preferences wurden in `/Users/niklaus/Documents/OpenCommander/ntfs/NTFS3G/.build-native/install-backup-20261110-r1259` gesichert; ZIP-Integrität wurde geprüft, Verzeichnis0700/Archive0600. Die originale App liegt zusätzlich unverändert als Previous-OpenCommander.app dort. Vorherige Build29-Sicherungen blieben erhalten.

Die bereits vollständig geprüfte Kandidaten-App wurde separat in /Applications bereitgestellt und dort nochmals geprüft. Nach dem reversiblen Namensaustausch war die Preferences-Datei vor dem ersten Start byteidentisch mit der gesicherten Fassung. Ein anschließender Registrierungsaufruf benutzte zunächst einen falschen Apple-Werkzeugpfad und brach nach dem bereits erfolgreichen Austausch ab. Der vorhandene korrekte Apple-Pfad wurde anschließend verwendet; installierte/Kandidaten-Binärprüfsummen, alte/neue Buildnummern, unveränderte Preferences und die vollständige installierte Distributionsprüfung wurden unabhängig erneut bestätigt. Es gab keinen Rückgriff auf eine ungeprüfte App.

## Tatsächliche Nachprüfungen

Der erste native Start zeigte die bestehende deutsche Oberfläche. Die kurzfristige OneDrive-Ladeanzeige ging in den gespeicherten Dokumente-Unterordner mit4 Dateizeilen über; keine neue Anmeldung war erforderlich. Die vorhandenen Dropbox- und Google-Drive-Verbindungen wurden nativ im linken Bereich geöffnet und zeigten ohne neue Anmeldung15 bzw.14 Zeilen-Controls. Diese Zahlen sind beobachtete native Controls, keine vollständige Inventur aller Kontodateien. Es wurde keine persönliche Datei geöffnet oder verändert. Danach wurden die ursprünglichen Pfade `/Users/niklaus/Desktop` und `OneDrive online:/Dokumente` wiederhergestellt.

Die gespeicherten öffentlichen Cloud-Navigationsprofile sind byteidentisch zur Vorab-Sicherung. Die JSON-Inhalte von History/history-v1.json, Transfers/copy-jobs-v1.json und CloudTransfers/queue-v1.json sind gegenüber der Sicherung semantisch unverändert; Historie und vorhandene abgeschlossene Karten wurden nicht entfernt.

Der vollständige installierte NTFS-Transfer-Runner r1260 endete mit Exit0. Ausschließlich ein neu erzeugtes eigenes64MiB-Abbild wurde eingehängt: Schreiben/Lesen, Foundation- und dauerhafte Datei-/Baumkopien, gespeicherte Pausen, vollständiges Abhängen, ehrlicher Offline-/Cancel-Zustand ohne lokale Ersatzkopie, erneutes Einhängen desselben Abbilds, exakte Wiederaufnahme und Undo mit erhaltener Quelle bestanden. Das Abbild wurde ausgeworfen und seine Abwesenheit zusätzlich über hdiutil verifiziert.26 überlappende PASS-Ausgabegruppen sind keine26 neuen manuellen Fälle. Es gab keinen neuen Elements-/NAS-Test und keinen Computer-Neustart.

## Grenzen des Abschlusses

Die Installation und ihre relevanten Integrationsprüfungen sind abgeschlossen. Die158-Fälle-Abnahme ohne WebDAV bleibt offen:95 bounded native_verified,56 partial,7 environment_required. Die erfolgreichen Live-Ersetzen-/Undo-Tests mit Drive und Dropbox sind separat dokumentiert; der anfänglich fehlgeschlagene kombinierte Lauf bleibt fehlgeschlagen. Die neuen Original- und Recovery-Testdaten wurden erhalten. Fehlende direkte iCloud-Anmeldung, nicht verfügbare Geräte und die restliche vollständige Provider-/GUI-/Sonderfallmatrix werden nicht als bestanden gemeldet. Dies ist keine neue öffentliche GitHub-Veröffentlichung.

Evidenz unter `ntfs/NTFS3G/.build-native/acceptance-20261030`: `production-b31-source-r1257.json`, `production-b31-r1257.log`, `sign-production-b31-r1258.log`, `notary-b31-r1258.json`, `staple-b31-r1258.log`, `distribution-b31-r1258.log`, `stage-distribution-b31-r1259.log`, `installed-distribution-b31-r1259.log`, `install-b31-r1259.json`, `installed-ntfs-b31-r1260.log`; ergänzend Runtime-/Dropbox-/Drive-Reports und das native Computersteuerungsprotokoll.
