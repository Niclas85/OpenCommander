# macOS 724 – Kopieren auf externe Datenträger

## Schreibgeschütztes NTFS

In Build 723 konnte der automatische Wechsel von Apples schreibgeschütztem NTFS auf OpenCommander NTFS bei USB-Datenträgern mit MBR ausbleiben. Auf der beobachteten Partition meldete macOS `Windows_NTFS` ohne `DiskUUID`. Der frühere Filter verlangte eine GPT-UUID und `Microsoft Basic Data`. Die Abschlussprüfung akzeptierte zudem nur `openntfs`, obwohl die Erweiterung auch `openntfs2` verwendet.

Die App und der Hilfsdienst bestimmen für MBR eine Kennung aus Startsitzung, IOMedia-Identität, Offset und Grösse. Sie gilt nur während dieses Anschlusses. Der Dienst prüft weiterhin Gerät, externe USB-Partition, Bootsektor und Zugriffsrechte. Der Schalter für automatisches Schreiben bleibt erforderlich. Bei Schreibschutz zeigt die Mac-App im Dateifenster eine Schaltfläche zur NTFS-Einrichtung. Ein abgewiesenes Ziehen zeigt den Grund im Zielbereich.

- Mit einem leeren USB-Testmedium jeweils MBR und GPT prüfen. Niemals einen Datenträger mit Nutzdaten für den Test formatieren.
- Bei deaktiviertem Treiber schreibgeschützten Ordner öffnen, hineinziehen und auf sichtbare Rückmeldung und unveränderte Quelle prüfen.
- Bei aktiviertem Treiber Schreibstatus und echten Mounttyp prüfen. Nur eine eindeutig benannte neue Testdatei schreiben, synchronisieren, lesen, sicher trennen, erneut anschliessen und Inhalt vergleichen. Alte Berechtigungen dürfen nach Gerätewechsel nicht gelten.
- Automatisierte Prüfungen mit `sh tests/run-ntfs-access-tests.sh` und `sh tests/run-ntfs-transfer-tests.sh --fskit-publication`. Ein Abbild ersetzt den physischen USB-Test nicht.

## Fehler 45 am Ende des Kopierens

Sechs protokollierte Kopien hatten alle Nutzbytes erreicht und scheiterten in der Phase `publishing` mit POSIX 45. Das damalige Dateisystem ist nicht belegt. Auf einem FAT32-Abbild reproduzierte der alte Kopierweg denselben Fehler bei der exklusiven Umbenennung. Neue einfache Kopien von APFS nach FAT32 verwenden die exklusive Zielerstellung und ein privates lokales Journal. Wiederaufnahme einer alten fehlgeschlagenen Umbenennung, Verschieben und Ersetzen sind davon ausgenommen.

- `sh tests/run-fat32-copy-tests.sh` prüft Kopie, Pause, Wiederaufnahme, Bytevergleich, Namenskonflikt und Ordner.
- Bei einer manuellen Wiederholung ein neues Ziel verwenden. Bereits im Finder kopierte Daten nicht überschreiben und keine unklaren temporären Dateien löschen.
- Unter Windows und Linux die gleichen Schritte mit FAT32 und exFAT wiederholen. Bei Kollision muss die alte Datei unverändert bleiben.

## Vorbereitung grosser Ordner

Die lokale Kopierwarteschlange reicht den ersten Inhaltsnachweis für eine neu angelegte einfache Kopie innerhalb desselben Aufrufs weiter. Zwei weitere Vorabprüfungen entfallen. Die erste Bestandsaufnahme und die Prüfung vor der Veröffentlichung bleiben bestehen. Wiederaufnahme nach App-Neustart, Cloud-Anbieter, Ersetzen, Verschieben und der separate NTFS-Kopierweg erhalten diesen Nachweis nicht.

- `sh tests/run-durable-tree-tests.sh` prüft die Reihenfolge der Phasen und eine zwischenzeitliche Änderung der Quelle.
- `sh tests/run-transfer-queue-tests.sh`, `sh tests/run-file-drop-tests.sh` und `sh tests/run-durable-copy-tests.sh` prüfen die zugrunde liegenden Vorgänge. Separat die Mausbedienung im installierten Build prüfen.

## Prüfergebnisse am 25. Dezember 2026

- Mac Catalyst Release 724, Developer-ID-Signatur, Notarisierung, angeheftetes Ticket, Gatekeeper und Installationsprüfung erfolgreich.
- Das installierte Programm hat ein externes USB-MBR-Laufwerk ohne DiskUUID automatisch mit Schreibzugriff eingebunden. Ein separates Testprogramm mit dem Kopiercode desselben Quellstands hat einen Ordner mit einer 77-Byte-Datei auf den echten Datenträger kopiert. Der Inhalt stimmte beim unmittelbaren Lesen, nach schreibgeschütztem Einbinden durch Apple und nach erneutem Anschluss unter anderem Gerätepfad überein. Danach war das Gerät nicht mehr verfügbar. Die Bereinigung auf dem Testmedium blieb offen.
- FAT32, exFAT, Datei-Drop, Kopierwarteschlange, lokale Datei- und Baumkopie sowie NTFS-Zugriffsregeln bestanden. Auf einem NTFS-Abbild bestand die Wiederaufnahme inklusive fremdem Ersatzmedium und Rückgängig. Die echte Mausgeste im installierten Fenster wurde nicht nachgestellt.
- Bei der Registrierung startete macOS zunächst Treiber aus älteren Entwicklungsverzeichnissen. Nach Abmeldung dieser Kopien bei Launch Services und erneuter Registrierung unter Programme wurde das installierte Modul verwendet. Nach einem Austausch am gleichen Pfad zusätzlich die tatsächlich geöffnete ausführbare Datei prüfen.
- **Offen, separates Mehrfachumbenennen auf NTFS** – In `sh tests/run-ntfs-transfer-tests.sh --fskit-publication` bestanden die Kopien und mehrere Rückgängig-Fälle. Beim Umbenennen zweier Einträge im Abbild nach dem ersten Eintrag den zweiten Zielnamen fremd belegen. Erwartet werden Erhalt der fremden Datei und Rücknahme des ersten Eintrags. Beim Prüfen des ersten Originalnamens trat Cocoa 260 auf. Auf Build 723 trat bei verwandten Versuchen auch changedSource auf. Keine Aussage über endgültigen Datenverlust. Den gesamten Lauf nicht als bestanden zählen.
