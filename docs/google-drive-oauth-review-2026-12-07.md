# Google Drive OAuth – Prüfstand zum 7. Dezember 2026

Das Google-Überprüfungscenter führt das Branding als geprüft. Der angefragte vollständige Drive-Bereich ist noch in Prüfung. Google beanstandete zwei Angaben in der Datenschutzerklärung und den zu knappen Funktionsnachweis im Demovideo.

Die veröffentlichte Datenschutzerklärung nennt jetzt die tatsächlich verarbeiteten Daten, ihre Nutzung für Dateifunktionen, Übertragung per TLS, lokale Zugriffsberechtigungen, Aufbewahrung und Widerruf. Sites veröffentlichte Version 8. Sowohl `/privacy` als auch `/privacy.html` führen zum aktualisierten Text. [Öffentliche Datenschutzerklärung](https://opencommander.top/privacy)

## Ablauf für das neue Demovideo

Ein frisches OpenCommander-Profil, ein separates Google-Testkonto und ein klar beschrifteter Drive-Testordner mit synthetischen Dateien bilden die Aufnahmeumgebung. Der Testordner enthält eine vorhandene Datei, die ausserhalb von OpenCommander angelegt wurde. Ein zweiter Ordner dient als Kopier- bzw. Verschiebeziel.

1. OpenCommander zeigen, den Zweck als Dateimanager erklären und «Verbindungen → Neue Verbindung → Google Drive online» wählen.
2. Die echte Google-Zustimmungsseite auf Englisch zeigen. App-Name und der vollständige Drive-Bereich müssen lesbar sein. Die für die Veröffentlichung registrierte OpenCommander-Desktop-Anwendung verwenden. Keine Passwörter, Sitzungstokens oder Bestätigungscodes aufnehmen.
3. Nach der Zustimmung das automatische Wechseln zurück zur App und den neu hinzugefügten Google-Drive-Ort zeigen.
4. Den vorhandenen Testordner öffnen und die zuvor ausserhalb von OpenCommander angelegte Datei anzeigen und in der App öffnen oder als Vorschau ansehen. Das demonstriert, weshalb die Berechtigung auf bereits vorhandene Drive-Dateien erforderlich ist.
5. Eine lokale Testdatei hochladen, umbenennen und zwischen zwei Drive-Testordnern verschieben. Den Fortschritt und das Ergebnis in beiden Ansichten zeigen.
6. Nur eine synthetische Datei löschen und, sofern die Aktion angeboten wird, wiederherstellen. Einen Freigabelink nur für eine dafür vorgesehene Testdatei erstellen und wieder widerrufen.
7. Einen kurzen Abschnitt zum Trennen des Orts in OpenCommander und zum separat möglichen Widerruf im Google-Konto zeigen.

Der Prüfnachweis braucht die echte vollständige Google-Zustimmung und die Dateivorgänge in der Desktop-App. Ein Mitschnitt ohne die Google-Zustimmungsseite oder mit einer anderen OAuth-App-Identität würde die Beanstandung offenlassen. [Google-Anforderungen an das Demovideo](https://support.google.com/cloud/answer/13804565?hl=en)

## Vorbereitete Testdateien

Der separate Drive-Testordner ist bereit. In `01 Existing files` liegt `Existing Drive file.txt`, ausserhalb der App angelegt und mit exakt 87 Byte bei Google Drive zurückgelesen. `02 Demo output` ist leer und für das Kopieren und Verschieben vorgesehen. `Upload from Mac.txt` und `Move and restore.txt` sind synthetische lokale Dateien. Die bereits installierte Kontokonfiguration blieb bytegleich.

Der Nachweis enthält die Dateigrösse und Prüfsumme. Er dokumentiert die Vorbereitung des Ordners. Die Google-Zustimmung und die Dateiaktionen für das Demovideo stehen noch aus. [Prüfbeleg](../ntfs/NTFS3G/.build-native/acceptance-20261030/google-review-fixture-687.54bvukhh/proof.json)

## Status der Einreichung

Die Datenschutzerklärung ist live. Eine isolierte englische OpenCommander-Demokopie mit der registrierten Herausgeber-Identität und synthetischen lokalen Dateien ist vorbereitet. Der Probelauf startete den Browser und wartete auf die Google-Rückgabe. Build 687 erreichte über den kopierten Einmallink im getrennten Chrome-Fenster die echte Google-Anmeldeseite. Der Probelauf endete vor der Eingabe von Anmeldedaten oder der Bestätigung eines Zugriffs. Ein weiterer Browserlauf mit dem produktiven Mac-Anmeldehelfer und der registrierten Identität erreichte nach Zustimmung den lokalen Rückruf. Die neu ausgestellte Autorisierung bestätigte das bestehende Konto und den synthetischen Drive-Ordner. Das temporäre Profil wurde bereinigt. Dieser Lauf erfolgte ohne sichtbare Mac-App und ohne Mitschnitt. Ein anschliessender sichtbarer Mac-Lauf bestätigte die Anmeldung aus der App, den gespeicherten Ort, die Vorschau einer vorhandenen synthetischen Datei und die automatische Wiederherstellung derselben Verbindung und Vorschau nach App-Neustart. Er wurde ohne Videoaufnahme durchgeführt. Das aktualisierte Video ist noch aufzunehmen. Sobald die Aufnahme vorliegt, verlangt das Prüfcenter eine Antwort in der bestehenden E-Mail-Unterhaltung mit Google Trust and Safety. [Google-Anforderungen an die Datenschutzerklärung](https://support.google.com/cloud/answer/13806988?hl=en)

## Browserübergabe auf dem geprüften Mac

macOS meldet Safari als Standard für HTTP und HTTPS. Eine separate native Abfrage von Safari reagierte innerhalb von 14 Sekunden nicht. OpenCommander meldete beim Start des Standardbrowsers einen Fehler. Derselbe laufende OAuth-Vorgang wurde nach «Link kopieren» in Chrome bis zur gespeicherten Verbindung abgeschlossen. Die Auswahl des Standardbrowsers blieb unverändert. Diese Beobachtungen belegen keine allgemeine Ursache für fehlgeschlagene Browserstarts. [Diagnosebeleg](../ntfs/NTFS3G/.build-native/acceptance-20261030/google-review-fixture-687.54bvukhh/default-browser-diagnostic.json)
