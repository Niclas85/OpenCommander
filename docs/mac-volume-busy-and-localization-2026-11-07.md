# Native volume lifecycle and busy error

Tested only a new owned 64 MiB HFS+ disk image named OpenCommander-MountQA-r1224. No Elements or NAS access and no personal-file changes.

## Actual lifecycle

QA160 Connections listed the image with Eject / Disconnect. Native eject completed and removed the mount. Reattached the exact same image without mounting it; the native Mount action then opened the volume and its exact 47-byte Proof.txt. Held an own Python descriptor and working directory on that volume. Native eject refused it, left the mount and proof intact, and restored Refresh/Done/eject interactions. No force option was used.

The error was initially rendered as a generic failure. An independent call to the same NSWorkspace API while the own holder was active confirmed NSOSStatusErrorDomain -47. Xcode SDK MacErrors.h defines fBsyErr as -47. Added a narrow mapping for that status and POSIX EBUSY to an explicit file/drive-in-use explanation. Other unknown OSStatus presentation is unchanged. Stored History retains only domain/code, without raw host diagnostics.

QA161 repeated the held-file refusal in German and displayed the new actionable German text. Released the own holder, retried through the same native panel, and eject succeeded. The proof bytes matched before the successful retry. Restored original pane paths and English QA language. Final mount absent; owned image retained for further tests.

## Validation and limits

- Catalyst build161 and isolated signing verification pass.
- Localized History runner exit0, all20 languages, including coded busy failures, serialization without private diagnostics and explicit resource presence.
- Native German busy message, released-holder retry, status/control recovery and exact own proof pass.
- AUTH-10 moves from environment_required to partial. Its reserved-app-transfer disconnection step remains untested. An external own open descriptor is not claimed as that transfer test.
- Production remains unchanged; computer not restarted.

Evidence: `ntfs/NTFS3G/.build-native/acceptance-20261030/mount-r1224.json`, `localized-busy-r1225.log`, `build-busy-r1225.log`.

## Newly exposed full-language failure

The full `python3 ios/localization_parity_test.py` gate fails. It found59 missing newer keys in each of French/Spanish/Italian/Portuguese/Dutch, and55 in each of the other13 bundled languages. English/German have complete key sets. The newly added busy key is present in all20. Existing targeted localization tests cover a narrower set and their success does not override this failed full gate. The missing-key inventory is `localization-key-gap-r1225.json`; the error log is `localization-busy-r1225.log` in the same evidence directory. Native Connections also used the host-language Done system label during a runtime switch to German. These are open software work, not hardware blockers.
