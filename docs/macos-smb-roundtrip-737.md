# SMB-Kopierprüfung · macOS Build 737

31. Dezember 2026, macOS 27.2.1, Mac Catalyst. Grundlage ist Build 736. Die Aufnahme zeigt den lokalen Testbuild vor der letzten Ergänzung für SMB-Server mit unveränderlicher Erstellungszeit. Der abschliessende Release-Build enthält auch diese Ergänzung.

## Befund

* Eine Freigabe meldete trotz mkdir mit 0700 die Rechte 0777. Eine weitere liess neu angelegte Ordner ohne Zugriffsrechte zurück. Neue Kopien von APFS auf SMB legen ihr privates Journal auf lokalem APFS an. Exklusive Zielerstellung und Eigentumsprüfung bleiben aktiv. Dies gewährt keine zusätzlichen Schreibrechte auf dem Server.
* Das vom SMB-Client gelieferte DOS-Archivbit führte beim Übertragen auf APFS zu EPERM. Bei SMB wird dieses einzelne synthetische Flag aus dem Vergleich und der Übernahme ausgenommen.
* Manche Server melden die Änderungszeit als Geburtszeit oder behalten ihre eigene Erstellungszeit. Das vorhandene Zeitstempelattribut speichert die präzisen Zeiten. Eine Rückkopie verwendet sie nur bei passenden nativen Zeitwerten nach dem Schliessen der Datei.

## Prüfung wiederholen

Ein leeres, beschreibbares Verzeichnis mit dem Präfix OpenCommander-LiveQA- auf einer SMB-Freigabe wählen. Den absoluten physischen Pfad verwenden. Der Test lässt Test.txt zur Kontrolle stehen.

```sh
sh tests/run-nas-exclusive-tests.sh --smb-roundtrip /Volumes/Freigabe/OpenCommander-LiveQA-26
```

Der Test vergleicht Quelle, Serverinhalt und Rückkopie sowie beide Datumswerte der lokalen Dateien. Alle drei Durchläufe mit dem finalen Code bestanden. Verwendet wurden Samba über Loopback mit streams_depot, die ursprüngliche KursDemo-Freigabe und eine Freigabe auf einem exFAT-Abbild. Das serverseitig vorbereitete Zielverzeichnis muss bereits beschreibbar sein.

Die separate Prüfung in der App mit F5 zeigte einen Upload und zwei Rückdownloads mit 100 Prozent. Die Datei auf dem Server, der unabhängige Download über smbclient, beide Rückkopien und die Quelle hatten jeweils 33 Bytes und SHA-256 `4316c2230bad3a763613d1dbc82f5823b6b07d17325a01663510406b421222c1`.

Nicht geprüft wurden physische NAS-Hardware, das Anlegen neuer Unterordner auf restriktiven Freigaben, Ersetzen, Verschieben und Netzunterbrechungen.

## Freigabeprüfung

Der Release-Build 737 für Apple Silicon wurde mit Developer ID signiert. Apple meldete für die Notarisierung «Accepted». Das Ticket wurde angeheftet und validiert. Die Verteilungsprüfung bestätigte die Profile, den eingebetteten NTFS-Hilfsdienst, die schreibfähige FSKit-Erweiterung und die Gatekeeper-Freigabe.

Nach dem regulären Beenden der bisherigen App wurde Build 737 unter Programme installiert. Die Verteilungsprüfung bestand erneut und das Hauptfenster öffnete sich. Der pausierte Auftrag blieb pausiert. Es erfolgte kein Systemneustart. Dies ist eine Paket- und Startprüfung. Ein Schreibtest an einem physischen NTFS-Laufwerk war nicht Teil dieses Durchlaufs.
