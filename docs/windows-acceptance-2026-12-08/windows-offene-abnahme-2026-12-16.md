# Offene Windows-Funktionsabnahme

## Stand vom 19. Dezember 2026

152 von 158 Fällen sind bestanden. Sechs Fälle sind teilbelegt. Das neueste praktisch geprüfte Paket ist v196 aus Code-Commit 552f7fb7. [Prüfmatrix](windows-acceptance-cases.csv)

AUTH-01 ist abgeschlossen. Der Dropbox-Nachtest belegt die Google-Browseranmeldung, die neue OpenCommander-Verbindung und den nativen Neustart. [Testbeleg](../evidence/windows-goal-local/auth-01-v196-dropbox-google-browser-and-native-restart.json)

| Fall | Geprüft | Voraussetzung für den Abschluss |
| --- | --- | --- |
| AUTH-06 | v196 zeigt Apples Live-Sitzungsablehnung und die Reparaturaktion auch bei leerem Cache für Dienstadressen. [Live-Nachtest](../evidence/windows-goal-local/auth-06-v196-native-live-icloud-empty-endpoint-cache.json) | Apple-Testkonto und bestätigungsfähiges Gerät für einen falschen Code und für gesperrten Webzugriff. |
| CLOUD-05 | Dropbox hat eine separate QA-Autorisierung im bestehenden Konto tatsächlich widerrufen. Windows v196 entfernte die alte Dateiliste und bot erneute Anmeldung an. Die ursprüngliche Verbindung funktionierte weiterhin. [Live-Testbeleg](../evidence/windows-goal-local/cloud-05-v196-dropbox-live-isolated-token-revocation.json) | Dedizierte Testkonten für den echten Widerruf der übrigen Anbieter und für den vollständigen Kontotest. |
| CLOUD-09 | Öffentliche Leselinks und Widerruf bei Google Drive, OneDrive und Dropbox geprüft. Google sperrte die direkte Freigabe einer QA-Verknüpfung. [Live-Nachtest](../evidence/windows-goal-local/cloud-09-v196-drive-live-shortcut-sharing-restriction.json) | Anbieter-Testkonto mit einer Kontorichtlinie, die öffentliche Links sperrt. |
| DEVICE-01 | Physische USB- und WPD-Geräte sind belegt. Windows meldet aktuell kein iPhone und das geprüfte Geräteprotokoll enthält keinen früheren Treffer. [Gerätebeleg](../evidence/windows-goal-local/device-01-windows-iphone-pnp-history-audit.json) | Entsperrtes iPhone am Datenkabel, Gerätefreigabe und eigene Testaufnahme. Medien öffnen und Entfernen in der Ortsleiste prüfen. |
| PLACE-06 | Native Ziehgeste mit virtuellem Laufwerk und physischer Wiederanschluss ausserhalb der Geste belegt. [Windows-Ereignisabgleich](../evidence/windows-goal-local/place-06-physical-arrival-windows-event-log-correlation.json) | Physisches Testlaufwerk einstecken, während die Orte-Ziehgeste gehalten wird. Danach Reihenfolge in derselben App und nach Neustart prüfen. |
| MEDIA-09 | Der Live-Nachweis mit einem Video über 2 GiB liegt für Google Drive, OneDrive und pCloud vor. [iCloud-Kontingent](../evidence/windows-goal-local/media-09-live-icloud-quota-shortfall.json) · [Dropbox-Kontingent](../evidence/windows-goal-local/media-09-v193-dropbox-live-qa-inventory-and-hard-quota.json) | Je ein synthetisches Video ab 2’147’483’649 Byte in einem freigegebenen Dropbox- und iCloud-QA-Ordner. Dropbox benötigt dafür ein grösseres Kontingent. In iCloud fehlen derzeit 803’827’137 Byte. |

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
