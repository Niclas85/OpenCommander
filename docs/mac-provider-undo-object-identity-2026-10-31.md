# Provider file identity in History/Undo, 31 October 2026

Continuation toward macOS/Linux parity, WebDAV excluded. The remaining manual
Linux plan is re-read against reference4f8a05db4085697646bb1a543f1fc9591d18f62e.
Its158 cases still have53 native_verified /97 partial /8 environment_required;
these new engine checks do not promote an original manual sequence.

## Actual defect and correction

r305 executes a new regression: copy an owned Google-style file to Dropbox,
persist/reopen History, clean the completed provider journal, then replace the
target with a new provider object holding identical bytes. Old Undo accepts the
replacement and mutates it. The runner exits1 with `Same-byte foreign provider
file authorized persisted Undo: copy-current`.

New supported path-backed provider objects save their stable providerID in the
Undo object, separately from the session-local logical ID/path. Undo verifies it
before mutation, including the retained previous version and source-restoration
preflight. Native Graph objects bind their existing immutable native ID instead.
Content checks remain required; a name and matching SHA256 cannot grant ownership
of another object. Read-only already-undone detection checks the previous object
ID as well as the restored content before reporting an earlier restoration.

Replacement intents now save originalProviderID before retiring the original
target and recheck it both at the original and retained name. Cached nested
cross-provider replacement journals must match the outer planned provider ID.
The final target must match the upload's owned provider ID, and the retained old
target must still match the saved original ID before its History record is built.

r308 also exposes a repeat-Undo defect for ordinary file replacement: after the
old target is restored, a retry reports cloud_undo_changed. The corrected
read-only completion path recognizes the exact restored previous provider object
for flat file replacements. It does not infer ownership for another mutation
or extend that path to unproved generic directory descendants.

## Older records and scope

The optional ID field keeps older History readable. A supported-provider Undo
without a verifiable object ID refuses before provider writes; it is not silently
upgraded by observing the current same-name file. The existing localized
"Undo is not available for this history entry" message is reused through
cloud_undo_unavailable in all20 supported language resources. A German/English
switch on the saved HistoryFailure verifies that the message is not frozen in
the old language. Existing stronger retained-source proofs remain usable.

This is root-object identity, not ownership of every generic directory child.
Native folder publication retains its separate created-child-ID capability.
Generic directory publication/descendant authority and native Google original
retirement remain separate work. Identity reads are boundary observations,
not an atomic provider transaction against an arbitrary concurrent writer.

## Observed evidence

Artifacts: `ntfs/NTFS3G/.build-native/acceptance-20261030/`.

- r305: actual copy-Undo foreign-object baseline failure, observed exit1.
- r306: four corrected groups, observed exit0: current copy/replacement targets,
  retained previous target and cross-move replacement replay.
- r307: broader default regression, observed exit0 (before the later plain-file
  replay correction/new process-loss test); not claimed as final-source coverage.
- r308: planned replacement guard and legacy/localization checks pass, then the
  plain replacement replay case fails, observed exit1.
- r309: six corrected focused groups, observed exit0.
- r310: seven groups, observed exit0, adding actual own-subprocess SIGKILL after
  complete provider restoration but before History acknowledges Undo. The child
  reopens the saved History independently. The parent verifies committed old
  content, expected SIGKILL and a private durable marker, substitutes a same-byte
  foreign previous object and requires refusal with zero source/target mutation;
  restoring only the generated original permits read-only successful replay.

All tests use generated files and controlled source transports. They do not
claim live provider acceptance, visible mouse testing or a computer restart.
The installed app remains unchanged. Final-source broad regressions and a
rebuilt QA app are still required after this correction.

## Upload publication ownership follow-up

The broader r311 checkpoint regression completed with exit0 and215 PASS lines
(including summaries). The independent r313 cloud-client run then exposed a
real replacement recovery gap: a committed upload could lose its final receipt
when the process died immediately after the provider rename. The stronger
replacement guard correctly refused to adopt that final name without ownership.
The failed generated restart fixture is retained; no ownership proof was
fabricated for its old journal.

New flat-file uploads to supported path-backed providers record a private,
fsynced publication proof before the final rename. It binds job/account/endpoint,
staged SHA256 content, private UUID path, final path, stable provider object ID
and the resolved parent storage identity. Recovery checks the exact saved ID,
parent and bytes before either acknowledging the published file or publishing
that exact private object. A missing proof never grants authority from a name
or identical bytes. A corrupt proof refuses. The final receipt also checks the
saved provider ID on subsequent replay. Recovery of a private upload uses the
same rename primitive as initial publication, avoiding an ordinary user Move's
extra recovery copy.

r315 compiled this bridge but stopped on the old test's assertion that removal
of only receipt.json must remove all ownership: the new independent durable
proof remained. The fixture now distinguishes proof-backed recovery from
absence of both proofs; the latter still cannot acquire destructive Undo.
r316 then completed the independent client/restart suite, including actual
controlled process kills at new/replacing publication and source retention,
with observed exit0. r317 completed the localized History suite, observed
exit0:20 languages,56 persisted error identities and305 explicit labels per
language, plus malformed provider templates and regional aliases.

r318 is not a pass: compilation stopped because OnlineUndo.swift was changed
while the compiler was still reading it. The source was frozen and a fresh
r319 run started. Its additional assertions cover same-byte foreign target
rejection, restoration of the owned object, and recovery before publication
without redundant provider copies. Final current-source results are recorded
separately after completion. These are synthetic transports, not live account,
mouse or hardware acceptance.

r319 completed with observed exit0 and92 PASS lines (including summaries).
It includes the same-byte foreign publication guard, recovery after restoring
the actual owned object, corrupt/missing publication proof checks, and a fresh
client recovering the exact private object without a redundant recovery copy.
The four controlled SIGKILL publication/retention combinations for new and
replacing transfers also completed. r320 compressed only four obsolete closed
checkpoint test binaries after verifying decompressed SHA256 against the raw
files, freeing45082603 bytes; the manifest preserves their hashes and archives.

r321 broad current-source run stopped with exit1 in the mid-upload parent
substitution fixture. The strengthened pre-publication authority check refuses
before final rename; the old assertion attempted to read the intentionally
absent final filename. The test now requires exact local/private upload bytes,
a failed card without a success receipt, and no final publication into the
unapproved parent. The separate late-Cancel test now arms on actual final
publication rather than any upload mutation, preserving its original final
authority-read boundary. No production guard was relaxed. r323 repeats the
full current-source runner after these fixture corrections.

r323 passed all three strengthened mid-upload parent-substitution cases,
then exposed an actual late-Cancel regression: cancellation during the new
post-publication parent identity read prevented the durable final receipt.
The bounded final verifier now runs in an independently uncancelled read
context after publication, like the existing queue final authority read.
It only reads identity/content and writes the local receipt; it cannot upload,
publish, or retire a source. Pre-publication cancellation remains effective.
r324 is the full regression of this correction.

r324 completed the full current-source checkpoint runner with observed exit0,
215 PASS lines including summaries and no FAIL line. It includes the actual
late-Cancel receipt regression, all three mid-upload parent-substitution cases,
provider-ID History/Undo substitution and real own-process-loss cases, native
directory copy/move/replacement queues and the52 download tests. This is bounded
software evidence, not a promotion of full158-case manual acceptance.
r327 archived all19 exact closed generated download-kill roots named by that
terminal run:177306702 logical bytes became243169 compressed bytes. Every
regular/hardlink file SHA256 and symlink target was verified from the archive
and again from the raw tree before raw removal. The current test binary is
preserved. No personal files or other projects were changed.

r326 Catalyst build-for-testing completed with observed exit0. The never-launched,
unregistered QA candidate in ui-20261031-r194 was rebuilt, its regenerated
filesystem extension detached for isolated testing, and its ad-hoc deep/strict
signature verified. r328 records both executable and debug dylib hashes and
current source hashes. The production signed/notarized Build29 remains unchanged.
CUA again reported locked desktop and the approved read-only driver observed
com.apple.loginwindow despite the user's unlock report. No mouse events or
lockscreen input were sent. Visible acceptance and production installation
therefore remain open; the158-case ledger is still53/97/8, complete=false.
