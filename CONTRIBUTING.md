# Contributing to OpenCommander

Thanks for helping improve OpenCommander.

## Good First Contributions

- Improve translations.
- Report bugs with clear reproduction steps.
- Test file operations on different Android versions.
- Improve app store screenshots or copy.
- Suggest small usability improvements.

## Bug Reports

Please include:

- Platform, operating-system version and OpenCommander build. For Android or iOS, include the device model.
- What you tried to do.
- What happened.
- What you expected.
- Whether the issue happened with files, folders or ZIP archives.

Record each confirmed OpenCommander defect in the [shared regression list](docs/cross-platform-regressions.md) when you find it. Record defects in the test tooling there too and state which results they invalidate. Reuse the existing issue ID when the cause matches and link the affected acceptance case IDs. Include the smallest test data set, reproduction steps, expected and actual results, and evidence without personal data. Add the fix reference and retest result when available. Link macOS findings to the affected Windows cases in the `Mac-Regressionen` column of the [case table](docs/windows-acceptance-cases.csv). Record Linux and Windows results separately for each tested build. Include the equivalent platform steps or the missing prerequisite if a case cannot be reproduced on that platform.

Check the CSV, JSON export and regression list references with `python3 tests/check-desktop-regression-links.py` before committing documentation changes.

## Feature Requests

Please describe:

- The workflow you want to improve.
- Why it matters.
- Whether it should work in portrait, landscape or both.
- Any privacy or permission implications.

## Development

Build debug APK:

```powershell
.\gradlew.bat :app:assembleDebug --no-daemon
```

OpenCommander should remain:

- free
- open source
- local-first
- without ads
- without tracking
- usable without an account
