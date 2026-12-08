# Folder app setup — 7 December 2026

After the first-run folder-app result is acknowledged, OpenCommander now continues to the storage-access and Help onboarding. This applies to both a confirmed association and a rejected or unavailable system request. The normal settings action stays in settings. The unconfirmed-association message no longer sends the user back through the same request.

The Mac Catalyst Release build and four targeted onboarding scenarios passed. The scenario harness exercised the production routing with controlled system replies. macOS continued to resolve ordinary folders to Finder in the preceding physical tests. In the visible isolated Mac QA run, acknowledging the controlled rejection opened Help. A new app process kept the completed onboarding state. The separately signed and notarized Build 688 was installed and passed the physical NTFS check. Successful system-wide reassignment remains outstanding.

# Folder default and unified Mac styling — 27 September 2026

The Mac app asks once whether it should open folders instead of Finder. No
association is changed by installation, first launch, or Later. The choice is
available again through the Default folder app toolbar button, including an
explicit action to return the folder association to Finder. Errors are shown;
success is reported only after the native API completion succeeds.

The AppKit bridge uses Apple's public
[setDefaultApplication(at:toOpen:completion:)](https://developer.apple.com/documentation/appkit/nsworkspace/setdefaultapplication(at:toopen:completion:))
for UTType.folder. This is not replacement of Finder's desktop or system UI.
Document associations are untouched. Folder capability is declared with Alternate
handler rank, and incoming file URLs are validated as non-package directories
and routed into the active pane without reopening the default handler.

The Mac toolbar uses neutral surfaces, red destructive actions, larger labels,
and consistent borders. Both panes share the blue accent; the light selection
color is blue. Dialog appearance follows the selected app theme.

Verification:
- Mac Catalyst experimental NTFS build and strict deep signature verification pass.
- Installed with the previous app backed up; NTFS build condition preserved.
- First-run choice visibly appears; Later dismisses it without choosing an app.
- Relaunch does not repeat the prompt; the toolbar reopens it with both choices.
- Light-mode layout visually inspected. English and German text included.
- Actual association change, rollback and OS-delivered folder-open events are
  implemented but NOT end-to-end verified: no user default was changed during QA.
- iOS build was blocked by disk exhaustion; it is not reported as passing.
- The first Mac build also hit disk exhaustion; its retry succeeded. Cleanup of
  the temporary iOS build was rejected by the environment; no files were deleted.

No release or push was performed. The current dialog is left open for the user's
own selection. Local installed-app backup: /tmp/OpenCommander-Before-Design.Mavhre.
