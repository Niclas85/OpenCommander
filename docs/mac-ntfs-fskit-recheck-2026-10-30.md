# Installed FSKit NTFS image recheck — 30 October 2026

The normal installed OpenCommander 1.3 Build 29 extension was tested again through `ntfs/NTFS3G/test-fskit.sh` as the normal login user. The script returned **exit 0** (`ntfs-fskit-image-r97.log` in the acceptance artifact directory). No administrator prompt, new extension approval, root invocation or computer restart was used.

Security.framework verified the installed extension signature, exact identity, sandbox and FSKit entitlements. Its identifier is `com.github.niklaus85.OpenCommander.NTFSModuleV2`, mount alias `openntfs2`. FSClient still omitted the registered module, but that advisory observation did not prevent an actual successful mount. It must not be interpreted as proof that the extension is disabled.

The test created a fresh 64 MiB image, verified that its attached device was virtual, used the Disk Image protocol and had exactly 67,108,864 bytes, and mounted it below a fresh private temporary directory. The physical drive Elements was not part of this test. The normal installed app, approved helper and extension were not replaced or reconfigured.

The log contains 22 PASS lines, covering signature validation, engine-level creation/read/write, free-space accounting, timestamps and their failure paths, Unicode/case-preserving lookup, invalid names/collisions, grow/shrink and zero-filled extension, directory rename/delete protection, replacement rollback, disk-full behavior, flush/device-write failures, pagination and index growth, and reopen/zero-write read-only behavior. Through the actual FSKit mount, create/read/write/copy/rename/replace/delete/truncate/fsync, case handling and timestamps passed.

After detaching the writable image, Apple's separate NTFS implementation reopened it **read-only**. It verified exact Unicode contents, a 517-byte truncated file, case-only rename spelling and deletion persistence. The verifier checks exact modification seconds/nanoseconds and the creation-date seconds recorded in its fixture. Both image attachments were detached successfully.

The completed, unattached image was gzip-archived only after checking ownership, type/size, absence from hdiutil's attachment inventory, stable source identity/size/mtime, and a full decompressed SHA-256 match. Its 67,108,864 bytes are retained byte-exactly in a 387,354-byte private archive. Only the original owned test-image work copy was removed. `ntfs-fskit-image-result-r97.json` records the hash, archive and installed version; logs and source remain unchanged. The retained archive can be expanded into a new owned fixture for further inspection.

This proves the installed extension's clean-image write/read/persistence path on this Mac. It does not certify current physical Elements media, automatic privileged physical-drive remounting, unsafe-removal/hibernated/corrupt volumes, every filesystem attribute, all supported OS versions, or complete DEVICE-04/05 acceptance. Native GUI tests and final installation remain separate.

## Native Wiederaufnahme und ausstehender Abbruch mit Build 92

Die isolierte App mit demselben ausführbaren Code wie der installierte Build 92 kopierte eine eigene 768-MiB-Datei auf ein frisch formatiertes NTFS-Abbild. Die installierte FSKit-Erweiterung band das Abbild ein. Bei 5 MiB bestätigte die App die Pause. Nach dem vollständigen Trennen stoppte «Fortsetzen» mit einem Hinweis auf das fehlende Ziel. Der lokale Einhängeordner blieb leer.

Ein zweites Abbild enthielt dieselben Zwischenstände, hatte aber eine andere NTFS-Seriennummer. Am selben Einhängepfad meldete die App «Am Ziel ist ein anderes Laufwerk eingebunden». Ein Vergleich aller Testdateien und Zwischenstände bestätigte identische Namen, Grössen und Prüfsummen auf dem zweiten Abbild. Der Vergleich nahm nur das von macOS gepflegte Verzeichnis `.fseventsd` aus. Auftrags-ID, gespeicherte 5 MiB und reservierte Pfade blieben über beide Ablehnungen und den anschliessenden Neustart der Test-App erhalten.

Mit dem ursprünglichen Abbild erreichte derselbe Auftrag nach «Fortsetzen» sichtbar 100 Prozent und erzeugte genau einen Historieneintrag. Ein unabhängiger Lesezugriff bestätigte 805.306.368 identische Bytes in Quelle und Ziel. Die native Rücknahme entfernte den öffentlichen Zielnamen. Die Quelle und die private Rücknahmekopie hatten weiterhin dieselbe Prüfsumme.

Ein zweiter Auftrag erreichte 4 MiB und wurde bei getrenntem Ziel abgebrochen. Die App zeigte «Abbruchprüfung erforderlich». Der leere Einhängeordner blieb unberührt und der offene Abbruch überstand einen Neustart der Test-App. Nach erneutem Einbinden lag der Teilstand noch am ursprünglichen Ort. «Fortsetzen» beendete die Abbruchprüfung. Die App zeigte «Abgebrochen — keine Übertragungs-Teildaten». Eine unabhängige Prüfung bestätigte, dass der Teilstand aus dem Übertragungsbereich entfernt wurde und Quelle, benachbarte Testdatei und frühere Rücknahmekopie bytegenau erhalten waren.

Beide Testabbilder wurden ausgehängt, die Test-App wurde beendet und macOS blieb in derselben Boot-Sitzung. Nachweise sind `native-ntfs-app-summary-r1847.json` und die einzelnen `native-ntfs-app-*-r1847.json` unter `ntfs/NTFS3G/.build-native/acceptance-20261030`. Diese native Prüfung ergänzt REC-08, REC-09 und REC-11. Der vollständige D2-Datensatz sowie die Prüfungen mit dem physischen Laufwerk und NAS bleiben offen.
