# macOS cloud browsing — 9 September 2026

## Google Drive for desktop trash — 17 December 2026

- The generic cloud warning previously blocked **Delete** inside Google Drive's
  synced folders, including online-only items under **My Drive**. OpenCommander
  now verifies the original entry with macOS File Provider and sends it straight
  to the system trash API for Google Drive for desktop to sync. OpenCommander
  creates no recovery copy. The app refreshes both panes and records the result
  in History. Restore the items in Google Drive.
- Regression check for a platform with a Google Drive sync integration. Create
  a small text file and a folder containing a file in Google Drive. Wait for the
  sync client to show the two entries as online-only. Open that synced folder
  in OpenCommander, select the text file and folder, then choose **Delete** and
  **Move to Trash**. Both rows should disappear. Check the same items in Google
  Drive's online trash after sync. Check that provider roots and preserved
  archives never enter this path.
- The arm64 Mac Catalyst test app passed the two-item test. Both items had zero
  allocated blocks before selection. The list went from two entries to zero,
  History recorded two entries, and the Google Drive API confirmed both original
  item IDs in the provider trash. `sh tests/run-cloud-storage-tests.sh` also passed.

## Initial provider trash audit — 17 December 2026

`sh tests/run-cloud-client-tests.sh --provider-trash-only` passed for all five
online backends. The tests covered files and folders, rejected replaced or
ambiguous selections and changed account bindings, and verified that deletion
passes no download or local recovery destination to the backend.
`sh tests/run-remote-tests.sh` also passed the pCloud/WebDAV mount-policy checks.

The table records the initial audit. The follow-up below documents the
completed live checks.

| Provider | Live result | macOS sync or mount |
| --- | --- | --- |
| Google Drive | Direct backend moved a test file and populated folder to Google Drive trash. The Drive API confirmed both original IDs. | The two-item File Provider test above passed in the Mac app. |
| OneDrive | The dedicated suite passed 157 checks, including conditional Graph recycle and five selected folders. The installed app was signed in, but a transfer reservation blocked creation of a new fixture. [Build 706 live evidence](../docs/cross-platform-regressions.md#onedrive-ordner-in-der-mehrfachauswahl-löschen-und-anmeldung-wiederherstellen) covers the native Microsoft connection. | The sync folder uses the online-location guidance. A live sweep of an active OneDrive File Provider account is outstanding. |
| Dropbox | Direct backend moved a test file and populated folder. Dropbox returned both paths as deleted and the active test folder was empty. | The sync folder uses the online-location guidance. No Dropbox sync client was active for a live test. |
| iCloud Drive | The direct backend accepted trash for a test file and populated folder, and its active list became empty. Independent verification in Recently Deleted is outstanding. | The system sync folder uses the online-location guidance. |
| pCloud | The automated direct-backend test passed. A connected direct account is needed for live trash verification. | An OpenCommander-mounted pCloud WebDAV share points to the online location or provider website for trash. No pCloud WebDAV share was mounted for a live test. |

The live backend checks used small synthetic objects through the same provider
runtime commands as the app. The production OneDrive transfer reservation was
left in place. The audit updated the test record without extending the Google
File Provider change to other sync folders.

### Sync-folder follow-up and pCloud live test — 17 December 2026

- The native trash route covers verified Google Drive, OneDrive, Dropbox and
  iCloud Drive File Provider entries. The bridge checks that the selected item
  belongs to the same domain as the account root. Account roots, preserved
  Google archives, OneDrive shared-library roots and macOS-managed top-level
  iCloud Desktop and Documents folders are protected. Legacy sync folders
  without a verified File Provider domain retain the online-location guidance.
- The previous iCloud listing stalled inside Foundation file coordination.
  Using `immediatelyAvailableMetadataOnly` for directory enumeration loaded
  the synthetic fixture in the rebuilt Mac Catalyst app. A single app action
  trashed a Unicode text file and a populated folder. Both rows disappeared,
  History showed two successes, and the authenticated iCloud endpoint reported
  the active fixture directory empty. After sign-in, iCloud.com **Recently
  Deleted** showed both test objects as `Prüfung` (the web view hides the
  `.txt` extension) and `Testordner`, with 29 days remaining on each.
- pCloud EU was tested through **pCloud online** in the Mac app. A synthetic
  file and a populated folder disappeared from the active listing and recorded
  two successes in History. Both appeared in the signed-in pCloud browser trash.
- The official OneDrive client was reconnected to the existing personal
  account. Its proposed sync folder was rejected during setup, so a new folder
  named `OneDrive-Personal-Sync` was created on the Mac. The `OneDrive` alias
  inside it resolves to the registered cloud root. Synthetic fixture upload to
  the personal OneDrive was verified on the web.
- Foundation trash rejected an uploaded file with `NSCocoaErrorDomain 513`
  during the live probes. The app now uses coordinated deletion for files and
  folders in verified OneDrive and Dropbox File Provider domains. It validates
  the provider and item identity and checks the upload state of each selected
  item and all descendants before deletion. A Dropbox test with pending uploads
  was refused and the fixture contents were verified byte for byte.
- After the Dropbox upload completed, the arm64 Mac Catalyst Build 723 test
  app moved an uploaded file and a populated folder from each sync folder.
  History recorded four successful operations and all four items disappeared
  from their active folders. The provider web recycle bins showed both
  OneDrive fixtures (`a79071d2`) and both Dropbox fixtures (`bd1156e3`).
  Dropbox grouped the items and displayed both exact fixture names in its
  recovery details. The items were left in the provider recycle bins.
- The cloud storage suite and the direct provider-trash regression checks
  for all five online backends passed.
- Build 723 was signed with Developer ID and Apple accepted the complete
  package with no issues. The installed app passed the NTFS distribution gate
  for the stapled ticket, Gatekeeper, writable FSKit and the helper. It
  replaced Build 722 in `/Applications` and started successfully without a
  Mac restart. Build 722 was retained as a rollback copy.

## Direct online trash in installed Build 723 — 18 December 2026

Opened the saved online locations in the Mac app. The toolbar **Delete**
command or the Delete key opened **Move to Trash**. After confirmation,
the entries disappeared from the active online listings. The provider
web interfaces confirmed the same synthetic entries:

| Direct online location | Confirmed in provider trash |
| --- | --- |
| OneDrive online | Empty OneDrive test folder ending in `a79071d2` |
| Google Drive online | `fixture.txt` from the dedicated Google Drive trash test folder, via the Delete key |
| Dropbox online | Empty Dropbox test folder ending in `bd1156e3` |
| iCloud Drive online | Empty iCloud test folder ending in `c5c78a1e466f49b9993e0329c97c5f61` in Recently Deleted |

The preceding pCloud EU test used the direct **pCloud online** location.

## Implemented

- Discover all directory-based File Providers below `~/Library/CloudStorage`,
  including multiple Google Drive/OneDrive accounts and other provider names.
- Discover iCloud Drive and conventional legacy home-directory sync folders;
  resolve symlinks and deduplicate their targets.
- Label Google folders containing `.drive_fs_ignore_preserved_domain` as
  local archives, keep them accessible, and sort them after active locations.
- Load macOS file lists and tree children off the UI thread. Coordinate cloud
  directory reads with NSFileCoordinator, prefetch directory metadata, and
  reject outdated asynchronous results after navigation/refresh.
- Distinguish loading, slow response, empty directory and read failure. Failed
  listings clear stale rows and expose a Try Again button; Cmd-R also retries.
- Observe the current cloud folder through NSFilePresenter with debounced
  refreshes. Refresh cloud panes after app activation. Stop old observers on
  navigation/deinitialization.
- Do not automatically recursively calculate cloud-folder sizes.
- Explain provider setup, My Drive, archives, retries and custom sync folders
  in Help (German/English, fallback for other languages).

## Verification

- Signed arm64 Mac Catalyst Debug build: **PASS**.
- iOS Simulator Debug build, signing disabled: **PASS** (no iOS UI run).
- Native Foundation tests: **PASS** provider discovery, multiple accounts,
  legacy roots, symlink deduplication, broken links, preserved-domain labels,
  path boundaries, Unicode, hidden files, directory metadata, empty versus
  missing directory and real coordinated-change notification delivery.
- Read-only live metadata: active Google Drive contains one top-level folder,
  with **696** entries in `Meine Ablage`; iCloud Drive contains **5** folders.
- Installed `/Applications/OpenCommander.app`: Google Drive's 696 entries
  visibly load; iCloud folders and an existing nested audio filename display.
  Cloud sizes display a dash rather than launching an account-wide size scan.
  The old Google domain is visibly labeled as a local archive.
  A displayed Google JPEG was independently verified as `compressed,dataless`
  with `ls -lO`: online-only placeholders are included, without opening content.
- Visible local recovery test: open a synthetic folder, temporarily rename it
  outside the app, Cmd-R, verify explicit missing-folder error, restore it,
  press Try Again, verify its test file reappears.
- Installed app signature verification passes, with the same designated
  requirement as the previous installed build. Previous bundle backed up to
  `/tmp/OpenCommander-AppBackup.hpQlHE/OpenCommander.app`.

Run the native tests with Xcode's selected SDK:

```sh
xcrun --sdk macosx swiftc -swift-version 5 \
  ios/OpenCommander/MacFileSystem.swift ios/tests/CloudStorageTests/main.swift \
  -o /tmp/opencommander-cloud-tests
/tmp/opencommander-cloud-tests
# Optional: only list metadata in locally configured real provider folders.
/tmp/opencommander-cloud-tests --live-read-only
```

## Limits

Follow-up: the Google Drive account subsequently reported a provider failure
when opening online-only content. See [image preview findings](IMAGE-PREVIEW-STATUS.md).
Successful metadata listing does not establish that cloud contents can download.

Legacy or custom sync roots remain accessible through Choose Other Folder.
An active File Provider domain is required for the native provider-trash
path. Finder badges and pin/evict controls are outside this sync-folder
implementation. The live trash tests used synthetic objects.

References: [Google's File Provider integration](https://support.google.com/drive/answer/12178485?hl=de),
[Microsoft's Files On-Demand overview](https://support.microsoft.com/en-us/onedrive/save-disk-space-with-onedrive-files-on-demand-for-mac),
[Apple file coordination](https://developer.apple.com/documentation/foundation/nsfilecoordinator).
