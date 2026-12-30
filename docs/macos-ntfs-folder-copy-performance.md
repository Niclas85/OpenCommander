# Ordner auf NTFS kopieren

Die beschleunigte Kopie greift für neue Ordner von APFS auf ein durch OpenCommander FSKit eingebundenes NTFS-Laufwerk. Verschieben, Ersetzen, einzelne Dateien und andere Dateisysteme behalten ihren bisherigen Prüfablauf.

Im Bereich **Übertragungen** öffnet das Schild neben der Parallelitätsauswahl die Option **Zusätzliche Prüfung für neue NTFS-Ordnerkopien**. Die Auswahl wird beim Einreihen gespeichert. Ein laufender oder pausierter Auftrag behält seine Einstellung. Ältere Aufträge ohne Einstellung verwenden den bisherigen Prüfablauf.

## Was geprüft wird

- Auch im Standardmodus erstellt OpenCommander ein Verzeichnis der Quelldateien mit SHA-256. Bei aktivierter Frühübertragung schreibt der Standardmodus schon während dieser Planung Daten der ersten vier geeigneten, nicht leeren Dateien und danach von Dateien ab 1 MiB. Insgesamt gelten 64 MiB und höchstens 256 Dateien als Obergrenzen für diese Phase. Die endgültigen Namen erscheinen erst nach der Planung. Die übrigen Dateien erhalten ihre endgültigen Namen über exklusives Anlegen. Ein Namenskonflikt erlaubt kein Überschreiben.
- Bei frisch angelegten Dateien wird der tatsächlich kopierte Datenstrom mit der geplanten Prüfsumme verglichen. Die App prüft Identität, Grösse und Zeitstempel der Quelle und liest vor Erfolg jede Zieldatei über den erneut geöffneten Pfad vollständig zur Prüfung ein.
- Für solche Dateien liegen Sicherungspunkte höchstens 4 MiB auseinander. Die Eigentumsmarkierung und jeder gespeicherte Zwischenstand werden weiterhin synchronisiert. Nur der Abschlussvermerk einer erneut prüfbaren Datei darf sich die Synchronisation mit dem nächsten Eintrag teilen. Statuswechsel werden sofort gesichert.
- Die Zusatzprüfung liest Quelle und Ziel bereits unmittelbar nach jedem Kopiervorgang nochmals vollständig. Bei Wiederaufnahme einer teilweise geschriebenen Datei bleiben der Vergleich des vorhandenen Inhalts und die bisherigen kleineren Blöcke aktiv.

## Vergleich auf Testabbildern

Gleicher Swift-Kopierkern vor und nach der Änderung, jeweils ein frisches 64-MiB-NTFS-Abbild mit dem installierten FSKit-Treiber von Build 726. Die APFS-Quelle bestand aus 101 Dateien mit den Namen 0 bis 100. Datei 100 hatte 9 000 000 Byte, die übrigen jeweils Dateinummer × 38 Byte. Jedes Byte entsprach der Dateinummer. Gemessen wurde vom Beginn der Planung bis zur erfolgreichen Rückkehr aus `resume`. Der unabhängige Bytevergleich danach war in beiden Läufen erfolgreich.

| Messung | Vorher | Nachher |
|---|---:|---:|
| Erste Nutzdaten gemeldet | 82 ms | 82 ms |
| Planung abgeschlossen | 2,27 s | 0,12 s |
| Kopie einschliesslich interner Prüfung | 10,63 s | 3,08 s |

Jeweils ein Messlauf auf einem Abbild. USB-Hardware, Finder, die grafische Oberfläche und die anschliessende Verarbeitung des Auftrags in der Warteschlange sind in diesen Zeiten nicht enthalten.

## Nachtest auf dem Mac

- `sh tests/run-ntfs-transfer-tests.sh --fskit-publication` prüft unter anderem die beiden Prüfmodi, Pause, Abbruch und Rückgängig.
- `sh tests/run-ntfs-transfer-tests.sh --fskit-resume` prüft die Laufwerksbindung und die Wiederaufnahme.
- `sh tests/run-transfer-queue-tests.sh` prüft die Warteschlange.

Für diesen Lauf wurde der Teststarter lokal an die gleichzeitig geladenen Treiberversionen angepasst. Die Testabbilder wurden separat eingebunden, die Treiber anhand ihrer Binärdateien geprüft. Das physische Laufwerk blieb unangetastet.

Alle drei Testläufe endeten mit Exitcode 0. Die Warteschlange meldete 86 bestandene Prüfungen. Die beiden NTFS-Läufe meldeten 36 bzw. 5 erfolgreiche Funktionsprüfungen, zusätzlich zu den Kontrollen der Signatur und Treiberzuordnung. Die neuen Fälle bestätigen die Wiederaufnahme nach 4 MiB und die Ablehnung einer zwischen Kopie und Schlussprüfung gezielt veränderten Zieldatei. Der Sprachabgleich für 20 Sprachen war erfolgreich.

## Physisches NTFS-Laufwerk

Auf dem bereits beschreibbar eingebundenen USB-Laufwerk «Volume» mit rund 399 MiB freiem Platz wurde derselbe Testdatensatz aus einem temporären APFS-Ordner über den Kopierkern von Build 727 übertragen. Der Test nutzte den bereits aktiven Treiber und einen separat kompilierten Testaufruf, keine installierte 727-Oberfläche. Erste Fortschrittsmeldung nach 0,20 s, Planung nach 0,52 s abgeschlossen, Kopie mit Prüfung nach 58,67 s abgeschlossen. Alle 101 Dateien (9 188 100 Byte) bestanden den unabhängigen Bytevergleich. Der eigene Testordner wurde entfernt und der freie Platz erneut kontrolliert. Ein Lauf mit dem Vorgänger auf diesem physischen Laufwerk fehlt. Der Zeitgewinn auf dem Abbild lässt sich daher nicht auf das Gerät übertragen.

## Build 728

Der Kopierkern fasst bis zu 16 Protokolleinträge in einem Schreibvorgang zusammen. Das betrifft nur wiederholbare Abschlüsse der beschleunigten Kopie, einschliesslich der Dateimetadaten. Die Besitznachweise und Byte-Sicherungspunkte werden weiterhin sofort geschrieben. Pause, Abbruch und erfolgreicher Abschluss schreiben die noch ausstehenden Einträge. Jeder Eintrag behält seine eigene Prüfsumme.

Der neue Treiber leitet die explizite Synchronisierung genau einmal an das Gerät weiter. Fehler werden gemeldet. Auch ein erneuter Aufruf ohne neue Schreibdaten erreicht das Gerät. Passende, bereits sektorausgerichtete Puffer werden direkt weitergegeben.

### Messungen auf dem bisherigen Treiber

Der instrumentierte Wiederholungslauf mit dem alten Kern auf dem USB-Laufwerk benötigte 30,17 s. Bis zum Ende der Datenübertragung vergingen 22,51 s, der erneute Zielvergleich benötigte etwa 0,04 s und die Metadatenphase 7,61 s. In diesen Zeiten stecken etwa 1,84 s für explizite Synchronisierungen. Der neue Kopierkern benötigte 38,24 s. Beide Male stimmten alle 101 Dateien. Die Testordner wurden entfernt. In vier Läufen auf frischen Abbildern lagen die Zeiten in der Reihenfolge alt, neu, neu, alt bei 2,80 / 3,15 / 5,14 / 6,07 s. Wegen der Streuung ist kein belastbarer Geschwindigkeitsgewinn nachgewiesen.

### Prüfung

- 31 Tests des Swift-NTFS-Pakets und 24 PASS-Meldungen des C-Engine-Tests, einschliesslich Fehler und Wiederholung der Synchronisierung.
- Abbruch während einer gepufferten Metadatenserie, erneutes Öffnen des Protokolls, Fortsetzen und Bytevergleich aller 20 Dateien erfolgreich.
- Beim ersten Gesamtlauf meldete das verkettete Rückgängigmachen einer Verschiebung einmal changedTarget. Der Einzeltest, ein Diagnoseversuch und die vollständige Wiederholung bestanden. Ursache ungeklärt. Der Schutz gegen vertauschte Zieldateien bleibt aktiv.
- Build 728 wurde von Apple notarisiert und installiert. Die installierte App bestand die Prüfung von Signatur, Profilen, Hilfsdienst, FSKit, Notarisierung und Gatekeeper.

### Gerätetest mit installiertem Treiber 728

Nach regulärem Aushängen und schreibgeschütztem Einbinden hat OpenCommander das physische NTFS-Laufwerk «Volume» automatisch beschreibbar eingebunden. Das FSKit-Aktivierungsprotokoll, die Zuordnung des laufenden Prozesses zur installierten Binärdatei und das geöffnete Gerät bestätigten die Treiberversion. Der Mac wurde nicht neu gestartet.

Drei Durchläufe mit dem separat ausgeführten Kopierkern von Build 728, identischem Datensatz und je einem frischen Zielordner. Die Zeiten enthalten Planung und interne Prüfung. Der zusätzliche Bytevergleich und das Aufräumen fanden danach statt.

| Lauf | Erste Meldung | Planung abgeschlossen | Gesamtdauer | Bytevergleich |
|---|---:|---:|---:|---:|
| 1 | 0,38 s | 0,70 s | 26,54 s | 101/101 |
| 2 | 0,18 s | 1,13 s | 28,23 s | 101/101 |
| 3 | 0,18 s | 0,51 s | 28,01 s | 101/101 |

Mittelwert 27,59 s, Median 28,01 s. Gegenüber dem einzelnen Vergleichslauf mit demselben Kern und dem bisherigen Treiber (38,24 s) war die mittlere Laufzeit rund 28 % kürzer. Die Messungen erlauben keine Hochrechnung auf andere Laufwerke oder Ordner. Alle drei Testordner wurden entfernt. Die grafische Oberfläche wurde nicht mitgemessen.
