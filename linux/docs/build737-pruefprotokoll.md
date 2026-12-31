# Linux-Abnahme zu macOS 1.3 Build 737

Referenz: `macos-v1.3-build737` (`a8bbaa6d`). Linux-Ausgangsstand:
`0a667596` aus `codex/file13-wayland-move`. Verglichen wurde auch
`codex/windows-732` (`05a15168`). Der Qt-Code dient Linux und Windows
gemeinsam. Dieses Protokoll belegt die Linux-Prüfungen.

## Bestanden

| Prüfung | Befund |
| --- | --- |
| DrawCompare | 48 pytest-Fälle. Die 46 Mac-Prüfungen sind als Qt-Fälle nachgebildet, davon 17 komplexe DXF-Fälle. Hinzu kommen der PDF-Bericht und die 16-MiB-Grenze. Für SPLINE und HATCH tragen die Testdateien die regulären DXF-Subclass-Marker. |
| Linux-Paket und Oberfläche | Das amd64-Archiv aus `74fdb0b5` bestand Paketprüfung und Smoke-Test entpackt mit X11 (`xcb`). Dasselbe Programm bestand den Smoke-Test unter Wayland. Der Menüablauf prüft SVG, DXF, Ansichtswechsel, Zoomen, Sprung zum Änderungsbereich und das Öffnen des exportierten PDF. JPEG, Archivformate, Kopieraktion, Handbuch und Wiederaufnahme wurden im gleichen Paketlauf geprüft. |
| Video | Das Paket dekodierte ein künstliches H.264-MP4 mit 36.207.825 Bytes. Die Miniatur entstand, der Mausklick sprang zur Mitte und der Film spielte bis 6000 ms. Qt-Tests prüften ausserdem Ziehen auf der Zeitleiste und die Sperre für bekannte Online-Platzhalter. |
| pCloud-Neustart | Ein frisches Qt-Fenster nutzte ein gespeichertes Testprofil und öffnete den vorgegebenen Unterordner über einen simulierten Mount und eine synthetische Dateiliste. Der alte Auftragsfehler blieb auf der blockierten Übertragungskarte. |
| SMB/GVfs in OpenCommander | Drei Kopieraufträge über die sichtbare Qt-Oberfläche, einschliesslich „Beide behalten“ und Rückkopie. Isolation über SMB2 auf Loopback mit eigener Testfreigabe. Quelle, Serverdatei, unabhängiger Abruf mit `smbclient` und GUI-Rückkopie waren je 39 Bytes und hatten SHA-256 `11868a9a04def8bfb5f4482f4f3fe474222135a9f532cba3b44bad47741d38aa`. |
| SMB-Zeitstempel | Die Quelle und die Rückkopie meldeten mtime `1738555506123456789` ns. Der Server meldete `1798738328000000000` ns. OpenCommander stellte die Präzision aus dem lokalen Journal wieder her. Geänderte Inhalte, ein neuer Zeitstempel und ein Ersatzobjekt wurden in separaten Prüfungen von der Wiederherstellung ausgeschlossen. Das Journal hatte Dateimodus `0600`. |
| SMB-Konflikt und Eigentum | Eine direkte No-Replace-Umbenennung auf der Testfreigabe lieferte bei belegtem Ziel `EEXIST` und funktionierte bei freiem Ziel. Die bestehende Datei blieb erhalten. Ein simulierter ersetzter Zwischenordner wurde bei Wiederaufnahme abgewiesen. |
| SMB-Schreibschutz und Wiederaufnahme | Der Server verweigerte das Schreiben ins geschützte Testverzeichnis. Eine Kopie wurde nach 1.048.576 Bytes pausiert. Ein neuer Transfer-Engine-Prozesszustand setzte ab genau diesem Zwischenstand fort. Die fertig kopierten 3.145.728 Bytes hatten SHA-256 `e9554bbe98f317f56d51f87e6f9a7e5edcfcaae4ba0dfa476ba127ad09b471e0`. |

Linux/ext4 kann die native Erstellungszeit nicht wie einen Änderungszeitstempel
setzen. Die SMB-Rückkopie belegt präzise mtime. Auf SMB verbleiben synthetische
Berechtigungen und das DOS-Archivbit beim Zielserver.

## Fehlgeschlagen

Der breite gezielte Lauf zählte 430 bestandene und fünf fehlgeschlagene Fälle.
Zwei der fünf Fälle sind unten als umgebungsbedingt blockiert ausgewiesen.

- `test_resume_and_discard_protect_replacement_ntfs_volume` schlägt auch
  auf `0a667596` fehl. Nach einer zuvor gespeicherten Abbruchanforderung
  wird beim Wiederanschluss abgebrochen. Der Test erwartet Fortsetzung.
- `test_cloud_list_direct_metadata_and_cancellation` schlägt auch auf
  `0a667596` fehl. Eine Verbindungsprüfung greift vor der erwarteten
  Einstufung der simulierten Providerantwort.
- Der Handbuchdrucktest verwendete einen veralteten Test-Stub ohne
  Sprachargument. Der korrigierte Test ist im Nachlauf bestanden.

## Blockiert oder offen

- Zwei rclone-Integrationstests (`test_rclone_mount_transfer_trash_and_recovery`
  und `test_rclone_cache_off_partial_resume`) konnten in dieser Sitzung
  keinen neuen FUSE-Mount erstellen. Der echte SMB-Test benutzte die
  bereits laufende GVfs-Instanz des Desktops und eine separat gemountete
  Loopback-Testfreigabe.
- CIFS-Kernelmount, physisches NAS, SMB-Server ohne No-Replace-Unterstützung
  und ein harter Netzabbruch waren nicht Teil des bestandenen Live-Laufs.
  Auf Backends ohne atomaren No-Replace-Aufruf bleibt der bisherige
  prüfende Rename-Fallback ohne Schutz gegen gleichzeitige fremde Clients.
- pCloud wurde mit Testdaten simuliert. Ein echter Konto-Login und ein
  frischer Provider-FUSE-Mount wurden nicht abgenommen.
- Paketprüfung unter amd64. ARM64, Windows, der Store sowie weitere
  Sprachübersetzungen der neuen Dialogtexte waren nicht Teil dieser Abnahme.

## Wiederholen

```sh
python -m pytest linux/tests/test_drawing_compare.py linux/tests/test_media.py
python -m pytest linux/tests/test_resumable_copy.py -k 'smb'
python -m pytest linux/tests/test_ui.py -k 'pcloud_saved_tab_reopens'
OPENCOMMANDER_SMOKE_QPA_PLATFORM=xcb sh linux/build.sh
```

Für SMB eine neue Loopback-Freigabe mit Testdaten einbinden. Je eine Datei
über F5 hin und zurück kopieren, bei einem Namenskonflikt „Beide behalten“
wählen und die Serverdatei zusätzlich mit `smbclient` abrufen. SHA-256 und
mtime von Quelle und Rückkopie vergleichen. Schreibschutz in einem eigens
angelegten Test-Unterordner prüfen. Für die Wiederaufnahme einen grösseren
Auftrag nach dem ersten Block pausieren und mit demselben Testprofil
fortsetzen. In der Übertragungsliste müssen die bereits geschriebenen
Bytes angerechnet werden.
