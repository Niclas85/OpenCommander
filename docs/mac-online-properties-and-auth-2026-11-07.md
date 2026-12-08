# Native online properties and retained authorization

Tested the signed Mac Catalyst QA app, build 159, on 7 November 2026. The installed production app was not replaced. Only existing OpenCommander test fixtures were inspected. No computer restart or provider file mutation was performed.

## Retained OneDrive authorization

Opened OneDrive online in the native file pane and waited for loading to finish. The root showed 15 visible file rows. Inspected the transfer panel before a normal app quit; no running transfer was observed. Relaunched the same QA bundle in a fresh process with the same isolated fixture and reopened OneDrive. The root again loaded 15 rows without a new sign-in dialog. This proves retention across this app restart, not across a computer restart or an actual provider token revocation.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/onedrive-auth-restart-r1217.json`.

## Direct Google Drive and Dropbox properties

Both provider roots opened after that same app restart. In each provider, opened the existing `OpenCommander-ThumbnailLoad-r1201-LXofCT` test folder, selected `Empty`, then context-clicked `Gallery` and chose Get Info. The properties named Gallery and displayed its complete provider path, rather than properties for the previously selected Empty folder.

The initial dialog explicitly said folder contents were not recursively calculated. Chose Calculate folder size. Google Drive and Dropbox both returned **32 kB (32210 B)**. The independent local originals contain 30 synthetic JPEGs totalling exactly 32,210 bytes. Dropbox displayed the native progress indicator while calculating. Dismissed both final dialogs normally.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/online-properties-native-r1218.json`.

## Scope of acceptance

These checks add evidence to AUTH-07, PROP-01 and PROP-03. They do not complete the original all-provider, NAS, large-data and display-scale prerequisites. The ledger keeps those cases partial. Live NAS is currently unavailable outside the home network. WebDAV is excluded.

## Current-source cloud regression

Ran `sh tests/run-cloud-client-tests.sh` using the Xcode 26.3.0 Swift toolchain and macOS SDK. The runner exited 0 with 99 PASS output lines and no FAIL lines. These are output groups, not 99 newly accepted ledger cases.

The folder-size group checked exact recursive bytes, exclusion of private recovery contents, unknown and inaccessible children as partial results, entry/time/overflow bounds, cancellation, and zero mutations. The wider runner also completed its separate-process restart phases and all four intentional child-SIGKILL boundaries for cloud-to-cloud publication/source retention, with and without replacement. Each crash was expected by the runner, followed by changed-source refusal, fresh-process reconciliation, and two-sided Undo. These are controlled provider fixtures, not a live network-outage or real NAS acceptance.

Log: `ntfs/NTFS3G/.build-native/acceptance-20261030/cloud-client-r1218.log`.

## 12. November 2026

Im isolierten Google-Drive-Testordner des signierten Build 95 waren zwei eigene Dateien markiert. Nach Rechtsklick auf `CrossMove.txt` war «Informationen» deaktiviert. Die Korrektur verwendet den angeklickten Eintrag unabhängig von der Mehrfachauswahl. Beim Abruf prüft sie die verfügbare Anbieter-Identität, den Namen, den Typ und den Elternordner. Frische Grössen und Zeitstempel derselben Datei werden angezeigt. Bei einer fremden gleichnamigen Datei, einem verschobenen oder gelöschten Eintrag werden die fremden Eigenschaften abgelehnt.

Die Online-Ansicht führt die zusätzlichen Felder wie Adresse, letzter Zugriff, Eigentümer, Zugriffsrechte und Dateisystem mit dem Hinweis «Nicht vom Dateisystem gemeldet», sofern der Client diese Angaben nicht erhält. Sie leitet daraus keine lokalen Rechte oder Nullwerte ab. Kontrollierte OneDrive-, Cloud-Client- und Swift-Sicherheitstests liefen erfolgreich. Belege sind `native-properties-b95-baseline-r1849.json`, `onedrive-tests-properties-final-r1849.log`, `cloud-client-tests-properties-final-r1849.log` und `swift-safety-properties-final-r1849.log`.

Der signierte und notarisierte Build 96 öffnete bei zwei markierten Google-Drive-Dateien das Informationsfenster für die angeklickte `CrossMove.txt`. Es zeigte 105 B und das Datum 11.11.2026, 20:50:30. Die gleichnamige Dropbox-Datei zeigte ihren eigenen Pfad, 59 B und 20:50:18. Beide Zeitpunkte und Grössen stimmten mit den unabhängig abgefragten Anbieterwerten überein. Objekt-IDs und SHA-256-Werte blieben identisch. Die nicht gemeldeten Rechte und Dateisystemfelder waren ausdrücklich als unbekannt bezeichnet.

Lokal blieb eine andere eigene Datei markiert, bis auf `B-Eigenschaften Grüße.txt` rechtsgeklickt wurde. Die Informationen zeigten den angeklickten Pfad, 39 B, das eingestellte Änderungsdatum und Rechte 0640 auf APFS. Die Ordnerinformationen zeigten zuerst keine rekursive Grösse. Der ausdrückliche Scan lieferte mindestens 5 B, drei Einträge und einen Lesefehler. Das externe 4.096-B-Linkziel wurde nicht eingerechnet. Die ursprünglichen Rechte des künstlich gesperrten Unterordners wurden zurückgesetzt. Die Testprofile wurden beendet und temporäre Konfigurationskopien entfernt. Nachweise sind `native-properties-b96-summary-r1849.json` und `native-properties-restored-r1849.json`. Die vollständige Anzeige- und Skalierungsmatrix sowie der echte SMB-Lauf sind weiterhin offen. Der NAS-Port war bei der aktuellen Prüfung nicht erreichbar.

Build 96 ist installiert und gestartet. Historie, Warteschlangen und gespeicherte Fensterbereiche wurden beim Start geprüft. Die installierte NTFS-Erweiterung bestand alle 25 Prüfschritte mit NTFS- und exFAT-Testabbildern. Beide Abbilder wurden ausgehängt und der Mac blieb in derselben Boot-Sitzung. Nachweise sind `postinstall-b96-r1849.json` und `ntfs-exfat-b96-r1849.log`.
