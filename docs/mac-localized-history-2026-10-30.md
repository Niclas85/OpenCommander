# Localized persisted History failures — 30 October 2026

Added 162 missing translations for nine core History error/detail/Undo labels across 18 languages: French, Spanish, Italian, Portuguese, Dutch and the 13 external JSON locales. German already had these labels; its missing general `ok` key was added. No English filler was used. The input translation matrix and addition counts are in `history-error-translations-r60.json` and `history-error-translations-result-r60.json` under the acceptance artifact directory.

A new native Foundation runtime test packages the actual localization JSON resources with the real `L10n` and `HistoryFailure` implementations. Six stable Cocoa failure identities are encoded once, then decoded and displayed under all 20 selected languages. Each must match its selected-language message, avoid the English fallback for non-English languages and exclude the supplied host-language/private-path error sentence. Three further labels are checked per language. Regional German/Chinese and legacy Indonesian aliases are exercised.

The first runtime run (`localized-history-r60.log`) failed on the regional Indonesian alias `in_ID`: normalization checked the whole identifier before splitting its region, so it selected English. The implementation now maps the parsed `in` base language to `id`. `localized-history-r61.log` passed all 20 language groups, 120 persisted failure renderings, nine labels per language and the regional aliases (exit 0). This test was added to the existing macOS verification job.

`tests/check-swift-localization.py` passed with 27 dictionaries and no duplicate literal keys. `tests/check-mobile-localization.py` passed its existing 17 mobile storage strings in all 20 languages. The all-language audit found zero placeholder mismatches in present entries (`localization-all-language-audit-r60.json`).

The **full locale gate remains incomplete**. `localization-full-r61.log` still fails on missing keys: the 13 external locale files each lack 299 base keys, down from 308; French/Spanish/Italian/Portuguese/Dutch each lack 382 base keys. English and German now have complete base key sets. These are structural resource counts, not a visual rendering or full translation-quality acceptance claim. Provider-specific messages outside the nine added labels may still fall back to English.

`catalyst-localized-history-r61.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The separate test clone uses the owned UI root and has its generated NTFS extension detached without registration. The computer-control inventory still returns locked Mac, so no visible language/drag acceptance is claimed and the production application has not been replaced. Source hashes are in `localized-history-source-hashes-r61.json`.

## Native OneDrive errors and preview presentation

A native-error audit found English sentences produced directly by OneDrive verification code. Twelve native verification failure sites and two browser source-change checks now throw the stable `cloud_changed` identity. Non-401 HTTP failures outside the existing conflict/rate-limit branches retain their HTTP code with the `cloud_request_failed` key; provider response bodies are not exposed. The existing 401 reconnect flow remains unchanged. Native preview errors now use the same presentation formatter, avoiding raw internal keys. Conflict/rate-limit descriptions follow `L10n.currentLanguage` rather than independently reading system/default preferences (their existing descriptions remain DE/EN; this is not a claim of full 20-language coverage of those detailed descriptions).

Both common cloud keys gained 36 translations across the other 18 languages. `localized-cloud-history-r67.log` passed actual bundled-resource rendering for 20 languages, eight persisted failure identities per language (six Cocoa plus two cloud keys), eleven labels each and regional aliases. `onedrive-localized-failures-r67.log` passed 38 native client groups, including current-version download failures encoded in one language and rendered in German, denied requests preserving HTTP403 without response-body leakage, and typed alerts following a changed app language. Earlier r66 native tests also passed; r67 adds the selected-language/preview/resource follow-up.

The full iOS locale gate was corrected to check built-in dictionaries as well as external JSON dictionaries. It remains failing, as it should: the full all-language audit (`localization-all-language-audit-r67.json`) finds 297 missing base keys in each external locale and 380 in each of five built-in non-EN/DE locales, with zero placeholder mismatches in present entries. English/German have complete base key sets. `localization-full-r67.log` fails on the built-in French gap; no gate was weakened. Duplicate-key and mobile-storage checks passed.

The authorized local mouse driver's **read-only** inspection reported `FRONT_APP com.apple.loginwindow` (`desktop-readiness-r65.log`), independently confirming the locked desktop; it issued no mouse/keyboard input. The later CUA inventory likewise still reports locked Mac. `catalyst-localized-failures-r67.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The r67 test clone has its filesystem extension detached without registration and its owned UI root restored. Production remains unchanged pending live acceptance; no complete language or Linux-parity claim is made. Source hashes are in `localized-native-source-hashes-r67.json`.

## Transfer controls and status labels

Added 234 missing explicit translations across 18 locales for thirteen transfer controls/status labels: Pause, Resume, Pause/Resume All, Remove All Completed, Remove Card, Queued, Completed, Stopped, Paused (manual resume), Cancelled (partial data retained), Waiting for a reserved path and unreadable/unwritable saved queue. The translations preserve that cards, not user files, are removed and that recovery data is retained. Existing English/German translations were not replaced. The matrix and counts are in `transfer-label-translations-r68.json` and `transfer-label-additions-r68.json`.

`tests/check-transfer-localization.py` now checks all twenty explicit resource dictionaries for these keys, nonempty values and matching placeholders; JSON duplicates refuse. It does not count English fallback as an entry. Legitimate identical words such as French “Pause” are allowed. `transfer-label-check-r68.log` passed; duplicate Swift dictionary and existing mobile storage checks also passed. The targeted structural check was added before the still-failing full language gate in CI.

The all-language audit `localization-all-language-audit-r68.json` now finds 284 missing base keys in each external locale and 367 in each of five built-in non-EN/DE locales, with no placeholder mismatches. The full language gate remains incomplete; no broad localization completion is claimed.

`catalyst-transfer-labels-r68.log` completed with `TEST BUILD SUCCEEDED`, exit 0. This resource-only update did not repeat unrelated network/transfer mutation suites. The final clone uses the owned UI root and has its generated filesystem extension detached without registration. CUA still reports locked Mac, so text layout/RTL/native button interactions remain visibly untested. Production is unchanged. Hashes are in `transfer-label-source-hashes-r68.json`.

## Transfer header and pagination

Added 144 further labels across 18 locales for the transfer title, parallelism label, newer/older job pages, formatted page/job count, empty queue, Done and overall progress. The EN/DE empty-queue messages were corrected to describe all transfer jobs rather than only copy jobs. Logic and scheduling were unchanged.

The explicit transfer-resource gate now checks 21 keys in all 20 languages, including the three integer placeholders in the page label. `localized-transfer-header-r71.log` passed the actual bundled-resource runtime test in all 20 languages, now also formatting page 2/4 with nine jobs without leftover `%d` or raw keys. Mobile and duplicate-key checks passed. The full audit `localization-all-language-audit-r71.json` still has 276 missing base keys in each external locale and 359 in each of five built-in non-EN/DE locales; the full language gate remains incomplete. No visual layout/RTL pass is claimed.

`catalyst-transfer-header-r71.log` completed with `TEST BUILD SUCCEEDED`, exit 0. The test clone's filesystem extension was detached without registration and the owned UI root restored. CUA still reports locked Mac; production remains unchanged. Source hashes are in `transfer-header-source-hashes-r71.json`.

## Coded network failures in selected app language

The shared error formatter now handles seven common URL-loading codes by stable identity: timeout, host lookup/connect/DNS failures, lost connection, offline state and cancellation. Known connection failures render the already translated `cloud_request_failed` message; cancellation uses `history_error_cancelled`. Persisted failures retain domain/code without saving the host-language sentence or a private capability URL. Unknown URL errors keep their existing presentation; specifically, certificate diagnostics are not replaced by a generic retry suggestion.

`localized-network-failures-r74.log` passed the actual bundled-resource runtime across all twenty languages, now covering fifteen persisted error identities per language (300 renderings), existing labels/page formatting and a check that certificate diagnostics remain specific. `history-network-regression-r74.log` passed all sixteen History-store groups, including actual owned child kills at three durability boundaries. Transfer-resource and duplicate-key checks also passed. `catalyst-network-failures-r74.log` completed with `TEST BUILD SUCCEEDED`, exit 0. These are coded-error presentation tests, not a live provider outage or visible native UI pass.

The r74 test clone has its generated filesystem extension detached without registration and its owned UI root restored. The final CUA inventory still reports locked Mac; production remains unchanged. Full locale gaps remain as recorded by the r71 audit. Source hashes are in `localized-network-source-hashes-r74.json`.

## Server failures and current help (r80–r81)

Eleven server error keys lacked explicit resources in all eighteen non-English/non-German locales. Added 198 translations for invalid settings, missing items, unsupported listings, changed sources, cycles, limits, unavailable service, missing SSH passwords, FTP/SSH failures and unknown export sizes. Connection checks, source retention and encrypted-key expiry instructions are preserved. Existing translations were not overwritten. The matrix is retained as `remote-error-translations-r80.json` in the acceptance artifact directory.

The real bundled-resource History runtime passed in all twenty languages (`localized-remote-failures-r80.log`, exit 0). It now round-trips eleven additional Remote-domain errors, preserves domain/code/key, changes presentation with the selected language, and verifies alert presentation matches the restored History text without English fallback. Including existing OS/cloud cases, this covers 26 persisted identities per language (520 renderings). Structural checks pass 32 explicit transfer control/status/error labels, 27 duplicate-free Swift dictionaries and 17 mobile storage labels in all twenty languages.

The English/German cloud help no longer claims publisher desktop registrations are unimplemented. Transfer help now describes supported single-file cloud jobs in the shared queue and shared parallelism limit, while distinguishing remaining cloud/server dialogs. It does not promise automatic replay or atomic cross-family global controls.

The full locale gate is still incomplete: `localization-all-language-audit-r81.json` shows 348 missing base keys in each of fr/es/it/pt/nl and 265 in each of the thirteen JSON locales. EN/DE have complete base dictionaries. There are no extra keys or placeholder mismatches in that audit. These resource/runtime checks do not establish complete UI translation or native visual acceptance.

`catalyst-remote-localization-r81.log` completed with TEST BUILD SUCCEEDED, exit 0. The latest test clone has the filesystem extension detached, the existing private test fixture restored, and a successful deep/strict ad-hoc signature verification. It has not been launched or installed over production. CUA's fresh inventory still reports locked Mac. Superseded, never-launched r74/r78 test build directories were removed after validating their test bundle identity and absence from the active executable inventory; active r50, latest r81, all acceptance logs and the ongoing duration run were retained (`superseded-test-build-cleanup-r81.json`).

## Navigation, connection forms and properties (r82–r83)

Added 79 previously missing labels to each of eighteen locales (1,422 explicit resource entries). They cover search/compare/multi-rename entry points, mounted locations, filters, active-pane state, filesystem properties, History navigation, SSH connection fields and cloud sign-in steps. Existing values were not replaced. Shortcut removal remains distinct from deleting files, server deletion remains permanent/no Trash, and displayed permissions remain scoped to the current process. The translation matrix and ordered key list are retained in `navigation-translations-r82.json` and `navigation-translation-keys-r82.json` in the acceptance artifact directory.

`localized-navigation-runtime-r82.log` returned exit 0: the actual resource-bundle runtime reads all 79 labels in each of twenty languages (1,580 label lookups) and matches them to explicit bundled/built-in entries, rather than an English fallback. Identical proper names such as “Apple ID” or shared words such as French “Documents” are allowed when explicitly present. A separate formatted-count check preserves shown-count then total-count order, including Hindi, without claiming RTL visual certification. Existing 520 persisted OS/cloud/server failure renderings and regional alias checks also pass. Static checks cover 111 explicit desktop navigation/connection/transfer labels in all twenty languages, duplicate Swift keys and placeholders.

The full locale audit remains red, with fewer gaps: each fr/es/it/pt/nl base dictionary lacks 269 keys; each of thirteen JSON dictionaries lacks 186. EN/DE base dictionaries are complete. No extra keys or placeholder mismatches were found (`localization-all-language-audit-r83.json`). This does not promote PROP-04 or PROP-08 to a complete visible native acceptance pass. The running duration binary predates resource-only changes and was not replaced.

`catalyst-navigation-localization-r83.log` ended with TEST BUILD SUCCEEDED (exit 0). The r83 clone was prepared for the existing owned test root, its filesystem extension detached without registration, and its ad-hoc signature verified deep/strict (exit 0). It remains unlaunched. A fresh CUA inventory still reported the locked-Mac error, so no new visible native test or installation was claimed. Production and the running r50 test host remain unchanged.

## Transfer phases and retained-data notices (r84–r85)

Added 31 further previously missing transfer texts in each of eighteen locales (558 entries). This covers preparation of pause/cancellation, copied versus verified data, saved-partial checking, original-source retention, verified publication, pending deletion and retained recovery locations. No existing translation was overwritten. The matrix and keys are in `phase-translations-r84.json` and `phase-translation-keys-r84.json` in the acceptance artifact directory.

`localized-phases-runtime-r84.log` returned exit 0. In addition to 520 persisted coded-error renderings, the actual bundle runtime now checks 110 explicit navigation/connection/property/phase labels in twenty languages (2,200 lookups). Three notices format an owned sentinel reference correctly. Preparing pause/cancellation and verifying data must remain textually distinct from paused/cancelled/copied; these checks do not establish language quality by themselves or replace a visible UI check. Static resource checks cover 142 explicit labels in all twenty languages without fallback, duplicates or placeholder drift.

The full locale gate is still red: fr/es/it/pt/nl each lack 238 base keys and thirteen JSON locales each lack 155; EN/DE remain complete. There are no extra keys or placeholder mismatches (`localization-all-language-audit-r85.json`). Current-source Catalyst build-for-testing exited 0 (`catalyst-phase-localization-r85.log`). The r85 clone's extension was detached and its ad-hoc deep/strict signature verified; it remains unlaunched and uninstalled. Device discovery returned no external physical disks and no mounted SMB share (`device-readiness-r85.json`); no device writes were attempted.

## Built-in desktop resources (r86–r87)

Added 79 desktop resource keys to each of fr/es/it/pt/nl (395 entries) that were already explicitly available in the thirteen JSON locales. These include clipboard, opening/preview, local volume access, NTFS approval/read-only notices, folder loading, server connection and the haenggi.vip link. Thirty entries reuse the existing Android translation only after an identical English-source match: more-apps link and five transfer labels in each of five languages. The matrices, key list and source mappings are retained as `builtin-short-translations-r86.json`, `builtin-short-desktop-keys-r86.json`, `builtin-android-reused-r86.json` in the acceptance artifact directory.

The initial runtime check (`localized-desktop-runtime-r86.log`, exit 133) incorrectly required four text lines. Existing Swedish and other JSON messages correctly separate heading, diagnostic and guidance in three lines; inspection found actual newlines, not a product escaping bug. The test was corrected to require at least these three separated lines and reject literal backslash-n and unformatted placeholders. Existing valid translations were not changed to satisfy the test.

The corrected runtime (`localized-desktop-runtime-r87.log`) returned exit 0. It checks 189 explicit desktop/navigation/property/phase labels in each of twenty languages (3,780 lookups), multiline diagnostics, clipboard counts, three-field volume status, haenggi.vip presence, reference formatting and the existing 520 persisted coded failures. Static checks cover 221 explicit resource labels across all languages, with no duplicates or placeholder drift. This is actual compiled Foundation/bundle behavior, not a new Catalyst UI launch.

The full audit still fails: five built-in locales now lack 159 keys each, and thirteen JSON locales lack 155 each. The four additional built-in-only gaps are three help chapters and the full legal text. None were filled with an English copy to turn the gate green (`localization-all-language-audit-r86.json`). Further resource edits will be batched before the next Catalyst rebuild; the latest prepared clone remains r85 and predates these 395 entries. No production installation or release occurred.

## Cloud forms and account-state errors (r88–r89)

Added 31 cloud form/status keys in eighteen locales (558 explicit entries). They distinguish public application/client IDs, the Google installed-desktop client secret and the user's Apple account password; distinguish website viewing from configuring an app connection; and preserve the no-success/no-account-saved outcomes of declined, expired or timed-out requests. The matrix is retained in `cloud-form-translations-r88.json` with `cloud-form-keys-r88.json` in the acceptance artifact directory. Existing values were not replaced.

`localized-cloud-form-runtime-r88.log` exited 0. Seven additional Cloud-domain failure identities round-trip through real HistoryFailure encoding and render in the selected language without English fallback: unavailable backend, expired/revoked Google login, invalid profile, safety limit, denied OAuth, temporarily unavailable connection and timeout. Together with prior cases this checks 33 persisted identities in twenty languages (660 renderings). It also checks 220 explicit desktop/navigation/connection/property/phase labels per language (4,400 lookups), distinct application/password labels and the iCloud.com identifier. Static resource checks cover 252 explicit keys in all twenty languages. This does not test real account revocation or new sign-in.

The full resource audit remains incomplete: fr/es/it/pt/nl each lack 128 base keys; thirteen JSON locales each lack 124. No extra keys or placeholder mismatches were found (`localization-all-language-audit-r88.json`). These are further resource-only edits awaiting a batched Catalyst rebuild; r85 remains the latest prepared clone, unlaunched and uninstalled.

The localization runner now records hashes of the successful executable, source and bundled JSON resources, then deletes only its own exact newly created `/private/tmp/OpenCommander-LocalizedHistoryBuild-*` tree. Cleanup runs after success; a failed invocation exits before it. `localized-cloud-form-cleanup-r89.log` exited 0 with the full runtime checks and hashes, and independent inspection confirmed that precisely its newly created directory was gone. This removes only owned test build output, not personal files, other runners, recovery data or the running duration fixture. Failed-run cleanup behavior was not newly fault-injected.

## File-tool and property messages (r90)

Added 44 more keys in eighteen locales (792 entries): bounded folder-size calculation and partial results, file creation, folder-app choice, archive extraction, NTFS automatic-access settings, online OneDrive descriptions, ZIP timestamps, remote download/readback phases, rename recovery, sort headers and conflict/invalid-name tool errors. The original permission/recovery/no-overwrite/no-rename meanings are preserved. Existing values were not overwritten. The key list and matrix are `tool-property-keys-r90.json` and `tool-property-translations-r90.json` in the acceptance artifact directory.

`localized-tools-runtime-r90.log` returned exit 0, retaining source/resource/executable hashes and removing only its successful temporary build. It checks 264 explicit resource values per language in twenty languages (5,280 lookups), plus 660 persisted coded-failure renderings. New formatted-result checks preserve owner/group/capacity/available field order, size/checked-count/read-error-count/reason order in partial folder-size results, actual newlines, sort indicators and file/rename references. The static gate covers 296 explicit keys with no fallback, duplicate-key or placeholder drift.

The remaining full-base gaps are 84 keys in each of five built-in locales and 80 in each of thirteen JSON locales, with no extra keys or placeholder mismatches (`localization-all-language-audit-r90.json`). These remain batched resource edits, not a new Catalyst launch/install.

The Linux reference was checked directly without executing its source: `linux/opencommander/i18n.py` at `4f8a05db4085697646bb1a543f1fc9591d18f62e` defines English/German dictionaries, 67 keys each. It provides no additional translations for these eighteen Mac locale resources (`linux-localization-reference-r90.json`). The twenty-language resource checks are the existing Mac/mobile build gate; they must not be described as evidence that Linux has twenty complete language dictionaries or as a complete Linux feature acceptance.

## Account binding and recovery notices; bare-template regression (r91–r94)

Added thirteen account-binding/configuration/recovery notices to eighteen locales (234 entries), preserving original-account binding for earlier transfers/Undo, explicit reconfirmation, file ownership/permissions, and distinctions between an unavailable provider and an empty directory. Fully contextual provider notices retain their provider-name argument. The matrix and key list are `cloud-recovery-translations-r91.json` and `cloud-recovery-keys-r91.json` in the acceptance artifact directory.

The initial resource run r91 exited 0 but did not assert that a bare argument-requiring error template is displayable. Extending the test reproduced an existing formatter defect (`bare-provider-template-baseline-r92.log`, exit 133): persisting `cloud_domain_disabled` without its provider argument could display a raw `%@` in History. Actual Pane.swift folder errors already call these templates with a provider name; that working path is unchanged.

HistoryFailure now persists only argument-free known provider keys. Known templates needing context, when supplied incorrectly as bare errors, render the existing translated generic failure while preserving domain/code. Older encoded bare-template records are handled the same way, without inventing/storing a provider name or private path. Direct alert presentation also routes that incomplete-key case through the formatter. Unknown literal provider diagnostics retain their existing handling.

`localized-cloud-recovery-runtime-r93.log` exited 0: 42 valid persisted identities per language (840 renderings), two malformed-template cases per language including old-record decoding and direct presentation, and 277 explicit resource keys per language (5,540 lookups). Contextual provider formatting and permissions `600` remain checked. `history-template-regression-r93.log` passed sixteen History-store groups, including three actual owned child SIGKILL durability boundaries. Static resource checks pass 309 explicit keys in all twenty languages. Full locale gaps remain 71 keys in five built-ins and 67 in thirteen JSON locales, without extra keys or placeholder mismatches (`localization-all-language-audit-r93.json`). This is not live provider outage/rebinding or native visual acceptance.

`catalyst-history-template-r94.log` ended with TEST BUILD SUCCEEDED (exit 0), including all resource batches since r85. All thirteen packaged JSON resources match current source exactly; hashes for those resources, the formatter, Swift dictionary and relevant source are in `history-template-source-hashes-r94.json`. The isolated r94 clone's extension was detached without registration and its ad-hoc signature verified deep/strict. It remains unlaunched and uninstalled: the fresh CUA inventory still reports locked Mac. Superseded never-launched r85 build output alone was removed after identity/process checks (`superseded-test-build-cleanup-r94.json`); active r50, latest r94, evidence logs and the live r70 duration process were preserved. That frozen duration binary predates the registry and formatter changes and cannot certify their long-duration behavior.

## Apple/Google login distinctions (r95)

Added eleven authentication/quota resources to eighteen locales (198 entries): incorrect Apple credentials, incomplete setup, generic HTTP 401 rejection, other sign-in failures, device verification, web-access approval, incomplete cloud login, missing OneDrive drive choice, Google shared-app quota/unavailability and sign-in method guidance. The current regular Apple password remains distinct from an app-specific password and from desktop client-registration fields. Existing values were preserved; the matrix is `cloud-auth-translations-r95.json` with `cloud-auth-keys-r95.json` in the acceptance artifact directory.

`localized-cloud-auth-runtime-r95.log` returned exit 0 with 52 valid persisted error identities per language (1,040 renderings), two malformed-provider-template cases each, and 288 explicit resource values each (5,760 lookups). It retains HTTP 401 text, separates incorrect credentials/device verification/web approval, and distinguishes quota from expired login. Static resource checks cover 320 explicit keys in all twenty languages without fallback, duplicates or placeholder mismatch.

`tests/run-cloud-runtime-tests.sh` also returned exit 0 with default isolated fixtures (`cloud-auth-classifier-regression-r95.log`). Existing production classifier tests recognize incorrect-password variants, device verification, web approval, generic Apple sign-in failure, HTTP 401 and Google quota/revocation distinctly, without echoing synthetic secret detail. Configuration/account/token identity and private-file checks, bounded process I/O, loopback-only callback routing and explicit password questions also pass. No `--install` flag, real provider login or personal configuration was used; this is not a live Apple/Google account acceptance.

The full resource audit still has 60 missing keys in five built-in locales and 56 in thirteen JSON locales, no extra keys or placeholder mismatches (`localization-all-language-audit-r95.json`). These resource-only changes await the next batched Catalyst build; the latest prepared clone remains r94, unlaunched and uninstalled.

## OAuth callbacks and assistant guidance (r96)

Added eleven assistant/configuration/privacy resources to eighteen locales (198 entries). They retain explicit distinctions between invalid desktop registration, occupied callback port, incomplete secure completion, expired browser flow, an actual verification code versus the literal SMS-request command, and merely opening a website versus connecting files. Extended guidance preserves existing-account behavior, private credential storage, location removal versus provider revocation, publisher/custom registration and device approval. The matrix and key list are `oauth-assistant-translations-r96.json` and `oauth-assistant-keys-r96.json` in the acceptance artifact directory.

The duplicate/equivalent-name notice previously instructed every cloud user to resolve names in Google Drive, although CloudFileClient's shared ambiguity handling covers other providers too. English/German now refer to the provider's app or website; all eighteen new translations use that same scope. Hiding ambiguous entries and blocking whole-folder copy/compare remains unchanged. This changes guidance only, not provider behavior.

`localized-assistant-runtime-r96.log` exited 0: 56 valid persisted identities per language (1,120 renderings), the malformed-template cases and 299 explicit resource values per language (5,980 lookups). New guards retain the exact loopback redirect `http://localhost:53682/`, callback port `53682`, PKCE identifier and literal `sms` guidance. Static checks cover 331 explicit keys across twenty languages with no fallback, duplicate-key or placeholder drift.

The full locale gate still lacks 49 base keys in each of five built-ins and 45 in each of thirteen JSON locales, with no extra keys or placeholder mismatch (`localization-all-language-audit-r96.json`). These are further resource-only edits pending the next batched Catalyst build. No real authentication, new access grant, native app launch, production install or release was performed.

## Preview and archive diagnostics (r105/r106)

Added six missing diagnostics in eighteen languages (108 actual translated
entries): the128MiB image limit, parameterized file-size limit, stalled/timed-out
preview, first2MiB read-only text notice, non-UTF-8 text, and unreadable/encrypted/
unsupported archives with no password-dialog support. Existing EN/DE behavior
and the actual preview/archive safety limits are unchanged. These changes remove
English fallback for those messages; they do not add password-protected archive
extraction. Translation input and exact applied values are retained in
`preview-archive-translations-r105.py` and `.json`.

The structural placeholder checker previously recognized %@/%d/%s but silently
ignored %lld. It now recognizes C length modifiers, positional arguments, widths
and precision. Regression assertions distinguish %lld from %d and preserve %%
and positional %@. The complete shared-key audit across all20 app languages and
Android resources found no existing placeholder mismatch under the stronger
checker. Missing keys remain failures; no gate or language was removed.

`localized-preview-archive-final-r106.log` returned exit0 using compiled
Localization.swift and bundled JSON locales:56 valid persisted identities per
language, two malformed-provider-template cases each and305 explicit resource
lookups each. The added size formatter check passes5000000123 as Int64 and
requires all digits to appear, without a raw %lld token or32-bit truncation. This
is a formatter/resource test, not a download of a file of that size. The final
summary count is now derived from the actual key array to prevent stale counts.
An initial added test called a nonexistent L10n.format helper; the retained r105
compiler failure was corrected to the actual L10n.get API before the successful
r106 runs. It is not counted as an app runtime failure or a passed run.

Static checks pass337 explicit desktop/connection/transfer resources in all20
languages,27 duplicate-free Swift dictionaries and17 mobile storage labels in
all20 languages (`localized-preview-structural-r106.log`). The unchanged complete
locale gate still fails:43 missing base keys in each of five built-ins and39 in
each of thirteen JSON locales; no extras or placeholder mismatch. The all-language
audit is `localization-all-language-audit-r105.json`; the full-gate failure log is
`localization-full-gate-r105.log`. EN/DE remain complete at571 base keys.

The prepared r104 test clone predates these six resources; they require the next
batched app build before installation. A fresh CUA inventory again reported the
Mac locked. No app was launched or replaced, no cloud account was changed and
no complete Linux/UI/manual case is promoted from this bounded resource run.
