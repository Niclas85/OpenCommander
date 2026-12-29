# Matilda-Vertonung auf dem Linux-PC

Jede Folge enthält `voice/lang` und `voice/short`. Darin liegen UTF-8-Texte pro Segment, `segments.json` mit Start, Ende und Soll-Dauer sowie `batch.jsonl` als dokumentierte Übergabedatei. Jede Zeile enthält ID, Sekunden, Dateinamen und Text. Dieses JSONL ist das Austauschformat des mitgelieferten Adapters.

Die konkrete Fish-Skill-Version und Matilda-Referenz waren auf dem Mac nicht auffindbar. Die native Syntax des installierten Linux-Launchers ist deshalb noch unbestätigt. Es wurden weder eine alternative Stimme noch eine Cloud-Engine verwendet.

1. Auf dem freigegebenen Linux-PC den installierten Skill-Launcher ermitteln und die bereits freigegebene Matilda-Referenz lokal bereitlegen.
2. `scripts/fish-batch.py 01/voice/lang --launcher /absoluter/pfad/zum/launcher --probe` liest die Hilfe innerhalb eines Linux-Netzwerk-Namespace ohne externen Netzwerkzugang.
3. Die von dieser Hilfe bzw. vom installierten Skill dokumentierten Dateiargumente als JSON-Array speichern. Das Array beginnt mit `"--model", "drama-3-local"`. Für Textdatei, Ausgabe und Matilda-Referenz die Platzhalter `{text_file}`, `{wav}` und `{matilda}` an den dokumentierten Stellen verwenden. Der Adapter erfindet keine Engine-Flags. Wenn die tatsächliche CLI kein solches Argumentformat unterstützt, die Übergabedatei mit dem nachgewiesenen Format der Installation umsetzen und die Segment-IDs beibehalten.
4. Den Adapter erneut mit `--command` und `--matilda` ausführen. Er verwendet denselben Offline-Namespace und sperrt parallele GPU-Läufe dieses Adapters. Während der Produktion auch andere GPU-Engines geschlossen lassen.
5. Jede WAV auf Inhalt, Schweizer Hochdeutsch, Stimme und Soll-Dauer abhören. Anschliessend `scripts/mix.py 01 lang 01/voice/lang/wav` ausführen. Für Shorts `short` einsetzen. Das Skript verweigert fehlende oder zu lange WAVs, rechnet auf AAC 48 kHz um und prüft die codierte Mischung auf ungefähr −16 LUFS und höchstens −1 dBTP. Anweisungen, die zu lang gesprochen sind, erneut einsprechen. Untertitel und Schnitt verwenden denselben Zeitplan.

Vor Veröffentlichung die Matilda-Referenz und die Bedingungen der installierten Fish-Version prüfen. Falls für diese Version vorgeschrieben, in der Videobeschreibung den Hinweis „Built with Fish Audio“ ergänzen.
