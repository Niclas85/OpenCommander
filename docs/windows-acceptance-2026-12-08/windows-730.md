# Windows-Nachtest zum Mac-Build 730

Am 30. Dezember 2026 wurde der Windows-Zweig codex/windows-730 aus 1f01180e erstellt. Die Referenz ist der Mac-Commit 60d6b076. Der Windows-Code liegt in 6eefa9e6. Der Test verwendet das portable Paket mit dem bisherigen Versionsstring 0.3.25rc14. 730 bezeichnet hier den Mac-Vergleichsstand.

## Änderungen

- Beim Ziehen zwischen den beiden Dateifenstern ist der geöffnete Ordner das Ziel, auch über einer Zeile oder dem Baum. Umschalt erlaubt die Wahl eines Unterordners. Im selben Fensterbereich und beim Import aus Explorer bleibt das bisherige Zeilenziel erhalten.
- Eine neue einfache Kopie eines lokalen NTFS- oder exFAT-Ordners beginnt im privaten Zwischenordner ohne vorherigen Durchlauf durch den ganzen Baum. Bis die Gesamtgrösse bekannt ist, erscheinen kopierte Bytes und Dateien. Beim Fortsetzen ermittelt die App fehlende Summen vor der Gutschrift gespeicherter Dateien. Verschieben, Ersetzen und Netzlaufwerke behalten ihre bisherigen Vorprüfungen.
- Die zusätzliche NTFS-Prüfung im Übertragungsbereich liest neue Kopien nochmals und vergleicht SHA-256. Die Einstellung gilt für neue Aufträge und wird je Auftrag gespeichert. Vorhandene Sicherheitsprüfungen bleiben auch bei ausgeschaltetem Zusatztest erhalten.
- Bei exFAT-Quellen prüft die App nach einer Pause den Inhalt abgeschlossener Dateien. Sie vergleicht den beim Erstellen des Rückgängig-Nachweises berechneten Zielhash mit dem gespeicherten Kopierstand. Bei einem Widerspruch meldet sie keinen Erfolg. Eine nach der Veröffentlichung veränderte Zieldatei kann bereits im Ziel sichtbar sein.
- Die Speicheranzeige berücksichtigt bei OneDrive auch das Feld remaining und zeigt null freien Speicher korrekt an. Nach der Google-Browserübergabe gibt es einen Warnhinweis. Die Tests verwenden kontrollierte Anbieterantworten und öffnen keine privaten Konten.

## Geräte und Grenzen

Die drei Tests auf dem physischen SanDisk E: (exFAT, Windows-Status Warning) mit Ziel C: (NTFS) verwenden den Windows-Dateikern aus dem Quellcode. Der Test legt einen eigenen QA-Unterordner an, pausiert nach zwei Dateien vor Abschluss des Ordners und öffnet das Testprofil mit einer neuen FileEngine. Der PC bleibt eingeschaltet. Die Datenträger wurden weder repariert noch ausgeworfen.

1. Unverändert stimmten beide SHA-256-Werte und die Unterordnerstruktur überein.
2. Bei einer geänderten Quelle mit gleicher Länge und gleichem Zeitstempel blockierte SourceChangedSincePause.
3. Bei einer direkt nach der Veröffentlichung geänderten Zieldatei blockierte SafetyError.

Die beiden Negativfälle hatten vor der Korrektur in der automatisierten Nachstellung fälschlich Erfolg gemeldet. Die unveränderte Referenzkopie funktionierte bereits. Der physische Nachtest ist in [exfat.jsonl](../evidence/windows-730/exfat.jsonl) mit Auftrags-IDs und Prüfsummen dokumentiert. Für einen erneuten Lauf unter Windows mit PYTHONPATH=linux dient windows/tests/exfat730_acceptance.py mit zwei ausdrücklich gewählten QA-Verzeichnissen auf exFAT und NTFS.

Windows verwendet den nativen NTFS-Treiber. Apple-Notarisierung, Gatekeeper, APFS-Klone, Apple-Metadaten, die macOS-NTFS-Erweiterung und deren Hilfsdienst sind plattformspezifisch. Windows behält gültige Namen wie ._Bild und a%3F unverändert. Eine Kopie von einem eingebundenen APFS-Medium mit unter Windows unzulässigen Zeichen wurde hier nicht getestet. Es gibt keine Messung der Zeitersparnis auf einem grossen Datenträger.

## Testumfang

Die gezielte Auswahl umfasst Qt-Ziehgesten, Archivexport, simulierte Explorer-Ereignisse, Wiederaufnahme, Cloud-Dialoge und Kontrollfälle für die neuen Funktionen. Kein erneuter vollständiger Lauf der 158 Abnahmefälle, keine Live-OAuth-Anmeldung und kein Store-Update. Im ersten Durchgang scheiterten 20 Gestentests an einer nicht definierten Variable im Testhelfer. Der Helfer wurde korrigiert. Im Zwischenlauf überschritt ein ZIP-Austauschtest seine Wartezeit.

Der abschliessende kombinierte Lauf umfasste 266 Fälle. 263 bestanden, zwei Symlink-Varianten wurden mangels Entwickler­modus bzw. Symlink-Berechtigung übersprungen, ein simulierter Dropbox-Neustart erreichte das Zeitlimit. Der gezielte Nachtest ohne parallelen Paketbau bestand für Dropbox und den ZIP-Austausch. Der Dropbox-Test dauerte insgesamt 22,662 Sekunden. Ein Last- oder Timingproblem lässt sich damit nicht ausschliessen. Drei weitere Fälle zu Dateinamen, Verschieben und Ersetzen bestanden im separaten Zehnerlauf. Nach Fallnamen zusammengeführt sind es **267 bestanden, 0 weiterhin fehlgeschlagen, 2 übersprungen**. [Einzelresultate mit Laufkennung und Dauer in Sekunden](../evidence/windows-730/tests.json).

## Paketprüfung

Der Paketbau nutzte das Publisher-Google-Profil und die vorhandene iCloud-Laufzeit. Nach der Archivierung wurde das ZIP separat entpackt, die EXE gegen das Build-Verzeichnis geprüft und sichtbar mit --smoke-test --smoke-report und --screenshot-view transfers gestartet. Der Prozess beendete sich mit Code 0. GUI-Kopie eines Testordners mit 2 MiB und Unicode-Datei bis 100 %, Pause und Wiederaufnahme, NTFS-Nachlesen, Zielregel, Vorschau, lokaler Testdownload und Archive bestanden. Der Paketprüfer bestätigte Windows- und WPD-Helfer, Unicode, Binärdownload und rclone. Eine echte Kamera war kein Bestandteil des Tests.

- [Paketbeleg](../evidence/windows-730/package.json) und [Selbsttest](../evidence/windows-730/packaged.json)
- ZIP SHA-256 911B0D45490628F9F4C9AA9BF23AF0FB1943D21C6B737155B47BE447E979952A
- EXE SHA-256 FE0108363CD115A5AAB72C608765B056F59FCDF174A2B1BC723937EDB8634ACE
- Der Screenshot liegt wegen des eingeblendeten lokalen Profilpfads nur im Windows-Worktree unter windows/build/730-transfers.png.
