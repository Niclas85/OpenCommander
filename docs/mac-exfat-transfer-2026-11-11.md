# exFAT-Kopiervorgang unter macOS

DEVICE-06 verlangt die Prüfung von D1 auf ext4, exFAT, NTFS und SMB. Für exFAT wurde ein eigenes 64-MiB-Abbild erzeugt und als virtuelles Gerät verifiziert. Der Versuch verwendete den regulären Kopiermotor `DurableFileCopy` aus dem aktuellen Quellstand.

Die Kopie der ersten regulären Testdatei scheiterte bei der Veröffentlichung mit POSIX-Fehler 45 (`ENOTSUP`). Nach dem erneuten, schreibgeschützten Einbinden enthielt der private Ordner weiterhin die Teildatei und das Auftragsjournal mit Zustand `paused`. Die Quelldatei war unverändert und unter dem öffentlichen Zielnamen war keine Datei angelegt worden.

Ein unabhängiger Aufruf von `renamex_np` mit `RENAME_EXCL` schlug auf demselben Abbild mit demselben Fehler fehl. Das Synchronisieren des Zielordners per `fsync` funktionierte. Der Versuch, dieses Abbild über `mount -F -t exfat` einzubinden, wurde vom System abgelehnt.

Die exklusive Neuanlage mit `O_EXCL` verweigerte dagegen einen Namen, der sich nur in der Groß- und Kleinschreibung unterschied. Eine eigene Testdatei mit Attribut zur Besitzprüfung ließ sich synchronisieren und nach erneutem Einbinden samt Attribut und exaktem Inhalt lesen.

Der vorhandene exklusive NAS-Kopiermotor lehnte ein Journal auf exFAT als ungültig ab. Mit einem privaten APFS-Journal ließ sich derselbe Kopiermotor bei 1 MiB anhalten. Nach dem erneuten Einbinden und Start in einem neuen Prozess stoppte er mit der Meldung, dass das Ziel erforderliche Metadaten oder Sicherheitsmerkmale nicht erhalten kann. Dieser Kopierweg ist daher für exFAT noch nicht freigegeben. Die Produktion verwendet weiterhin den bisherigen Kopiermotor.

Ein unabhängiger Berechtigungstest bestätigte eine weitere Einschränkung. `fchmod` meldete für `0644`, `0600` und `0444` jeweils Erfolg, obwohl der tatsächlich gelesene Modus `0777` blieb. Das Ergebnis trat mit und ohne die Mountoption `noowners` auf. Ein künftiger Kopierweg muss diese Abweichung beim Prüfen der Metadaten berücksichtigen.

Die Nachweise liegen in `exfat-device-raw-r1460.log`, `exfat-diagnose-r1460.log`, `exfat-verify-r1460.log`, `exfat-fskit-r1458.log`, `exfat-claim-r1461.log`, `exfat-exclusive-r1462.log`, `exfat-exclusive-local-r1463.log` und `exfat-metadata-r1464.log` bis `r1465.log` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`.

## Metadaten und Wiederaufnahme

Bei der Untersuchung r1467 waren die Datei-Hashes bereits gleich. exFAT meldete jedoch Modus `0777` statt `0644` und rundete den Änderungszeitpunkt auf 10 Millisekunden. Der Erstellungszeitpunkt wurde auf diesem Mac sekundengenau gelesen. Der Kopiermotor speichert die ursprünglichen POSIX-Modusbits und die genaue Zeit in den bereits verwendeten portablen Attributen. Er übernimmt die gespeicherte Zeit nur, wenn sie zu beiden aktuell gelesenen nativen Zeitstempeln passt. Die Modusbits dienen der späteren Rückkopie auf ein geeignetes Dateisystem.

Der reproduzierbare Lauf `sh tests/run-exfat-transfer-tests.sh` formatiert ausschließlich ein frisch angelegtes und verifiziertes 64-MiB-Abbild. Lauf r1472 pausierte eine Kopie bei 1 MiB und setzte sie nach vollständigem Aushängen mit einem neuen Prozess fort. Die 3-MiB-Datei war bytegleich. Nach einer Rückkopie auf APFS stimmten Inhalt und Metadaten mit der Quelle überein. Ein Unicode-Namenskonflikt mit anderer Groß-/Kleinschreibung erhielt das vorhandene Ziel. Auch ein Ordner mit einer leeren Unicode-Datei wurde kopiert. Lauf r1474 wiederholte diese Prüfungen auf einem weiteren frischen Abbild und bestätigte, dass eine erst nach dem Anlegen des Journals entstandene Zieldatei mit abweichender Schreibweise ebenfalls unverändert blieb. Der NAS-Journal-Test r1473 bestand mit 51 PASS-Zeilen.

## Rückgängig mit privatem Journal

Für eine Kopie ohne Ersetzen bindet der Auftragsnachweis das private APFS-Journal an seinen ursprünglichen Ordner und an die exFAT-Volume-ID. Beim Rückgängig prüft der Kopiermotor außerdem Inhalt, Metadaten und Besitzmerkmal des veröffentlichten Ziels. Der Test r1477 las den gespeicherten Rückgängig-Beleg erneut ein, entfernte das eigene Ziel aus dem sichtbaren Ordner und verglich die erhaltene Quelle. Eine Kopie des Journals in einem anderen privaten Ordner wurde abgewiesen. Ein nachträglich veränderter Zielordner blieb bei Rückgängig unangetastet. Die Prüfungen für Kopie, Wiederaufnahme und Namenskonflikte liefen auf demselben frischen Abbild erneut erfolgreich.

Die NAS-Journalsuite r1478 lief nach dieser Änderung mit 51 PASS-Zeilen durch.

## Abbruch und Warteschlange

Der erste Abbruchversuch nach dem erneuten Einbinden legte offen, dass macOS auf exFAT die Inode-Nummern zwischen Einbindungen ändern kann. Die Abbruchbereinigung prüft deshalb die Volume-ID, das Besitzmerkmal des Auftrags und die vorhandenen Bytes. Innerhalb derselben Einbindung prüft sie auch, ob der aktuell geöffnete Dateieintrag am erwarteten Pfad liegt. Die Teildatei bleibt in einem auf dem Zielvolume angelegten Wiederherstellungsordner erhalten.

Auf dem frischen Abbild in r1481 wurde der Abbruch direkt nach dem Verschieben in den Wiederherstellungsordner unterbrochen. Ein erneuter Abbruch bestätigte den gespeicherten Zustand und die bytegleiche Teildatei. Ein fremder Dateieintrag am ursprünglichen Zielpfad blieb erhalten. In r1483 legte die reguläre Warteschlange für eine neue Kopie das Journal im lokalen Auftragsordner an, hielt bei einer Kollision beide Dateien und erzeugte einen verwendbaren Rückgängig-Beleg. Der Abbruch eines wieder geladenen Auftrags zeigte den Pfad zu den erhaltenen Teildaten im Auftragsstatus.

Lauf r1485 bestätigte zusätzlich den Abbruch einer Ordnerkopie. Der Quellbaum blieb erhalten, die Zieldatei wurde in den Wiederherstellungsordner verschoben und der sichtbare Zielordner entfernt. Die allgemeinen Warteschlangen- und NAS-Journaltests r1484 bestanden mit 56 beziehungsweise 51 PASS-Zeilen.

## Verschieben von APFS auf exFAT

Die Warteschlange verwendet das private Journal für neue Datei- und Ordnerkopien auf exFAT und für Verschiebeaufträge ohne Ersetzen von APFS auf exFAT. Beim Verschieben prüft der Kopiermotor Quelle und veröffentlichtes Ziel unmittelbar vor dem Zurücklegen der Quelle auf APFS. Er bindet beide Volumes über ihre Identität und prüft Inhalt und Metadaten. Der ursprüngliche Eintrag wird per exklusivem Umbenennen in den privaten Wiederherstellungsordner verschoben. Anschließend synchronisiert der Kopiermotor beide Quellordner.

In r1488 endete der erste Prozess nach dem Zurücklegen der Quelle. Das Testabbild wurde vollständig ausgehängt und erneut eingebunden. Ein neuer Prozess glich den gespeicherten Auftrag ab und Rückgängig stellte die Quelle bytegenau wieder her. Ein anderer Test änderte die Quelle unmittelbar vor dem Zurücklegen. Der Auftrag stoppte und erhielt die geänderte Quelle sowie die geprüfte Zielkopie. Die reguläre Warteschlange verschob außerdem einen Ordner von APFS auf exFAT und stellte ihn per Rückgängig mit identischem Dateiinhalt wieder her. In r1489 wurden diese Prüfungen wiederholt. Der zusätzliche Abbruch direkt vor dem Zurücklegen der Quelle erhielt die Originaldatei bytegenau und entfernte die eigene Kopie aus dem sichtbaren Zielordner.

## Verschieben von exFAT auf APFS

Die Warteschlange verwendet das private Journal auch für Verschiebeaufträge ohne Ersetzen von exFAT auf APFS. Auf dem exFAT-Quellvolume erhält der Wiederherstellungsordner das Besitzmerkmal des Auftrags. Die Quellablage prüft das Merkmal, die Volume-ID und den freien Namen. Sie verwendet einen geöffneten Ordnerdeskriptor für das Umbenennen. Rückgängig stellt die Quelle über die exklusive Neuanlage wieder her und erhält das Ziel, wenn der ursprüngliche Quellname belegt ist.

Im Lauf r1492 stoppte der erste Prozess nach dem Zurücklegen der exFAT-Quelldatei. Nach dem erneuten Einbinden stellte ein neuer Prozess den verschobenen Zustand fest. Rückgängig erhielt zunächst einen inzwischen neu angelegten Quellnamensinhaber und das APFS-Ziel. Nachdem der Test den neu angelegten Eintrag unter einem anderen Namen gesichert hatte, stellte Rückgängig die ursprünglichen Bytes wieder her. Ein über die reguläre Warteschlange verschobener Ordner mit Unicode-Dateinamen wurde ebenfalls bytegenau zurückgenommen.

## Verschieben zwischen exFAT-Volumes

Der Lauf r1495 verwendete drei verifizierte, eigens erstellte 64-MiB-Abbilder mit unterschiedlichen Volume-Seriennummern. Ein Auftrag zwischen zwei dieser Abbilder pausierte nach 1 MiB. Ein anderes exFAT-Volume wurde am ursprünglichen Zielpfad eingebunden und mit einer eigenen Datei unter dem Zielnamen versehen. Fortsetzen und Abbrechen wurden abgewiesen. Der Verzeichnisinhalt des Ersatzvolumes, seine Datei und der pausierte Auftrag blieben unverändert.

Nach dem erneuten Einbinden beider ursprünglichen Abbilder schloss ein neuer Prozess denselben Auftrag mit bytegleichem Ziel ab. Rückgängig stellte die Quelle wieder her. Die reguläre Warteschlange verschob außerdem einen Ordner mit einer japanisch benannten Datei zwischen denselben Volumes und stellte ihn per Rückgängig bytegenau wieder her. Die drei Abbilder wurden ausgehängt.

## Ersetzen auf exFAT

Beim Ersetzen bleibt das Auftragsjournal auf APFS. Die vorherige Zielversion wird in einen gekennzeichneten Wiederherstellungsordner auf dem Zielvolume verschoben. Der Kopiermotor prüft Inhalt und Metadaten der vorherigen Version vor der Ablage und beim Abgleichen. Die vorherige Version bleibt für Abbruch und Rückgängig verfügbar.

Im Lauf r1498 wurde der erste Prozess nach der Ablage der alten Zielversion unterbrochen. Nach dem Aushängen und erneuten Einbinden schloss ein neuer Prozess das Ersetzen ab. Rückgängig stellte den vorherigen Inhalt wieder her. Ein Abbruch nach 1 MiB einer weiteren Ersetzung stellte ebenfalls den vorherigen Inhalt wieder her. Über die reguläre Warteschlange wurde außerdem eine Datei zwischen zwei exFAT-Volumes verschoben und am Ziel ersetzt. Rückgängig stellte beide ursprünglichen Inhalte bytegenau wieder her.

Die vollständige Gerätematrix, die Abnahme in der signierten App und die Installation bleiben offen.

## Signierter Build 46

Build 46 wurde für Mac Catalyst gebaut, mit Developer ID signiert und von Apple notarisiert. Die Prüfung des fertigen Pakets bestätigte Gatekeeper, das Notarisierungsticket, die Verteilungsprofile und die schreibfähige NTFS-Erweiterung. Build 46 startete aus seinem eigenen Pfad mit einem getrennten Profil. Der Mac war gesperrt, sodass die exFAT-Aktionen in der Oberfläche nicht ausgeführt werden konnten. Die Testinstanz wurde beendet und das Testabbild ausgeworfen. Build 45 blieb installiert.

Der zusätzliche exFAT-Lauf r1507 prüfte eine nachträglich veränderte Sicherung bei Ersetzen. Abbruch hielt an und erhielt die Teildatei und die veränderte Sicherung. Der vor der Installation erneut ausgeführte NTFS-Lauf r1506 mit dem vorhandenen Treiber bestand mit 26 PASS-Zeilen. Der Paketnachweis für Build 46 steht in `distribution-b46-r1508.log`, die Hashes und der offene Status der Oberflächenprüfung in `release-b46-inputs-r1508.json`.

## Datenaustausch zwischen NTFS und exFAT

Der Lauf r1531 nutzte ein frisch formatiertes NTFS-Abbild und ein separat geprüftes exFAT-Abbild. Die reguläre Warteschlange aus dem aktuellen Quellstand verwendete den installierten NTFS-Treiber aus Build 45. Sie kopierte in beide Richtungen, behielt bei der Namenskollision beide Einträge und prüfte den bytegenauen Inhalt nach dem Rückweg. Rückgängig entfernte beide Kopien und erhielt das Original sowie die vorher vorhandene Datei. Ein Ordner mit einer leeren Unicode-Datei wurde ebenfalls auf NTFS kopiert.

Beim Verschieben von exFAT auf NTFS scheiterten zunächst sowohl der private Kopierweg an der Metadatenprüfung als auch der reguläre Baumtransfer beim Zurücklegen der Quelle. Der private Kopierweg speichert nun die ursprünglichen POSIX-Modusbits auf OpenCommander-NTFS als portables Attribut, da die Erweiterung feste Modusbits meldet. Die Warteschlange verschob anschließend reguläre Dateien in beide Richtungen. Rückgängig stellte jeweils die ursprünglichen Bytes wieder her. Beide Testabbilder wurden ausgeworfen. Die Nachweise stehen in `ntfs-exfat-move-r1529.log` bis `ntfs-exfat-move-r1531.log`.

Build 47 wurde vor dieser Änderung signiert und notarisiert. Der jüngste Quellstand ist im Testprogramm geprüft. Die Prüfung in der installierbaren App und die vollständige Gerätematrix sind offen.

Der Wiederholungslauf r1533 las beim Verschieben auf NTFS zusätzlich das gespeicherte Attribut zurück und bestätigte den ursprünglichen exFAT-Modus `0777`. Die abschließenden Regressionen r1532 endeten erfolgreich mit 31 exFAT-, 51 NAS-Journal- und 56 Warteschlangen-Prüfungen. Die exFAT-Suite wiederholte unter anderem Wiederaufnahme nach vollständigem Aushängen, Namenskollisionen, Ersetzen und Abbruch.

Lauf r1534 unterbrach je einen Datei-Verschiebeauftrag von NTFS nach exFAT und von exFAT nach NTFS direkt nach der dauerhaften Ablage der Quelle. Beide virtuellen Geräte wurden vollständig ausgeworfen und neu eingebunden. Ein neuer Testprozess las die zwei gespeicherten Journale, bestätigte die exakten Zielbytes und stellte beide Originale per Rückgängig bytegenau wieder her. Beide Abbilder wurden erneut ausgeworfen. Reproduzierbar mit `sh tests/run-ntfs-transfer-tests.sh --exfat-peer`. Protokoll: `ntfs-exfat-cold-move-r1534.log`.

## Signierter Build 48

Der vollständige Mac-Catalyst-Release-Build mit dem NTFS–exFAT-Verschiebeweg wurde im zweiten Versuch gebaut. Beim ersten Versuch meldete die Build-Datenbank Platzmangel. Für den zweiten Versuch wurden ausschließlich ältere generierte OpenCommander-Build-Ausgaben und nach dem Build dessen Compiler-Modulcache entfernt.

Build 48 ist mit Developer ID signiert. Apple hat ihn notarisiert und das angeheftete Ticket wurde geprüft. Die Paketprüfung bestätigte beide Verteilungsprofile, den NTFS-Zugriffshelfer, die schreibfähige FSKit-Erweiterung und Gatekeeper. Der signierte Build startete anschließend in einem eigenen Profil mit zwei lokalen Testordnern, initialisierte seine Historie und wurde beendet. Die installierte App wurde per Hash geprüft und ist weiterhin Build 45.

Die Oberflächenprüfung war wegen des gesperrten Macs nicht möglich. Der vollständige D2-Lauf und die Geräteabnahme bleiben offen. Das Build- und Prüfprotokoll liegt in `production-b48-r1536.log`, `notary-b48-r1537.json`, `distribution-b48-r1537.log` und `signed-b48-startup-r1538.json`.

## Ausgehängtes NTFS-Laufwerk

Bei privaten Verschiebejournalen prüft der Kopiermotor jetzt die gespeicherte Identität des Ziels und anschließend die der Quelle. Ein fehlendes NTFS-Quellvolume löst die Quellenprüfung aus. Für das fehlende NTFS-Ziel meldet er weiterhin die abweichende Zielidentität am leeren Einhängepunkt. Die native Volume-Erkennung berücksichtigt den expliziten Dateisystemnamen `openntfs2`.

Lauf r1539 hängte NTFS nach der dauerhaften Ablage beider Quellen aus, während exFAT eingebunden blieb. Fortsetzen und Abbrechen lehnten beide Aufträge mit der jeweils erwarteten Fehlerkennung ab. Ein Verzeichnisfingerabdruck bestätigte, dass das exFAT-Abbild unverändert blieb. Der leere Einhängepunkt blieb leer und beide Aufträge blieben in ihrem gespeicherten Zustand. Nach dem erneuten Einbinden beider Abbilder schloss ein neuer Prozess beide Aufträge ab. Rückgängig stellte die Originale bytegenau wieder her. Die Abbilder wurden ausgeworfen. Protokoll: `ntfs-exfat-offline-r1539.log`. Dieser Folgeschritt ist im Quellstand geprüft und entstand nach dem signierten Build 48.

Die exFAT-Regressionssuite r1540 bestand mit 31 Prüfungen. Der NTFS-Lauf `--wrong-volume` bestand ebenfalls. Ein zweites NTFS-Abbild mit identischen Auftragsdaten und anderer Seriennummer wurde am selben Pfad abgewiesen. Am ursprünglichen Abbild ließen sich danach Datei- und Ordnerkopien fortsetzen, der ausstehende Abbruch bereinigte nur seine eigene Teildatei, und Rückgängig erhielt die Quelle. Die Laufprotokolle sind `exfat-offline-regression-r1540.log` und `ntfs-wrong-volume-r1540.log`.

## Rückkopie über die Warteschlange

Der gezielte Test r1578 kopierte eine APFS-Datei über die Warteschlange auf exFAT und anschließend zurück. Die Rückkopie verwendete den Standardmotor und verlor die auf exFAT portabel gespeicherten Metadaten. Insbesondere hatte die Rückkopie den exFAT-Modus `0777` anstelle des ursprünglichen APFS-Modus `0640`.

Kopien von exFAT auf unterstützte lokale Volumes verwenden nun ebenfalls den Kopiermotor mit privatem Journal, wenn ein neuer Zielname angelegt wird. Lauf r1579 bestand mit 32 Prüfungen auf frisch formatierten virtuellen Geräten. Er bestätigte die bytegenaue Rückkopie auf APFS mit den ursprünglichen Modusbits und Zeitstempeln sowie Rückgängig für beide Kopien. Die übrigen Prüfungen deckten Wiederaufnahme in einem neuen Prozess nach Aushängen, Ablehnung eines fremden Volumes, Unicode-Namenskollisionen, Ersetzen und Abbruch ab. Die virtuellen Geräte wurden ausgeworfen. Protokolle sind `exfat-outbound-baseline-r1578.log` und `exfat-outbound-fixed-r1579.log`.

Lauf r1581 bestand mit 25 Prüfungen zwischen virtuellen NTFS- und exFAT-Geräten mit der installierten NTFS-Erweiterung. Beide Kopierrichtungen, Wiederaufnahme nach Aushängen und Rückgängig wurden geprüft. Hinzu kamen 51 NAS-Journal- und 18 Drag-and-drop-Softwareprüfungen in r1580. Die Warteschlangensuite bestand in r1582 mit 56 Prüfungen. Die Testvorbereitung für Pfadreservierungen verwendet jetzt einen gespeicherten Auftrag, dessen Ausführung bereits begonnen haben kann. Eine zuvor nur eingereihte und pausierte Kopie besaß in diesen Testfällen bewusst keine Wiederherstellungsreservierung.

## Installierter Build 51

Build 51 mit der exFAT-Korrektur und der schreibfähigen NTFS-Erweiterung wurde mit Developer ID signiert. Apple akzeptierte die Notarisierung. Die Paketprüfung bestätigte das angeheftete Ticket, Gatekeeper und die Profile für App und Erweiterung. Der Start mit getrenntem Profil und der Start nach dem Austausch unter `/Applications/OpenCommander.app` wurden geprüft. Build 45 und das vorhandene Profil wurden vor dem Austausch privat gesichert. Historie, Aufträge und gespeicherte Online-Ordnerauswahl sind nach dem Start inhaltlich identisch. Der Mac blieb durchgehend eingeschaltet.

Der Test der installierten NTFS-Erweiterung bestand mit 26 Prüfungen einschließlich Lesen, Schreiben, Wiederaufnahme nach Aushängen und Rückgängig. Das eigene Testabbild wurde ausgeworfen. Protokolle unter `ntfs/NTFS3G/.build-native/acceptance-20261030` sind `distribution-b51-r1586.log`, `install-b51-r1587.json`, `postinstall-b51-r1588.json` und `installed-ntfs-b51-r1588.log`.

Für D2 fehlen die 17,5 GiB freier Speicher laut Kapazitätsprüfung. Die vollständige sichtbare Oberflächenprüfung erfordert macOS-Authentifizierung. Die physische Laufwerks- und NAS-Abnahme bleibt offen. WebDAV war ausgenommen.

## Ersetzen von exFAT auf APFS in Build 55

Im Ausgangstest r1624 verlor die Warteschlange beim Ersetzen eines APFS-Ziels die Metadaten der exFAT-Quelle. Kopieren und Verschieben mit Ersetzen verwenden jetzt für diese Kombination das private Auftragsjournal. Auf APFS wird die alte Zielversion exklusiv in einem dem Auftrag zugeordneten privaten Ordner gesichert. Abbruch und Rückgängig lesen die frühere Version anhand ihres Inhalts- und Metadatennachweises zurück.

Der Abschlusslauf r1631 bestand 36 Prüfungen mit eigenen virtuellen exFAT-Laufwerken. Er prüfte bytegenaues Kopieren, Wiederaufnahme nach Aushängen in einem neuen Prozess, Unicode-Namenskollisionen einschließlich einer erst nach Auftragserstellung angelegten Zieldatei sowie Ersetzen, Abbruch und Rückgängig. Beim Verschieben von exFAT auf APFS mit Ersetzen stellte Rückgängig beide ursprünglichen Einträge samt Metadaten wieder her. Die virtuellen Laufwerke wurden ausgeworfen.

Build 55 wurde mit Developer ID signiert, von Apple notarisiert und mit getrenntem Profil gestartet. Nach lokaler Sicherung von Build 54 und des App-Profils wurde er unter `/Applications/OpenCommander.app` installiert und gestartet. Historie, Aufträge und die gespeicherte Online-Ordnerauswahl blieben inhaltlich erhalten. Der installierte NTFS-Treiber bestand 25 Prüfungen im Austausch mit virtuellen exFAT-Laufwerken. Der Mac blieb in Betrieb.

Nachweise sind `exfat-apfs-replace-baseline-r1624.log`, `exfat-apfs-replace-final-r1631.log`, `distribution-b55-r1631.log`, `install-b55-r1632.json`, `postinstall-b55-r1632.json` und `installed-ntfs-exfat-b55-r1632.log` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`. Die vollständige Gerätematrix und die sichtbare exFAT-Oberflächenprüfung bleiben offen.

Ergänzend bestanden 56 Auftragsprüfungen, 19 Prüfungen auf einem lokalen NFS-Testserver und 51 NAS-Journalprüfungen. Der NTFS-Einzellauf mit der installierten Erweiterung bestand 26 Prüfungen, darunter Schreiben, Lesen und Wiederaufnahme nach Aushängen. Die Protokolle lauten `transfer-queue-r1631.log`, `nfs-resume-r1631.log`, `nas-journal-r1633.log` und `installed-ntfs-b55-r1633.log`. Der NAS-Journallauf konnte nach dem Freigeben eigener älterer Buildprodukte wiederholt werden. Die reale NAS-Freigabe war in diesem Netz weiterhin nicht eingebunden.

Die lokalen Datei- und Ordnerläufe r1634 bestanden je 13 Prüfungen. Bei der letzten D2-Vorprüfung waren rund 505 MiB verfügbar. Für den vollständigen Lauf sind 17,5 GiB erforderlich. Die automatisierte sichtbare Prüfung verlangte weiterhin macOS-Authentifizierung.

## Lange Namen und Build 60

Auf einem eigens formatierten exFAT-Abbild scheiterte „Beide behalten“, wenn der Nummernzusatz den Zielnamen über die Dateisystemgrenze verlängerte. Ein Zielname mit genau 255 UTF-16-Einheiten reichte ebenfalls nicht aus. macOS benötigt zwei zusätzliche Einheiten für den Namen der AppleDouble-Begleitdatei, in der es die Auftragsmarkierung und Metadaten speichert.

Die Warteschlange wählt jetzt den Zielnamen. Auf exFAT begrenzt sie automatisch nummerierte Namen auf 253 UTF-16-Einheiten, ohne Zeichen zu teilen. Für einen längeren ursprünglichen Namen wählt sie auch bei freiem Ziel den gekürzten, nummerierten Namen. Die Testfälle prüfen eine Kollision mit 255 ASCII-Zeichen, eine Kollision mit Emojis und einen freien langen Zielnamen. Sie lesen die Kopie und gegebenenfalls die bereits vorhandene Datei bytegenau zurück. Der Lauf bestätigte außerdem Wiederaufnahme in einem neuen Prozess nach vollständigem Aus- und Einhängen sowie die Ablehnung eines anderen Volumes am gleichen Pfad.

Der vollständige Wiederholungslauf bestand 37 exFAT-Prüfungen. Ein früherer Wiederholungslauf war wegen vorübergehenden Platzmangels abgebrochen. Für den erneuten Lauf wurden nur eigene generierte Build- und Testdateien entfernt. Zusätzlich bestanden 56 lokale Auftrags-, 52 Cloud-Warteschlangen- und 18 Drag-and-drop-Softwareprüfungen. Die Cloud- und Drag-and-drop-Suiten verwendeten eigene Testdaten.

Build 60 wurde von Apple notarisiert, mit getrenntem Profil gestartet und unter `/Applications/OpenCommander.app` installiert. Für den Austausch wurde der alte App-Prozess nach Prüfung auf laufende Übertragungen und offene schreibbare Dateien beendet. Historie, Aufträge und gespeicherte Online-Ordnerauswahl waren nach dem Start identisch. Die macOS-Startsitzung blieb gleich. Die vollständige D2-Prüfung benötigt weiterhin 17,5 GiB. Der Mac war für die sichtbare Abnahme gesperrt. WebDAV war ausgenommen.

Nachweise im bestehenden Prüfverzeichnis sind `exfat-long-name-baseline-r1687.log`, `exfat-long-name-r1688.log`, `exfat-long-name-final-r1694.log`, `transfer-queue-exfat-r1691.log`, `cloud-queue-exfat-install-r1695.log`, `file-drop-exfat-install-r1695.log`, `distribution-b60-r1692.log`, `postinstall-b60-r1694.json`, `d2-capacity-preflight-r1691.json` und `native-ui-preflight-r1691.log`.

Die installierte NTFS-Erweiterung bestand danach 25 weitere Prüfungen mit getrennten NTFS- und exFAT-Abbildern. Der Lauf bestätigte Kopieren und Verschieben in beide Richtungen, Rückgängig sowie das Fortsetzen nach dem erneuten Einbinden. Beide Abbilder wurden ausgeworfen. Nachweis ist `installed-ntfs-exfat-b60-r1696.log`.

## Lange Namen innerhalb von Ordnern

Lauf r1697 reproduzierte, dass die Planung einen zu langen Dateinamen in einem Quellordner akzeptierte. Die Längenprüfung findet jetzt vor dem Anlegen des Journals und vor Änderungen am Ziel statt. Sie gilt auch beim Ersetzen und berücksichtigt den Platz für die AppleDouble-Begleitdatei. Bei bereits gespeicherten Aufträgen aus älteren Versionen prüft „Fortsetzen“ den Namen erneut. „Abbrechen“ bleibt möglich. Die Fehlermeldung ist in allen 20 App-Sprachen vorhanden.

Lauf r1704 bestand 39 exFAT-Prüfungen, darunter die Ablehnung vor jeder Zieländerung mit und ohne vorhandenen Zielordner sowie Fortsetzen und Abbrechen eines nachgebildeten älteren Auftrags. Dazu kamen 51 NAS-Journal- und 56 Warteschlangenprüfungen. Der erste Versuch der NAS-Journalsuite stoppte während der Kompilierung wegen Platzmangels. Vor dem erfolgreichen Lauf wurden doppelt vorhandene eigene App-Bundles entfernt, nachdem Dateihashes, Links, Signaturen und Notarisierungstickets der erhaltenen Kopien geprüft waren.

In der signierten App mit getrenntem Profil öffnete F5 den Namenskonflikt. „Behalten“ legte die nummerierte Kopie an. Die Zielansicht zeigte beide Dateien, die unabhängig bytegenau gelesen wurden. Ein weiterer F5-Auftrag stoppte bei 0 % mit der deutschen Fehlermeldung. Es gab weder einen Teilordner noch ein Auftragsjournal für diese Kopie. „Rückgängig“ entfernte anschließend nur die nummerierte Kopie. Das exFAT-Abbild wurde ausgeworfen.

Nachweise sind `exfat-nested-name-baseline-r1697.log`, `exfat-nested-name-final-r1704.log`, `nas-journal-exfat-final-r1704.log`, `transfer-queue-exfat-final-r1704.log`, `storage-older-duplicate-apps-r1703.json` und `native-exfat-result-r1705.json` im bestehenden Prüfverzeichnis.

Der signierte und von Apple notarisierte Build 61 wurde installiert. Die bisherige App wurde nach Prüfung der Auftragszustände und ihrer offenen Dateideskriptoren beendet. Der Mac blieb eingeschaltet. Historie, Aufträge und gespeicherte Online-Ordner waren nach dem Start unverändert. Der vorher geöffnete OneDrive-Ordner samt Dateiliste erschien in der Oberfläche ohne erneute Anmeldung. Nachweise sind `distribution-b61-r1701.log` und `postinstall-b61-visible-r1706.json`.

Die installierte NTFS-Erweiterung bestand 26 Prüfungen am virtuellen Abbild. Dazu gehören Lesen und Schreiben, Kopieren von Ordnern, Wiederaufnahme nach Aus- und Einhängen und Rückgängig. Der erste Versuch wurde wegen vollem Datenträger unterbrochen. Nach Entfernen der eigenen abgeschlossenen NAS-Testdaten und des bereits ausgeworfenen fehlgeschlagenen Testabbilds bestand die Wiederholung. Das neue Abbild wurde ausgeworfen. Nachweise sind `installed-ntfs-b61-r1706.log` und `installed-ntfs-b61-final-r1707.log`. Für den vollständigen D2-Lauf standen bei der erneuten Vorprüfung rund 305 MiB von benötigten 17,5 GiB zur Verfügung. Ein physisches externes Testlaufwerk war nicht verfügbar.

## Wiederholungsprüfung mit Build 63

Der erneute exFAT-Lauf bestand 39 Prüfschritte mit neu formatierten virtuellen Abbildern. Geprüft wurden Kopieren, Verschieben und Wiederaufnahme in beide Richtungen zwischen APFS und exFAT sowie zwischen zwei exFAT-Volumes. Namenskonflikte, Ersetzen, Rückgängig und die Ablehnung eines falschen Mediums am selben Pfad sind eingeschlossen. Nachweis ist `exfat-b62-r1730.log`.

Mit der installierten NTFS-Erweiterung von Build 63 bestanden 25 weitere Prüfschritte mit NTFS- und exFAT-Abbildern. Dazu gehören Kopieren, Verschieben in beide Richtungen, Fortsetzen nach dem erneuten Einbinden und Rückgängig mit bytegenauer Kontrolle. Beide Abbilder wurden ausgeworfen und die eigenen Testdaten entfernt. Nachweis ist `installed-ntfs-exfat-b63-r1734.log`. Der erneute D2-Vorabtest ergab 6,9 von benötigten 17,5 GiB. Ein physisches externes Testmedium war nicht angeschlossen.
