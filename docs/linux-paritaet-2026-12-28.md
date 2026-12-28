# Linux-Abgleich vom 28. Dezember 2026

Der Stand mit 179 historischen Abnahmen und zwölf Ausnahmen bleibt getrennt
vom aktuellen Nachtest. Die beiden Register enthalten 191 und 300 Zeilen mit Fall-IDs.

## Live-Test TRASH-11

Die Abnahme nutzte die Linux-Quell-App mit Qt und X11, einen isolierten Prozess
und einen flüchtigen Arbeitsbereich je Konto. Der Papierkorb-Code entspricht
`c72e7d3cba7e2a58bd7d11cf4e6827e43856a147`. Die ergänzte Namensabfrage
für die Eigenschaften war beim Lauf bereits im Arbeitsverzeichnis.
Die Quelle der Einträge war die direkte Online-Liste der App. Der Testtreiber
setzte die Liste im Fenster und rief den Bestätigungsdialog sowie die
Papierkorbaktion der App auf. Er prüfte vor der Zustimmung die exakten
Testnamen und die Vorauswahl Abbrechen. Die lokale Sitzung erlaubte keinen
eigenen FUSE-Mount. Tastatur, Menü und Werkzeugleiste wurden in diesem Lauf
nicht einzeln bedient.

Je Dienst wurden eine Datei, ein Ordner mit einer Datei und eine Kontrolle
isoliert angelegt. Inhaltsvergleich mit SHA-256 vor dem Entfernen, danach
Prüfung der Rückmeldungen, der sichtbaren Liste und der Historie ohne lokale
Wiederherstellungskopie. Eine neue Anbieterabfrage sowie eine weitere Abfrage
in einem frischen Prozess bestätigten nur die unveränderte Kontrolle.

| Anbieter | Datei und Ordner | Kontrolle | Kontoname | Gesamt, belegt, frei | Browser und Wiederherstellung |
| --- | --- | --- | --- | --- | --- |
| Google Drive | bestätigt | identisch | erhalten | alle drei | offen |
| OneDrive | bestätigt | identisch | erhalten | alle drei | offen |
| Dropbox | bestätigt | identisch | erhalten | alle drei | offen |
| iCloud Drive | bestätigt | identisch | erhalten | nicht verfügbar | offen |
| pCloud EU | bestätigt | identisch | erhalten | alle drei | offen |

Beim ersten iCloud-Upload fehlte die Datei im Ordner. Der Treiber ergänzte
nur diese Datei und bestätigte alle drei Inhalte vor der Papierkorbaktion.
Bei OneDrive brach eine zusätzliche Auswahl von fünf Ordnern nach zwei
Entfernungen ab. Die genaue Ursache ist ungeklärt. Nach Prüfung der verbliebenen
Objekte gelang die Aktion für die drei übrigen Ordner. Bei einem unabhängigen
Nachtest mit fünf neuen befüllten Ordnern wurden alle fünf in einer einzigen
Auswahl bestätigt. Der unmarkierte Kontrollinhalt blieb auch nach Prozesswechsel
identisch.

| Kontrollinhalt | SHA-256 |
| --- | --- |
| Hauptlauf | `a986223c93efbec64bd4d463949d0bee218e20a391356cd1cd4781187a7a0337` |
| Fünfernachtest | `9c7cd729e62db20dfca9924361d54d4426c5327c8f5fbaa5160468dd405f67c8` |

**Gesamtstatus bleibt offen.** Für die Nachweise im Anbieter-Papierkorb und
die Wiederherstellung der aktuellen Objekte fehlt eine bedienbare angemeldete
Browsersitzung. Kontrollobjekte und Testordner verbleiben für die Prüfung.
Die [älteren Nachweise](abnahme-723/linux-723.md) zu Sync, Browser und
Wiederherstellung gelten für die dort genannten Builds.

## Paket und Dateisysteme

* Privates amd64-Paket aus lokalem Commit `d6e17d899a6c1aa8bc221197de15db250d38ac55`,
  inhaltsgleicher GitHub-Baum `c72e7d3cba7e2a58bd7d11cf4e6827e43856a147`.
  SHA-256 `aeff327bc3116e12892a14ca9025a93c448286ee994be6bfd101b104bc6fb596`.
  109 Quelldateien im Manifest, Paketprüfung ohne Fehler. Private bestehende
  Google-Desktop-Registrierung erkannt. Keine neue Browserfreigabe geprüft.
  Entpackter X11-Kurztest bestanden. Nach Installation im isolierten Benutzerprofil
  kopierte F5 einen Ordner mit 40 Dateien zu je 2048 Byte. Strg+Z entfernte die
  Ausgabe aus der normalen Ansicht und erhielt alle 40 Dateien in der privaten
  Rücknahmeablage. Der anfängliche Test auf ein vollständig leeres Verzeichnis
  war zu streng. Der nachträgliche Vergleich derselben Ausgabe mit
  `verify_copy_undo` bestätigte Inhalt, Originale und leere Historie.
* [NTFS und exFAT](https://github.com/Niclas85/OpenCommander/actions/runs/52336523560)
  bestanden auf zwei neuen 64-MiB-Abbildern mit dem Linux-Dateimodul aus
  `c72e7d3c`. Je 20 Dateien, drei abgewiesene ungültige Namenspläne,
  Umbenennen, erneutes Öffnen der Historie, Rücknahme und SHA-256-Vergleich.
  Hardwareauswurf und NAS bleiben getrennt.
* [FILE-11](https://github.com/Niclas85/OpenCommander/actions/runs/52336010209/artifacts/18066349807)
  bestanden am Paket `b28cc64b` mit SHA-256
  `5cd2eb806258f35ccd0b4cf4d4f308d56735e87195fc3eeae1531e9511431c91`.
  Schreibschutz, voller Datenträger, Fortsetzen und Integrität geprüft.
* [Externe Dateigesten](https://github.com/Niclas85/OpenCommander/actions/runs/52334649394/artifacts/18067211621)
  und [Installation](https://github.com/Niclas85/OpenCommander/actions/runs/52334649394/artifacts/18065493751)
  am Paket `068f21ed` bestanden. Fünf Thunar-Teilprüfungen, Export nach
  Ristretto und sieben Installations- und Navigationsprüfungen. Nautilus bleibt
  für den aktuellen Stand separat offen.

## Automatisierung und Grenzen

Die 20 gezielten Nachtests zu Laufwerksanzeige, Transferansicht, Drag-and-drop
und OneDrive-Menü bestanden auf X11. Die vier Prüfungen für Baum und Ablageziel
bestanden nach Korrektur der Testgeometrie auch ohne Bildschirm. Die
13 Kontonamen- und Eigenschaftstests bestanden mit kontrollierten Antworten.
Die Zahlen überlappen und werden nicht zum Fallzähler addiert.

Die bisherige CI meldete einen Konflikt zwischen der Erhaltung der lokalen
Datei-ID beim Verschieben mit Ersetzen und der Unabhängigkeit der Ursprungsdaten
nach einer Unterbrechung. Dieser Sonderfall bleibt offen. Kein gezielter
FILE-14- oder F6-Wiederanlauf. Die lokalen Prüfungen belegen keine vollständige
Freigabe. Der öffentliche APT- und Snap-Stand blieb unverändert.
