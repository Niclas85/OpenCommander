# Localization repair, first complete language group

On 7 November 2026, filled the59 missing keys in each built-in French, Spanish, Italian, Portuguese and Dutch dictionary. Added295 explicit translations covering server/SSH trust and password dialogs, recovery and queue errors, connection/volume errors, properties, location instructions, keyboard guidance, complete affected help paragraphs and the existing mobile legal text. Technical identifiers, shortcuts, limits and format placeholders were preserved. No English fallback entries were added to claim completeness.

## Structural checks

All seven built-in dictionaries (English, German, French, Spanish, Italian, Portuguese, Dutch) now contain604 keys and exactly match the English key set and placeholder signatures. The read-only inventory of all20 languages found no extra keys or placeholder mismatches. However, each of the13 bundled JSON locales still lacks55 keys. The full unmodified `python3 ios/localization_parity_test.py` gate therefore remains failed, now reaching zh-Hans after all seven complete built-in languages. Its failure is not suppressed or converted to a skip.

Inventory and full-gate log: `ntfs/NTFS3G/.build-native/acceptance-20261030/localization-inventory-r1226.json` and `localization-full-r1226.log`.

## Native close label

Connections previously used UIKit’s system Done button, which kept its host-language caption when the app switched to German. It now uses the existing explicit `settings_done` translation with done styling and the same close action. The localization regression explicitly requires that resource for every language.

The signed Catalyst QA build162 succeeded. Actual runtime switching showed Fertig on ConnectionsClose in German and Terminé in French without restarting the app. French Get Info for the own Move.txt fixture also displayed the newly supplied provider metadata/permission explanation in French. Dismissed the dialogs and restored English and the original local paths. No file mutation or account change was performed. The installed production app was not replaced.

## Regression and limits

`tests/run-localized-history-tests.sh` exited0 for20 languages, persisted coded failures and311 explicit UI labels each. This is targeted runtime/resource coverage, not proof that all604 labels render correctly at every size or that the remaining13 full dictionaries are complete. QA build/signature and source whitespace checks pass.

Evidence: `localization-native-r1226.json`, `localized-history-r1226.log`, `build-localization-r1226.log` in the same acceptance directory. PROP-04 and SAFE-08 remain partial. All original non-WebDAV acceptance requirements remain in scope; no full completion or installation claim.
