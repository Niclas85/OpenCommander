# Complete localization resources and current OneDrive check

On 7 November 2026, added the final 55 missing strings each for Arabic, Hindi, Thai and Ukrainian (220 entries). Hindi resume captions now distinguish continuing from starting again. Format placeholders, recovery prefixes, commands and name masks are preserved.

The unchanged full structural gate now passes: **20 languages, 131 Android keys, 604 iOS keys**. Every iOS locale has exactly 604 entries, with no missing/extra keys or placeholder mismatches. This supersedes the prior missing-key failures recorded in r1225–r1228.

The localized History runner exited 0 and loaded every supplied entry through the actual L10n loader in all 20 languages, plus persisted-error, required-label and formatting checks. Catalyst QA build 165 and isolated signature verification passed.

Native own-file Get Info was opened separately in Arabic, Hindi, Thai and Ukrainian. The translated provider metadata/POSIX note appeared in all four; actual screenshots showed readable glyphs and wrapped content. This narrow inspection does not certify a complete RTL, display-scale, theme or provider matrix. The Hindi resume caption change was resource-tested; no new resume operation is claimed. English and both original local pane paths were restored.

After the user reported Microsoft sign-in, the fresh QA165 process opened the real OneDrive root: the loading indicator finished, 29 entries and the folder tree appeared without another sign-in. This confirms current access, not a new OAuth/account-selection acceptance. No cloud files were changed.

Evidence in `ntfs/NTFS3G/.build-native/acceptance-20261030`: `localization-full-r1229.log`, `localized-history-r1229.log`, `build-localization-r1229.log`, `localization-inventory-r1229.json`, `localization-native-r1229.json`. Production was not replaced and the computer was not restarted. PROP-04 and SAFE-08 remain partial because their full original matrices are still open.
