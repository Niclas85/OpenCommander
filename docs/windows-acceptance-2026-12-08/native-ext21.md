# OpenCommander Windows 0.3.25rc21 – nativer ext-Treiber

Stand 1. Januar 2027. Lokaler Entwicklungsbuild für Windows x64. **Keine Freigabe für produktive Partitionen.**

## Architektur und Bedienung

Unter **Verbindungen → Linux-Laufwerke · ext2, ext3, ext4 (nativ)** kann man ein Dateisystemabbild einbinden oder verfügbare Linux-GPT-Partitionen suchen. Der Standard ist schreibgeschützt. Die Option für Schreiben verlangt eine zusätzliche Bestätigung. Vor dem Aushängen den Datenträger in beiden Bereichen verlassen.

OpenCommanderExt.exe ist ein separater C++-Dateisystemprozess auf Basis des installierten WinFsp 2.1.25156. Seine Win32-Ein-/Ausgabe läuft ohne WSL. Der Prozess nutzt angepasste Ext4Windows-Callbacks und lwext4. Windows stellt das Dateisystem auch anderen Programmen unter einem Laufwerksbuchstaben bereit. Der Zugriff ist auf das Windows-Konto des Treiberprozesses ausgelegt. Linux-UIDs und ACLs werden nicht vollständig abgebildet. Es gibt keinen neu installierten OpenCommander-Kernel-Treiber. Der WSL-Dialog ist separat geblieben.

[Quellen, Lizenzhinweise, Build und Testaufrufe](../../windows/native_ext/README.md) · [SHA-256 der Programme](../evidence/windows-ext21/hashes.json)

## Ergebnisse

| Prüfung | Ergebnis | Umfang |
|---|---|---|
| Native Dateisysteme | 9/9 bestanden | ext2, ext3 und ext4 jeweils 1, 2 und 4 KiB Blockgrösse |
| Qt-Automation | 13/13 bestanden | Ein neuer End-to-End-Fall mit dem echten nativen Treiber und zwölf Dialog-/Parser-Regressionen. Der separate WSL-Livetest war abgewählt. |
| Lokale Windows-EXE | Bestanden | Selbsttest und Anzeige einer Testdatei auf dem separat vom nativen Treiber bereitgestellten Laufwerk |
| Geräteprüfung mit simulierten Windows-Antworten | [44/44 bestanden](../evidence/windows-ext21/partition.txt) | Gerätewechsel, Sperrfehler, fehlerhafte Metadaten und Schreibschutz |
| Windows-Gerätezugriff auf GPT-Partition | [Bestanden auf virtueller Testplatte](../evidence/windows-ext21/vhd.txt) | Windows-Gerätepfad, Schreiben, erneutes Einbinden mit Schreibschutz, Aushängen und unabhängige Kontrolle |

Die Zahlen bezeichnen unterschiedliche Prüfebenen. [Einzelbelege](../evidence/windows-ext21/checks.json) und [Qt-Protokoll](../evidence/windows-ext21/qt.txt).

- Neun eigene 16-MiB-Dateisysteme wurden mit mke2fs erzeugt. Windows testete ungültige Superblöcke, fehlende Kapazität im Abbild, Schutz vor belegtem Laufwerksbuchstaben und Zweitöffnung, Schreibschutz einschliesslich Bytevergleich, Verzeichnisanlage, blockiertes Aushängen bei offener Datei, Überschreiben, Unicode, Umbenennen, Löschen und erneutes Einbinden. Der Treiber erhielt nur den Windows-Abbildpfad.
- Für jedes Ergebnis liefen unabhängig e2fsck -fn mit Rückgabecode 0 und debugfs über den ausgehängten Datenträger. Der gelesene Inhalt entsprach den Testbytes, SHA-256 1dd57d25aeb73a965ee7c3f9301016ef9124b8b36187a281af963f11ef4fb829. Linux diente nur der Erzeugung und Kontrolle.
- Die Qt-App aus dem Quellstand führte die echte Kopieraktion mit Grüße.txt aus. Der SHA-256-Wert war 819dbcfd81b6e08ed7c14feedbe11001e3a3483ef13b3f0c918946594ed9dd65. Nur Dateiauswahl, Bestätigung und Hintergrundsuche wurden im Test vorgegeben. Die App blockierte das Schliessen mit eingebundenem Abbild und das Aushängen bei geöffnetem Dateibereich.
- Für den lokalen Starttest wurde die Oberfläche mit PyInstaller neu gebaut. Wegen geringen Speicherplatzes nutzt sie unveränderte Laufzeitdateien des rc20-Builds über NTFS-Hardlinks. Keine Neuinstallation oder Veröffentlichung. [Selbsttest](../evidence/windows-ext21/smoke.json), [Verbindungen](../evidence/windows-ext21/connections.png) und [Dateibereich](../evidence/windows-ext21/ext4.png). Die 24-Byte-Testdatei wurde vor dem EXE-Start über das native Laufwerk geschrieben. SHA-256 des vollständigen ext4-Abbilds nach Schreibzugriff und nach erneutem schreibgeschütztem Öffnen jeweils 15c37406d1f6d9042989caf955926b53b16836d7a928ae6b636765c6317330dd.
- Fehler im Nachtest behoben. WinFsp hielt Dateicaches und Windows Verzeichnisbenachrichtigungen. FlushAndPurgeOnCleanup und die Unterscheidung von Verzeichnisbeobachtern gegenüber offenen Dateien und veränderbaren Metadaten verhindern die falsche Belegt-Meldung. Der Qt-Abschluss verwendet eine eigene Methode statt des geerbten finished-Signals. Bei offenen Dateien bleibt die Sperre wirksam. Ein früherer Prüflauf scheiterte am freien Platz auf C:. Nun wird pro Durchlauf nur ein Testabbild gleichzeitig benötigt. Der MSVC-Build meldete C4005 wegen einer erneuten offsetof-Definition im Fremdcode.

## Nachprüfung der Partitionssperre

In 500dbe36 wurde die Sperre vor dem Abgleich mit der ausgewählten Partitions-ID angefordert. Bei einem Medienwechsel wäre dadurch ein anderes Volume kurzzeitig gesperrt worden. Die neue Prüfung fragt Gerätetyp, Datenträger- und Partitionsnummer, GPT-Typ und ID, Schreibschutz, Sektorgrösse, Startposition und Länge vor und nach der Sperre ab. Änderungen von Position, Grösse oder Attributen führen zum Abbruch. Der C++-Test ruft dieselbe Funktion mit simulierten Windows-Antworten auf. Er prüft auch, dass die Sperre bei anfänglicher Abweichung gar nicht angefordert wird. Der Build bricht bei einem Fehler ab.

Für den korrigierten Treiber wurden alle neun Abbildkombinationen, die 13 Qt-Fälle und die Laufwerksanzeige der unveränderten EXE wiederholt. Der allgemeine Selbsttest stammt vom ersten Durchlauf der EXE. Die 44 simulierten Fälle ersetzen keinen realen Aufruf der Geräte-IOCTLs.

## Geräteversuch auf virtueller Testplatte – bestanden

Die Metadatensuche fand eine Linux-GPT-Partition auf der Systemplatte. Sie wurde nicht geöffnet. Der Versuchsdatenträger OC-QA-5839d6be-d240-4b77-99ce-06fd9e3b655b.vhd trägt die Partitions-ID 394f6b3b-73d4-473e-bb95-d4d34046f21f. SHA-256 49a7039c7d14aa403cd239727f7bace5e3dc89d3699814304efc91eb4b8c4710. Get-DiskImage bestätigte die nicht angehängte 20-MiB-VHD. sfdisk --verify bestätigte die GPT und blkid das ext4-Dateisystem ab Offset 1048576.

Der erste Anlauf ohne Administratorrechte endete mit 0x80070522. Nach der Windows-Bestätigung wurde die geprüfte Kopie als Datenträger 3, Partition 1 ohne Laufwerksbuchstaben angefügt. OpenCommanderExt.exe aus 9d4d8e75 verwendete den Gerätepfad im Modus volume mit der erwarteten GUID. Die Linux-GPT-Partition hatte 16 MiB und 512 Byte pro logischem Sektor. Das Original auf E: blieb unverändert.

1. Im Schreibmodus stellte der Treiber die Partition auf R: bereit. Der erhöhte Prüflauf legte den Ordner OC-QA-9d4d8e75 an, schrieb Grüsse.txt und benannte die Datei in native.txt um. Der Inhalt bestand aus 46 Bytes. Das Aushängen endete mit Code 0.
2. Beim erneuten Einbinden im Lesemodus verweigerte Windows den Versuch, blocked.txt anzulegen. Die Prüfsumme von native.txt blieb gleich. Auch dieser Prozess endete mit Code 0. Windows trennte die VHD um 16:37:53 Uhr. Get-DiskImage bestätigte danach Attached=False.
3. [Unabhängige Prüfung](../../windows/native_ext/verify_detached.py) der ausgehängten Kopie mit e2fsck -fn und debugfs. Alle fünf Phasen bestanden, Rückgabecode 0. Die Datei entsprach dem Soll bytegenau. SHA-256 in beiden Windows-Durchläufen und unabhängig unter Linux war `2f2b8282f982b80b33de867a3c94cf3c385865fde3c561e8e1f3f6a931f4f262`. Ausserhalb der Partition blieb jedes Byte gleich. [Prüfsummen](../evidence/windows-ext21/vhd.json)

Der Versuch belegt die Windows-Partitionsschnittstelle auf einer virtuellen GPT-Platte. Die Zugriffe erfolgten im erhöhten Testprozess. Die Sichtbarkeit in einem gleichzeitig laufenden Standardkonto, physische Speichermedien, Stromausfall und parallele Fremdzugriffe waren nicht Teil dieses Versuchs.
