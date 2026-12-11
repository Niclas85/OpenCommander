# Mac-Bildreferenz für OpenCommander unter Windows

Die PNGs stammen aus früheren macOS-Abnahmen. Die Bilder zeigen ausschliesslich OpenCommander-Fenster und -Dialoge. Sie lassen sich unter Windows direkt öffnen. Für den Funktionsabgleich gilt der dokumentierte Stand von macOS Build 708. Neue Aufnahmen aus Build 708 stehen noch aus.

[Windows-Ziel zum Kopieren](Windows-Codex-Ziel.txt) · [Windows-Abnahme und Funktionsabgleich mit Build 708](../opencommander-windows-codex-uebergabe-2026-12-08.md#funktionsabgleich-mit-macos-build-708)

| Mac-Aufnahme | Was unter Windows zu vergleichen ist |
| --- | --- |
| [Hauptfenster in Hell, Build 542](01-hauptfenster-hell-build542.png) | Farbgruppen der Werkzeugleiste, Orte-Leiste, zweiteiliges Fenster, aktiver Rahmen, Tabs, Pfad und Navigation, Baum, Namensfilter, Sortierspalten, Scrollleisten. |
| [Suche im hellen Fenster, QA-Aufnahme](02-suche-im-hellen-fenster.png) | Eigener Suchbutton, Dialog über dem Zweifensterlayout und Eingabefelder im Kontext des aktiven Ordners. |
| [Suche im dunklen Fenster, QA-Aufnahme](03-suche-im-dunklen-fenster.png) | Kontrast im Dialog und abgedunkelter Hintergrund. |
| [Suchdialog in Dunkel, Detailaufnahme](04-suche-dunkel-detail.png) | Suchpfad, Dateinamenmuster und standardmässig abgewählte Gross-/Kleinschreibung. Die Windows-Suche soll im aktiven Pfad starten, den Pfad ändern lassen und Treffer samt Pfad anzeigen. |
| [iCloud-Verbindungsdialog, Build 656](05-icloud-verbindungsdialog-build656.png) | Aufbau eines Verbindungsdialogs im App-Fenster mit klarem Abbruch und nächstem Schritt. Das Verhalten der Anmeldung anhand der Windows-Prüfunterlagen prüfen. |

## Ergänzende Prüfpunkte zu Build 708

- **Orte und Verbindungen** – Orte sind direkt anwählbare Ziele aus dem Hauptfenster. In Verbindungen sind neue und bestehende Anbindungen sowie Status und nötige Neuanmeldung auffindbar. Die Scrollleiste erhält eine eigene Spur ausserhalb der Icons. Prüfe das mit vielen Orten und bei kleinem Fenster.
- **Übertragungen** – Das Bedienfeld bleibt im Hauptfenster. Kopfzeile mit aktueller Auslastung und Werten 1–4, Statusfilter und Auftragskarten mit Fortschritt, Fehlern und verfügbaren Aktionen. Nach «Alle abgeschlossenen entfernen» werden Anzahl und Seitennavigation sofort neu berechnet. Prüfe Wertewechsel und Persistenz im neuen Windows-Build.
- **Historie** – Aktion, Ergebnis und Uhrzeit sind ablesbar. «Rückgängig» ist bei rückgängig machbaren Aktionen direkt erreichbar. Der Anbieter-Papierkorb hat einen eigenen Verlaufseintrag mit verständlichem Wiederherstellungsweg. Übersetzungen und lange Meldungen auch in schmalen Fenstern prüfen.

Für diese Zustände sowie für das Hauptfenster ohne Dialog in Dunkel fehlen aktuelle Bildbelege aus Build 708. Die älteren Aufnahmen dienen bis dahin als Layoutreferenz. Für die sichtbare Windows-Abnahme je Ansicht einen eigenen Screenshot erstellen und Abweichungen begründen. Verwende kurze Testabläufe und kleine Testdateien, und führe bereits laufende Testziele regulär weiter.
