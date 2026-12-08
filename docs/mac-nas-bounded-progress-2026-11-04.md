# NAS: begrenzte Fortschrittsdaten und bestehende Aufträge

Die echte QA55-Kopie des ursprünglichen D2-Umfangs (20.005 Dateien, über5GiB) zeigte einen erheblichen Schreibverstärker: ihr7.773.341Byte-Inventar mit20.011 Einträgen wurde pro1MiB Nutzdaten und pro Eintragszustand vollständig atomar neu geschrieben. Der separate1000-Einträge-Test r637 endet mit Exit1, weil bereits der erste Fortschrittsschritt das Inventar verändert. Der echte Auftrag wurde bestätigt pausiert; keine zweite Kopie wurde angelegt.

## Korrektur

`exclusive.json` bleibt als unverändertes version2-Inventar erhalten. Der zusätzliche `exclusive-progress-v1.bin` beginnt mit Formatkennung und SHA-256 des exakten Basisinventars. Danach folgen längenbegrenzte, sequenzielle, verkettete Prüfsummen-Datensätze mit ausschließlich veränderlichen Zuständen, Eintragsindex, Besitzflag, Offset, Abschluss und Metadatenbestätigung. Jeder Datensatz ist höchstens16KiB, die gesamte Datei höchstens256MiB. Quelle, Ziel, Namen, Größen, Inhaltsprüfsummen und ursprüngliche Attribute werden nicht als Fortschritt neu geschrieben.

Die bisherigen Schutzprüfungen bleiben bestehen: exklusives Erstellen und Besitzmarker, fsync der Zielbytes vor ihrem Fortschritt, vollständige Prüfung vorhandener Präfixbytes, vollständige Inhalts-/Attributprüfung, unveränderte Quelle und sichere Sicherungs-/Quarantänewege. Nur unter der bestehenden exklusiven Stagesperre darf ein beim Absturz unvollständig geschriebener letzter Datensatz entfernt werden. Reine Inspektion verändert nichts. Ein beschädigter vollständig vorhandener Datensatz, ein verändertes Basisinventar, Symlink oder FIFO wird abgelehnt. Nicht blockierende Lese-Öffnung verhindert das Hängen an einem FIFO; echte Netzwerk-Lesefehler behalten ihren Netzwerkfehler statt als erfundene Journalbeschädigung zu erscheinen.

Ein zusätzlich gefundener letzter-Block-Fall ist korrigiert: Sind nach einem Absturz bereits alle Bytes vorhanden, setzt die erfolgreiche vollständige Präfix-/Hashprüfung den dauerhaften Offset auf die Dateigröße, bevor der Abschluss gespeichert wird. Es muss dafür kein weiterer Datenblock geschrieben werden.

## Tatsächliche Prüfungen

- r645, Exit0:1000-Einträge-Inventar bleibt identisch, erster Block benötigt712Byte Log; kalter Prozess übernimmt einen unvollständigen letzten Datensatz sicher; tatsächlicher SIGKILL nach geflushten Zielbytes vor Checkpoint, einschließlich genau letztem Block; verifizierbarer Abschluss/Undo-Datensatz; alter version2-Zwischenstand; beschädigter Datensatz/Basis, Symlink und FIFO verweigern ohne Zieländerung.
- Realer SMB-Lauf r643, Exit0: Unicode/hidden/empty tree, Pause/neuer Prozess, veränderte Teilkopie, zwei konkurrierende Erstellungen, Ersetzen/Undo, Abbruch, verlorene Schreib-/Ersetzungs-/Quellbestätigung, Verschieben/Undo, Finder-Tags/FinderInfo/Resourcefork/Zeitstempel und Rückkopie. Explizite ACL auf diesem Server nicht vollständig unterstützt: sicher verweigert, Quelle erhalten. Keine neue Elements-/NTFS-Hardwareprüfung. Dieser physische Lauf bestätigt das neue Logformat vor den anschließenden leseseitigen Fehler-/FIFO-Härtungen; keine erfundene identische Quellhash-Zertifizierung.
- Aktueller gehashter r646, Exit0 und Quellen unverändert:15 lokale Abschluss-/Queue-Prüfausgaben sowie481 Cloud-Checkpoint-Prüfausgaben einschließlich Zusammenfassungen. Unter anderem private Eigentumsbeweise, Ersetzen/Undo, manipulierte Pläne, Pause/Neustart und tatsächlicher Prozessabbruch.
- QA56 r648 gebaut; r651 bestehendes isoliertes Entwicklungsprofil, vollständige strenge Signaturprüfung, ausschließlich QA-FSKit abgetrennt. Produktions-Build29 bleibt unverändert.

Der echte ursprüngliche Auftrag bleibt `2C3EDB71-8015-42F6-83DD-C37E937F448E`. Unabhängiger NAS-Lesetest bestätigt332.398.592 vorhandene Bytes exakt als Präfix der eigenen2GiB-Quelldatei (r647). Das NAS war bei diesem Lesen mehrere Minuten langsam; TCP445 war erreichbar. Keine neue Einbindung, kein Auswerfen, kein Neustart und kein erzwungenes Beenden erfolgten. Die spezifischen Lese-/Stat-Aufträge wurden weiter beobachtet und endeten regulär erfolgreich.

QA55 wurde normal beendet. QA56 findet denselben Auftrag pausiert bei6%; ausdrückliches Fortsetzen zeigt Copying mit Pause-Steuerung. Seine vollständige5GiB-Übertragung und unabhängige Prüfung sämtlicher Zieldateien stehen noch aus. Während der vorhandenen Präfixprüfung zeigt die Karte noch Copying ohne neue Bytefortschritte: präzisere Phase/Fortschrittsanzeige und zeitnahe Steuerungsprüfung innerhalb der Präfixschleife sind weitere konkrete Softwarefälle. Die neue echte Kopie darf deshalb noch nicht als vollständig abgenommen bezeichnet werden.

## Zweistündiger Cloud-Client-Lauf

r596 endet tatsächlich mit Exit0 nach7202,56 Sekunden; alle vier lang laufenden generischen Drive-Client-Testspuren bestehen1111 Zyklen, je291.241.984 verifizierte Bytes, Ausfälle/Pause/Fortsetzen und persistentes Undo. Ursprüngliche Quell-/Binärhashes bleiben im Abschlussbericht erhalten. Er ist ein kontrollierter Client-Lauf und bestätigt weder die später geänderte native OneDrive-Revisionmap noch die neue NAS-Implementierung, echte Internetprovider oder einen vierfachen D2-GUI-Dauerlauf. SAFE-06 bleibt entsprechend teilweise offen.

Keine Produktionsinstallation, kein Commit/Push/Release und keine Behauptung vollständiger158-Fälle-Abnahme aus diesen Ergebnissen.

Der zusätzliche echte Migrationsnachweis r652 endet regulär mit Exit0: Die neue Log-Kennung ist vorhanden und bindet exakt den SHA des alten7,7MB-Inventars. Die Kartenanzeige erreicht später419,4MB/5,37GB (7%, ein abgeschlossener Eintrag), derselbe Auftrag läuft weiter. Die während aktiven SMB-Schreibens gelieferte Pfad-Stat-Größe481B ist kein Beweis einer aktuellen vollständigen Loglänge und kein Übertragungszähler. Ein eigener einsekündiger Prozess-Sample r653 bestätigt den wartenden Worker in `pread` der bestehenden Präfixprüfung; die native Oberfläche antwortet weiterhin. Es wurde kein zweiter Auftrag gestartet und kein Dateibesitz durch bloß gleiche Namen/Bytes neu vergeben.


## Fortsetzung: Steuerung, Auftragsbindung und verlorene Verschiebe-Antwort

- r655 reproduziert Exit1: Pause/Abbrechen wurde erst nach dem vollständigen vorhandenen Präfix beachtet. r658 besteht Exit0: Präfix-, Quell-/Zielhash- und Metadatenprüfung beachten Steuerung zwischen Blöcken; geprüfte Bytes werden getrennt von kopierten Gesamtbytes angezeigt. Eine bereits abgeschlossene Prüfung einer einzelnen Datei ist kein100%-Gesamtabschluss. Ein laufender Betriebssystemaufruf bleibt bis zur Rückkehr nicht unterbrechbar.
- r660 reproduziert Exit133: Ein gültiger, aber zu anderen Quell-/Zielpfaden gehörender Wiederaufnahmestand konnte ein fremdes Testziel veröffentlichen, bevor die äußere Quittierungsprüfung scheiterte. Die Warteschlange prüft nun die gespeicherten Pfade und Verschiebe-/Ersetzungsbefugnisse vor dem Fortsetzen. r661 besteht Exit0 für Datei-, Baum- und NAS-Engine. Kein Hash-/Eigentumsbeweis wurde entfernt.
- r662 reproduziert Exit133: Nach erfolgreicher Quellaufbewahrung und verlorener NAS-Antwort konnte Abbrechen im wieder geöffneten Auftrag einen abgeschlossenen Move ohne Quittung/Undo verbergen. r665 besteht Exit0: Ein nachgewiesener abgeschlossener Move wird vollständig verifiziert und erhält genau seinen bestehenden Undo-Beweis. Vor dem Move startet Abbrechen keine Kopie. Bei nicht erreichbarem Wiederaufnahmestand bleibt die Abbruchabsicht reserviert/pausiert über das erneute Öffnen erhalten; ausschließlich ausdrückliches Fortsetzen prüft diesen Abbruch, statt neue Kopierarbeit zu starten. Der Test entfernt dazu nur seinen eigenen Stage-Pfad vorübergehend; dies simuliert Nichterreichbarkeit, keinen echten abgezogenen NAS-Server.
- Die neuen Prüfungen betreffen zunächst die aktuellen Quellen. Die weiterhin laufende QA56 verwendet noch den vorherigen Binärstand und denselben echten5GiB-NAS-Auftrag. Letzter sichtbarer Fortschritt885MB/5,37GB (16%,1/20005Dateien). Keine doppelte Übertragung und kein App-Neustart wurden dafür ausgelöst.
- r666 führt die aktuellen NAS-Journal-, Karten-, Abschluss-/History- und Cloud-Checkpoint-Suiten aus. Maßgeblich sind deren einzelne terminale Ergebnisse und der gehashte Abschlussbericht; ein gestarteter Lauf ist kein bestandenes Ergebnis.

Die vollständige ursprüngliche NAS-D2-Zielprüfung, die158-Fälle-Abnahme und die Produktionsinstallation bleiben getrennte Abschlussbedingungen.

r666 ist nun vollständig beendet: alle vier Suiten Exit0 und unveränderte gehashte Quellen. NAS29, Karten7, Abschluss15 und Cloud481 PASS-Zeilen einschließlich Zusammenfassungen sind Umfangshinweise, keine158 manuellen Freigaben. Finaler Catalyst-Buildr671 und isolierte QA-Signierungr672 enden ebenfalls mit Exit0. Letzter echter QA56-Fortschritt951,1MB/5,37GB (17%,1/20005Dateien); sein kompletter Readback bleibt offen.


## Aktueller realer NAS-Lauf und QA59

r674 endet tatsächlich mit Exit0 nach rund26Minuten auf der echten Freigabe. Unicode/hidden/leere Verzeichnisse, neue-Prozess-Wiederaufnahme, manipulierte Teilkopie, zwanzig gleichnamige Zwei-Auftrags-Rennen, Ersetzen/Undo, Abbrechen, verlorene Schreib-/Ersetzungs-/Quellaufbewahrungsantworten und Metadaten-Roundtrip bestehen. Nicht unterstützte explizite ACLs wurden sicher vor dem Move abgewiesen; keine vollständige ACL-Unterstützung behaupten. Kein Elements-Argument wurde übergeben. Die gehashte NAS-Quelle blieb während dieses Laufs unverändert.

Nach bestandenen aktuellen Regressionen wurde genau derselbe große D2-Auftrag einmal geordnet bei1.412.431.886/5.369.669.134Bytes pausiert. QA56 endete normal, QA59 wurde mit gleichem privatem Root/identischer bestehender QA-Signieridentität gestartet. Der Auftrag blieb pausiert ohne automatisches Kopieren. Die zusätzlich geprüfte kalte History-Wiederöffnung fand während dieser gespeicherten Pause statt; kein weiterer NAS-Datenstart und kein mehrfaches Neuaufbauen des Präfixes für diese UI-Schritte.

Danach wurde derselbe Auftrag ausdrücklich fortgesetzt. Die reale Karte zeigt jetzt „Gespeicherte Teildaten prüfen“, bereits kopiert1,41GB/5,37GB und Gesamtfortschritt26%, getrennt von zuletzt66,1MB/1,41GB geprüften Präfixbytes (4%). Vollständige5GiB-Übertragung und unabhängige Prüfung aller20005Zieldateien bleiben offen. Keine vollständige NAS-Abnahme aus diesem Zwischenstand ableiten.
