# Localization repair, second complete language group

Added55 missing translations each for Swedish, Polish, Turkish, Indonesian and Vietnamese on7 November2026, 275 explicit entries. This includes the missing server/password/trust guidance, recovery and transfer errors, keyboard instructions, default-folder-app prompts, properties, mounting errors and four complete help paragraphs. No English fillers were used. Exact missing key sets, nonempty values, format-placeholder signatures and technical literals ([N]/[E]/[C], SHA-256, FTP/FTPS/SFTP, .OpenCommander-Replaced- and ssh-add -t 1h) were checked before updating each JSON resource.

Twelve language dictionaries now contain all604 reference keys. Chinese/Japanese/Korean/Arabic/Hindi/Russian/Thai/Ukrainian still each lack55 entries, 440 total. The unchanged full structural gate remains failed at zh-Hans, with no skip or success substitution. The all-language inventory reports no extra keys or placeholder mismatches.

## Runtime and native checks

Extended the existing localized History runner to load every supplied entry through L10n in each language, rather than only the pre-existing311-label list. All20 locales passed supplied-entry loading (604 each for12 complete locales,549 each for8 incomplete locales), persisted-error/format tests and the existing explicit-label checks. This does not assert schema completeness for those8 locales; the separate full gate still fails.

Catalyst QA build163 and isolated profile/signature verification succeeded. In the native active language picker, six Up presses wrapped English to Vietnamese; inspected the selected Vietnamese row before Return. Get Info for the own Move.txt fixture displayed the new Vietnamese provider metadata/permission note. Switched to Polish and inspected the corresponding new note; the actual screenshot showed readable diacritics and line wrapping without clipped text. Eight Down presses then wrapped Polish to English; inspected the selected English row before Return and restored the original pane paths.

Initial scroll/key attempts while the QA app was behind Finder did not select a language and are not counted as successful keyboard acceptance. Activated the QA window using its own Window menu, then repeated the keyboard sequence. No personal file, account or production installation was changed.

Evidence under `ntfs/NTFS3G/.build-native/acceptance-20261030`: `localization-inventory-r1227.json`, `localization-native-r1227.json`, `localized-history-r1227.log`, `build-localization-r1227.log`, `localization-full-r1227.log`.

PROP-04, PROP-07 and SAFE-08 remain partial. The complete non-WebDAV goal and installation gate are unchanged.
