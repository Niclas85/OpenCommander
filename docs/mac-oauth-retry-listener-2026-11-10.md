# Neuer Anmeldeversuch nach Ablehnung, Abbruch und Timeout

Die vollständige PublicCloudOAuth-Suite mit ergänzten echten Loopback-Socket-Prüfungen endete mit Exit0. Je eine Sitzung wurde durch einen tatsächlich empfangenen access_denied-Callback, CancellationError oder abgelaufene Wartefrist beendet. Der Listener wurde wie im produktiven Aufrufer geschlossen. Anschließend konnte ein neuer Listener denselben Port übernehmen. Ein absichtlich verspäteter Callback mit altem State/Code wurde über TCP an den neuen Listener gesendet und abgewiesen; erst der folgende neue State mit neuem Code beendete die Sitzung erfolgreich.

Alle Antworten enthalten no-store und geben die synthetischen Codes/States nicht wieder. Die bestehende Suite prüfte zusätzlich PKCE, Host-/State-Grenzen, Tokenantworten, bereinigte Fehler, private Konfiguration und Publisher-Paketierung erfolgreich. Drei neue PASS-Gruppen sind keine drei vollständigen manuellen Abnahmefälle. Es wurden weder reale OAuth-Konten angesprochen noch Konfiguration, Anmeldedaten oder Rechte bestehender Konten verändert.

Das ergänzt AUTH-03 um echte Rückkanal-/Wiederanlaufbelege. Die native vollständige Browser-/Dialogsequenz mit eigenen Provider-Testkonten bleibt partial. Der Produktionscode wurde hierfür nicht geändert; eine erneute Installation ist nicht erforderlich. Installiert bleibt die bereits geprüfte Build32 mit NTFS.

Evidenz: ntfs/NTFS3G/.build-native/acceptance-20261030/oauth-retry-listener-r1274.log und ios/tests/CloudOAuthTests/main.swift.

## 29. November 2026 – Abbruch in der nativen OneDrive-Oberfläche

Im frischen lokalen Testprofil des signierten Builds 531 wurde OneDrive
online geöffnet und eine echte Microsoft-Geräteanmeldung begonnen. Nach
«Abbrechen» blieb der Bereich abgemeldet. «Erneut anmelden» öffnete
einen neuen Dialog mit einem anderen Gerätecode. Beide Codes wurden nur
im Arbeitsspeicher verglichen. Nach dem zweiten Abbruch war der Bereich
weiterhin abgemeldet und bedienbar. Der Ablauf erteilte Microsoft keine
Dateiberechtigungen. Die native Simulation der Ablehnung und der
Zeitüberschreitung bleibt für den vollständigen Fall AUTH-03 offen.

Im aktuellen Quellstand beginnt der Ablauf des Microsoft-Gerätecodes
beim Empfang des Codes. Eine monotone Frist begrenzt auch eine bereits
laufende Tokenabfrage. Der Regressionstest lässt diese Abfrage beginnen,
hält die Antwort über die Frist hinaus zurück und prüft, dass die App
den vorhandenen Anmeldetoken behält. Vergleichs- und Korrekturquellen
sind getrennt mit SHA-256 dokumentiert. Der Vergleichslauf brach wegen
einer Änderung am Quellcode während des Builds ab. Ein gültiges Ergebnis
des Wiederholungslaufs liegt noch nicht vor.

## Abruptes App-Ende während des Google-Rückrufs

5. Dezember 2026, REG-XP-137. Ein abrupt beendeter Mac-Testprozess aus Build 652 hinterliess einen rclone-Anmeldeprozess am lokalen Port 53682. Der Vorher-Nachher-Vergleich verwendete das echte rclone, eine synthetische Desktop-App-ID und die jeweiligen signierten Hilfsprogramme. Der bereits lauschende Prozess von Build 652 belegte den Port drei Sekunden nach Ende seines Prüfhosts weiterhin. Build 653 gab denselben Port nach 0.034 Sekunden frei. Im nativen App-Test schloss sichtbares Abbrechen den Dialog und entfernte den unbestätigten Entwurf. Nach absichtlichem hartem Ende der isolierten App wurde der belegte Rückrufport ebenfalls frei. Beide App-Tests verwendeten einen lokalen Adapter. Es wurde kein Anbieter-Konto angemeldet und kein unbestätigter Ort gespeichert. 46 Runtime-Prüfungen bestanden. Die 42 dateihinterlegten NTFS-Treiberabschnitte, Berechtigungen und Profile blieben gegenüber Build 652 identisch. Der Live-Abschluss der Google-Anmeldung mit eigenem Client und die vollständige OAuth-Anbietermatrix stehen weiterhin aus.
