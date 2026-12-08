# All configured cloud connections after restart

AUTH-07 original steps require opening all successfully configured test accounts after quitting and restarting the app, preserving names, account binding and credentials without an unnecessary sign-in. It does not require a new OAuth grant, token revocation, direct iCloud setup or the complete file-operation matrix. Those have separate ledger cases.

On 7 November 2026, inspected only the public connection records in the isolated QA app preferences. Exactly two backend profiles were configured, Drive QA Source (Google Drive) and Dropbox QA Target (Dropbox), plus the native OneDrive connection. There were no saved server profiles. Did not read credential files or Keychain contents.

Quit the signed QA build 160 normally. Launched a fresh process (PID 24182) without synthetic provider flags. Opened each of the three locations and a known existing owned test subfolder. Results:

| Connection | Root file rows | Owned subfolder rows | New sign-in |
| --- | ---: | ---: | --- |
| OneDrive online | 15 | 6 | No |
| Drive QA Source | 5 | 2 | No |
| Dropbox QA Target | 5 | 2 | No |

Each list finished loading. The known owned OneDrive test folder and the Google/Dropbox thumbnail test structures prove connection to the expected test data. The complete stored public connection-record SHA-256 was identical before and after, preserving names, IDs, roots and backend references. No account was recreated, revoked or silently rebound. Restored the original local pane.

Together with the earlier independent OneDrive/Google path/content restart proofs, this completes AUTH-07 for every successfully configured test connection. Marked that case native_verified. Direct iCloud is unconfigured and remains explicitly open under AUTH-05. AUTH-01 fresh three-provider OAuth, AUTH-04 account selection and other separate authorization cases are not implied to pass.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/auth-all-restart-r1223.json` and its scoped launch log. No personal files were modified, the computer was not restarted and production was not replaced.
