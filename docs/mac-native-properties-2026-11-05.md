# Native Eigenschaften: Auswahl, NAS, Online und Ordnergrößen

## Zeitlimit während eines Cloud-Abrufs

Der Vorher-Test reproduzierte, dass die Ordnergrößenprüfung eine ausstehende Antwort eines Unterordners über ihr Zeitlimit hinaus abwartete. Die Korrektur startet für jeden Unterordner einen Timer mit der noch verfügbaren Zeit. Läuft er ab, wird der offene Anbieterabruf abgebrochen und der bisherige Teilbetrag angezeigt. Der gezielte Nachher-Test bestätigt fünf bereits gelesene Bytes, einen Abbruch des offenen Lesezugriffs und den Hinweis auf das Zeitlimit. Auch unbekannte Größen, verweigerter Zugriff, Eintragslimit, Überlauf und ein ausdrücklicher Abbruch sind geprüft. Der finale Quellstand verwendet eine absolute monotone Frist. Für ihn läuft die vollständige Cloud-Client-Suite noch.

Nachweise sind `online-folder-size-before-r1743.log` und `online-folder-size-after-r1744.log`. Diese kontrollierten Läufe prüfen die Berechnung und das Abbruchsignal. Die vollständige native NAS- und Cloud-Abnahme bleibt offen.

Der vollständige erneute Lauf mit der absoluten Frist endete mit Status 0 und 104 PASS-Zeilen. Er prüfte auch den Abbruch eines von zwei Bereichen während der gemeinsamen Konfigurationsprüfung. Nachweis ist `cloud-client-folder-size-final-r1747.log`.

Der separate native Vorher-Lauf mit Build 65 nutzte einen eigenen FTP-Server auf der lokalen Loopback-Adresse. Der Dialog zeigte zunächst die unberechnete Größe. Erst die ausdrückliche Berechnung listete den Ordner und den absichtlich verzögerten Unterordner. Die Oberfläche meldete nach 15 Sekunden weiterhin einen laufenden Scan. Nach der Serverantwort bei 18,014 Sekunden zeigte sie das Teilresultat von 5 B. Der Server registrierte keinen Abbruch. Nachweis ist `native-folder-timeout-b65-r1748.json`.

Der Wiederholungstest mit signiertem und notarisiertem Build 66 nutzte denselben Server in einem getrennten Profil. Die Verbindung des verzögerten Unterordners wurde nach 10,552 Sekunden beendet, bevor der Server eine Ersatzantwort sendete. Der Dialog zeigte „Mindestens 5 B (Teilresultat)“, zwei geprüfte Einträge, null Lesefehler und den Hinweis auf die erreichte Zeitgrenze. Der Testserver und die beiden Testinstanzen wurden danach beendet. Nachweise sind `native-folder-timeout-b66-r1749.json` und `native-folder-timeout-ftp-events-r1749.jsonl`.

## Lesbare Einträge neben Verknüpfungen

In einem separaten FTP-Testordner lagen eine Datei mit 5 B, ein Unterordner mit einer Datei von 7 B und ein symbolischer Link. Build 66 meldete 0 B und einen Lesefehler, weil der Link die gesamte Ordnerliste für die Größenberechnung unbrauchbar machte. Die Korrektur behält lesbare Einträge für die Größenberechnung. Sie meldet die übersprungenen Zeilen als Lesefehler und folgt weder dem Link noch einer freigegebenen OneDrive-Verknüpfung. Die strikte Prüfung für andere Dateioperationen bleibt bestehen.

Die beiden kontrollierten Suiten endeten mit Status 0. Der Cloud-Lauf enthält 105 PASS-Zeilen und prüft lesbare Nachbarn neben mehrdeutigen Namen und Linkdateien. Der OneDrive-Lauf enthält 99 PASS-Zeilen und prüft, dass kein Abruf für freigegebene oder gelöschte Ordner ausgelöst wird. Nachweise sind `native-folder-size-links-b66-r1752.json`, `cloud-folder-size-safe-siblings-r1750.log` und `onedrive-folder-size-shortcuts-r1750.log`.

Der signierte und notarisierte Build 67 zeigte im selben FTP-Testordner mindestens 12 B, vier geprüfte Einträge und einen Lesefehler. Das Serverprotokoll bestätigt die Abfrage des Unterordners mit der 7-B-Datei. Für den Link enthält es keine Listenabfrage. Nachweise sind `native-folder-size-links-b67-r1753.json` und `native-folder-size-links-ftp-events-r1753.jsonl`.

QA59 wurde während der weiterhin laufenden ursprünglichen D2→SMB-Kopie bedient. Die App wurde für diese Prüfungen weder beendet noch neu gestartet. Alle veränderten Dateien sind eigene Testfixtures.

Die ursprüngliche PROP-01-Schrittfolge wurde lokal, auf dem echten SMB-NAS und in OneDrive Online wiederholt: zuerst einen anderen Eintrag markieren, dann den Zieleintrag rechtsklicken und Informationen wählen. Lokal wurden die 421 B große eigene PNG, ihr richtiger Name/Pfad/Typ und Datum angezeigt. Auf dem NAS wurde die 99 B große eigene TXT statt der zuvor ausgewählten 15-B-Datei angezeigt; das bewusst gesetzte Änderungsdatum erschien korrekt als 14.11.2023, 23:13:20. Unabhängige SHA-Prüfung bestätigte beide NAS-Dateien unverändert. OneDrive zeigte nach Auswahl des eigenen Ordners „Verschiebeziel“ und Rechtsklick auf „Metadaten Grüße.txt“ die richtige Datei, ihren logischen Pfad, 54 B und das Änderungsdatum. Die bestehende Anmeldung lud die reale Liste ohne neue OAuth-Abfrage. Das bestätigt diese Anmeldung zu diesem Zeitpunkt, nicht alle Konten oder jede AUTH-07-Variante.

Dabei war das Online-Datum noch ein roher ISO-Zeitstempel. Die Quelle formatiert Provider-Zeitstempel nun wie lokale Eigenschaften in der ausgewählten Sprache und aktuellen Zeitzone. Sekundenbruchteile und UTC-Versätze werden als Zeitpunkte geparst; fehlende/ungültige Werte werden als unbekannt angezeigt. Der gezielte Swift-Sicherheitslauf r710 endete mit Exit 0, ebenso der native Build r712. Diese Korrektur ist noch nicht in der laufenden QA59-App enthalten.

Für PROP-03 zeigte der native Informationsdialog der unveränderten ursprünglichen großen D2-Quelle zunächst „Ordnerinhalt nicht rekursiv berechnet“. Erst der ausdrückliche Berechnen-Button lieferte 5.369.669.134 B, genau wie das ursprüngliche D2-Manifest. Das ist eine Metadatensumme der vollen logischen Dateien, kein Durchsatznachweis physisch belegter 5 GiB.

Ein separates eigenes lokales Fehler-Fixture enthält 21 B lesbare Daten, einen auf 000 gesetzten Unterordner mit 23 B und einen symbolischen Link auf ein eigenes 4096-B-Ziel außerhalb des Scanordners. Unlesbarkeit wurde vor dem nativen Test unabhängig durch PermissionError bestätigt. Die native Berechnung zeigte 21 B als Teilresultat, drei geprüfte Einträge und einen Lesefehler; die Linkdaten wurden nicht mitgezählt. Die eigene Berechtigung wurde anschließend auf 0700 zurückgestellt.

Der Teilbericht enthielt noch das systemsprachliche „bytes“. Die Quelle verwendet dafür jetzt dieselbe B-Darstellung wie normale Dateieigenschaften. Der zusätzliche Regressionstest prüft genau diesen Unterschied. Die noch ausstehende native Prüfung des korrigierten Datums und der Einheiten bleibt ausdrücklich offen. Die vollständige Auflösungs-/Skalierungsmatrix sowie weitere Provider sind durch diese Einzelprüfungen nicht pauschal abgenommen; PROP-01 und PROP-03 behalten zunächst ihren Teilstatus.

Evidenz liegt in native-properties-fixture-r709.json, native-folder-size-r711.json und properties-date-r710.log unter ntfs/NTFS3G/.build-native/acceptance-20261030. Die beobachteten Oberflächen stammen aus dem laufenden QA59-Binary; neu erstellte Builds wurden nicht darübergeschrieben und nicht installiert.

Nach Wiederherstellung der eigenen Leserechte wurde Informationen tatsächlich mit Command-I erneut geöffnet und die Größe erneut berechnet: genau 44 B ohne Teilwarnung. Das 4096-B-Linkziel blieb ausgeschlossen.

Der abschließende Sicherheitslauf r713 und der aktuelle inkrementelle native Build r714 endeten jeweils mit Exit 0. r714 ersetzt den früheren Buildinhalt im ausschließlich vorbereiteten, nicht laufenden QA61-Produktpfad ui-20261105-r712. Die laufende QA59 sowie die produktive Installation blieben unverändert.

## SMB-Eigenschaften in Build 124

Der native Kontextmenü-Test wählte zuerst die Referenzdatei und öffnete danach die Informationen zur angeklickten Unicode-Datei auf der echten SMB-Freigabe. Grösse, Änderungszeit und die vom Mac über SMB gemeldeten Rechte stimmten mit dem unabhängigen Dateisystemvergleich überein. Der SMB-Mount meldete Modus 0700, obwohl chmod 0640 erfolgreich zurückgekehrt war. Die App zeigte 0700 mit dem Hinweis, dass NAS-Rechte vom Anbieter gemeldet werden und synthetisch sein können. Beide eigenen Testdateien blieben unverändert. Nachweis ist `smb-properties-native-r1926.json`. Fehlende Metadaten und die übrigen D1-Anzeigevarianten bleiben separat zu prüfen.

Im selben signierten Build 124 meldete der Informationsdialog eines SMB-Ordners zunächst «Ordnerinhalt nicht rekursiv berechnet». Erst der Klick auf «Ordnergrösse berechnen» zeigte 12 B. Unabhängiges Lesen bestätigte die beiden Testdateien mit 5 und 7 B. Escape kehrte zur Dateiliste zurück. In einem getrennten kontrollierten Lauf meldete die Swift-Sicherheitssuite fehlende Metadaten ausdrücklich als unbekannt und prüfte die deutschen und englischen Texte sowie fehlende und ungültige Anbieterzeitstempel. Nachweise sind `smb-folder-size-native-r1927.json` und `properties-safety-b124-r1927.log`. Die übrigen Anbieter-, Fehler- und Anzeigevarianten sind damit nicht vollständig abgenommen.

Ein weiterer nativer SMB-Lauf fügte einen echten symbolischen Link auf eine lesbare eigene 1-MiB-Datei ausserhalb des Scanordners hinzu. Die Berechnung zeigte weiterhin genau 12 B für die beiden regulären Dateien. Ein unabhängiger Vergleich bestätigte Link und unveränderte Zielbytes. Nachweis ist `smb-folder-link-native-r1928.json`. Der SMB-Fehler- und Timeoutfall sowie die vollständige D1-Matrix bleiben offen.

Der Versuch, einen eigenen SMB-Unterordner per chmod 000 unlesbar zu machen, reproduzierte keinen Zugriffsfehler. Der Mount meldete 0700 und liess das Verzeichnis lesen. Bei der Prüfung des Scans zeigte sich eine Lücke bei der Zeitgrenze. Lief die Frist während eines Dateisystemaufrufs ab und kehrte die Auflistung danach mit dem Verzeichnisende zurück, konnte der Bericht vollständig erscheinen. Die Korrektur prüft die Frist nach der Rückkehr dieser Aufrufe erneut. Ein deterministischer Regressionstest deckt das verspätete Verzeichnisende ab. Die Swift-Sicherheitssuite bestand. Ein blockierter Dateisystemaufruf selbst wird dadurch nicht unterbrochen. Nachweis ist `folder-deadline-r1929.log`.

Build 125 mit der Fristkorrektur wurde signiert, notarisiert, installiert und gestartet. Paketprüfung und Gatekeeper bestätigten die enthaltene schreibfähige FSKit-Erweiterung. Historie, Warteschlangen, gespeicherte Ordnerauswahl und macOS-Boot-Sitzung entsprachen dem Stand vor der Installation. Der erste Compilerlauf und die ersten Installationsvorprüfungen stoppten vor dem Austausch. Nach Korrektur der Swift-Signatur, Prüfung der offenen Metal-Cache-Dateien und erfolgreicher Wiederholung der Ticketvalidierung bestand die Installation. Nachweis ist `postinstall-b125-r1929.json`.

## 29. November 2026 – Fenstertitel, Sprache und Eigenschaften

Die separate signierte Testkopie von Build 531 zeigte nach dem Start im
englischen Dunkelmodus einen lesbaren nativen Fenstertitel. Der Wechsel
auf Deutsch über die Einstellungen zeigte «Sprache geändert» und
«Dateien». Der Kontextklick auf die lokale Testdatei öffnete den deutschen
Informationsdialog. Er zeigte den vollständigen Pfad, 36 B sowie
Erstellungs- und Änderungszeit. Die Werte stimmten mit `stat` überein.
Escape kehrte zur Dateiliste zurück. Nach Beenden und erneutem Öffnen
der Test-App zeigten die Einstellungen weiterhin Deutsch und Dunkelmodus.
Die produktive App lief mit derselben Prozess-ID weiter. Diese Prüfung
deckt den lokalen Fall bei der aktuellen Anzeigeskalierung ab. Die
übrigen Auflösungen und Anbieter der Fälle PROP-01 und PROP-04 bleiben offen.
