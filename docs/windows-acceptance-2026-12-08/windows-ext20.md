# Windows 0.3.25rc20 – Linux-Laufwerke

Unter **Verbindungen → Linux-Laufwerke · ext2, ext3, ext4** eine vertraute WSL-Distribution auswählen und **Laufwerke suchen** anklicken. Die Suche startet die Distribution bei Bedarf. Ein eingebundenes Dateisystem auswählen und mit **Öffnen** in den aktiven Dateibereich wechseln. Der Dialog zeigt den Mount-Modus. Für Schreibzugriff benötigt der Linux-Benutzer zusätzlich passende Rechte im Zielordner.

OpenCommander liest die Mount-Tabelle im Hintergrund und überprüft vor dem Öffnen erneut Mount-ID, Gerät, Einhängepunkt und Modus. Die Dateioperationen laufen über `\\wsl.localhost`. Der Schalter startet keine Partitionierung, Reparatur oder Treiberinstallation. Bei langsamem WSL-Start kann die Abfrage nach 15 Sekunden abbrechen. Dann die Suche erneut starten.

## Grenzen

Die Funktion setzt ein bereits in WSL eingebundenes Dateisystem voraus. Für separat angeschlossene physische Datenträger gelten die [WSL-Voraussetzungen von Microsoft](https://learn.microsoft.com/en-us/windows/wsl/wsl2-mount-disk). Das Einbinden erfordert Administratorrechte und beansprucht das ganze Laufwerk. Die Windows-Systemplatte ist ausgeschlossen. USB-Sticks sind über wsl --mount nicht direkt unterstützt. Bereits von einem Windows-Treiber bereitgestellte Laufwerksbuchstaben lassen sich wie gewohnt öffnen.

## Prüfungen am 1. Januar 2027

- [Paketprüfung](../evidence/windows-ext20/package.json) mit ZIP-CRC, 790 Dateien und Bytecode-Abgleich von zwölf Modulen. [EXE-Selbsttest](../evidence/windows-ext20/smoke.json) bestanden.
- Die EXE zeigte den [Eintrag unter Verbindungen](../evidence/windows-ext20/connections.png) und die [Testdatei im ext4-Bereich](../evidence/windows-ext20/ext4.png). Das Prüfskript nutzte die Dateioperationen aus dem Quellstand für Kopieren und Umbenennen. Linux sha256sum und Windows-Rücklesen bestätigten die 11 Bytes. Die EXE wurde für diesen Screenshot direkt mit dem Zielpfad gestartet.
- [Einzeltests und Nachläufe](../evidence/windows-ext20/tests.csv). ext2 und ext3 wurden mit synthetischen Mount-Tabellen geprüft. Keine physische Linux-Partition wurde eingebunden. Native Qt-Läufe protokollierten auch COM-Diagnosen und einzelne Zeitüberschreitungen, darunter ein Fenstergrössentest, der im Nachlauf bestand.
- Über alle Läufe bestanden 27 unterschiedliche Fälle jeweils beim letzten Versuch. Identische Tests über den Windows-Wrapper und den direkten Import zählen einmal. Im letzten gezielten Lauf ext20h bestanden 17 von 17. Der frühere Test-Dummy für die Laufwerkssuche blockierte auch das echte Verzeichnislesen mit dem Argument cancel. Im Live-Test wurde er entfernt. Ein Suchlauf fand beim Start keine beschreibbare ext4-Wurzel, der Nachlauf war erfolgreich.
- Der native Qt-Test aus dem Quellstand öffnete über den neuen Dialog die ext4-Wurzel von OpenCommander-Ubuntu-24.04. Im eigenen temporären Verzeichnis unter /var/tmp prüfte er die Liste und kopierte Grüße.txt über die Kopieraktion. SHA-256 unter Windows und Linux war 819dbcfd81b6e08ed7c14feedbe11001e3a3483ef13b3f0c918946594ed9dd65. Anschliessend erfolgten Umbenennen und Rückkopieren mit der Datei-Engine sowie Bytevergleich. Für den Live-Test OPENCOMMANDER_TEST_WSL_DISTRO auf den Namen einer eigenen WSL2-Testdistribution setzen und windows/tests/test_windows_ext.py mit pytest starten.
