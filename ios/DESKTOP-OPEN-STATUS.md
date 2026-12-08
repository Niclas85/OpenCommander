# Current native file opening — 4 November 2026

Ordinary folders and supported archives open in the pane. Enter/Open displays supported images and media in the integrated viewer, matching the Linux interaction. Other documents use the macOS default application through NSWorkspace. The Open With context action always offers the native application picker for the clicked file and preserves the default association. Cancelling that picker returns the status line to Ready.

The current FILE-10 acceptance uses a new33-file D1 fixture with empty A/B targets, a read-only R target, Unicode/long/hidden/zero/one-byte/1MiB files, nested/empty folders, local symlink and separate collisions. Actual Enter opens the expected text in TextEdit and the PNG in the integrated blue-image viewer. Explicit Open With→Preview opens that exact PNG URL and motif. Open With→Chrome creates the correct200×100 local image tab; browser page-content inspection is policy-blocked and not claimed. Native source/association readback remains exact. A stale Opening file status after Cancel was reproduced in QA52 and corrected. Final signed QA53 visibly returns to Ready after Cancel; the dataset and associations remain unchanged.

Evidence: `../ntfs/NTFS3G/.build-native/acceptance-20261030/desktop-open-result-r597.json`. This bounded result does not certify every document format or account/provider matrix. The September observations below are historical and do not override the current media-routing behavior.

# macOS default-application opening — 9 September 2026

The Mac Catalyst app now delegates file opening to public AppKit NSWorkspace
APIs through the signed, embedded OpenCommanderMacBridge native bundle.
Double-click, Command-O and Command-Down use the system's default application,
without an image-only extension allowlist. Ordinary directories navigate inside
OpenCommander; document/application packages and ZIP files use their system
handler. Their contents remain accessible through the tree/context menu.

The context menu offers Open With (a native application picker, without changing
default associations), Preview, and Browse Contents where applicable. Space and
Command-Y invoke Quick Look separately; preview support depends on Quick Look.
The in-app Help explains these distinctions.

Physical URLs are handed directly to the chosen application, including cloud
URLs. Successful handoff does not guarantee successful decoding or downloading.
ZIP members are extracted to unique temporary directories; edits to those copies
are not written back into the ZIP. Preparation runs asynchronously with a timeout.

## Verification

- Signed Mac Catalyst and unsigned iOS Simulator builds: PASS.
- Native bridge principal-class/shared-protocol load: PASS.
- Visible double-click tests from installed OpenCommander: TXT → TextEdit;
  JPG, PNG and PDF → Preview; MP4 → QuickTime; RTFD package → TextEdit: PASS.
- Unknown extension: default-open error displayed; Open With → TextEdit opened
  the synthetic content: PASS.
- Selected PDF + Space: native Quick Look panel with the correct filename: PASS.
- DOCX → Pages and WAV → Music: application handoff observed, but their first-run
  license/setup screens prevented content verification. No terms were accepted.
- ZIP default opening, every possible document format, and cloud content opening
  are not claimed as runtime-tested. A compatible, initialized app is required.
- Google Drive still independently reports an account/provider failure; see
  IMAGE-PREVIEW-STATUS.md. No Drive reset or permission reset was performed.

All content-open tests used synthetic local files. Existing user documents,
external disks, file associations and unrelated application windows were preserved.
The update is installed at /Applications/OpenCommander.app with the same signing
identity/designated requirement. No commit or push was performed for this change.

The fixture/protocol test source is tests/DesktopOpenTests/main.swift.
