# Windows Cloud-Verbindungen und WinFsp – Abnahme am 27. Dezember 2026

Getestet auf dem physischen Windows-11-x64-Rechner, Build 26200. Windows-Kandidat **0.3.25rc14**. Die lokal installierte Microsoft-Store-Version **0.3.197.0 / 0.3.25rc13** blieb aktiv. Ausgangsbasis war der geprüfte Windows-Stand `188fd1f7`. Der genannte Vorbereitungsbranch war beim Abgleich auf GitHub nicht vorhanden.

## Ergebnisse

| Prüfung | Ergebnis | Nachweis |
| --- | --- | --- |
| Eigenschaften per Rechtsklick | Bestanden im finalen Paket | pCloud lieferte nach App-Neustart Kontoname, Anbieter, Gesamt-, belegten und freien Speicher sowie Verbindungsstatus. Der Beleg enthält Präsenzprüfungen ohne persönliche Werte. |
| Direktliste ohne Laufwerk | Bestanden im finalen Paket | Nach Beenden und Neustart erschienen die drei eigenen pCloud-QA-Einträge in «Browse without a drive». Der zugehörige WinFsp-Mountpfad war weiterhin unbenutzt. |
| Eingebundener Cloud-Ort | Bestanden im finalen Paket | Derselbe pCloud-Ordner erschien über den real installierten WinFsp-Treiber. Kein Einrichtungsdialog. Die QA-Laufwerkseinbindung wurde anschliessend getrennt. |
| Neue Verbindung und gespeicherte Konten | Bestanden im finalen Paket | Der Anmeldebereich war im Vordergrund. «Manage saved accounts» öffnete den separaten Dialog mit «Sign in again», «Repair connection» und «Disconnect». Zwei synthetische Dropbox-Profile und der pCloud-Ort waren nach einem App-Neustart wieder vorhanden. |
| Speicherwerte aller Anbieter und abgelaufene Sitzungen | Bestanden im kontrollierten Nachtest | Geprüft wurden die fünf Providerpfade, Nullwerte, fehlende Felder, Kontoabfragen, Fehler ohne Profilverlust und OAuth-Erneuerung vor dem Mount. Für iCloud liefert das eingesetzte Backend keine Kontospeicherquote. Die Oberfläche zeigt «Nicht verfügbar». |
| Fehlendes und alternativ registriertes WinFsp | Bestanden im kontrollierten Nachtest | 32-Bit-Registry, 64-Bit-Registry und der Standardpfad wurden simuliert. Einrichtungsdialog, erneute Prüfung und Direktliste wurden geprüft. Auf dem realen Rechner war WinFsp installiert. |
| Google-App-Freigabe | Extern blockiert | Das Überprüfungscenter zeigte fünf abgeschlossene Schritte und bei «Funktionen der App» einen Fehler. Google beanstandet das Demovideo. Der im Store-Paket enthaltene Desktop-Client ist dem OpenCommander-Projekt zugeordnet. Details und Drehfolge stehen in der [Google-Prüfdokumentation](../../windows/GOOGLE-VERIFICATION.md). |
| Saubere Store-Installation des Kandidaten | Offen | Das MSIX für 0.3.198.0 wurde gebaut und inhaltlich geprüft. Eine von Microsoft signierte Store-Ausgabe dieses Kandidaten liegt erst nach der Freigabe und Store-Verarbeitung vor. |
| Weitere Live-Anmeldungen und Windows-Neustart | Offen | Der Paketlauf nutzte die bestehende pCloud-QA-Sitzung. Neue echte Autorisierungen für Google Drive, OneDrive, Dropbox und iCloud sowie zwei tatsächlich verschiedene Konten desselben Anbieters wurden in diesem Lauf nicht geprüft. Das Fortbestehen der pCloud-Sitzung wurde nach einem App-Neustart geprüft. Der Rechner wurde nicht neu gestartet. |

Die gezielte Windows-Regression meldete **222 bestanden, 0 fehlgeschlagen**. Der anschliessende UI-Nachtest meldete **30 bestanden, 0 fehlgeschlagen**. Beide Läufe enthalten dieselben neuen UI-Tests. Der Paketstarttest bestätigte die Windows-Oberfläche, Dateioperationen und HTTPS. Die Texte wurden für beide Desktopsprachen aktualisiert. Die englische Oberfläche wurde am Paket geprüft, der deutsche Ablauf zusätzlich im Qt-Nachtest.

## Pakete und Abgrenzung

- Portable x64 **SHA-256** `357cf4909d3772f17bc17232b4ee6361b6b043bb3294a39d9bebf21a751f77f2`
- EXE **SHA-256** `13e48015a74a77679062ff5c0890164ecbeacac654557a0748a6e61b34fb8c3e`
- Unsignierter Store-Entwurf x64 **SHA-256** `86923a305d2c091d6028746505a35e708c290d09a0ce067a832350432b594549`. Alle 788 Dateien der AppX-Blockliste und die Identität der enthaltenen EXE wurden geprüft.

OpenCommander hat beim Direktzugriff weder Dateien heruntergeladen noch rekursiv aufgelistet. Für Eigenschaften wurden Kontometadaten abgefragt. Die im Paket sichtbaren drei Dateien und Ordner stammten ausschliesslich aus dem vorhandenen QA-Ordner. Temporäre Testanmeldedaten wurden entfernt. Die normale Store-Instanz und ihre Profile wurden nicht verändert.

[rclone-Kontoquote](https://rclone.org/commands/rclone_about/) · [Offizieller WinFsp-Download](https://winfsp.dev/rel/) · [Microsoft zum Verpacken von Desktop-Apps](https://learn.microsoft.com/windows/msix/desktop/desktop-to-uwp-prepare)

[Maschinenlesbarer Nachweis](../evidence/windows-goal-local/windows-cloud-connection-ux-2026-12-27.json)
