# Localization repair, third complete language group

Added55 missing translations each for Simplified Chinese, Japanese, Korean and Russian on7 November2026, 220 entries. Preserved format placeholders, name masks, paths, key names, transfer limits, SSH commands and private recovery prefixes. Validation required each exact missing-key set before writing. Korean Resume, Resume All and paused-status guidance were also corrected from restart wording to the distinct resume term 재개; the operation itself was unchanged.

Sixteen language dictionaries now contain604 keys each. Arabic, Hindi, Thai and Ukrainian each still lack55 keys (220 remaining). The unmodified full structural gate therefore remains failed, now at Arabic. The all-language inventory shows no extra keys or placeholder mismatches. The failure was not skipped or relabeled as success.

## Actual verification

- Localized History runner exited0. It loaded every supplied entry through L10n in all20 languages (604 each in16 complete locales,549 each in4 incomplete locales), with persisted-error/format checks and311 separately required UI labels each. Supplied-entry success does not establish schema completeness for the other4 locales.
- Catalyst QA build164 and isolated profile/signature verification passed.
- Activated the QA window before using keyboard commands. Switched to each of Chinese, Japanese, Korean and Russian in turn. Native Get Info for the own Move.txt fixture displayed its new provider metadata/POSIX permission note in that language. Actual screenshots were inspected for readable glyphs, accents and wrapping, with no clipped property note observed.
- Dismissed each dialog, restored English using the picker’s keyboard navigation and restored the original local pane paths. No account or personal-file mutation, no computer restart and no production replacement.

The Korean caption change was checked as a resource through the real loader. This run does not claim a new paused-transfer/resume acceptance or a full display-scale/provider matrix.

Evidence under `ntfs/NTFS3G/.build-native/acceptance-20261030`: `localization-inventory-r1228.json`, `localization-native-r1228.json`, `localized-history-r1228.log`, `build-localization-r1228.log`, `localization-full-r1228.log`. PROP-04 and SAFE-08 stay partial; the complete non-WebDAV goal remains active.
