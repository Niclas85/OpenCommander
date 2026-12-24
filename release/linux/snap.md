# OpenCommander im Snap Store

[Öffentlicher Testkanal](https://snapcraft.io/opencommander) für amd64 mit
`core24` und strikter Snap-Isolation.

```sh
sudo snap install opencommander --channel=latest/edge
snap run opencommander
```

## Paketprüfung vom 24. Dezember 2026

Version `0.3.25rc13`, Store-Revision `1`, Kanal `latest/edge`.
SHA-256 `6f57da8d8e3fc9fbb7c923be11da8ea0d8f600c5eb33f7741eb52ee9d9919d41`.

- Installation aus dem öffentlichen Kanal auf Ubuntu 24.04 erfolgreich.
- Versionsaufruf und Start mit erzwungenem AppArmor-Profil
  `snap.opencommander.opencommander` erfolgreich.
- Zweifensteransicht mit synthetischer TXT- und ZIP-Datei im linken
  Quellordner und leerem Zielordner rechts bestätigt.
- Der eingebaute Funktionstest bricht bei der ersten lokalen Kopie mit
  `PermissionError: [Errno 13] Permission denied: '/proc/self/mountinfo'`
  ab. Der Stack führt über `linux_mounts` und `mount_identity` zum
  Kopiermodul. Die weiteren Schritte des Laufs blieben offen. Anzeige eines
  ZIP-Eintrags belegt weder Archivöffnung noch Extraktion.

Zur Wiederholung den eingebauten Test aus einer normalen Desktop-Sitzung
starten. Links und rechts nur eigens angelegte Testordner angeben.

```sh
testdir=$(mktemp -d "$HOME/OpenCommander-Snap-Test.XXXXXXXX")
snap run opencommander --smoke-test \
  --left "$testdir/source" --right "$testdir/target" \
  --state-dir "$testdir/state" --smoke-report "$testdir/smoke.json"
```
