# Offene Windows-Abnahme vom 16. Dezember 2026

Die praktische Matrix führt 158 Fälle. Davon sind 136 bestanden und 22 teilbelegt. Die folgenden Voraussetzungen ergeben sich aus dem Soll und den bereits vorhandenen Paketbelegen. Die automatisierten Tests haben eine eigene Auswertung. [Praktische Prüffälle](windows-acceptance-cases.csv)

| Fall | Fehlender Nachweis und Voraussetzung |
| --- | --- |
| START-09 | In einem vorhandenen separaten Windows-Gast den benötigten optionalen Windows-Dienst gezielt unverfügbar machen und die Bedienbarkeit prüfen. Die ffmpeg-Variante ist belegt. |
| PLACE-06 | Physisches Testmedium während gehaltener Orte-Ziehgeste wieder anschliessen und anschliessend die gespeicherte Reihenfolge prüfen. Das native schreibgeschützte Windows-DVD-Abbild bestand denselben Ablauf in v158. [Prüfbeleg](../evidence/windows-goal-local/place-06-windows-v158-native-optical-arrival-7d237b52.json) |
| REC-03 | Separaten Windows-Gast mit D2-Testjournal und eigenem Ziel für den erzwungenen Prozessabbruch während einer laufenden Kopie bereitstellen. |
| REC-06 | Im separaten Windows-Gast einen eigenen D2-Zwischenstand verändern und die Sperre sichtbar im Paket prüfen. |
| REC-07 | Im separaten Windows-Gast die Quelle eines pausierten D2-Auftrags ändern und die unveränderten Daten sowie die Wiederaufnahmesperre prüfen. |
| REC-08 | Separater Windows-Gast mit einem D2-Journal und kontrolliert trennbarer Quelle oder trennbarem Ziel. Die physische Datenträgervariante benötigt zusätzlich ein gesundes entbehrliches Medium. |
| REC-09 | Zwei gesunde entbehrliche Medien, eine Person zum Wechsel und derselbe Laufwerksbuchstabe für das Ersatzmedium. Die vollen D2-Fehlerschritte gehören in den separaten Windows-Gast. |
| REC-10 | Separater Windows-Gast für den erzwungenen Prozessabbruch nach Zielverifikation. In der entpackten v164 schloss der erste Klick auf «Resume» nach regulärem Neustart den ursprünglichen nativen WebDAV-Verschiebeauftrag ab. [Prüfbeleg](../evidence/windows-goal-local/rec-10-windows-v164-webdav-first-resume-ab164fdc.json) |
| REC-11 | Separater Windows-Gast mit D2 und kontrolliert abtrennbarem Ziel. Die entpackte v165 bestätigte die gespeicherte Bereinigung am nativen WebDAV-Testziel und kennzeichnete den unbekannten Serverfortschritt auch nach dem Neustart. [Prüfbeleg](../evidence/windows-goal-local/job-01-rec-11-windows-v165-webdav-progress-b39af9ff.json) |
| AUTH-01 | Dedizierte OneDrive-, Google-Drive- und Dropbox-Testkonten für frische Browser-Zustimmung und Dateiliste im aktuellen Paket. |
| AUTH-04 | Dediziertes Microsoft-Testkonto mit mehreren echten Speichern für Browser-Zustimmung, Auswahl und Wiederöffnung. Explizite Auswahl bei zwei persönlichen Speichern und Abwahl der Empfehlung sind in v159 auf Deutsch und Englisch belegt. Zwei Starts je Testprofil bestätigten gespeicherte ID, korrekte Dateiliste und SHA-256 der Testdatei. [Prüfbeleg](../evidence/windows-goal-local/auth-04-v159-onedrive-drive-choice-restart-eec043fa.json) |
| AUTH-06 | Isoliertes Apple-Testkonto mit Gerätebestätigung für falschen Code, abgelaufene Sitzung und verweigerten iCloud-Webzugriff. |
| AUTH-09 | Zweiter registrierter Google-OAuth-Client und separates Google-Testkonto für neue Zustimmung und Dateiliste. Die entpackte v164 bewahrte nach dem abgebrochenen Wechsel und App-Neustart die bisherige Client-Bindung mit synthetischen Zugangsdaten. [Prüfbeleg](../evidence/windows-goal-local/auth-09-windows-v164-google-client-cancel-ab164fdc.json) |
| CLOUD-05 | Dedizierter Anbieter-Testzugang für einen echten Widerruf, insbesondere Microsoft. In v161 sind Kaltstart während eines simulierten Dropbox-OAuth-Ausfalls, manuelle Wiederholung, Neustart und Abgrenzung zum widerrufenen Erneuerungstoken belegt. [Prüfbeleg](../evidence/windows-goal-local/cloud-05-v161-dropbox-cold-start-f8dead0d.json) |
| CLOUD-09 | Dediziertes Anbieter-Testkonto, dessen Richtlinie die öffentliche Linkfreigabe tatsächlich verbietet. Erstellen und Widerrufen eigener Links sind live belegt. Die native Dialogprüfung mit v162 bestätigte die simulierten Dropbox-Richtlinienablehnungen in beiden Sprachen. [Prüfbeleg](../evidence/windows-goal-local/cloud-09-v162-dropbox-sharing-policy-02cc8061.json) |
| DEVICE-01 | Echtes iPhone mit Datenkabel, entsperrtem Gerät, Gerätefreigabe und entbehrlicher Testaufnahme. Medienzugriff und Aktualisierung beim Abziehen prüfen. |
| DEVICE-02 | Gesundes entbehrliches physisches USB-Medium mit einer Person zum Wiederanschluss. Im aktuellen Paket sicheren Auswurf im Leerlauf und erneutes Öffnen prüfen. |
| DEVICE-03 | Gesundes entbehrliches Wechselmedium und eine Person am Gerät für den kontrollierten Verlust während der Kopie. Für den ergänzenden Nachtest ein nativ eingebundenes eigenes NTFS-Testabbild bereitstellen. |
| DEVICE-05 | Separater Windows-Gast und ein gezielt unbrauchbares, entbehrliches Testabbild für den nativen Mountfehler. |
| DEVICE-06 | Gesundes natives exFAT-Testvolume für D1, Namensgrenzen, Unicode und SHA-256 mit dem aktuellen Paket. Für die verbleibende Read-only-Variante ein entsprechend eingebundenes eigenes Testabbild. |
| MEDIA-09 | Live-Grenzprüfung mit einem synthetischen Video über 2 GiB in dedizierten Dropbox- und iCloud-Testordnern. Die exakte Grenze, Zeitlimit, Cachebereinigung und folgende Bildvorschau sind in v159 über WinFsp-WebDAV belegt. [Prüfbeleg](../evidence/windows-goal-local/media-09-v159-winfsp-exact-video-limit-eec043fa.json) |
| SAFE-06 | Vorhandener separater Windows-Gast mit vier unabhängigen SMB-Testzielen, D2, kontrollierbarem Gastnetz und mindestens zwei Stunden Laufzeit. Für alle Enddaten die SHA-256 prüfen. |

Die vier Start- und Installationsfälle wurden mit v128 im separaten Windows-Standardkonto abgeschlossen. [Prüfbeleg](../evidence/windows-goal-local/windows-v128-separate-account-start-acceptance-1df82287.json)
