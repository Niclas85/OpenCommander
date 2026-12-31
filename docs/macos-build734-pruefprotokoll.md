# OpenCommander macOS 1.3 · Build 734

Geprüft am 31. Dezember 2026 auf Apple Silicon mit der installierten NTFS-Ausgabe.

## Fehler und Korrektur

In Build 733 zeigte die Statuszeile nach dem Start «Die Aktion konnte nicht abgeschlossen werden», obwohl pCloud seine Dateiliste erfolgreich geladen hatte. Beim ersten Abgleich verglich die Oberfläche die wiederhergestellten Aufträge mit einer leeren Liste.

Build 734 übernimmt vor dem Start der Auftragsverarbeitung die IDs der bereits fehlgeschlagenen Aufträge aus dem gespeicherten Protokoll. Ein neu hinzugekommener Fehler bleibt schon bei der ersten Aktualisierung erkennbar. Wechselt ein Auftrag zurück in die Bearbeitung und scheitert erneut, erhält der Nutzer wieder eine Meldung. Die Anmeldung bei pCloud wurde nicht geändert.

## Automatisierte Prüfungen

| Befehl im Projektverzeichnis | Bestanden | Schwerpunkt |
| --- | ---: | --- |
| `sh tests/run-transfer-queue-tests.sh` | 87 | Alte Fehler bleiben sichtbar, neue Fehler und Wiederholungen werden gemeldet, keine Doppelmeldung |
| `sh tests/run-cloud-runtime-tests.sh` | 53 | Cloud-Konfiguration, pCloud EU/USA, Browseranmeldung und Ordnerabfragen mit Testdaten |
| `sh tests/run-coordinated-queue-tests.sh` | 33 | Lokale und simulierte Cloud-Aufträge, Reservierungen und Wiederaufnahme |
| **Gesamt** | **173** | **Abschliessende Läufe** |

Im ersten kombinierten Lauf war die APFS-Testkopie abgeschlossen, bevor die erwartete Planungsanzeige beobachtet wurde. Für die Prüfung des Planungsfortschritts verwendet der Test nun einen Verschiebeauftrag mit 16 Testdateien, der den Verzeichnisbaum vorab erfasst. Der vollständige Wiederholungslauf bestand. Der Kopieralgorithmus blieb unverändert.

## Live-Test zum Nachstellen

1. Einen fehlgeschlagenen und einen pausierten Auftrag im Protokoll belassen. pCloud online öffnen und bei inaktiver Warteschlange die App beenden.
2. Die App starten, ohne einen Ort anzuklicken. Auf das Ende der Ladeanzeige warten. Prüfen, ob der Inhalt und der Status «pCloud online» erscheinen.
3. Die Übertragungen öffnen und kontrollieren, dass frühere Fehler weiterhin auffindbar sind. Die Ansicht schliessen und OpenCommander vollständig beenden.
4. Die App erneut öffnen und Schritt 2 wiederholen. Die Anzahl der Aufträge vor und nach dem Test vergleichen.

**Ergebnis:** Beide Starts zeigten automatisch 20 Einträge ohne Anmeldeaufforderung und ohne die frühere Fehlermeldung in der Statuszeile. Im lokalen Auftragsprotokoll blieben 15 abgeschlossene, sieben fehlgeschlagene, zwei abgebrochene und ein pausierter Auftrag erhalten. Es wurden keine Cloud-Dateien verändert.

## Distribution und Grenzen

Developer-ID-Signatur, Profile, NTFS-Hilfsdienst, FSKit-Erweiterung mit Schreibunterstützung, angeheftetes Apple-Notarisierungsticket und Gatekeeper bestanden die Prüfung mit `python3 scripts/check-macos-ntfs-distribution.py /Applications/OpenCommander.app`. Der Live-Test betraf den Neustart der App. Der Mac wurde nicht neu gestartet. Es gab keinen erneuten Schreibtest auf einer physischen NTFS-Platte.
