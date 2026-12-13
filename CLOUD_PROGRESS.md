# OpenCommander Linux – Cloud-Fortschritt

Stand 13. Dezember 2026. Arbeitsbranch `codex/linux-macos-parity`. Veröffentlichter Ausgangscommit `4b57f23ce3c2e7bfd4b28ab968368ceea682ac08`. Der letzte lokal paketierte Quellstand ist `61df823427ec63fc92c9a438c3803bab9a10869e`. Das Debian-x86_64-Paket hat die SHA-256 `b78fe4bd8dff03682b9da47257a18de7e83f84c258ae7315821f40bcac5f772c`.

## Register

| Register | Gesamt | Bestanden oder nachgestellt ohne Fehler | Fehlgeschlagen | Offen | Blockiert |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux-Abnahme | 191 | 29 | 3 | 101 | 58 |
| Mac-Regressionsbefunde unter Linux | 300 | 3 | 0 | 173 | 124 |

Die Zahlen enthalten bestätigte frühere Ergebnisse. Für jeden Fall steht der tatsächlich geprüfte Build im [Abnahmeregister](docs/linux-abnahmefaelle.csv). Die [Regressionsliste](docs/linux-mac-regressions-nachtest.csv) übernimmt eine Blockade nur, wenn alle zugeordneten Linux-Fälle blockiert sind. Teilnachweise lassen die volle Abnahme offen.

## Wiederanlauf und Korrekturen

- Die wiederhergestellte Debian-13-Umgebung hat Python 3.12.14, Qt/PySide6 6.11.2, rclone 1.75.2 und den separaten AT-SPI-Treiber geladen. Paket-Neubau und Start unter X11 mit realer GUI-Kopie liefen erfolgreich.
- **SERVER-01**. In `238871e` wurde der relative Import bei direktem Start des GIO-Helfers korrigiert. 144 verwandte Tests bestanden. Der reproduzierte Fehler und der anschliessende freie und belegte Zielpfad sind als JSON belegt. Der native F5-Transfer benötigt in dieser Umgebung FUSE.
- **Medien und Instanzweiterleitung**. In `61df823` wurden Linux-Instanz-Sockets vom tiefen temporären Verzeichnis entkoppelt. Sieben Desktop-Quelltests bestanden. MEDIA-03, MEDIA-08 und MEDIA-11 bestanden im lokalen X11-Paketlauf. Die Cloud-Varianten bleiben offen. START-05 bestand am selben Paket nach.
- **Offene X11-Auffälligkeiten**. PLACE-07 hatte im Cloud-Treiber wechselnde Fehler beim Ziehbild- und Escape-Nachweis. NAV-02 erreichte nach einer lokalen Treiberdiagnose die dritte Ebene, der Nachweis der horizontalen Scrollleiste blieb offen. ARCH-09 schlug im Cloud-Treiber am Baumziel für ZIP und TAR fehl. Bei FILE-13 bestanden die lokalen Thunar-Transfers und das Scrollen am Rand, der Baum-Hover blieb offen. Ristretto kann im Cloud-Treiber den systemweit registrierten Tumbler-Dienst nicht starten.
- **Automatisierte Regression**. Vollständige Läufe wurden gestartet. Der erste Lauf erbte `LC_ALL=C.UTF-8`, was die in `conftest.py` vorgesehene deutsche Locale überschreibt. Der Wiederholungslauf entfernt nur diese beiden geerbten Locale-Overrides. Zahlen folgen aus dem JUnit-Bericht.

## Belege und CI

Die Cloud-Belege liegen in diesem Auftrag unter `/workspace/shared/downloads/opencommander-abnahme-2026-12-13`. Enthalten sind SHA256SUMS, Smoke-JSON, App-Screenshots, Desktop-Berichte und Pytest-Logs. Der [vorhandene Ubuntu-Job am Ausgangscommit](https://github.com/Niclas85/OpenCommander/actions/runs/49121247739/job/151102832809) meldet den Paketbuild, Pytest und das separate Zielvolume als erfolgreich. SFTP, Orte-Drag und Installation enthielten Fehler. Für die beiden neuen Korrekturen steht der ergänzende Ubuntu-Lauf noch aus.

## Nächster Arbeitsschritt

Den Ubuntu-Lauf am Arbeitsbranch für SERVER-01 und die privilegierten Dateisystemfälle auswerten. Parallel die X11-Abweichungen bei NAV-02, PLACE-07 sowie ARCH-09 anhand der gespeicherten Anwendungsfenster und Treiberprotokolle eingrenzen. Danach die unabhängigen offenen P0-Fälle zu Namenskonflikten, Warteschlange, Pause und Wiederaufnahme am entpackten Paket prüfen. Dedizierte Testkonten und physische Geräte bleiben Voraussetzung für die ausdrücklich blockierten Fälle.
