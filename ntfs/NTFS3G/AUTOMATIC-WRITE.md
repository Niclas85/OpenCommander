# NTFS-Schreiben auf dem Mac einrichten

Voraussetzung ist macOS 15.4 oder neuer und die signierte OpenCommander-Version
mit NTFS-Schreibunterstützung im Ordner **Programme**.

1. Öffne **Verbindungen** und klicke im Abschnitt **NTFS** auf **NTFS-Schreiben einrichten**. Beim ersten Mal registriert OpenCommander die mitgelieferte Erweiterung und den Hintergrunddienst und öffnet **Systemeinstellungen → Allgemein → Anmeldeobjekte & Erweiterungen**.
2. Aktiviere dort unter **App-Hintergrundaktivitäten** den Eintrag **OpenCommander**, falls er ausgeschaltet ist. Öffne darunter **Erweiterungen → Nach Kategorie → Dateisystemerweiterungen**. Aktiviere **OpenCommander NTFS 2** und bestätige die macOS-Abfrage, falls sie erscheint.
3. Schließe ein USB-NTFS-Laufwerk an und kehre zu OpenCommander zurück. Die App prüft die Freigaben und zeigt, ob das Laufwerk schreibbar eingebunden ist, noch ein Laufwerk fehlt oder eine weitere Freigabe nötig ist. Wenn macOS den Gerätezugriff verweigert, führt **Festplattenvollzugriff öffnen** direkt zur benötigten Einstellung. Aktiviere dort **OpenCommander**. Falls macOS darum bittet, beende und öffne nur die App erneut.
4. Öffne das Laufwerk unter **Orte**. **NTFS · Lesen/Schreiben** bestätigt den Schreibzugriff. Falls es weiter **Nur Lesen** meldet, öffne **NTFS-Schreiben einrichten** erneut. Bei einer bekannten ausstehenden Freigabe öffnet die App direkt die passende Systemeinstellung. Andernfalls startet derselbe Klick eine Prüfung und zeigt das Ergebnis in OpenCommander.

Der Klick in OpenCommander startet die Einrichtung. Die macOS-Freigaben bestätigst
du einmalig im System. Ein Neustart des Mac ist dafür nicht erforderlich. Für
spätere USB-NTFS-Laufwerke prüft OpenCommander den Schreibzugriff, solange die App
läuft. Nach erteilten Freigaben prüft derselbe Eintrag die Laufwerke und öffnet die
Statusanzeige. Dort kannst du die Prüfung wiederholen oder den automatischen
Zugriff deaktivieren.
Die Schritte stehen auch in der App-Hilfe unter **USB, NAS, Netzlaufwerke und NTFS**.

Ist ein Laufwerk in Gebrauch oder meldet NTFS einen unsicheren Zustand, zeigt
OpenCommander das Ergebnis an und versucht bei Bedarf, das Laufwerk wieder
schreibgeschützt bereitzustellen. Bei einem belegten Laufwerk schließe offene
Dateien und Übertragungen und wähle dann **Laufwerke prüfen**.

## NTFS-Laufwerk sicher auswerfen

Öffne **Verbindungen → Laufwerke** und klicke beim externen Laufwerk auf das
Auswurfsymbol. In neueren Builds findest du die Aktion zusätzlich direkt unter
**Orte**, neben dem Laufwerksnamen und im Kontextmenü als **Auswerfen / Trennen**.
Ziehe das Kabel erst nach der Meldung **Laufwerksaktion abgeschlossen.** ab.
Blockiert ein laufender oder pausierter OpenCommander-Auftrag die Aktion,
schliesse ihn ab oder brich ihn ab und versuche es erneut. Meldet macOS, dass das
Laufwerk belegt ist, schliesse dort geöffnete Dateien auch in anderen Apps.

The helper uses Apple's SMAppService daemon approval. It does not store
administrator credentials or modify sudoers.

## Scope and boundaries

- Disabled by default. Requires the separately approved FSKit extension and a
  signed write-enabled build installed in Applications.
- While OpenCommander runs, it observes mounts and attempts normal unmount /
  writable remount of external **USB NTFS partitions** only. Internal disks,
  whole disks, disk images, non-NTFS and non-writable media are refused.
- The service authenticates the XPC client's signing identifier, Apple signing
  anchor and team. The app likewise verifies the helper. Only the active console
  user is eligible; arbitrary commands, paths and user IDs are not an IPC API.
- After the last client disconnects and device permissions are restored, the
  helper exits after a short idle period. A new client cancels the pending exit.
  Service Management keeps the registration for the next connection.
- The independent root worker checks partition UUID, geometry, physical-device
  description, NTFS boot signature, original device owner/group/mode and device
  descriptor identity. It grants a **maximum 60-second ownership lease** for the
  selected raw partition and a fixed /Volumes/OpenCommander-UUID mountpoint.
- Restoration uses retained file descriptors, not a potentially reused pathname.
  EOF from daemon death, explicit lease completion or timeout restores ownership.
  The worker ignores TERM/HUP/INT/PIPE during its bounded lifetime. SIGKILL and
  catastrophic OS/hardware failure are not covered by a userspace guarantee.
- Mounting happens in the login user's FSKit context. No dirty/hibernation safety
  override, force unmount, checkpoint repair, format, journal reset or raw write.
  Failed mounting attempts restore Apple's read-only mount where possible and
  do not retry in a loop. The device is retried after reconnection/app relaunch.
- Disabling stops future automatic attempts and unregisters the service. It does
  not forcibly unmount a drive containing active user work.
- The lease temporarily permits other processes running as that same user to
  access that raw partition. This is a macOS 15 FSKit compatibility compromise,
  not a general-purpose privilege API. Do not present it as zero additional risk.

## Verification and remaining acceptance

Live acceptance on 14 October 2026: user approved the SMAppService background
item in Settings. Initial test found and fixed relative executable lookup and
empty-string MountPoint handling. Added regression checks. Updated signed build14
re-registered with retained approval (no second password). Elements automatically
mounted writable twice, including after app relaunch. A new 4408-byte file was
fsynced/read, then independently verified through Apple's read-only NTFS after
normal unmount. SHA256 matched again after the second automatic writable mount:
`0be852739ee7f57faf1abc416a0265f45129219cc4005cb49a0b2b9331a1ea08`.
Raw permissions were restored to root:operator 0640; UI lists Elements at the
stable /Volumes/OpenCommander-005C1A70-98E8-48E6-8809-334901DC6E32 path.
Hardware unplug/replug and deliberate worker/daemon failure acceptance remain
open. These two successful mounts are not evidence for those scenarios.

The signed arm64 app and helper build; static signature/plist validation passes.
Policy tests reject malformed/missing/mismatched identities, internal/whole/image
media, non-NTFS partition descriptions and read-only media. Command exit/timeout
tests and remote transport regression pass. These are not proof of the complete
privileged lifecycle. Live setup, writable automount, cancellation, daemon/client
interruption, reconnect and independent readback must be recorded separately.
The physical one-shot write test from build13 does not certify this new service.

On 3 December 2026, the installed build 603 initially received FSKit exit 69
because `OpenCommander NTFS 2` was disabled. After the user enabled it, the
installed signed driver mounted an isolated image and passed writes, Unicode
renames, replacement and independent Apple NTFS readback. The queue also resumed
the same job after remounting the original image, rejected a different image at
the same mountpoint, and undid the completed copy.

The physical `Elements` test reached the approved helper, which reported that
macOS denied direct device access. System Settings showed Full Disk Access for
OpenCommander switched off. Both attempts restored the Apple read-only mount
and the raw device retained `root:operator` permissions with mode `0640`.
After the user granted Full Disk Access, OpenCommander mounted the physical
disk writable. Both F5 transfers in the app, local to Elements and back to a
separate local directory, reached 100%. All three 88-byte copies matched by
SHA-256 (`fe606c72b85c20fa189805d6fecfb35ed5e4a07574bbfa9c23fc8432ef80a47a`).
A separate Unicode file was written, fsynced and reopened on the physical
mount. This run did not involve a reboot or a cable disconnect.

Build 615: Im sichtbaren Mac-Testprofil war der NTFS-Eintrag unter
**Verbindungen** vorhanden. Ein Klick zeigte die Meldung, dass Änderungen am
Hintergrunddienst nur im Hauptprofil möglich sind. F5 kopierte eine eigene
55-Byte-Datei mit Unicode-Namen auf das bereits schreibbar eingebundene
USB-Laufwerk Elements. Die App zeigte 100 %, und das unabhängige Rücklesen
bestätigte dieselbe SHA-256-Prüfsumme wie bei der Quelle.
Die erstmalige Freigabe im Hauptprofil ist ein eigener Abnahmeschritt.

Am 4. Dezember 2026 war Elements mit der installierten Version 622 über
OpenCommanders FSKit-Erweiterung schreibbar eingebunden. Eine neu erzeugte
4’134-Byte-Testdatei mit Unicode-Namen wurde geschrieben, synchronisiert und
bytegenau zurückgelesen. Der Testordner wurde anschließend entfernt. Die
überarbeitete Statusführung wurde separat im Quellstand geprüft. Die sichtbare
Erstfreigabe ohne bereits erteilte macOS-Freigaben bleibt offen.

Build 625 enthält die überarbeitete NTFS-Einrichtung und die Korrekturen für die Wiederaufnahme von Cloud-Übertragungen. Apple hat den signierten Build notarisiert. Die Paketprüfung bestätigte den Schreibtreiber und alle Berechtigungen. Die 46 geprüften Mach-O-Dateisektionen des Treibers sowie seine Berechtigungen und Signaturprofile sind unverändert gegenüber Build 624. Build 625 ist installiert. Die sichtbare F5-Kopie und Rückgängig auf Elements bestanden. Der Einrichtungsdialog im Hauptprofil meldete mit den bereits erteilten Freigaben ein schreibbar eingebundenes USB-NTFS-Laufwerk. Die erstmalige macOS-Freigabe bleibt ein eigener Testfall.

Beim physischen Wiederanschluss unter Build 627 erschien Elements in der
laufenden App und die eigene Testdatei war lesbar. Der noch aktive Hilfsdienst
aus Build 626 wurde von macOS der Rückrollkopie zugeordnet. macOS verweigerte
deshalb den Rohgerätezugriff und OpenCommander stellte den schreibgeschützten
Mount wieder her. Build 628 enthält die Begrenzung des Leerlaufs. Der
Komponententest prüft zwei Verbindungen, die erneute Verbindung während der
Wartezeit und das Beenden nach der letzten Verbindung. Build 628 ist signiert
und notarisiert. Der Schreib-Nachtest mit dem neu gestarteten Hilfsdienst
steht aus.

Wenn OpenCommander nach einem Update einen noch laufenden Hilfsdienst aus
einer anderen App-Kopie erkennt, öffne **Verbindungen → NTFS-Schreiben
einrichten → NTFS-Hilfsdienst neu registrieren**. OpenCommander registriert
nur den eigenen Hintergrunddienst erneut. Falls macOS die Freigabe erneut
verlangt, bestätige sie unter **Anmeldeobjekte & Erweiterungen** und kehre
zur App zurück. Aktiviere den Festplattenvollzugriff, wenn OpenCommander ihn
nach der erneuten Prüfung ausdrücklich verlangt.

Ab Build 636 kannst du den Hilfsdienst auch bei bereits eingebundenem Laufwerk prüfen.
Öffne dafür **Laufwerke prüfen** im NTFS-Dialog. Wenn OpenCommander noch den Hilfsdienst
einer alten App-Kopie erkennt, erscheint dort die Aktion zur Neuregistrierung.
Die Erkennung des alten Hilfsdiensts erfolgt vor einem möglichen Aushängen.

Apple references:
- https://developer.apple.com/documentation/servicemanagement/smappservice
- https://developer.apple.com/documentation/fskit/fsresource
- https://developer.apple.com/forums/thread/788609
