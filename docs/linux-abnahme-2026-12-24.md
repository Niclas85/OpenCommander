# Ubuntu-Funktionsabnahme vom 24. Dezember 2026

Der geprüfte Linux-Paketstand ec98937f70a5429632f09d36cd1b62fbce93accd entspricht dem Quellbaum 5a9ed3001fe8b061912e5c6990b229783c7e7baa auf dem Entwicklungsbranch bei 25295ebe7c0b8444b56b967bff540eb3277267fe.

Paket-SHA-256 `5c6ff9344f7208ed7203cfc1604e118dd112e70103233fe5cc105671d33cdcfc`

## Stand der 191 Linux-Fälle

Alle 179 Fälle des vereinbarten Prüfumfangs sind mit direkten oder ergänzenden gleichwertigen Nachweisen abgedeckt. Drei davon sind mit dokumentierten Abweichungen bestanden. Insgesamt sind zwölf der 191 ursprünglichen Fälle ausgenommen. Der Stand umfasst frühere anwendbare Funktionsnachweise. Es gab keinen vollständigen Neulauf.

- Der Ein-Konto-Umfang schliesst AUTH-12, CLOUD-10, CLOUD-12 und TOOLS-07 wegen des zusätzlichen Identitätswechsels aus. AUTH-06 und CLOUD-05 sind wegen des separaten Testkontos für Eingriffe in die Anmeldung ausgenommen.
- Die bisherigen Ausnahmen FILE-09, FILE-14, ARCH-05, ARCH-06 und SAFE-03 bleiben bestehen.

## Ergänzte Nachweise

| Fall | Beobachtung und Abdeckung |
| --- | --- |
| PLACE-05 | Gespeicherte Reihenfolge nach Neustart und physischem Wiedereinstecken. Im Vorlauf wich die erste Abfrage ab. Bei gezielt vorgegebener Position stimmten alle sechs Orte in 16 aufeinanderfolgenden Abfragen, im Einstellungsdialog und abschliessend in der Leiste überein. |
| PLACE-06 | Physisches Einstecken beim Ziehen in Leiste und Einstellungen. Die Ziehquelle blieb erhalten, Favorit C stand danach jeweils vor A und B. Gespeicherte Reihenfolge und Geräteanzeige geprüft. |
| DEVICE-01 | Dieselbe exFAT-Partition erschien nach physischem Wiedereinstecken innerhalb von 2,53 Sekunden in der laufenden Anwendung. Name und Volume-ID stimmten überein. Öffnen und Inhalt sind separat durch die frühere physische USB-Neueinbindung und das geprüfte exFAT-Abbild belegt. |
| DEVICE-07 | Import genau eines Testfotos über den realen AFC-Medienpfad per F5 in einen privaten lokalen Ordner. SHA-256 der Quelle vor und nach dem Import und der Kopie identisch. Lokale Kopie entfernt. Nach Trennung der AFC-Einbindungen verschwand der Medienort. Hinweise vor Freigabe und vollständiges Verschwinden stammen aus isolierten Gerätesimulationen. Das physische Abziehen des iPhone-Kabels wurde nicht beobachtet. |

## DEVICE-02 · Vom Prüfumfang ausgenommen

Auf Wunsch des Auftraggebers entfällt dieser Fall, da kein USB-Testmedium mit zwei Partitionen verfügbar ist. Die bisherigen Teilnachweise bleiben dokumentiert. DEVICE-02 zählt nicht als bestanden.

Die Reservierung auf einem echten USB-Laufwerk, die getrennte Behandlung zweier Partitionen eines Testabbilds, Verlauf, Tabs und SMB-Trennung sind belegt.

### Physischer Auswurf am USB-Testlaufwerk mit einer exFAT-Partition

Über das Kontextmenü der Orte-Leiste blockierte „Safely eject“ den Auswurf bei einem gespeicherten pausierten Kopierauftrag. Das Medium blieb eingebunden. Nach Abbruch desselben Auftrags war die lokale Quelle unverändert und keine Zieldatei angelegt. Beim erneuten Auswerfen verschwand die Partition aus der Orte-Leiste und aus der GIO-Liste. Das zweite Laufwerk blieb eingebunden. Die App meldete „Disconnection has not been confirmed.“ Das Betriebssystem führte das USB-Gerät danach mit 0 Byte. Der Lauf belegt das Aushängen und die vorsichtige Rückmeldung, keine bestätigte physische Trennung.

Nicht durchgeführt wurde der physische Auswurf eines USB-Geräts mit zwei Partitionen bei pausiertem Auftrag auf der Geschwisterpartition und nach Freigabe. Die vorhandenen Nachweise für die Sperre auf einer Geschwisterpartition stammen aus Simulationen. Zwei getrennte Laufwerke prüfen diese gemeinsame Sperre nicht.
