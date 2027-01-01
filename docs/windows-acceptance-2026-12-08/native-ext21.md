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
| Windows-Gerätezugriff auf GPT-Partition | Blockiert | Windows hat das Anhängen der vorbereiteten VHD bereits im Nur-Lese-Modus mit HRESULT 0x80070522 abgewiesen. |

Die Zahlen bezeichnen unterschiedliche Prüfebenen. [Einzelbelege](../evidence/windows-ext21/checks.json) und [Qt-Protokoll](../evidence/windows-ext21/qt.txt).

- Neun eigene 16-MiB-Dateisysteme wurden mit mke2fs erzeugt. Windows testete ungültige Superblöcke, fehlende Kapazität im Abbild, Schutz vor belegtem Laufwerksbuchstaben und Zweitöffnung, Schreibschutz einschliesslich Bytevergleich, Verzeichnisanlage, blockiertes Aushängen bei offener Datei, Überschreiben, Unicode, Umbenennen, Löschen und erneutes Einbinden. Der Treiber erhielt nur den Windows-Abbildpfad.
- Für jedes Ergebnis liefen unabhängig e2fsck -fn mit Rückgabecode 0 und debugfs über den ausgehängten Datenträger. Der gelesene Inhalt entsprach den Testbytes, SHA-256 1dd57d25aeb73a965ee7c3f9301016ef9124b8b36187a281af963f11ef4fb829. Linux diente nur der Erzeugung und Kontrolle.
- Die Qt-App aus dem Quellstand führte die echte Kopieraktion mit Grüße.txt aus. Der SHA-256-Wert war 819dbcfd81b6e08ed7c14feedbe11001e3a3483ef13b3f0c918946594ed9dd65. Nur Dateiauswahl, Bestätigung und Hintergrundsuche wurden im Test vorgegeben. Die App blockierte das Schliessen mit eingebundenem Abbild und das Aushängen bei geöffnetem Dateibereich.
- Für den lokalen Starttest wurde die Oberfläche mit PyInstaller neu gebaut. Wegen geringen Speicherplatzes nutzt sie unveränderte Laufzeitdateien des rc20-Builds über NTFS-Hardlinks. Keine Neuinstallation oder Veröffentlichung. [Selbsttest](../evidence/windows-ext21/smoke.json), [Verbindungen](../evidence/windows-ext21/connections.png) und [Dateibereich](../evidence/windows-ext21/ext4.png). Die 24-Byte-Testdatei wurde vor dem EXE-Start über das native Laufwerk geschrieben. SHA-256 des vollständigen ext4-Abbilds nach Schreibzugriff und nach erneutem schreibgeschütztem Öffnen jeweils 15c37406d1f6d9042989caf955926b53b16836d7a928ae6b636765c6317330dd.
- Fehler im Nachtest behoben. WinFsp hielt Dateicaches und Windows Verzeichnisbenachrichtigungen. FlushAndPurgeOnCleanup und die Unterscheidung von Verzeichnisbeobachtern gegenüber offenen Dateien und veränderbaren Metadaten verhindern die falsche Belegt-Meldung. Der Qt-Abschluss verwendet eine eigene Methode statt des geerbten finished-Signals. Bei offenen Dateien bleibt die Sperre wirksam. Ein früherer Prüflauf scheiterte am freien Platz auf C:. Nun wird pro Durchlauf nur ein Testabbild gleichzeitig benötigt. Der MSVC-Build meldete C4005 wegen einer erneuten offsetof-Definition im Fremdcode.

## Nachprüfung der Partitionssperre

In 500dbe36 wurde die Sperre vor dem Abgleich mit der ausgewählten Partitions-ID angefordert. Bei einem Medienwechsel wäre dadurch ein anderes Volume kurzzeitig gesperrt worden. Die neue Prüfung fragt Gerätetyp, Datenträger- und Partitionsnummer, GPT-Typ und ID, Schreibschutz, Sektorgrösse, Startposition und Länge vor und nach der Sperre ab. Änderungen von Position, Grösse oder Attributen führen zum Abbruch. Der C++-Test ruft dieselbe Funktion mit simulierten Windows-Antworten auf. Er prüft auch, dass die Sperre bei anfänglicher Abweichung gar nicht angefordert wird. Der Build bricht bei einem Fehler ab.

Für den korrigierten Treiber wurden alle neun Abbildkombinationen, die 13 Qt-Fälle und die Laufwerksanzeige der unveränderten EXE wiederholt. Der allgemeine Selbsttest stammt vom ersten Durchlauf der EXE. Die 44 simulierten Fälle ersetzen keinen realen Aufruf der Geräte-IOCTLs.

## Offener Geräteversuch

Die Metadatensuche fand eine Linux-GPT-Partition auf der Systemplatte. Sie wurde nicht geöffnet. Der Versuchsdatenträger OC-QA-5839d6be-d240-4b77-99ce-06fd9e3b655b.vhd trägt die Partitions-ID 394f6b3b-73d4-473e-bb95-d4d34046f21f. SHA-256 49a7039c7d14aa403cd239727f7bace5e3dc89d3699814304efc91eb4b8c4710. Get-DiskImage bestätigte die nicht angehängte 20-MiB-VHD. sfdisk --verify bestätigte die GPT und blkid das ext4-Dateisystem ab Offset 1048576.

Für die nächste Prüfung muss Windows die Testplatte mit Administratorrechten ohne Laufwerksbuchstaben anfügen. Ausschliesslich deren verifizierte Partitions-ID verwenden. Die Gerätepfade, Sperre, erhöhte Benutzerbestätigung, Sichtbarkeit im Standardkonto und tatsächlicher Schreibzugriff über die Windows-Partitionsschnittstelle sind unbestätigt. Anschliessend müssen Aushängen, erneutes Öffnen, ein unabhängiger Inhaltsvergleich und e2fsck folgen. Kein Nachweis für Stromausfall, parallele Fremdzugriffe, andere Windows-Konten oder vertrauensfremde Datenträger.
