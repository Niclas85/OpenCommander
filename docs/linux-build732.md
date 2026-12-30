# Linux-Abgleich mit macOS Build 732 am 30. Dezember 2026

## Vergleich und Paket

23 GitHub-Branchspitzen abgerufen. Tag `macos-v1.3-build732` und
`codex/macos-google-drive-trash` zeigten auf `1f67a233ce81b6c3648554d1a8522c346035999a`.
Die Linux-Arbeit setzt auf `codex/file13-wayland-move` bei `356af998` auf.
`codex/linux-desktop` bei `b70467e2` ist älter. Kein Plattformmerge.

| Referenz | Linux-Umsetzung |
| --- | --- |
| [Kopierdiagnose 724](https://github.com/Niclas85/OpenCommander/blob/1f67a233/docs/macos-copy-diagnostics-724.md) und [725](https://github.com/Niclas85/OpenCommander/blob/1f67a233/docs/macos-copy-rename-725.md) bei c6627c54 | Früher Kopierstart und Mehrfachumbenennen übernommen. Die Warteschlange berücksichtigt jetzt reservierte Namen, Sonderzeichen, abschliessende Punkte und Leerzeichen, Längenbudget und Kollisionen bei identischer Schreibweise nach Normalisierung. Die Zuordnung bleibt beim Fortsetzen stabil. |
| 730 bei 60d6b076 | Vorhandene 19 gezielte Prüfungen in [CLOUD_PROGRESS.md](../CLOUD_PROGRESS.md) wiederverwendet. Ziel ist das offene Fenster, mit Alt der gewählte Unterordner. Früher Start, exFAT-Wiederaufnahme und zusätzliche NTFS-Prüfung bleiben erhalten. |
| [Papierkorb 731 und 732](https://github.com/Niclas85/OpenCommander/blob/1f67a233/docs/macos-trash-731.md) | Löschauswahl, asynchrone Grösse, Präferenz je identifizierbarem Laufwerk, Umschalt+Entf mit Bestätigung. Orte → Papierkorb zeigt protokollierte Löschungen mit Pfad, Datum und Grösse. Mehrfachauswahl, Wiederherstellen, endgültiges Entfernen und bestätigtes Leeren der aufgelisteten Einträge. |
| Linux-spezifisch | [FreeDesktop-Papierkorb](https://specifications.freedesktop.org/trash/latest/) mit Rezeptdatei und Nutzdaten. Der Systemdialog ist separat erreichbar. Fremde Einträge werden nicht geleert. Nur bestätigte, nachweislich leere und bekannte Hilfsordner sind zur Bereinigung vorgesehen. Bei fehlender Ablage kein stiller Wechsel zu endgültigem Löschen. |
| Laufwerke und Cloud | Linux-Mountstatus und native Treiber statt Apple-Erweiterung. Meldungen für Laufwerksfehler ergänzt. Anbieteraktionen mit Identitätsprüfung bleiben getrennt. Ziele für OneDrive und iCloud im Browser angepasst. Keine Änderung am Schlüsselbund oder an bestehenden Konten. |

Lokales Standardpaket 0.3.25rc15, Linux x86_64, Benutzerinstallation
`~/.local/opt/opencommander/0.3.25rc15-486177bc09`. Der Menüeintrag verweist auf
diesen Ordner. Frühere Installation behalten. Keine APT- oder Snap-Veröffentlichung.

- Quellcommit im Paket `486177bc09b5c16192a082f8f35a27b9aaad5a6a`
- [GitHub-Code](https://github.com/Niclas85/OpenCommander/commit/10d67d01af1a153c2f11a39ea929f4b57fbf5be4) mit identischem Git-Baum nach erneutem Abruf
- Quellmanifest mit 118 Dateien und SHA-256 `49e9bfc569fda3ee50475211fb988d5e5e8728d7f842b2e0136ff35adf63e182`
- OpenCommander-linux-x86_64.tar.gz mit geprüfter SHA-256 `83307ded68c44a337ae2a5ca0b40c08c8fa363cdd293976a2a1ab2cdb5c041f3`

## Nachweise

39 bestandene Prüfungen, 0 verbleibende Fehler in diesen Prüfungen.
Die Zählung umfasst einzelne Tests und ausdrücklich ausgewiesene Szenarien.
Sie wird dem historischen Stand von 179 abgeschlossenen Hauptfällen und
12 Ausnahmen aus [191 Entscheidungen](linux-abnahmefaelle.csv) nicht addiert.
Die [300 Regressionszeilen](linux-mac-regressions-nachtest.csv) dienten dem Abgleich.

| Ebene | Anzahl | Beobachtung |
| --- | ---: | --- |
| pytest im isolierten Profil | 24 | 12 Prüfungen zu Papierkorb, Fehlern und Qt-Bedienung, 4 Namens- und Wiederaufnahmetests inklusive simulierter exFAT-, FAT32- und NTFS-Zuordnung, 8 zu simulierten Anbieteraktionen, Scrollen und Laufwerksfunktionen. Tests in linux/tests/test_linux_trash.py und test_ui.py. |
| NTFS3 und FAT32 auf gemounteten Testabbildern | 6 | Jeweils Pause und Fortsetzen nach Neuladen mit vorhandenem Ziel und sechs SHA-256-Vergleichen, Mehrfachumbenennung mit Rückgängig, Papierkorb mit Teilwiederherstellung und Entfernung. Privates XDG-Verzeichnis auf dem jeweiligen Abbild. |
| WebDAV über FUSE | 1 | Lokales HTTPS-Testziel, echter rclone-Mount. Wiederherstellung einer Datei über die konfigurierte Verbindung nach erneutem Laden, Kontrollobjekt unverändert. |
| Entpacktes Paket | 1 | Paketprüfung ohne Auditfehler. GUI-Kopie bis 100 %, Umbenennen, SHA-256, JPEG, Bildabruf, ZIP/TAR/7z, Laufwerksmenü, gespeicherte Kopierpause und Fortsetzung, Handbuch. WebP war kein Teil dieses Laufs. |
| Installierte App unter X11 mit Xvfb und Openbox | 7 | Die sieben unten aufgeführten Szenarien mit Maus und Tastatur in privaten Sitzungen und eigenen Dateien. |

1. Entf und Papierkorb bestätigt. Quelle verschwand, Daten und .trashinfo mit Löschdatum vorhanden.
2. Wiederherstellung über Orte. Inhalt bytegleich, beide Papierkorbdateien entfernt.
3. Umschalt+Entf bestätigt. Nur das markierte Objekt entfernt, kein Papierkorbeintrag, Kontrollinhalt unverändert.
4. Datei und befüllten Ordner zusammen verschoben. Zwei Belege und gespeicherte Laufwerkswahl nach regulärem Beenden vorhanden.
5. App mit demselben Testprofil neu gestartet. Beide Einträge gemeinsam zurückgeholt, Kinddatei und Kontrolle bytegleich, privater Papierkorb leer.
6. Strg und Mehrfachauswahl auf eine freie Fläche der Gegenseite gezogen. Beide Quellen und Kopien bytegleich, Zielkontrolle unverändert.
7. Aus Nautilus mit Strg auf eine belegte Dateizeile gezogen. Kopie im offenen Zielverzeichnis bytegleich, Quelle und bestehende Datei erhalten.

Im Paketbild bei 776 × 758 sind der aktive blaue Rahmen und die Markierung ACTIVE,
der Papierkorb ganz links, die Orte-Scrollleiste und die abgeschlossene
Übertragung sichtbar. Die Datumsspalte braucht bei dieser Breite horizontales Scrollen.

## Ursachen und Grenzen

Der erste Qt-Tastaturtest verlor nach dem modalen Dialog den Listenfokus.
Der Test stellt ihn jetzt explizit her. Der Nachtest und die installierte App
bestätigten die Aktion. Im isolierten Desktop wurde die Standardmanager-Frage
nur im Testprofil unterdrückt. Für Nautilus wurden die Fensterkoordinaten
des ausgewählten Symbols verwendet, da die gelieferten relativen Koordinaten
auf dem Desktop daneben lagen.

FUSE war im eingeschränkten Prozess nicht verfügbar. Der temporäre Mount
gelang in der Ubuntu-Benutzersitzung. Der direkte Dateisystemversuch ohne
Verbindungskontext erhielt EINVAL. Die App verwendet für die geprüfte
WebDAV-Datei den abgesicherten HTTPS-MOVE. Ein generischer Restore ohne
Verbindungskontext bleibt damit unbelegt.

Zwei blockierte Live-Prüfungen für diesen Paketstand sind getrennt erfasst.

- Kein gemountetes exFAT-Testvolume vorhanden. Der simulierte Test ersetzt keinen echten exFAT-Lauf.
- Kein dedizierter physischer Datenträger mit tatsächlich fehlerhaftem NTFS für eine Diagnose unter Schreibschutz. Keine absichtliche Beschädigung oder Reparatur vorhandener Medien.

Nicht erneut ausgeführt wurden Live-Anmeldungen, Auswerfen produktiver Medien,
Wayland und SMB am realen NAS. Vorhandene [Linux-Belege](linux-nachweise-2026-12-28/)
zu Google Drive, OneDrive, Dropbox, pCloud und iCloud gelten für die dort
genannten Stände. Die Anbieterprüfungen dieser Runde waren simuliert.
Das Standardpaket enthält keine eingebetteten Herausgeber-Clients für Google,
OneDrive oder Dropbox. Der ausstehende Google-OAuth-Test bleibt separat.
Keine Änderungen an macOS oder Windows, keine Löschung vorhandener Wiederherstellungsdaten.
