# Windows v186 · Vorbereitung der zehn offenen Kurztests

OpenCommander v186 ist unter `%LOCALAPPDATA%\Programs\OpenCommander-v186` installiert. Das Windows-Startmenü und die OpenCommander-Befehle im Explorer zeigen auf diese Installation. Das bestehende Fenster mit v128 läuft weiter. Für den nächsten normalen Start erst laufende Übertragungen in v128 abschliessen und das alte Fenster regulär schliessen. [Installationsbeleg](../evidence/windows-goal-local/windows-v186-installed-acceptance-prep-c5f60039.json)

Für die Abnahme den Startmenüeintrag **OpenCommander v186 – Testprofil** verwenden. Er startet mit einem separaten Profil unter `%LOCALAPPDATA%\OpenCommander-QA-v186`. Dort liegen die vorkonfigurierten Orte **QA links** und **QA rechts**, der D1-Ordner mit 37 Dateien und vier Unterordnern, ein Namenskonflikt und eine lokale Kontrolldatei. Die Datei `QA-SHA256.json` enthält die erwarteten Prüfsummen. Im Testprofil sind noch keine Cloud-Konten verbunden.

## Geräte und Konten

- **Ein gesunder, beschreibbarer exFAT-USB-Stick** mit einem entbehrlichen Testordner. Derselbe Stick genügt für PLACE-06 und DEVICE-06. Der angeschlossene SanDisk meldet «Full Repair Needed» und war bisher nur Lesequelle.
- **Ein iPhone mit datenfähigem Kabel**, entsperrt, mit einer entbehrlichen Testaufnahme. Die Gerätefreigabe «Diesem Computer vertrauen» am iPhone bestätigen, falls sie erscheint.
- **OneDrive, Google Drive und Dropbox** mit Browserzugriff und je einem eigenen QA-Ordner. Vorhandene Konten kommen infrage, wenn das frische Testprofil vor dem ersten Abruf verlässlich auf den vereinbarten QA-Umfang begrenzt werden kann. Wo das technisch nicht möglich ist, braucht es ein separates Testkonto. Für OneDrive muss das Testkonto mindestens zwei auswählbare Speicher anbieten, darunter den persönlichen Hauptspeicher.
- **Ein separates iCloud-Testkonto** mit Zugriff auf ein vertrauenswürdiges Gerät für den Bestätigungscode. Die Varianten «Sitzung abgelaufen» und «Webzugriff verweigert» betreffen ausschliesslich dieses Testkonto.
- **Eine zweite Google-Desktop-OAuth-Anwendung** mit lokalem JSON-Export und berechtigtem Google-Testkonto. Die vorhandene App-Registrierung dient als erster Client. Zugangsdaten und Codes ausschliesslich direkt in den vorgesehenen Dialog eingeben.
- **Ein widerrufbares Cloud-Testkonto** für den echten Entzug der App-Autorisierung, insbesondere OneDrive. Ein bestehendes dafür entbehrliches Testkonto kann wiederverwendet werden. Für den Richtlinienfall zusätzlich ein Anbieter-Testkonto, bei dem öffentliche Links durch die Konto- oder Organisationsrichtlinie gesperrt sind. Die Sperre kann in einem getrennten Testkonto der unterstützten Anbieter bereits eingerichtet sein.
- **Je ein eigenes, bereits gespeichertes Testvideo mit mehr als 2 GiB** bei Dropbox und iCloud Drive. Für den Kurztest reichen die Anbieter-Metadaten bis zur sichtbaren Grössenmeldung. Eine Datei von genau 2 GiB reicht dafür nicht. Die zuletzt geprüften Konten hatten für eine neu hochzuladende Testdatei zu wenig freien Platz.

## Ablauf und erwarteter Beleg

| Fall | Kurzer Ablauf | Beleg |
| --- | --- | --- |
| PLACE-06 | Im Testprofil einen QA-Ort ziehen und halten. Den gesunden Stick in diesem Moment anschliessen. Ziehen abschliessen und App neu öffnen. | USB-Ort sichtbar, beide QA-Orte und ihre Reihenfolge bleiben erhalten. |
| DEVICE-06 | D1 unter einem eigenen Ordner auf den gesunden exFAT-Stick kopieren. Unicode, Namensgrenze, versteckte Datei, «Beide behalten», «Ersetzen» und Rückgängig prüfen. | Namen, Inhalte und SHA-256. NTFS- und SMB-Nachweise sind bereits vorhanden. |
| DEVICE-01 | iPhone freigeben, Testaufnahme im Geräteort öffnen und den Geräteort nach dem Abziehen beobachten. | Aufnahme lesbar, Ort wird nach dem Abziehen aktualisiert. |
| AUTH-01 | OneDrive, Google Drive und Dropbox im Testprofil einzeln verbinden. Den jeweiligen Zugriff im Browser bestätigen und den bekannten QA-Ordner öffnen. | Browser startet, richtige Verbindung gespeichert, erwartete Dateiliste je Anbieter. |
| AUTH-04 | Im Microsoft-Testkonto den persönlichen Hauptspeicher bewusst auswählen. Starten und erneut öffnen. | Derselbe Drive und sein QA-Ordner werden nach dem Neustart geöffnet. |
| AUTH-06 | Im Apple-Testkonto falschen Code, ungültige oder abgelaufene Sitzung und verweigerten Webzugriff getrennt prüfen. | Drei verständliche Rückmeldungen mit passender nächster Aktion und ohne vertrauliche Werte. |
| AUTH-09 | Eingabe mit nur einer Client-ID prüfen. Vollständiges zweites Paar lokal importieren, Anbieterfreigabe durchführen und die Dateiliste öffnen. Danach leere Eingabe und Neustart prüfen. | Clientwechsel und Dateiliste funktionieren, unvollständige oder leere Eingaben überschreiben keine gültige Verbindung. |
| CLOUD-05 | Autorisierung des dafür vorgesehenen Testkontos beim Anbieter widerrufen. Dateiliste neu öffnen und erneut anmelden. | App kennzeichnet den Fehler, zeigt keine alte Liste als aktuell und bietet Neuanmeldung an. |
| CLOUD-09 | Testlink für eine eigene QA-Datei erstellen, abgemeldet öffnen und beim Anbieter widerrufen. Im beschränkten Konto die Richtlinienablehnung prüfen. | HTTPS-Link zum richtigen Objekt, Widerruf und verständlicher Richtlinienhinweis. |
| MEDIA-09 | Jeweils das grosse Testvideo bei Dropbox und iCloud Drive in der Vorschau wählen. | Grössenwarnung erscheint vor dem Download. Die Timeout- und Cache-Varianten sind separat belegt. |

Die zehn Fälle bleiben bis zum jeweiligen Live-Nachweis teilgeprüft. Der Stand der praktischen Abnahme ist 148 von 158 bestanden. Für diese Runde sind kurze Funktionstests direkt auf diesem Rechner vorgesehen.

[Abnahmematrix](windows-acceptance-cases.csv) · [Bisherige Belege und offene Voraussetzungen](windows-offene-abnahme-2026-12-16.md)
