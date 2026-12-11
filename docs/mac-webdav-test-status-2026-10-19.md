# WebDAV live test: explicitly deferred

User permitted skipping the test if setup/simulation is not suitable.

Read-only checks against authorized NAS 192.168.0.22:
- SMB Test share is mounted at /Volumes/Test.
- TCP 5005/5006 unavailable; no service detected at these usual WebDAV ports.
- HTTP 8080 returns 501 for OPTIONS and Depth: 0 PROPFIND.
- HTTPS 443 is reachable but certificate verification fails (self-signed).
  Verification was not bypassed; no credentials were transmitted.

NAS WebDAV acceptance is **not performed**, not passed. No NAS settings changed.
A different configured port/path could exist; these probes do not prove that
the NAS has no WebDAV capability. A local simulation would only test a local
server and would not certify this NAS, TLS trust or real-account behavior.

Native WebDAV feature parity remains open separately from this deferred live
test. Skipping the test does not establish implementation or full Linux parity.

## 10. Dezember 2026 – Nachtest auf macOS mit Build 703

Geprüft wurde eine isolierte Kopie der installierten Mac-App mit einem lokalen
WsgiDAV-Testserver auf 127.0.0.1 und kleinen synthetischen Dateien.

| Prüffall | Ergebnis |
| --- | --- |
| Anmeldung am Testserver | Falsches Passwort ergab HTTP 401. Korrekte Anmeldung und Ordnerliste über PROPFIND ergaben HTTP 207. |
| WebDAV-Dateioperationen am Testserver | Unicode-Datei herunterladen, Ordner erstellen, hochladen, kopieren, umbenennen und löschen bestanden über HTTP. Hin- und Rückübertragung waren bytegleich. Nach dem Löschen lieferte der Server HTTP 404. |
| «Mit Server verbinden» in der Mac-App | WebDAV ist im Protokollmenü nicht verfügbar. |
| In macOS eingebundene WebDAV-Freigabe in der Mac-App öffnen | macOS legte einen authentifizierten `webdav`-Mount an. Beim Öffnen des Mountpfads blockierte OpenCommander. Auch ein separater `ls`-Aufruf auf demselben Mount hing. Das Prozess-Sample zeigt einen synchronen `stat`-Aufruf im UI-Thread über `showGoToFolderDialog` und `CommanderTools.searchDirectory`. Der parallel ausgeführte direkte PROPFIND blieb erfolgreich. |

Der Test-Mount, die isolierte App und der lokale Server wurden beendet.
Für Windows und Linux lässt sich der Oberflächenfall mit einem temporären
WebDAV-Mount reproduzieren, dessen Dateisystemzugriff stockt. Die Anwendung
soll bedienbar bleiben und den Abbruch der Navigation ermöglichen. Für den
regulären App-Dateitest sind ein funktionierender Mount oder ein nativer
WebDAV-Client nötig. NAS, pCloud und HTTPS-Vertrauensprüfung bleiben offen.

### Debug-Nachtest vom 10. Dezember 2026

- Die Mac-App prüft Pfade aus «Gehe zum Ordner» jetzt vollständig im
  Hintergrund. Nach 15 Sekunden verwirft sie den Navigationsauftrag und
  meldet die Zeitüberschreitung. Eine verspätete Antwort kann die inzwischen
  gewählte Position nicht überschreiben. Die Kernelabfrage für die
  Netzwerk-Mounts standardisiert keine URL über das Dateisystem. Der
  lokale Startvolume-Name wird unabhängig von Foundation-Mountmetadaten
  gelesen, weil ein blockierter Mount auch diese Abfrage im App-Start aufhielt.
- In der signierten Test-App wurde ein bisher unbekannter Ordner auf einer
  authentifizierten lokalen WebDAV-Freigabe geöffnet, während ihr Server
  vorübergehend angehalten war. Die Zeitüberschreitung erschien sichtbar.
  Anschliessend öffnete dasselbe Fenster sofort den lokalen Testordner
  und zeigte dessen Datei. Der automatisierte Test bestätigt zusätzlich,
  dass ein verspäteter Hintergrundaufruf die lokale Auswahl nicht ersetzt.
- Am Mac-Mount selbst waren Lesen und Schreiben nach erfolgreicher
  Authentifizierung bytegleich. Auf der Gastfreigabe wurden zusätzlich
  Ordnererstellung, Umbenennung und Löschen am Mount nachgewiesen.
  Der Dateilisten-Nachweis innerhalb der isolierten App bleibt offen.
  Das macOS-Schutzprotokoll zeigt während der Dateiliste des ersten
  Testbuilds eine ausstehende Netzwerkvolume-Freigabe. Auch im signierten
  Nachtest wurde keine vollständig geladene WebDAV-Dateiliste beobachtet.
- Beide Test-Mounts wurden ausgehängt. Direkte WebDAV-Einrichtung,
  pCloud und NAS bleiben offen.

## 11. Dezember 2026 – WebDAV im Verbindungsdialog

Unter **Verbindungen → Mit Server verbinden → WebDAV** kann eine vollständige
HTTPS-Adresse oder ein Hostname eingegeben werden. Bei einem Hostnamen
verwendet OpenCommander HTTPS. macOS bindet die Freigabe ein und übernimmt die
Anmeldung. Benutzername und Passwort gehören weder in die Adresse noch in
die Befehlszeile. Klartext-HTTP ist auf lokale Loopback-Tests beschränkt.

- Der Mac-Catalyst-Build bestand. Der native Integrationstest verwendete
  dieselbe Mount-Brücke, Ordnerauflistung und Kopierroutine wie die App.
  Einbinden, Erkennen als Netzwerkort, Auflisten, bytegleiches Kopieren in
  beide Richtungen, Umbenennen, Löschen und Trennen bestanden.
- Ein isolierter HTTPS-Testserver mit selbstsigniertem Zertifikat wurde vom
  nativen Mountwerkzeug im Modus ohne Dialoge abgewiesen. Am echten
  pCloud-EU-Endpunkt war die Zertifikatsprüfung erfolgreich. Der anonyme
  PROPFIND erhielt erwartungsgemäss HTTP 401. Der pCloud-Konto-Login und
  Dateioperationen am echten Konto stehen aus.
- Am NAS waren die geprüften Ports 5005 und 5006 nicht erreichbar. Auf 443
  antwortete ein Server mit einem selbstsignierten Zertifikat. Die Prüfung
  endete dort vor der Authentifizierung. Für einen NAS-Nachtest werden die
  eingerichtete WebDAV-Adresse und ein vertrauenswürdiges Zertifikat benötigt.
- Der gesperrte Mac blockierte die sichtbare Prüfung des neuen Dialogs und
  der Dateiliste. Die installierte Version wurde für den Test nicht ersetzt.

Zur Wiederholung des automatisierten Tests einen entbehrlichen
WebDAV-Gastserver mit Schreibzugriff nur an `127.0.0.1` binden. Im
freigegebenen Ordner muss `WebDAV-Fixture.txt` mit dem Inhalt
`WebDAV local test` und abschliessendem Zeilenumbruch liegen. Den Lauf mit
`sh tests/run-remote-tests.sh --webdav-fixture http://127.0.0.1:PORT/`
starten. Er erzeugt eigene Testdateien mit Zufallsnamen und trennt die
Testfreigabe am Ende.

### Sichtbare Abnahme und pCloud-EU-Nachtest am 11. Dezember 2026

- In der Mac-App wurde WebDAV im Verbindungsdialog ausgewählt. Der Dialog
  wies eine externe HTTP-Adresse mit der HTTPS-Fehlermeldung ab.
  Der lokale WebDAV-Testserver wurde über denselben Dialog verbunden,
  in der Dateiliste angezeigt und aus der Leiste «Orte» getrennt.
- Die pCloud-EU-Verbindung wurde mit dem macOS-Anmeldedialog im Finder
  hergestellt. Die App zeigte ihren eigenen Testordner auf der
  authentifizierten Freigabe an und kopierte eine Unicode-Testdatei
  per F5 bytegleich auf APFS. Der erste Verbindungsversuch allein
  über OpenCommander lieferte für das zuvor nicht eingebundene Konto
  keinen Anmeldedialog. Der Korrekturstand erkennt denselben bereits
  eingebundenen HTTPS-Endpunkt und nennt bei Fehlern den Finder-Anmeldeweg.
- Beim ersten Upload blockierte pCloud beziehungsweise der macOS-Treiber
  die Umbenennung des noch geöffneten Auftragsjournals mit EBUSY. Eine
  gezielte Prüfung im eigenen Ordner ergab auch ENOTSUP für RENAME_EXCL
  bei geschlossener Quelle und fehlendem Ziel. Der Korrekturstand verwendet
  für WebDAV-Ziele den vorhandenen Kopierpfad mit temporärer Ablage. Eine
  geschlossene Testdatei liess sich daraus mit FileManager bytegleich
  veröffentlichen. Dieser Pfad verwendet die normale Konfliktabfrage
  und das normale Rückgängig der App, ohne dauerhaftes Kopierjournal.

Build 704 bestand den sichtbaren pCloud-EU-Nachtest. Die App kopierte die
eigene Upload-Datei per F5 in den eingebundenen pCloud-Testordner und lud
eine separate Unicode-Datei per F5 auf APFS herunter. Beide Ergebnisse
wurden byteweise mit den Quellen verglichen. Der WebDAV-Dialog öffnete
die bestehende pCloud-EU-Freigabe auch mit der Adresse ohne abschliessenden
Schrägstrich. Der eigene Testordner wurde anschliessend entfernt.

Der geprüfte Build 704 erhielt ein Apple-Notarisierungsticket und wurde in
`/Applications/OpenCommander.app` installiert. Die Qualitätsprüfung der
installierten Signatur, des Tickets und der vollständigen NTFS-Komponenten
bestand. Nach dem Start zeigten sich das Hauptfenster und der WebDAV-Eintrag
im Verbindungsdialog. Die Mac-Startsitzung blieb dieselbe.

### Direkte WebDAV-Anmeldung am 11. Dezember 2026

Der WebDAV-Dialog zeigt jetzt Benutzername und Passwort. Bei pCloud Europa
wird als Server `https://ewebdav.pcloud.com` verwendet. Die macOS-WebDAV-
Implementierung erhält die Anmeldedaten über einen privaten
Dateideskriptor. OpenCommander entfernt den Dateinamen, bevor es die
Anmeldedaten hineinschreibt, und speichert sie weder im Profil noch in
der Historie. Die native TLS-Prüfung bleibt aktiv. Ein selbstsignierter
HTTPS-Testserver wurde auch über den Anmeldepfad abgewiesen.

Eine bereits eingebundene Freigabe lässt sich mit leeren Anmeldefeldern
erneut öffnen. Bei eingegebenen Zugangsdaten fordert OpenCommander zuerst
zum Trennen der Freigabe auf, damit ein alter Mount keine neue Anmeldung
vortäuscht. Ein lokaler WebDAV-Testserver mit Digest-Anmeldung kann mit
`OPENCOMMANDER_WEBDAV_FIXTURE_AUTH=1` und dem oben beschriebenen
`--webdav-fixture`-Aufruf geprüft werden. Das entbehrliche Testkonto
verwendet `oc-webdav-fixture` und `dedicated-test-only`.

Der authentifizierte lokale Integrationstest hat die falsche Anmeldung mit
der vorgesehenen Anmeldemeldung abgewiesen. Mit den gültigen Testdaten
bestanden Einbinden, Netzwerkerkennung, Auflisten, bytegleiches Kopieren
in beide Richtungen, Umbenennen, Löschen und Trennen.

Build 705 verband sich mit dem echten pCloud-EU-Konto direkt aus dem
OpenCommander-Dialog. Die vorherige Finder-Einbindung war getrennt.
Der neue OpenCommander-Mount wurde über das System und im Dateifenster als
«WebDAV (Sicher) · Lesen/Schreiben» verifiziert. Die App kopierte eine eigene
51-Byte-Datei zur Freigabe und eine andere 53-Byte-Datei zurück nach APFS.
Beide Ergebnisse stimmten byteweise mit den Quellen überein. Der eigene
Testordner wurde entfernt, die pCloud-Verbindung blieb eingebunden.

Der Developer-ID-Build 705 wurde von Apple notarisiert, in Programme
installiert und gestartet. Im installierten Build wurden der WebDAV-
Dialog und seine Anmeldefelder sichtbar bestätigt. Die Mac-Startsitzung
blieb dieselbe.
