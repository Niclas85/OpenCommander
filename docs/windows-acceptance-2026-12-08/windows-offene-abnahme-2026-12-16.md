# Windows-Funktionsabnahme

## Stand vom 19. Dezember 2026

Die Windows-Funktionsabnahme ist im vereinbarten Umfang abgeschlossen. Die Prüfläufe verteilen sich auf die in der Matrix dokumentierten Windows-Pakete. Das neueste praktisch geprüfte Paket ist v196 aus Code-Commit 552f7fb7363222f15c9399885a7376bc9e419cb8.

| Ergebnis | Anzahl |
| --- | ---: |
| Bestanden | 158 |
| Fehlgeschlagen | 0 |
| Blockiert oder teilbelegt | 0 |
| Nicht zutreffende Fälle | 0 |

Der SHA-256 des v196-ZIP lautet 52ef53ed9b83c939ef5f6580f22c88fbb2bcb95b8c29da246e6be8e32f93c2a8. Die Paketprüfung verglich zuvor alle 783 ZIP-Einträge. Für diesen Abschluss wurden die Hashes des vorhandenen ZIP und der entpackten EXE erneut geprüft. [Prüfmatrix](windows-acceptance-cases.csv) · [Beleginventar](../evidence/windows-goal-local/windows-v193-158-cases-evidence-inventory.json)

AUTH-01 ist abgeschlossen. Der Dropbox-Nachtest belegt die Google-Browseranmeldung, die neue OpenCommander-Verbindung und den nativen Neustart. [Testbeleg](../evidence/windows-goal-local/auth-01-v196-dropbox-google-browser-and-native-restart.json)

CLOUD-09 ist nach demselben Prüfumfang wie macOS abgeschlossen. Die drei Anbieter bestanden die Live-Freigabe und den Widerruf. Eine kontrollierte Graph-403-Antwort belegte die verständliche Kontorichtlinienmeldung in der nativen Windows-Oberfläche. Die echte Organisationsrichtlinie bleibt als Zusatzprüfung dokumentiert. [Abgleich und Windows-Belege](../evidence/windows-goal-local/cloud-09-windows-macos-acceptance-scope-reconciliation.json)

PLACE-06 und MEDIA-09 sind nach demselben Prüfumfang wie macOS abgeschlossen. Windows belegt den Gerätewechsel bei gehaltener Ziehgeste mit einem nativen Abbild. Die Mediengrenzen sind über Metadaten ohne Inhaltsabruf belegt. Sichtbare Timeouts und Bereinigung wurden mit kleinen Medien bei allen fünf Anbietern live geprüft. [Abgleich und Testbelege](../evidence/windows-goal-local/windows-macos-five-open-cases-scope-reconciliation.json)

CLOUD-05 ist abgeschlossen. Nach dem echten Widerruf stellte die Browser-Neuanmeldung die getrennte Dropbox-Autorisierung wieder her. Die entpackte Windows-App v196 zeigte nach verifizierter Kontobindung dieselbe QA-Datei. Anbieter-ID und SHA-256 blieben identisch. [Live-Nachtest](../evidence/windows-goal-local/cloud-05-v196-live-dropbox-google-browser-repair.json)

DEVICE-01 ist für den vom Nutzer festgelegten SanDisk-Umfang abgeschlossen. Der echte Wiederanschluss war nach 5,359 s in «Orte» sichtbar. Ein separater nativer Lauf bestätigte den korrekten Inhalt per SHA-256. Die iPhone-Variante ist aus diesem Abnahmeumfang ausgenommen. [SanDisk-Belege](../evidence/windows-goal-local/device-01-sandisk-only-acceptance-user-scope.json)

AUTH-06 ist abgeschlossen. Der Nutzer hat den falschen Apple-Gerätecode und den gesperrten iCloud-Webzugriff selbst in OpenCommander unter Windows getestet. Die manuelle Bestätigung enthält keine Build-Nummer. Die native Windows-Prüfung mit kontrollierten Antworten belegt die verständlichen Meldungen und die nächsten Schritte. Das Paket v196 hat zusätzlich Apples echte Ablehnung einer abgelaufenen Sitzung sichtbar verarbeitet. [Manueller Nachweis und Paketbelege](../evidence/windows-goal-local/auth-06-windows-user-confirmed-live-code-and-web-denials.json)

## Historischer Stand vom 17. Dezember 2026

Die praktische Matrix führt 158 Fälle. Davon sind 148 bestanden und 10 teilbelegt. Die folgenden Voraussetzungen ergeben sich aus dem Soll und den bereits vorhandenen Paketbelegen. Die automatisierten Tests haben eine eigene Auswertung. [Praktische Prüffälle](windows-acceptance-cases.csv)

Normale App- und Cloud-Tests laufen direkt auf dem Windows-Rechner. Für freigegebene Live-Prüfungen sind die vorhandenen Nutzerkonten im vereinbarten QA-Umfang vorgesehen. Dazu gehören Dateiliste, erneutes Öffnen der bestehenden Verbindung und Dateiaktionen mit eigenen Testdateien in einem dafür vorgesehenen Ordner. Für OneDrive und Google Drive gilt die vereinbarte Begrenzung auf ein isoliertes Profil und den QA-Ordner. Ein echter kontoweiter Widerruf oder eine Änderung der Anbieterrichtlinie braucht einen getrennten Testzugang oder eine ausdrückliche Freigabe für genau diesen Eingriff. Für die aktuelle Abnahme gelten kurze Funktionstests direkt auf Windows. VM-Varianten und der zweistündige Dauerlauf entfallen gemäss Vorgabe vom 17. Dezember. Die bereits geprüfte kurze Parallelitätsprobe zählt als SAFE-06-Funktionsnachweis.

| Fall | Fehlender Nachweis und Voraussetzung |
| --- | --- |
| PLACE-06 | Physisches Testmedium während gehaltener Orte-Ziehgeste wieder anschliessen und anschliessend die gespeicherte Reihenfolge prüfen. Das native schreibgeschützte Windows-DVD-Abbild bestand denselben Ablauf in v158. [Prüfbeleg](../evidence/windows-goal-local/place-06-windows-v158-native-optical-arrival-7d237b52.json) |
| AUTH-01 | Frische Browser-Zustimmung und anschliessende Dateiliste in einem sauberen Testprofil. Die vorhandenen Nutzerkonten können dafür im vereinbarten QA-Umfang verwendet werden, sobald der Testdialog zugänglich und die vereinbarte Kontobegrenzung technisch sichergestellt ist. |
| AUTH-04 | Dediziertes Microsoft-Testkonto mit mehreren echten Speichern für Browser-Zustimmung, Auswahl und Wiederöffnung. Explizite Auswahl bei zwei persönlichen Speichern und Abwahl der Empfehlung sind in v159 auf Deutsch und Englisch belegt. Zwei Starts je Testprofil bestätigten gespeicherte ID, korrekte Dateiliste und SHA-256 der Testdatei. [Prüfbeleg](../evidence/windows-goal-local/auth-04-v159-onedrive-drive-choice-restart-eec043fa.json) |
| AUTH-06 | Die Live-Fehlervarianten für falschen Bestätigungscode, abgelaufene Sitzung und verweigerten Webzugriff brauchen einen geeigneten Apple-Testzugang. Die drei Dialogabläufe sind in v183 mit isolierten Antworten belegt. [Prüfbeleg](../evidence/windows-goal-local/auth-06-v183-icloud-wizard-code-expiry-web-access-27401dd2.json) |
| AUTH-09 | Eine echte Google-Zustimmung mit einem zweiten registrierten OAuth-Client steht aus. Der erfolgreiche Wechsel und das Wiederöffnen der Dateiliste sind im isolierten v184-Paket belegt. [Windows-Prüfbeleg](../evidence/windows-goal-local/auth-09-v184-google-client-success-and-restart-e5da7abf.json) |
| CLOUD-05 | Dedizierter Anbieter-Testzugang für einen echten Widerruf, insbesondere Microsoft. In v161 sind Kaltstart während eines simulierten Dropbox-OAuth-Ausfalls, manuelle Wiederholung, Neustart und Abgrenzung zum widerrufenen Erneuerungstoken belegt. [Prüfbeleg](../evidence/windows-goal-local/cloud-05-v161-dropbox-cold-start-f8dead0d.json) |
| CLOUD-09 | Dediziertes Anbieter-Testkonto, dessen Richtlinie die öffentliche Linkfreigabe tatsächlich verbietet. Erstellen und Widerrufen eigener Links sind live belegt. Die native Dialogprüfung mit v162 bestätigte die simulierten Dropbox-Richtlinienablehnungen in beiden Sprachen. [Prüfbeleg](../evidence/windows-goal-local/cloud-09-v162-dropbox-sharing-policy-02cc8061.json) |
| DEVICE-01 | Echtes iPhone mit Datenkabel, entsperrtem Gerät, Gerätefreigabe und entbehrlicher Testaufnahme. Medienzugriff und Aktualisierung beim Abziehen prüfen. |
| DEVICE-06 | Schreibprüfung und vollständiger D1-Rundlauf auf nativem exFAT. Die kurzen SanDisk-Lesetests und beide SMB-Kopierrichtungen sind in v185 abgeschlossen. [Prüfbeleg mit SHA-256](../evidence/windows-goal-local/device-06-v185-sandisk-and-native-smb-00a86747.json) |
| MEDIA-09 | Live-Grenzprüfung bei Dropbox und iCloud Drive. Die Bild- und Videogrenzen, die Zeitüberschreitung und die anschliessende Bildvorschau sind in v183 am nativen WinFsp-WebDAV-Testziel belegt. [Prüfbeleg](../evidence/windows-goal-local/media-09-v183-native-image-and-video-boundaries-27401dd2.json) |

Die vier Start- und Installationsfälle wurden mit v128 im separaten Windows-Standardkonto abgeschlossen. [Prüfbeleg](../evidence/windows-goal-local/windows-v128-separate-account-start-acceptance-1df82287.json)

Die neun abgeschlossenen Funktionsfälle und ihre Zuordnung zu den Windows-Paketbelegen sind dokumentiert. [Kurzabnahme und SHA-256](../evidence/windows-goal-local/windows-v183-short-native-function-acceptance-27401dd2.json)

REC-09 bestand den Nachtest in v183 mit zwei nativen Windows-Testabbildern. Der physische Wechsellauf aus einem früheren Windows-Paket bleibt separat ausgewiesen. [Laufwerkswechsel, Fortsetzen und Rückgängig](../evidence/windows-goal-local/rec-09-v183-native-drive-swap-resume-27401dd2.json)

DEVICE-02 und DEVICE-03 bestanden die kurze Funktionsprüfung am aktuellen Windows-Paket mit eigenen Testmedien. [Einbinden, Auswerfen und Wiederaufnahme](../evidence/windows-goal-local/device-02-03-v183-native-mount-eject-recovery-27401dd2.json)
