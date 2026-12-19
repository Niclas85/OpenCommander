# Windows-Abgleich mit macOS Build 723

Windows-Kandidat **v197 x64 / 0.3.25rc13**, Code-Commit **1572418d07473fe20c872d8ceb1be2c5f8d71ab7**, Branch `codex/windows-macos-723`. Die reguläre Windows-Verknüpfung startet v194. Der Nachtest lief mit der neu entpackten v197-EXE auf demselben physischen Rechner in separaten Profilen. Das vorhandene Benutzerprofil, die bisherigen Teststände und die Änderungen im `codex/linux-desktop`-Worktree wurden erhalten. Der Kandidat hat keine Authenticode-Signatur.

- Windows-Paket SHA-256 `2262d08156868004b1f3e488c0b32247b9bb93abee2e546bdf8f45585fe32798`. Alle 783 ZIP-Einträge wurden nach dem Entpacken geprüft.
- OpenCommander.exe SHA-256 `2cdd1d6cf9b1ec0f545889531ceae8d0271f8100bc78898747290daaad28f69e`. Die Paketprüfung für den Google-Herausgeber-Client und die gebündelten Windows-, WPD- und Medienhelfer bestand.
- Referenz ist das Mac-Tag `macos-v1.3-build723` auf `b69d3b72631de68053bd55ed62495bfd3c6484e5`. Die Bildreferenz auf `780b6e6` stammt aus älteren Mac-Builds. [Mac-Release-Notiz](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build723/docs/releases/macos-ntfs-2026-12-17.md) · [Cloud-Status](https://github.com/Niclas85/OpenCommander/blob/macos-v1.3-build723/ios/CLOUD-STORAGE-STATUS.md)

## P0 Anbieter-Papierkorb

Jeder Lauf nutzte kleine, eindeutige Testobjekte unter einem vorhandenen QA-Pfad. Die Windows-EXE zeigte «In den Papierkorb legen». Nach dem Löschen waren nur die Kontroll-Dateien gelistet. Nach dem Neustart waren die gelöschten Objekte weiterhin weg. Die Historie enthielt Zeitstempel und einen separaten Eintrag je vom Anbieter bestätigtem Objekt. Es entstand kein lokaler Wiederherstellungsordner. Die live gesendeten Requests wurden bei diesen kurzen Läufen nicht vollständig mitgeschnitten. «Kein lokaler Download» ist durch den Anbieterpfad und die unveränderte lokale Ansicht belegt. Der Verzicht auf einen Inhaltsabruf ist separat durch die vorhandenen kontrollierten Nachweise abgedeckt.

| Direkter Online-Ort | Native Löschung und Historie | Anbieterbrowser | Inhalt und Kontroll-Datei |
| --- | --- | --- | --- |
| Google Drive | Datei und befüllter Ordner, 2 Einträge | Beide im Papierkorb gesehen und wiederhergestellt | Ordnerstruktur und alle SHA-256-Werte korrekt |
| Dropbox | Datei und befüllter Ordner, 2 Einträge | Beide im Papierkorb gesehen. Dropbox meldete Wiederherstellung von Datei, Ordner und Kinddatei | Ordnerstruktur und alle SHA-256-Werte korrekt |
| OneDrive | Datei und befüllter Ordner, danach fünf Ordner in einer gemeinsamen Auswahl, 7 Einträge | Alle sieben im Papierkorb gesehen und wiederhergestellt | Alle Ordnerstrukturen und SHA-256-Werte korrekt |
| pCloud EU | Datei und befüllter Ordner, 2 Einträge | Beide im Papierkorb gesehen, «Restored 2/2 item(s)» | Ordnerstruktur und alle SHA-256-Werte korrekt |
| iCloud Drive | Ordner per Werkzeugleiste und Datei per Delete, 2 Einträge. Nach Neustart blieb die Kontroll-Datei sichtbar | Beide iCloud.com-Tabs zeigten «Anmelden». Browserpapierkorb und Wiederherstellung sind offen | Der separate Inhaltsabruf der Kontroll-Datei scheiterte. Für die QA-Dateien fehlen die Prüfsummen nach Wiederherstellung |

Das Google-Drive-Kontextmenü öffnete denselben Anbieter-Dialog. Abbrechen liess die Datei in der Liste und erzeugte keinen Historieneintrag. Die Testobjekte blieben für die Nachprüfung in ihren separaten QA-Ordnern. [Native Einzelbelege](../evidence/windows-goal-local/windows-v197-macos-723-native-retests.json)

## Drei korrigierte Abweichungen

1. **Windows-Sync-Erkennung.** Die Löschentscheidung berücksichtigt die Cloud-Files-Registrierung und Cloud-Platzhalter, auch unter benutzerdefinierten Pfaden. Eine Registrierung allein liefert keinen Nachweis über Anbieter, Konto und die fertigen Uploads aller Nachfahren. In diesem Fall verweist die App auf den direkten Online-Ort oder die Anbieterwebsite. Der kontrollierte Test bestätigte, dass ein Ordner mit einer noch nicht hochgeladenen Kinddatei intakt blieb und keine Historie entstand. Auf dem Rechner wurde ein tatsächlich registrierter OneDrive-Sync-Pfad lesend erkannt. Ein sicherer Live-Löschpfad für bestätigte Windows-Sync-Konten und der Live-Nachweis mit Online-Platzhaltern bleiben offen. [Windows Cloud Files API](https://learn.microsoft.com/en-us/windows/win32/api/cfapi/nf-cfapi-cfgetsyncrootinfobypath)
2. **Google-Drive-Erneuerung.** Ein zweites HTTP 401 nach erzwungener Erneuerung zeigt einen vorübergehenden Fehler. Ein erneuerter Access-Token bleibt gespeichert, auch wenn der Anbieter keinen neuen Refresh-Token mitliefert. Der bekannte Refresh-Token und die Kontobindung bleiben erhalten. Ein vom Token-Endpunkt bestätigtes `invalid_grant` führt weiterhin zur Neuanmeldung. Dieser Nachtest nutzte kontrollierte Antworten. Die entpackte EXE öffnete Google Drive und OneDrive je zweimal live mit bestehenden Autorisierungen ohne Browserdialog und las die bekannte Testdatei bytegleich. Echte erzwungene Erneuerung und echter Widerruf in v197 stehen aus. Die OAuth-Konfiguration liegt weiterhin im ACL-geschützten Benutzerprofil. Die vollständige Migration der Anmeldedaten in Windows Credential Manager steht aus.
3. **WebDAV-Adresse.** Am vorhandenen Profil erkennt OpenCommander gleichwertige HTTPS-Sammlungsadressen mit oder ohne letzten Schrägstrich oder Standardport. Eine doppelte Verbindung für denselben Benutzer wird vor einem Netzwerkaufruf abgewiesen. Anderer Benutzer, Port oder Verzeichnispfad bleiben unterscheidbar. Die gespeicherte Anfrage-URL bleibt erhalten. Der Nachtest war kontrolliert.

## Übertragungen in der entpackten EXE

- **Gemeinsames Limit.** Vier Kopien über einen separaten lokalen WebDAV-Testserver und eine NTFS-Kopie zeigten die Zustände 1/1, 4/4, 4/2, 2/2 und 0/2. Beim Senken auf zwei liefen die begonnenen Aufträge weiter. Ein NTFS-Auftrag lief gleichzeitig mit einem WebDAV-Auftrag. Alle fünf Kopien und die unabhängige Kontroll-Datei stimmten per SHA-256. Limit 2 blieb nach Neustart erhalten.
- **Aufräumen, Fortsetzen und Rückgängig.** 51 kleine NTFS-Kopien belegten zwei Seiten. Nach dem Entfernen der abgeschlossenen Einträge war die Seitennavigation ausgeblendet. Ein alter pausierter Auftrag blieb nach dem Neustart der App erhalten. Fortsetzen lieferte dieselbe SHA-256 wie die Quelle. Rückgängig entfernte nur das Ziel dieses Auftrags. Alle 51 übrigen Kopien blieben bytegleich erhalten. [Transferbelege](../evidence/windows-goal-local/windows-v197-macos-723-native-retests.json)

## Oberfläche und Inventar

Die 20 v197-Fenster- und Dialogaufnahmen zeigen Hauptfenster, Suche und Trefferpfad, Orte, Verbindungen, iCloud, Übertragungen, Historie und Hilfe. Geprüft wurden Deutsch und Englisch, Hell/Dunkel und kompaktes Fenster mit prozessbezogener Qt-Skalierung 100, 150 und ergänzend 200 Prozent. Windows verwendet native Icons, eigene getrennte Qt-Dialoge und die Windows-Tastaturkürzel. Der bestehende Toolbar- und Zweifensteraufbau wurde mit den Windows-Aufnahmen gegen die Mac-Referenz verglichen. Die Bilddateien bleiben lokal, da im App-Fenster Pfade sichtbar sind. Der Nachweis enthält ihre SHA-256-Werte.

Die historische Abnahme mit 158 Fällen bleibt erhalten. Das 300er-Regressionsinventar behält alle individuellen Ergebnisse und Belege aus den dort genannten Builds. Der separate Nachtest kennzeichnet aktuelle Varianten und berichtet fehlende Nachweise. Frühere Windows-Belege bleiben beim ursprünglichen Build. Ein neuer vollständiger Durchlauf für Explorer-Drag-and-drop, SMB/NAS, SFTP, NTFS/exFAT und USB/MTP ist für v197 offen. Es wurde kein langer SAFE-06-Lauf gestartet.

[Varianten und Status](windows-macos-723-nachtest.csv) · [158-Fall-Matrix](windows-acceptance-cases.csv) · [300 Regressionseinträge](windows-mac-regressions-nachtest.csv) · [139 gezielte automatisierte Nachtests](../evidence/windows-goal-local/windows-v197-macos-723-targeted.xml)


Der aktuelle Nachtest erfasst 17 Varianten mit 12 bestanden, 0 fehlgeschlagen, 2 blockiert, 3 offen und 0 nicht zutreffend. Davon getrennt liefen 139 gezielte automatisierte Tests erfolgreich. Ein zusätzlicher breiter Windows-Quelltestsatz zeigte Fehler und lieferte bis zum Berichtsschluss kein abschliessendes Ergebnis.
