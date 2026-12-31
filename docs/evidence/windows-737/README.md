# Windows 0.3.25rc20 · Vergleich mit macOS 1.3 Build 737

Windows 11 Pro x64, NTFS. Windows-Basis 05a15168, Mac-Referenz macos-v1.3-build737 (a8bbaa6d).
Die [Paketprüfung](package.json) enthält beide SHA-256-Werte, den Bytecodevergleich und den Abgleich der 876 Dateien. ZIP lokal unter windows/artifacts/OpenCommander-windows-x64.zip. Kein Store-Upload.

## Umfang

93 automatisierte Fälle bestanden, 0 fehlgeschlagen, 0 übersprungen. [Einzelergebnisse](cases.json), Aufrufe in [TESTING.md](../../../windows/TESTING.md). Es handelt sich um gezielte Nachtests. Die frühere Abnahme und die Tests aus der Mac-App werden nicht mitgezählt.

* 46 Qt-Portierungen der Mac-Fälle, davon 17 komplexe CAD-Fälle. Gemeinsamer Modellrahmen, Kurven, gekrümmte Schraffurgrenzen, Löcher, Netze und verdeckte Kanten. Korrigiert wurden die Abtastung von Extrema, Strichbreite, Bewegungsschätzung und Pfeilüberdeckung. Das Raster ist eine visuelle Näherung. Unbekannte Geometrie als PDF ausgeben. Nur eigenständige statische SVG im unterstützten Teilumfang.
* 8 zusätzliche Fälle für [Dialog](detail.png), [gerenderten PDF-Export](report.png), [Video](player.png) mit [separat gelesenem Decoderbild](frame.png), Platzhalterattribute, alte und neue Transferfehler, zweimal Grössenlimit und langen Unicode-Pfad sowie Orientierung und Grobfilter. Das Schliessen des Hauptfensters nach DrawCompare scheiterte am fehlenden Abbruchsignal. Behoben und nachgetestet. Die PDF-Prüfung wertet Farben und Beschriftungsbereiche auf weissem Papier aus. Der erste Prüfausschnitt lag unter der Beschriftung.
* 14 ergänzende Fälle aus test_732_supplement.py mit kontrollierten Antworten, unter anderem pCloud EU. 25 weitere Tests aus test_windows.py mit dem Filter aus TESTING.md.

## Paket und Windows-Integration

* [Smoke](smoke.json) und drei [EXE-Vergleiche](portable.json) erfolgreich, Suchpfad auf Windows und System32 beschränkt. Eigenes Profil, Testdaten, Aufnahme nur des Dialogs. [PDF Deutsch 125 %](pdf-1.25.png), [DXF Englisch 150 %](dxf-1.5.png), [SVG Deutsch 150 %](svg-1.5.png). Qt-Skalierungsfaktoren im Prozess. Die erste DXF-Aufnahme zeigte die Seitennummer vor Abschluss des Layouts. Bei Wiederholung im selben Paket vollständig. Python ist auf dem Testrechner installiert. Sichtbarer Export- und Videotest mit Qt und QTest aus dem Quellstand, kein separater Nachweis dieser beiden Aktionen in der EXE.
* [SMB](smb.txt) über Windows FileEngine, isolierter lokaler SMB-Server, signierte Verbindung, R: und UNC. 2 125 000 Byte, Pause nach 1 MiB, Zuordnung getrennt, erneut verbunden und dieselbe ID fortgesetzt. Alle vier Hashes gleich. Erstell- und Änderungszeit nach Rückkopie identisch. Servererstellzeit abweichend. Eine geänderte Serverzeit verwarf die alte Zuordnung. Kollision abgewehrt, schreibgeschützte Quelle kopiert und Schreibzugriff verweigert. Kein produktives NAS. Bei WinError 58 kann die fehlende Stream-Unterstützung nun anhand der Volume-Eigenschaften erkannt werden. Das lokale SQLite-Journal bindet Zeitstempel an Freigabe, Datei-ID, Grösse, Zeiten und Digest. Benötigt dasselbe Profil und stabile IDs. Temporäre Nutzdaten können weiter auf der Freigabe liegen.
* [pCloud](pcloud-offline.txt) zweimal im Paket mit gesperrtem Netzwerkweg und synthetischer EU-Konfiguration geöffnet. Profil und Konfiguration blieben erhalten. Keine Aussage zur Live-Dateiliste.
* Windows protokollierte einen unerwarteten Systemstart am 31.12.2026 (Ereignisse 41 und 6008). Kein Neustart durch den Testauftrag. Nach beschädigten Ergebnisdateien Paketstarts und Qt-Tests wiederholt, Bilder und JSON validiert, Installation erneut mit dem ZIP verglichen.

## Grenzen

Zwei externe Blockaden bleiben. Für pCloud fehlt eine gültige isolierte Live-Sitzung. Die vorhandene Store-Version 0.3.197.0 enthält den neuen Code nicht. Die Bedienung von Video, PDF-Export und SMB direkt in der verpackten EXE bleibt separat offen. Die früheren Live-Sync-Fälle Google Drive, Dropbox und iCloud bleiben ohne zugeordnete echte Testclients offen. Keine vollständige visuelle Gleichheit oder erneute Gesamtabnahme aller früheren Windows-Fälle behauptet.
