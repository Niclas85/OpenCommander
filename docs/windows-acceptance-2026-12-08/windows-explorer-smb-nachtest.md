# Windows-Nachtest mit Explorer und SMB

Geprüft wurde OpenCommander Windows 0.3.25rc13 aus dem regulär gebauten x64-ZIP, Produktcommit `79d5b36`. SHA-256 des ZIP `31f8f30e77e088da970c9e157be0c3b1c4083c03b2b61723a915e7587e10ebeb`. Die App lief mit separaten Prüfprofilen und eigenen lokalen und entfernten Prüfordnern.

## SERVER-08 bestanden

| Prüfung | Beobachtung |
| --- | --- |
| UNC-Freigabe öffnen | Der rechte Bereich zeigte den eigens angelegten Testordner in der bestehenden Windows-SMB-Sitzung. |
| NTFS → SMB per F5 | Die 30-Byte-Datei mit Umlaut wurde kopiert. Die Quelle blieb vorhanden. Der Auftrag zeigte 100 Prozent und der Zielhash stimmte mit der Quelle überein. |
| NTFS → SMB per F6 | Die zweite 30-Byte-Datei wurde verschoben. Der Auftrag zeigte 100 Prozent. Die Quelle war anschliessend abwesend und der Zielhash stimmte überein. |
| SMB → NTFS per F6 | Die Datei wurde zurückverschoben. Der Auftrag zeigte 100 Prozent, die lokale SHA-256 stimmte und die Datei war auf SMB abwesend. |
| Unerreichbarer Host | Die App zeigte beim absichtlich unerreichbaren Testhost «Der Netzwerkpfad wurde nicht gefunden» (WinError 53) und «Erneut laden / Retry». Im anderen Bereich liess sich weiterhin eine lokale Datei auswählen. |

Der angelegte SMB-Testordner wurde nach der Prüfung entfernt. [Ausgangsdaten](../evidence/windows-explorer-smb-followup/smb-before.json) · [Transfer auf SMB](../evidence/windows-explorer-smb-followup/smb-outbound.json) · [Rücktransfer](../evidence/windows-explorer-smb-followup/smb-inbound.json) · [Negativtest](../evidence/windows-explorer-smb-followup/smb-unreachable.json)

## Drag-and-drop zwischen Explorer und OpenCommander

| Richtung | Einzeldatei | Verschachtelter Ordner mit leerem Unterordner | Zwei gemeinsam ausgewählte Dateien |
| --- | --- | --- | --- |
| Explorer → OpenCommander | Blockiert | Blockiert | Blockiert |
| OpenCommander → Explorer | Blockiert | Blockiert | Blockiert |

Der reale Windows-Explorer und die entpackte App waren mit eindeutigen Prüfdaten geöffnet. Die Computersteuerung wies den Zieh-Endpunkt in beiden Richtungen vor der Eingabe als ausserhalb des Quellfensters ab. Die Ausgangsdateien und Ordner wurden erfasst. Ein Prüfsummenvergleich für bestätigte manuelle Ziehgesten steht aus. [Ausgangsdaten](../evidence/windows-explorer-smb-followup/dnd-before.json) · [Zielprüfung](../evidence/windows-explorer-smb-followup/dnd-destination-audit.json)
[Fehlerausgaben der Computersteuerung](../evidence/windows-explorer-smb-followup/dnd-window-boundary.txt)

## Nachprüfung mit Produktcommit `f3bf05f`

Die regulär gebaute und separat entpackte Windows-App zeigte die SMB-Freigabe unter `\\192.168.0.22\Test` im rechten Bereich an. Die 44-Byte-Datei wurde per F5 kopiert. Die App zeigte «Completed · 100% · 44 B / 44 B». Der SHA-256-Wert am Ziel, an der lokalen Quelle und im Ausgangsmanifest war identisch. Der separate Testordner enthält die Kopie für den weiteren Nachtest. Verschieben, Rücktransfer und der Fehlerfall sind oben für `79d5b36` belegt. [Kopie und Prüfsummen](../evidence/windows-explorer-smb-followup/smb-final-copy.json)

Am 14. November bestanden sechs echte Ziehgesten in der seinerzeit installierten Version 0.3.25rc13. Im aktuellen Lauf waren bei der erneuten Zielprüfung alle 14 erwarteten Datei- und Ordnereinträge abwesend. Die sechs neuen Ziehgesten bleiben offen. [Früherer Lauf mit SHA-256-Werten](../evidence/windows-acceptance-20261114/explorer-native-drag-complete.json) · [Erneute Zielprüfung](../evidence/windows-explorer-smb-followup/dnd-recheck.json)

## SMB-Nachprüfung mit Produktcommit `9689366`

Die App aus dem regulären Windows-x64-ZIP öffnete den isolierten Testordner auf `\\192.168.0.22\Test` in der bestehenden Windows-SMB-Sitzung. F5 von NTFS auf SMB und F6 in beide Richtungen zeigten 100 Prozent. Die unabhängig gelesenen SHA-256-Werte stimmten mit den Ausgangswerten überein. Nach beiden Verschiebevorgängen fehlte die jeweilige Quelldatei. Beim unerreichbaren Testhost blieben die lokale Dateiauswahl und die Schaltfläche «Erneut laden» verfügbar. Die App meldete «Der Netzwerkpfad wurde nicht gefunden» (WinError 53). Der entfernte Testordner wurde aufgeräumt. [Paketidentität, Transfers und Fehlerfall](../evidence/windows-explorer-smb-followup/smb-9689366.json)

## Explorer-Nachprüfung mit Produktcommit `9689366`

Je eine echte Fenster-zu-Fenster-Ziehgeste für eine Einzeldatei wurde in beiden Richtungen versucht. Die Eingabefunktion wies beide Zielkoordinaten bereits vor dem Drücken der Maustaste ab. Bei der Zielprüfung fehlten alle 14 erwarteten Einträge. Das native Ergebnis für Datei, Ordner und Mehrfachauswahl bleibt in beiden Richtungen offen. Beide Prüffenster wurden für die manuellen Ziehgesten nebeneinander bereitgestellt. [Eingabegrenze](../evidence/windows-explorer-smb-followup/dnd-9689366-input.txt) · [Zielprüfung](../evidence/windows-explorer-smb-followup/dnd-9689366.json)

### SMB-Namenskonflikte im entpackten Paket `d0869f6`

Der F6-Dialog zeigte bei allen drei eigenen Prüfnamen den Konflikt. «Abbrechen» erhielt beide Inhalte. «Beide behalten» verschob die lokale Datei unter einem zweiten Namen und erhielt das vorhandene SMB-Objekt. «Ersetzen» verschob die Datei an den ursprünglichen Zielpfad und erhielt den vorherigen Inhalt als Rückgängig-Sicherung. Rückgängig stellte bei beiden ausgeführten Varianten die ursprünglichen Pfade und SHA-256-Werte wieder her. Der unabhängige Abruf traf im ersten Ersetzen-Rücklauf auf eine kurzzeitige Zugriffssperre, deshalb erfolgte die Abschlussprüfung in einer separaten Wiederholung. Die SMB-Kontrolldatei blieb unverändert. Beide Testfenster und Prüfverzeichnisse wurden geschlossen bzw. bereinigt. Die Zeitüberschreitungen aus dem automatisierten Gesamtlauf traten im nativen Nachtest nicht auf. [Testbeleg](../evidence/windows-goal-local/smb-conflicts-replace-and-keep-packaged-d0869f6.json)

### Unicode-Namenskonflikt auf echtem SMB nach Neustart (REG-XP-110)

Die entpackte EXE `d0869f6` zeigte bei F5 den Konflikt. Nach «Ersetzen» enthielt der unveränderte SMB-Zielname die Bytes der Quelle. Die App wurde regulär neu gestartet. Strg+Z stellte die ursprünglichen Zielbytes wieder her. Lokale Quelle, separat gespeicherter NFD-Nachbar und Kontrolle blieben per SHA-256 unverändert. Windows erkannte die vorab gelesene alternative Grossschreibung als Alias. Auf dieser Freigabe waren NFC und NFD eigenständige Objekte. Beide Testfenster wurden geschlossen und der eigene SMB-Testordner entfernt. [Prüfbeleg](../evidence/windows-goal-local/reg-xp-110-packaged-smb-unicode-d0869f6.json)

### Ordner von SMB auf NTFS ersetzen und wiederherstellen (REG-XP-124)

Die entpackte EXE `d0869f6` zeigte nach zwei F5-Aufträgen jeweils «Abgeschlossen» und 100 Prozent. Beide Aufträge wurden in der Historie gespeichert. Die zweite Fassung enthielt eine geänderte und eine neue Datei. Die nur in der ersten Fassung vorhandene Datei verschwand beim Ersetzen. Strg+Z stellte die erste Fassung einschliesslich leerer Datei und leerem Unterordner wieder her. Die geänderte SMB-Quelle und die unabhängige NTFS-Kontrolle blieben erhalten. Die Namen und SHA-256-Werte stimmten. Das Testfenster wurde geschlossen und der eigene SMB-Testordner entfernt. [Prüfbeleg](../evidence/windows-goal-local/reg-xp-124-packaged-smb-folder-to-ntfs-d0869f6.json)

### SMB-Ordnerkopie nach App-Neustart rückgängig machen (REG-XP-036)

Die entpackte EXE `d0869f6` kopierte den Unicode-Testordner per F5 auf die echte SMB-Freigabe und zeigte 100 Prozent. Ein separater Leseprozess bestätigte alle Namen, Unterordner und SHA-256-Werte über dieselbe Windows-SMB-Sitzung. Nach regulärem Neustart entfernte «Rückgängig» den öffentlichen Zielordner. Ein privater OpenCommander-Arbeitsordner blieb bis zur Bereinigung bestehen. Quelle und SMB-Kontrolldatei blieben unverändert. Beide App-Instanzen wurden geschlossen und der eigene Testordner entfernt. [Prüfbeleg](../evidence/windows-goal-local/reg-xp-036-packaged-smb-undo-after-restart-d0869f6.json)

## Windows v104 · Übergabe an die native Windows-Shell

Mit den per SHA-256 abgeglichenen Modulen aus der entpackten EXE `cda5ee4c` bestanden aus- und eingehende Übergaben einer Datei, eines Ordners und einer Mehrfachauswahl. Beim Ausgang erhielt der native Windows-Empfänger `IDropTarget` die angebotenen Dateien. Beim Eingang stellte Windows die gewählten Pfade als Unicode-`CF_HDROP` bereit. Der Datei-Ansicht wurden diese Pfade als Qt-Drop-Ereignis übergeben. Die Quellen und die regulären Datei-Prüfsummen blieben unverändert. Die verschachtelten leeren Ordner waren auch am Ziel vorhanden.

Beim Ziehen aus einem ZIP wurden nur die ausgewählten Einträge bereitgestellt. Der native Windows-Empfänger kürzte führende Leerzeichen im Datei- und Unterdateinamen. OpenCommander warnte davor auf Deutsch und Englisch. Beim Entpacken in OpenCommander blieben beide Namen vollständig erhalten. Die Inhalte waren in beiden Varianten bytegleich. Der Test verwendete COM-Aufrufe ohne fensterübergreifende Mausgeste. Der praktische Nachtest mit zwei sichtbaren Fenstern bleibt offen. [Prüfprotokoll mit SHA-256](../evidence/windows-goal-local/windows-v104-native-shell-drop-contract-cda5ee4c.json) · [Microsoft: Shell Data Object](https://learn.microsoft.com/en-us/windows/win32/shell/dataobject)
