# Eingereichter Google-Drive-Nachweis

## Status am 27. Dezember 2026

Das Überprüfungscenter im Projekt `opencommander-511504` zeigt fünf abgeschlossene Schritte. Schritt 6 «Funktionen der App» steht auf Fehler. Google verlangt ein Demovideo, das die Funktionsweise der App ausreichend zeigt. Die veröffentlichte Store-Version enthält den registrierten Desktop-Client «OpenCommander Linux Desktop». Eine gültige Clientregistrierung allein erteilt keine Google-Freigabe für die angefragten Bereiche.

Für den Ersatznachweis eine zusammenhängende Aufnahme mit einem autorisierten separaten Testkonto verwenden. Im Browser App-Name und tatsächlich angefragten Drive-Bereich sichtbar machen. Anschliessend ohne Schnitt die Dateiliste und die beantragten Aktionen an synthetischen Dateien zeigen, einschliesslich eines vor der Anmeldung angelegten Dokuments. Den Abbruch bei einer von Google blockierten Anmeldung beachten. Google fordert nach der Korrektur eine Antwort im bestehenden Thread mit dem Trust-and-Safety-Team.

[Google-Überprüfungscenter](https://console.cloud.google.com/auth/verification?project=opencommander-511504) · [Googles Anforderungen an die App-Überprüfung](https://support.google.com/cloud/answer/13804565)

## Ursprüngliche Einreichung

Stand: 14. Oktober 2026. Projekt `opencommander-511504`, vorhandener nativer
Desktop-Client „OpenCommander Linux Desktop“, gemeinsame Windows-/Linux-App.
Produktionsmodus, Domaininhaberschaft und veröffentlichtes Branding sind
bestätigt. Der eingeschränkte Scope `https://www.googleapis.com/auth/drive`
ist noch nicht genehmigt. Der vollständige Antrag wurde am 14. Oktober 2026
eingereicht; die Konsole bestätigt den Eingang beim Trust-and-Safety-Team und
zeigt „Der Datenzugriff Ihrer Anwendung wird überprüft“.

## Vorbereitete Datennutzung

Kategorie: **Drive-Produktivität**. Kein zusätzlicher Scope ist vorgesehen.

Scope-Begründung (941 Zeichen; passend zum 1000-Zeichen-Feld der Konsole):

> OpenCommander is an open-source desktop file manager for Windows and Linux. Users browse their existing Drive folders, read and upload files, copy or move files between local storage and Drive, rename and delete selected items, undo supported changes and create or revoke sharing links. These actions are explicitly initiated by the user. The drive.file scope cannot list or manage arbitrary pre-existing files that were not created or individually opened with this app, so it cannot support a general file manager. The app uses the native Desktop OAuth client and a local rclone backend. OAuth tokens and caches stay in the local user profile. Drive contents and metadata are exchanged directly with Google or with another user-selected destination during an explicit transfer. There is no OpenCommander server receiving account data, no advertising use, sale or AI training. The public privacy policy explains data handling and revocation.

## Verfahren für ergänzende Aufnahmen

Die Konsole verlangt ausdrücklich einen **YouTube-Link**. Das Video muss die
tatsächliche Browser-Zustimmung zeigen; falls Google den Hinweis auf die ungeprüfte
App einblendet, diesen mit aufnehmen. App-Name und öffentliche Desktop-Client-ID
müssen erkennbar sein. Die Zustimmungssprache soll Englisch sein.
Keine Passwörter, Tokens, Codes oder persönlichen Drive-Dateien aufnehmen.

1. Separates lokales Abnahmeprofil und ausschließlich eigene synthetische
   Testdateien verwenden; das vorhandene Benutzerprofil nicht überschreiben.
2. Im Browser den tatsächlichen Desktop-OAuth-Zustimmungsprozess zeigen.
   Die öffentlichen Links zur Homepage und Datenschutzerklärung erläutern.
3. In der App den vorbereiteten Testordner öffnen. Auflisten, Lesen/Download,
   Upload, Umbenennen, Rückgängig und einen Freigabelink mit Aufhebung zeigen.
   Bestehende, außerhalb der App erzeugte Testdateien demonstrieren, weshalb
   `drive.file` für allgemeine Dateiverwaltung nicht genügt.
4. Direkten lokalen Zugriff über rclone, lokale Token-Ablage und Widerruf beim
   Anbieter erklären. Keine private Token-Datei öffnen.
5. Aufnahme vor Veröffentlichung prüfen; einen vorhandenen Herausgeberkanal
   verwenden. Ein öffentlich zugängliches, nicht gelistetes Video ermöglicht
   Google die Prüfung, ohne es im Kanalfeed zu bewerben.
6. Erst den tatsächlichen Videolink in die Konsole eintragen, Datennutzung und
   Begründung speichern, Antragsübersicht prüfen und vollständigen Antrag senden.
   Etwaige neue Vertrags-/Sicherheitsprüfungsanforderungen separat bewerten.

## Veröffentlichter Nachweis

`windows/build/google-verification-video/OpenCommander-Google-OAuth-Demo.mp4`:
118 Sekunden (1:58), 14 kommentierte Szenen, H.264; vollständig ohne Decodierfehler
geprüft. Es handelt sich um eine Schrittfolge aus tatsächlich aufgenommenen
Screenshots, keine kontinuierliche Bildschirmaufnahme. Die Titelseite sagt dies
ausdrücklich. Keine simulierten Anwendungsschirme oder fremden Drive-Dateien.
Kontoangaben und lokale Profilpfade sind verdeckt.

Die Aufnahme zeigt den vorhandenen Desktop-Client und den echten OAuth-Ablauf.
Beim bereits autorisierten Testkonto zeigte Google die bestehende Drive-
Berechtigung; ein Warnbildschirm wurde in diesem Ablauf nicht eingeblendet.
Die App-Demo verwendet den installierten, korrigierten Windows-Build. Upload,
Download (82 Byte, bytegenau geprüft), Umbenennen und Rückgängig nach
Verzeichnisaktualisierung sowie die Umbenennung einer vor der Anmeldung
vorhandenen synthetischen Drive-Datei sind bestätigt.

Das Video wurde mit ausdrücklicher Benutzerfreigabe einschließlich der
YouTube-Zustimmung auf dem vorhandenen Kanal „Nikki Haenggi“ als **Nicht gelistet**
veröffentlicht: https://youtu.be/LQkSLbaxRpg . Jeder mit dem Link kann es ansehen.
YouTubes Vorprüfung meldete keine Urheberrechtsprobleme. Der Link, die Kategorie
und die Scope-Begründung sind in Google gespeichert und Teil des eingereichten
Antrags. Die ergänzenden Angaben erläutern ausdrücklich die Screenshot-Schrittfolge
und das bereits autorisierte Testkonto; ein Warnbildschirm wird nicht behauptet.

Google entscheidet über die Anerkennung und kann ergänzende Aufnahmen verlangen.
Die Konsole nennt für die erste Kontakt-E-Mail 3–5 Tage und für die Prüfung
4–6 Wochen; dies sind Angaben des Dienstes, keine garantierten Fristen.
Der finale Fragebogen enthält die Kenntnisnahme einer jährlich zu erneuernden
CASA-Sicherheitsbewertung für eingeschränkte Scopes. Es wurde keine Bewertung
gebucht, kein Prüfer beauftragt und keine Zahlung veranlasst. Google informiert
im weiteren Verfahren über die erforderlichen Schritte. Die Einreichung ist
keine Scope-Genehmigung; Warnhinweise und Nutzerobergrenze bleiben zu beachten.
