# Offene Windows-Abnahme vom 16. Dezember 2026

Die praktische Matrix führt 158 Fälle. Davon sind 131 bestanden und 27 teilbelegt. Die folgenden Voraussetzungen ergeben sich aus dem Soll und den bereits vorhandenen Paketbelegen. Die automatisierten Tests haben eine eigene Auswertung. [Praktische Prüffälle](windows-acceptance-cases.csv)

| Fall | Fehlender Nachweis und Voraussetzung |
| --- | --- |
| START-02 | Offizielles Installationspaket in einem separaten Windows-Testkonto installieren, über dessen reguläres Startmenü starten und die echte Ordnerzuordnung vergleichen. |
| START-03 | Im separaten Windows-Testkonto über die App zustimmen, einen Ordner im echten Explorer öffnen und die ursprüngliche Zuordnung wiederherstellen. |
| START-07 | Einstellungen und Start mit zuletzt fehlendem Ordner nach Prozessneustart im separaten Windows-Testkonto prüfen. Die lokale Wiederherstellung von Einstellungen und Baumweiten ist bereits belegt. |
| START-08 | App-Wechsel im separaten Windows-Testkonto mit einer Kopie des bereinigten alten Profils, pausiertem Auftrag und Historie durchführen. |
| START-09 | In einem vorhandenen separaten Windows-Gast den benötigten optionalen Windows-Dienst gezielt unverfügbar machen und die Bedienbarkeit prüfen. Die ffmpeg-Variante ist belegt. |
| PLACE-06 | Gesundes USB-Medium mit einer Person am Gerät wieder anschliessen, während die Orts-Ziehgeste aktiv bleibt. Reihenfolge nach Loslassen prüfen. |
| REC-03 | Separaten Windows-Gast mit D2-Testjournal und eigenem Ziel für den erzwungenen Prozessabbruch während einer laufenden Kopie bereitstellen. |
| REC-06 | Im separaten Windows-Gast einen eigenen D2-Zwischenstand verändern und die Sperre sichtbar im Paket prüfen. |
| REC-07 | Im separaten Windows-Gast die Quelle eines pausierten D2-Auftrags ändern und die unveränderten Daten sowie die Wiederaufnahmesperre prüfen. |
| REC-08 | Separater Windows-Gast mit einem D2-Journal und kontrolliert trennbarer Quelle oder trennbarem Ziel. Die physische Datenträgervariante benötigt zusätzlich ein gesundes entbehrliches Medium. |
| REC-09 | Zwei gesunde entbehrliche Medien, eine Person zum Wechsel und derselbe Laufwerksbuchstabe für das Ersatzmedium. Die vollen D2-Fehlerschritte gehören in den separaten Windows-Gast. |
| REC-10 | Separater Windows-Gast für einen erzwungenen Prozessabbruch genau nach verifizierter Zielkopie und vor Ende der Löschbereinigung beim Verschieben. |
| REC-11 | Separater Windows-Gast mit D2 und kontrolliert abtrennbarem Ziel. Abbruch bei getrenntem Ziel speichern und nach Wiederverbindung die gezielte Bereinigung prüfen. |
| AUTH-01 | Dedizierte OneDrive-, Google-Drive- und Dropbox-Testkonten für frische Browser-Zustimmung und Dateiliste im aktuellen Paket. |
| AUTH-04 | Dediziertes OneDrive-Testkonto, das tatsächlich mehrere Speicher anbietet. Eigenen Hauptspeicher auswählen und die Auswahl nach Neustart prüfen. |
| AUTH-06 | Isoliertes Apple-Testkonto mit Gerätebestätigung für falschen Code, abgelaufene Sitzung und verweigerten iCloud-Webzugriff. |
| AUTH-09 | Zweiter registrierter Google-OAuth-Client und separates Google-Testkonto für neue Zustimmung beim Clientwechsel und anschliessende Dateiliste. |
| CLOUD-05 | Dedizierter Anbieter-Testzugang, dessen Autorisierung tatsächlich widerrufen werden darf und der anschliessend wieder angemeldet werden kann. Die Microsoft-Widerrufsvariante ist ausdrücklich offen. |
| CLOUD-09 | Dediziertes Anbieter-Testkonto, dessen Richtlinie die geforderte Linkfreigabe tatsächlich verbietet. Beim Erstellen und Widerrufen eigener Links liegen bereits Live-Belege vor. |
| DEVICE-01 | Echtes iPhone mit Datenkabel, entsperrtem Gerät, Gerätefreigabe und entbehrlicher Testaufnahme. Medienzugriff und Aktualisierung beim Abziehen prüfen. |
| DEVICE-02 | Gesundes entbehrliches physisches USB-Medium mit einer Person zum Wiederanschluss. Im aktuellen Paket sicheren Auswurf im Leerlauf und erneutes Öffnen prüfen. |
| DEVICE-03 | Gesundes entbehrliches Wechselmedium und eine Person am Gerät für den kontrollierten Verlust während der Kopie. Für den ergänzenden Nachtest ein nativ eingebundenes eigenes NTFS-Testabbild bereitstellen. |
| DEVICE-04 | Eigenes nativ schreibgeschützt eingebundenes NTFS-Testabbild. Die letzte Einbindung scheiterte mit HRESULT 0x80070522. Der beschreibbare NTFS-Teil ist belegt. |
| DEVICE-05 | Separater Windows-Gast und ein gezielt unbrauchbares, entbehrliches Testabbild für den nativen Mountfehler. |
| DEVICE-06 | Gesundes natives exFAT-Testvolume für D1, Namensgrenzen, Unicode und SHA-256 mit dem aktuellen Paket. Für die verbleibende Read-only-Variante ein entsprechend eingebundenes eigenes Testabbild. |
| MEDIA-09 | Dedizierte Dropbox- und iCloud-Testordner mit synthetischem Video über 2 GiB für die Live-Grenzprüfung. |
| SAFE-06 | Vorhandener separater Windows-Gast mit vier unabhängigen SMB-Testzielen, D2, kontrollierbarem Gastnetz und mindestens zwei Stunden Laufzeit. Für alle Enddaten die SHA-256 prüfen. |

Der Abgleich ergab unter diesen 27 Fällen keinen bisher unbelegten reinen Offline-Fall der normalen Oberfläche, der auf dem vorhandenen Host ohne zusätzliche Voraussetzungen abgeschlossen werden kann. Ein weiteres isoliertes Profil im aktuellen Windows-Konto würde die geforderte Prüfung im separaten Windows-Benutzerkonto nicht abdecken. Mit dem separaten Benutzerkonto lassen sich START-02, START-03, START-07 und START-08 angehen. Ein vorhandener separater Windows-Gast kann zusätzlich mehrere Wiederaufnahmefälle sowie SAFE-06 abdecken.
