# OpenCommander macOS 1.3 (Build 695) — Signed & Notarized Release with NTFS

Apple Silicon (arm64). The desktop app requires **macOS 13 or newer**;
integrated writable NTFS support requires **macOS 15.4 or newer** and user
approval of the included FSKit extension and authorization helper.

## Complete signed & notarized distribution

This package includes:

- **OpenCommander.app** (Version 1.3, Build 695)
- **OpenCommander NTFS 2** (NTFS-3G-backed writable FSKit filesystem extension)
- Narrowly scoped **NTFS authorization helper**
- Unrestricted Developer ID distribution profiles

All executable components are Developer ID signed with hardened runtime. Apple
notarized the complete app on **2026-12-08**; the notarization ticket is stapled
and Gatekeeper + distribution policy verification (`check-macos-ntfs-distribution.py`)
is enforced by the packaging script. Notarization is not a filesystem reliability
certification or App Store review.

No publisher API key, private signing key, password, cloud token or account
configuration is included. End users do not need an Apple developer account.

## Installation & NTFS setup

1. Quit any running OpenCommander instance and keep a backup of your previous
   app if desired.
2. Copy `OpenCommander.app` into `/Applications`.
3. For writable NTFS on macOS 15.4+: open
   **System Settings → General → Login Items & Extensions → By Category → File System Extensions**
   and enable **OpenCommander NTFS 2**, then approve the authorization helper
   when prompted.
4. Do not disable Gatekeeper or macOS security protections. Hibernated, dirty or
   damaged NTFS volumes may be refused writable mounts to protect their contents.
   Keep backups before using experimental NTFS writing on important data.

## Highlights & verified scope (157 / 157 macOS acceptance cases passed)

- **Dual-pane file manager & tabs**: independent left/right panes, folder trees,
  persistent per-pane tabs (`⌘T`, `⌘W`, `⇧⌘[`, `⇧⌘]`), Finder service
  (*Open in OpenCommander*), Quick Look, search, SHA-256 folder comparison and
  multi-rename with preview.
- **Direct cloud & server connections**: OneDrive, Google Drive, Dropbox and
  iCloud Drive online access; SMB/NAS shares, SFTP (key, ssh-agent or password),
  FTPS and FTP with host-key verification and optional macOS Keychain storage.
- **Resumable transfers, history & Undo**: pause/resume across restarts,
  overlapping-path reservations, verified completion, paginated history and
  guarded Undo.
- **Locations bar & Connections UI**: active location indicator, provider icons,
  dual-pane context menus (*open in other pane*, *open in new tab*), quick folder
  pinning, live filtering and 20 complete UI languages.
- **Archives**: browse and safely extract ZIP, TAR, TGZ, TAR.BZ2, TAR.XZ,
  TAR.ZST, 7z and RAR5 (with traversal/bomb protection) and create ZIP archives.
- **Verification**: All **157 agreed macOS acceptance cases** passed (documented
  in `docs/opencommander-macos-abnahmebericht-2026-12-06.md` and
  `docs/mac-open-case-requirements-audit.json`), plus Build 695 post-install
  Gatekeeper, Finder service and physical NTFS write/rename/readback checks.
- **Explicit exclusions**: **WebDAV** and automatic macOS Finder folder-default
  replacement (`START-03`, superseded by the verified Finder service) are
  excluded from the macOS scope. Public Google OAuth verification may still show
  a consent warning or test-user limit unless using your own Google OAuth client.

## Source & licenses

Use the accompanying `OpenCommander-<commit>-ntfs-source.zip` matching
`SOURCE-COMMIT.txt` and verify both archives against `SHA256SUMS-NTFS-*.txt`.
The source archive contains the complete pinned NTFS-3G vendor source, patches,
build/test scripts, `COPYING` and third-party notices.

- OpenCommander GUI & core: **MIT** (`LICENSE-OpenCommander.txt`)
- NTFS-3G FSKit integration: **GPL-2.0-or-later** (`LICENSE-NTFS-GPL.txt`)
- Bundled third-party components: `NTFS-THIRD-PARTY.md`, `LICENSE-Zstandard.txt`,
  `LICENSE-ZIPFoundation.txt`
