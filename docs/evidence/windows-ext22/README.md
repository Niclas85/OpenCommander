# Windows 0.3.25rc22 · Abnahme vom 1. Januar 2027

**Experimenteller Testbuild. Keine Produktionsfreigabe für echte ext-Datenträger.** Basis 38931849, eigener Branch codex/windows-ext-acceptance-rc22. Die parallel entwickelte Journalfunktion gehört nicht zu diesem Build. ZIP, EXE und Treiber sind über [SHA-256](verified.json) zugeordnet. Die laufende Installation rc18 und die Store-Einreichung v200 wurden nicht ersetzt.

## Befund und Korrekturen

* Der alte Treiber lieferte beim parallelen Schreiben mit Lücke und anschliessendem Ersetzen auf ext3 bei Offset 73728 die alten Bytes „previous“ anstelle von Nullen. [Reproduktion](old-error.txt). Die erste Beobachtung erlaubte noch keine eindeutige Zuordnung zum Dateisystem. Der Windows-Build initialisiert neu zugeteilte Blöcke bei beiden partiellen Schreibpfaden in lwext4 mit Nullen. Bestehende Blöcke behalten ihre Nachbarbytes. Bei explizitem Flush prüft der Host zusätzlich FlushFileBuffers und meldet I/O-Fehler.
* Beim Hänger in der laufenden rc18 entfielen 324 von 961 auswertbaren [Hauptthread-Stichproben](sample.txt) auf WindowsFolderModel.data in Zeile 603. Bei 15 Hz entspricht das ungefähr 21,6 Sekunden insgesamt. Dies belegt keine einzelne zusammenhängende Pause. Die Darstellung der Laufwerkswurzeln benutzt jetzt den im Modell vorhandenen Namen und die Beschriftung des Hintergrundscans. Ein Nachtest deckte eine veraltete Qt-Beschriftung auf. Das Modell verwendet jetzt auch benannte lokale Laufwerke aus dem Scan. Der Test prüft den tatsächlichen Scannerwert auf Deutsch und den Text für Bedienungshilfen. Die UAC-Anforderung der Partitionsfunktion läuft in einem separaten Task.
* [48 Wechsel](nav.json) zwischen zwölf lokalen synthetischen Verzeichnissen mit je einer Datei im sichtbaren Qt-Hauptfenster aus dem Quellstand, ohne Integrationsscan. Median 24,05 ms, Maximum 55,72 ms. Ausführung vom Repo mit python docs/evidence/windows-ext22/navigation.py und PYTHONPATH=linux. Kein direkter Geschwindigkeitsvergleich mit der Benutzersitzung oder einer nicht erreichbaren Netzwerkfreigabe.

## Nachtests

| Prüfgruppe | Bestanden | Beleg |
| --- | ---: | --- |
| ext2/3/4, 1/2/4 KiB, reguläres Einbinden, Schutzprüfungen, BUSY, Unicode, Kopieren, Umbenennen, Löschen, erneutes Lesen | 9 | check-*.log |
| Neu belegte Blöcke auf vorher mit Q gefüllten Medien, 64 Teilschreibvorgänge, unabhängiges Linux-Lesen | 9 | final-*.log, reuse |
| Vier parallele Aufgaben, zwölf Ordner, Lücken, Ersetzen und Änderung von Nachbarbytes | 9 | parallel |
| Platzmangel, Kontrolle, Platz freigeben, erneut schreiben | 9 | full |
| Prozessabbruch nach Flush bzw. mit aktivem Schreiber | 18 | interrupt, inflight |
| Virtuelle GPT-Platte über echte Windows-Partitionsschnittstelle | 1 | [Protokoll](vhd-run.log), [Linux-Nachprüfung](vhd-verified.json) |
| SanDisk USB, ext4-Abbild im QA-Ordner auf exFAT | 1 | [Nachweis](usb-image.log) |
| Partitionserkennung und Sperren mit simulierten Windows-Antworten | 44 | [Protokoll](partition.txt) |
| Qt und ext, einschliesslich simulierter UAC-Antworten | 15 | [Protokoll](qt.log) |
| Navigation und Baumansicht | 11 | [Protokoll](tree.log) |

126 bestandene Einzelprüfungen, keine fehlgeschlagenen Nachtests dieser Auswahl. Keine vollständige App-Abnahme. Abgewählte pytest-Fälle zählen nicht mit. [54 Abbildfälle](matrix.json) mit Dateisystem, Blockgrösse, Treiber- und Inhaltsprüfsummen. Dazu windows/native_ext/check.py und resilience.py mit Treiberverzeichnis und WSL-Distribution ausführen, OC_EXT_BLOCK_SIZE jeweils 1024, 2048 und 4096. Bei Abbruch verweigerte der Host das erneute schreibende Öffnen unverändert mit Code 6. Nur auf einer RAM-Kopie führte Linux e2fsck -p und danach e2fsck -fn sowie debugfs aus. Die vorher synchronisierte Kontrolldatei blieb identisch. Die gerade geschriebene Datei war kein zugesicherter Datenstand. Keine Reparatur am Original.

Die 20-MiB-Test-VHD wurde nach beiden Durchgängen abgehängt. Eine Schreibprobe im Lesemodus wurde abgelehnt. SHA-256 blieb identisch, e2fsck meldete 0, ausserhalb der Partition blieben alle Bytes gleich. Der USB-Test verwendete eine temporäre 16-MiB-Datei. Keine Änderungen an der Partitionierung. Die gepackte EXE bestand Start- und Paketprüfung ([smoke.json](smoke.json), [pkg.log](pkg.log)). [App-Fenster](ext4.png) mit erneut schreibgeschützt eingebundener Datei. SHA-256 des ext4-Abbilds vor und nach dem Lesedurchgang f0cbf167257616f011e206c85b91c2545f1488a3a768594092cadbd55d7b7c75.

## Offene Hardwareprüfung

Voraussetzung ist ein ausdrücklich entbehrliches USB-Testmedium, GPT, Linux-Datenpartition, 512 Byte logische Sektorgrösse, sauberes unverschlüsseltes ext4, ohne LVM, RAID oder Ruhezustand. Für eine allgemeine ext2/3-Freigabe auch diese Formate gesondert auf Hardware prüfen. Drei offene Prüfgruppen sind der direkte Lese-/Schreibzyklus mit dauerhaftem Wiederanschluss, ein realer Verbindungsverlust unter Last mit Schutz bei Gerätewechsel und die unabhängige Linux-Integritäts- und Inhaltsprüfung der realen Partition nach den Versuchen. Ein absichtlicher Verbindungsabbruch ist nur an einem dafür freigegebenen Testmedium vertretbar. Kein solches Medium verfügbar.
