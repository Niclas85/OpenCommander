# Windows 0.3.25rc15 · Abgleich mit macOS 732

30. Dezember 2026, Windows 11 x64 (26200), Python 3.12.10, Qt/PySide 6.11.2. Windows-Basis 7a1e4336 auf codex/windows-730, Arbeit auf codex/windows-732. Getrennter Worktree, bestehende Windows-Instanz und lokale Websiteänderungen erhalten. Kein Store-Upload. [Paket und Hashes](../evidence/windows-732/package.json).

## Referenzen und Grenzen

- c6627c54 und macos-copy-diagnostics-724.md / macos-copy-rename-725.md. Die Windows-Regeln für Unicode, reservierte Namen, Konflikte und Metadaten bleiben aktiv. Die Kopierdiagnose unterscheidet Bestandsaufnahme und Datenübertragung.
- 60d6b076. Der Windows-Stand [730](windows-730.md) enthält die Zielwahl beim Ziehen, frühen Kopierstart bei neuen einfachen lokalen NTFS-/exFAT-Ordnern und die Nachprüfung fortgesetzter Aufträge. Für Verschieben, Netzwerk und Ersetzen bleibt die Vorprüfung. Keine Übernahme der Apple-Treiber oder APFS-Klonlogik.
- 1f67a233 (macos-v1.3-build732), macos-trash-731.md und Prüfplan 6e13e13c, linux-abgleich-macos-732.md. Windows verwendet Shell und Laufwerksidentität. Vergleichsumfang sind die Änderungen und die unten aufgeführten Varianten. Die früheren 158 Abnahmefälle und 300 Regressionseinträge bleiben historische Belege. Keine neue Vollabnahme dieser beiden Listen.
- Änderungen in der gemeinsamen Qt-Struktur sind auf Windows beschränkt. Keine Änderung am Apple-Projekt oder den Linux-Builds. Die neue Bedienung ist deutsch und englisch. Eine vollständige visuelle Gleichheit aller Sprachen und Skalierungen wurde nicht belegt.

## Papierkorb

Entfernen bietet auf lokalen Datenträgern eine Wahl. Umschalt+Entfernen wählt endgültiges Entfernen und verlangt zusätzlich eine Warnbestätigung mit Nein als Vorgabe. Die gespeicherte Wahl wird aus der Volume-Identität abgeleitet. Auf Cloud-Pfaden gibt es keinen Wechsel zum endgültigen Löschen. Netzwerkpfade verwenden den vorhandenen geschützten OpenCommander-Weg, sofern unterstützt.

Das Windows-Shell-Verfahren prüft vor dem Löschen die Recycling-Flags. Bei Ablehnung gibt es keinen zweiten Versuch als endgültiges Löschen. Das [Papierkorbfenster](../evidence/windows-732/papierkorb.jpg) arbeitet mit Quittungen des aktuellen Profils. Leeren betrifft nur angezeigte Einträge und leert keinen fremden Windows-Papierkorb. Ein extern entfernter Eintrag kann weiter angezeigt werden. Vor der Aktion wird seine Identität geprüft. Ältere und entfernte Einträge ohne Grössenbeleg zeigen einen Strich. Bei lokaler Wiederherstellung wird ein neu belegter Name abgewiesen. Die Bereinigung prüft protokollierte Hilfsordner erneut und entfernt nur leere Verzeichnisse ohne Rekursion. Keine Bereinigung historischer Wiederherstellungsdaten.

## Nachtests

[Einzelergebnisse](../evidence/windows-732/tests.csv) aus den abgeschlossenen pytest-Läufen, nach Modul und Test einschliesslich Parametern dedupliziert. Bei mehrfachen Läufen zählt der letzte Befund. 785 Varianten, 780 bestanden, 0 fehlgeschlagen, 4 durch fehlende Windows-Symlink-Berechtigung blockiert, 1 Linux-GVFS-Fixture nicht anwendbar. Adressen in Testparametern sind durch Fallkennungen ersetzt. Das ist eine gezielte Auswahl aus der Windows-Suite.

- Zwei OAuth-Fälle. Bei explizit leerem Refresh-Token wurde fälschlich ein alter Wert eingesetzt. Eine fehlende Eigenschaft darf übernommen werden, ein explizit leerer Ersatz wird jetzt abgewiesen. Google Drive und Dropbox erneut erfolgreich getestet.
- Drei WPD-Fälle. Frühes Laden von pythoncom beeinflusste das COM-Apartment der Geräteprüfung. Shell-Import und Aufruf laufen nun auf einem eigenen STA-Thread. Alle drei Umbenennungsvarianten bestanden im Nachlauf.
- Drei Tests für Umschalt+Entfernen hatten instabile Auswahl nach Sprachwechsel. Explizite Zeilenauswahl im Test und Prüfung vor dem Tastendruck. Alle vier Kombinationen aus Deutsch/Englisch und Ja/Nein bestanden.
- Der Dropbox-Ablehnungsfall lief einmal in ein Zeitlimit und bestand beim Nachtest. Ein zusätzlicher kombinierter Lauf endete mit einer Zugriffsverletzung beim Aufbau des Qt-Testfensters. In getrennten Prozessen bestanden 18 Papierkorb-/UI-, 54 Bindungs-/Geräte- und 34 UI-Prüfungen. Diese Zahlen überschneiden sich mit dem Gesamtwert. Der kombinierte Nachlauf bestand anschliessend mit 83 von 83 Tests. Der einmalige Absturz bleibt ohne gesicherte Ursache.
- Erstes Paket mit fehlerhafter TLS-Initialisierung verworfen. Neubau mit der bereits unter 730 eingesetzten Windows-Umgebung und aktiver HTTPS-Prüfung. In einem Zwischenpaket war cloud_listing noch nicht aktuell. Daher erneuter vollständiger Paketbau und Vergleich der eingebetteten Python-Codeobjekte mit den Quelldateien.

## Physische Datenträger und Kopieren

[Messwerte und SHA-256](../evidence/windows-732/physical.jsonl). Auf C: (NTFS) und E: (SanDisk exFAT, Windows meldet Warning) wurden je zwei Unicode-Dateien umbenannt, rückgängig gemacht, in den Papierkorb gelegt und nach erneutem Öffnen des Testprofils wiederhergestellt. Beide Hashpaare stimmen überein. Separate Einstellungen überprüft, zwei bekannte leere Hilfsordner auf E: entfernt. Die übrigen drei exFAT-Läufe prüften Fortsetzen sowie nachträgliche Änderungen an Quelle und Ziel. Beide Änderungen führten wie vorgesehen zum Abbruch. Der erste Hilfsskriptvergleich setzte die Reihenfolge der sortierten Vorschau fälschlich mit der Eingabereihenfolge gleich. Der Nachtest verglich anhand des Quellpfads.

## Anbieter-Papierkörbe

[Online-Prüfschritte und Hashes](../evidence/windows-732/cloud.jsonl). Die Live-Aktionen liefen über die Windows-Anwendungsmodule list_cloud, select, prepare_trash_confirmation und move_to_trash mit gespeicherten QA-Verbindungen. Jeweils eine Datei und ein befüllter Ordner gemeinsam ausgewählt. Zwei erneute Listen zeigten ausschliesslich die Kontroll-Datei. Nutzdaten wurden zum Prüfen vor und nach dem Verschieben gelesen. Die Löschfunktion nutzte Anbieteraktionen. Kein separater Netzwerk-Mitschnitt. Die Live-Aktion ist kein Nachweis aller drei UI-Auslöser in der EXE.

| Anbieter | Online-Ort und Nachweis | Ergebnis nach Wiederherstellung | Sync-Client |
|---|---|---|---|
| Google Drive | Beide IDs in der gefilterten Papierkorbliste, untrash nur im eigenen QA-Ordner | 3/3 SHA-256 | Kein eigener Live-Sync-Test |
| OneDrive | Beide Objekte im Web-Papierkorb ausgewählt und wiederhergestellt | 3/3 SHA-256 | Client aktiv, kein Zugriff auf persönliche Sync-Dateien |
| Dropbox | Web-Wiederherstellung samt Unterdatei | 3/3 SHA-256 | Kein laufender Client festgestellt |
| iCloud Drive | Beide Objekte unter Kürzlich gelöscht einzeln wiederhergestellt | 3/3 SHA-256 | Kein laufender Client festgestellt |
| pCloud EU | Browserzugang allein genügt nicht. Kein nutzbares direktes pCloud-Profil in der Windows-Testumgebung | blockiert | Kein laufender Client festgestellt |

Der erste iCloud-Aufbau nutzte versehentlich den Lesehelfer zum Hochladen. Mit dem normalen Backend und neuem QA-Pfad bestanden Aufbau, Löschung und Rücklesen. Die wiederhergestellten Testobjekte bleiben als Nachweis erhalten. Keine persönlichen Dateien entfernt, kein Widerruf bestehender Anmeldungen. Fehlende Live-Sync-, Platzhalter- und Konfliktvarianten werden durch automatisierte Schutztests nur teilweise abgedeckt. Die vorhandene geschützte Windows-Profilkonfiguration bleibt erhalten. Keine Behauptung, dass alle OAuth-Daten einzeln im Credential Manager verschlüsselt sind.

- Bei der Rückkehr zu Google Drive und OneDrive in zwei Bereichen zeigte das Zwischenpaket b7d8878c nach erneutem Start einen Zugriffskonflikt auf rclone.conf. Die manuelle Wiederholung lud alle sechs Einträge ohne Anmeldung. Das Windows-Profil sichert die Datei bereits beim Start. Beim Einbinden wird der vorhandene Pfad nun ohne erneute schreibende Initialisierung verwendet. Beim Lesen werden vorübergehende Sperren begrenzt wiederholt, Abbruch bleibt möglich. Die 29 gezielten Tests zu Mounts, OAuth und WinFsp bestanden.
- Im Konfliktdialog fehlte Überspringen. In Windows kann man jetzt bei Kopieren und Verschieben die erkannten kollidierenden Quellen aus dem Auftrag ausschliessen. Später auftretende Namenskonflikte verwenden einen freien Namen. Ein erster Test zählte das benötigte Rückgängig-Verzeichnis als zusätzliche Nutzdatei. Der Nachtest prüfte Nutzdateien und die tatsächliche Rücknahme des Ersetzens. Alle acht gezielten Interaktionstests bestanden.

## Prüfplan Build 732

| Fall | Stand | Beleg oder Grenze |
|---|---|---|
| L01 | teilweise | test_pane_target_matrix und test_windows_default_drop_over_folder_and_ntfs_setting. Freie Fläche und Unterordnerziel mit Umschalt im Qt-Test. |
| L02 | teilweise | Explorer-Modifikatoren, Baum und Auto-Scroll als Qt-Ereignisse. Der [frühere Live-Lauf](windows-explorer-smb-nachtest.md) gehört zu rc13. |
| L03 | bestanden | test_many_files_resume_and_hash. 64 Dateien mit je 1 KiB, erste Bytes während der Zählung, Pause, erneutes Öffnen des Auftrags, Summen, SHA-256 und Rücknahme. |
| L04 | bestanden | test_collision_modes. Kopieren und Verschieben mit Überspringen, Ersetzen samt Rückgängig und Abbruch. |
| L05 | bestanden | Native Shell-Quittung für Datei und befüllten Ordner, Wiederherstellung und automatisches Nachlesen. |
| L06 | bestanden | test_restore_after_restart erhält die zwischenzeitlich neu angelegte Datei. |
| L07 | bestanden | test_shift_delete in DE und EN, Standard Nein, Abbruch, bestätigtes Löschen. |
| L08 | teilweise | Auswahl per Dialog und neu geladene QSettings, getrennte Volume-Schlüssel auf C: und E:. Kein vollständiger Zwei-Laufwerk-Dialogtest nach Prozessneustart. |
| L09 | bestanden | test_cleanup_guards und exFAT-Lauf. Unbekannte und erneut befüllte Ordner blieben erhalten. |
| L10 NTFS | teilweise | Neue und fortgesetzte Kopien, SHA-256, Mehrfachumbenennen, Metadaten und Pfad über 260 Zeichen. Kein physisches Abziehen. |
| L10 exFAT | teilweise | SanDisk E: eingesteckt belassen. Kein Reparaturversuch oder Auswurf in Abwesenheit des Benutzers. |
| L10 FAT32 | blockiert | Kein entsprechendes Volume. |
| L11 SMB | blockiert | Gemapptes NAS getrennt. Auch direkter UNC-Lesetest ohne Erfolg. |
| L11 WebDAV | blockiert | Keine angemeldete dedizierte Testfreigabe verfügbar. Kontrollierte WebDAV-Tests separat im CSV. |
| L12 Google Drive | teilweise | Echte Papierkorbaktion und Wiederherstellung mit ID-Nachweis. Sync- und Namenskonflikt-Livetest offen. |
| L12 OneDrive | teilweise | Web-Papierkorb und Rücklesen bestanden. Sync- und Namenskonflikt-Livetest offen. |
| L12 Dropbox | teilweise | Web-Wiederherstellung bestanden. Sync- und Namenskonflikt-Livetest offen. |
| L12 iCloud Drive | teilweise | Web-Wiederherstellung bestanden. Sync- und Namenskonflikt-Livetest offen. |
| L12 pCloud | blockiert | Direkter Zugang im App-Profil fehlt. |
| L13 Google Drive | teilweise | Varianten zur Sitzungserneuerung und Offline-Fehlern automatisiert. Kein physischer Netzabbruch. |
| L13 OneDrive | teilweise | Gesonderter Nachtest der parallelen Konfiguration. Kein physischer Netzabbruch. |
| L13 Dropbox | teilweise | Widerruf und temporärer Ausfall mit kontrollierten Antworten. |
| L13 iCloud Drive | teilweise | Erfolgreiche Live-Listen und Rücklesen, kein erzwungener Offline-Betrieb. |
| L13 pCloud | blockiert | Kein App-Profil. |
| L14 | bestanden | test_transfer_pages_disappear_after_removing_completed_cards und test_windows_clear_completed_restarts_paging_and_explains_empty_filters. |

25 Varianten, davon 7 bestanden, 13 teilweise offen, 5 extern blockiert. Die Zählung ist unabhängig von pytest. Weder Sicherheitswarnungen noch Berechtigungsanforderungen wurden umgangen.

## Installationsnachweis und sichtbarer Nachtest

Der endgültige Build 0.3.25rc15 trägt die ZIP-Prüfsumme 3fdf7bc1484da896731c4469303aef738956b0fae713cabc5ca6f1f9f1884a77. Die EXE hat SHA-256 27650c52598c0db7741138cfefac6329ef0813f0657438fca85e28bf208ec54d. Das inkrementelle Zwischenpaket mit altem Konfliktdialog wurde verworfen. Nach dem sauberen Neubau stimmten zehn geprüfte Codeobjekte, die ZIP-CRC und alle 789 Einzeldateien. [Paket-Selbsttest](../evidence/windows-732/packaged.json) mit TLS, lokaler Übertragung, NTFS-Nachlesen und beiden Bereichen bestanden. Startmenü und Explorer-Kontextbefehl wurden über install-local.ps1 benutzerspezifisch auf die neue Installation umgestellt. Der Store-Build bleibt unverändert.

- [Listen der installierten EXE](../evidence/windows-732/installed.jsonl). Nur die vier Zeilen mit Präfix final- stammen aus dem fertigen Paket. Je zwei QA-Pfade wurden vorgegeben, die Anwendung regulär geschlossen und mit demselben Profil ohne Pfadvorgaben neu gestartet. Bei beiden Starts jeweils sechs passende sichtbare QA-Namen für Google Drive / OneDrive und Dropbox / iCloud. Keine erneute Anmeldung, keine Wiederholen-Schaltfläche nötig. Windows selbst wurde nicht neu gestartet.
- Beispiel.txt (19 Byte) per Maus von links auf die freie rechte Fläche kopiert. Bei Wiederholung [Überspringen](../evidence/windows-732/konflikt.jpg) ausgewählt. Die Statusleiste meldete einen übersprungenen Eintrag. [Löschwahl](../evidence/windows-732/loeschen.jpg) und [Papierkorb](../evidence/windows-732/papierkorb.jpg) über die Orte-Leiste geprüft. Nach dem Verschieben blieb nur rechts eine Datei. Nach Wiederherstellung und Abbruch der [zusätzlichen Warnung](../evidence/windows-732/warnung.jpg) waren wieder beide Dateien vorhanden. Beide hatten durchgehend denselben geprüften Inhalt mit SHA-256 5f7ec634365926c705daf1e6052a073c8970ad96e94cca0140c034be38db19e9, soweit vorhanden.
- Offene Beobachtung zur Bedienung. Beim ersten Aufruf der Löschwahl nach dem Ziehen meldete Windows kurz „Keine Rückmeldung“. Die App erholte sich ohne Eingriff. Beim erneuten Aufruf mit Umschalt+Entf trat die Verzögerung nicht auf. Einzelne Mausklicks der Teststeuerung liefen ebenfalls in ein Zeitlimit. Ursache nicht eindeutig zugeordnet. Die Qt-Standardtasten der Warnung zeigen auf diesem Rechner Yes und No trotz deutschem Dialogtext.
- Das Testfenster wurde geschlossen. Die parallel bereits vorhandene rc13-Instanz lief unverändert weiter.
