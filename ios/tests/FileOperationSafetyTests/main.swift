import Foundation
#if os(macOS)
import AppKit
#endif

precondition(HistoryPaging.indices(count: 0, page: 0).isEmpty)
precondition([0, 1, 50, 51, 101].map { HistoryPaging.pageCount(count: $0) } == [0, 1, 1, 2, 3])
precondition(HistoryPaging.indices(count: 50, page: 2) == Array((0..<50).reversed()))
precondition(HistoryPaging.indices(count: 1000, page: 0) == Array((950..<1000).reversed()))
precondition(HistoryPaging.indices(count: 1000, page: 19) == Array((0..<50).reversed()))
precondition(HistoryPaging.indices(count: 1000, page: Int.max) == HistoryPaging.indices(count: 1000, page: 19))
precondition(HistoryPaging.indices(count: 3, page: -1) == [2, 1, 0])
let pagedHistory = (0..<20).flatMap { HistoryPaging.indices(count: 1000, page: $0) }
precondition(pagedHistory == Array((0..<1000).reversed()) && Set(pagedHistory).count == 1000)
print("PASS bounded history pages preserve every original Undo index exactly once, newest/oldest and invalid-page bounds")
import CryptoKit

let fm = FileManager.default
// An isolated APFS test disk can hold the large streaming fixtures when the
// system volume has little space. The suite still owns only its new subfolder.
let scratch = ProcessInfo.processInfo.environment["OPENCOMMANDER_SWIFT_TEST_SCRATCH"].map {
    URL(fileURLWithPath: $0, isDirectory: true)
} ?? fm.temporaryDirectory
let fixture = scratch.appendingPathComponent("OpenCommander-SafetyTests-\(UUID().uuidString)")
try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: fixture) }
let displayDocuments = fixture.appendingPathComponent("Documents")
let displayChild = displayDocuments.appendingPathComponent("Grüße 日本語/file.txt")
let displaySibling = fixture.appendingPathComponent("Documents-other/file.txt")
precondition(FilePathPresentation.path(for: displayDocuments, documents: displayDocuments, virtualDocumentsRoot: false) == displayDocuments.path)
precondition(FilePathPresentation.path(for: displayChild, documents: displayDocuments, virtualDocumentsRoot: false) == displayChild.path)
precondition(FilePathPresentation.path(for: displayDocuments, documents: displayDocuments, virtualDocumentsRoot: true) == "/Documents")
precondition(FilePathPresentation.path(for: displayChild, documents: displayDocuments, virtualDocumentsRoot: true) == "/Documents/Grüße 日本語/file.txt")
precondition(FilePathPresentation.path(for: displaySibling, documents: displayDocuments, virtualDocumentsRoot: true) == displaySibling.path)
print("PASS native host paths stay absolute; iOS virtual Documents root/Unicode children preserve component boundaries")
func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { fatalError("FAIL: " + message) }
}
func write(_ name: String, _ content: String) throws -> URL {
    let url = fixture.appendingPathComponent(name)
    try Data(content.utf8).write(to: url)
    return url
}
func contents(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
do {
    func rejects(_ action: () throws -> Void) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try check(rejected, "exclusive creation unexpectedly succeeded")
    }
    for name in ["", ".", "..", "a/b", "a:b", "a\0b"] {
        try check(!SafeFileOperations.validNewFileName(name), "invalid component admitted")
    }
    let empty = fixture.appendingPathComponent("Neue Grüße 日本語.txt")
    let record = try SafeFileOperations.createEmptyFile(empty)
    try check(try Data(contentsOf: empty).isEmpty && record.createdFile == true, "empty Unicode creation missing")
    let saved = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(record))
    try check(saved.createdFile == true && saved.createdDirectory != true, "New File History type lost on reopen")
    try saved.undo(move: false)
    try check(!SafeFileOperations.exists(empty), "exact new-file Undo did not remove our empty file")
    let occupied = try write("Occupied.txt", "preserve me")
    try rejects { _ = try SafeFileOperations.createEmptyFile(occupied) }
    try check(try contents(occupied) == "preserve me", "existing file truncated")
    let directory = fixture.appendingPathComponent("Occupied folder")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    try rejects { _ = try SafeFileOperations.createEmptyFile(directory) }
    let dangling = fixture.appendingPathComponent("Dangling.txt")
    try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "missing-target")
    try rejects { _ = try SafeFileOperations.createEmptyFile(dangling) }
    try check(try fm.destinationOfSymbolicLink(atPath: dangling.path) == "missing-target", "dangling link replaced")
    let edited = fixture.appendingPathComponent("Edited new file.txt")
    let editedRecord = try SafeFileOperations.createEmptyFile(edited)
    try Data("later user edit".utf8).write(to: edited)
    try rejects { try editedRecord.undo(move: false) }
    try check(try contents(edited) == "later user edit", "Undo removed edited new file")
    print("PASS exclusive empty Unicode file creation, persisted typed History/Undo, existing file/directory/dangling-link protection and edited-file Undo refusal")
    let replaced = fixture.appendingPathComponent("Replaced during creation.txt")
    let retained = fixture.appendingPathComponent("Our retained empty inode.txt")
    try rejects {
        _ = try SafeFileOperations.createEmptyFile(replaced, beforeProof: {
            try fm.moveItem(at: replaced, to: retained)
            try Data("different occupant".utf8).write(to: replaced)
        })
    }
    try check(try contents(replaced) == "different occupant" && Data(contentsOf: retained).isEmpty, "raced occupant or original removed")
    let mutated = fixture.appendingPathComponent("Mutated during creation.txt")
    try rejects {
        _ = try SafeFileOperations.createEmptyFile(mutated, beforeProof: { try Data("new bytes".utf8).write(to: mutated) })
    }
    try check(try contents(mutated) == "new bytes", "creation failure removed external bytes")
    let linked = fixture.appendingPathComponent("Linked during creation.txt")
    let alias = fixture.appendingPathComponent("Other link.txt")
    try rejects { _ = try SafeFileOperations.createEmptyFile(linked, beforeProof: { try fm.linkItem(at: linked, to: alias) }) }
    try check(SafeFileOperations.exists(linked) && SafeFileOperations.exists(alias), "hard-link refusal removed entries")
    print("PASS creation ownership proof refuses raced replacement, in-place mutation and new hard link; failure retains all entries without destructive Undo")
}
do {
    let previousLanguage = L10n.currentLanguage
    defer { L10n.currentLanguage = previousLanguage }
    for (language, kind) in [("de", "Archiv"), ("en", "Archive")] {
        L10n.currentLanguage = language
        for (name, format) in [("Archiv.TAR.GZ", "TAR.GZ"), ("日本語.tar.zst", "TAR.ZST"), ("Pack.7Z", "7Z"), ("Pack.ZIP", "ZIP")] {
            try check(CommanderNativeArchive.supports(name) && CommanderNativeArchive.typeLabel(name) == "\(kind)\n\(format)", "archive eligibility/type label disagree")
        }
        try check(!CommanderNativeArchive.supports("note.txt") && CommanderNativeArchive.typeLabel("note.txt") == "TXT", "ordinary file classified as archive")
        try check(!CommanderNativeArchive.supports("notes") && CommanderNativeArchive.typeLabel("notes").isEmpty, "extensionless file classified as archive")
    }
}
print("PASS localized archive type and compound format agree with archive recognition in English and German")
let propertyFile = try write("Properties ä.txt", "fresh metadata")
try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: propertyFile.path)
let fileProperties = CommanderFileProperties(at: propertyFile, includeLocalizedType: true)
try check(fileProperties.size == 14 && !fileProperties.isDirectory && !fileProperties.isSymbolicLink, "properties selected regular file")
try check(fileProperties.localizedTypeDescription != nil, "properties report the system type for the selected regular file")
try check(fileProperties.permissions == "0640" && fileProperties.created != nil && fileProperties.modified != nil && fileProperties.accessed != nil, "properties fresh dates and reported mode")
try check(fileProperties.filesystem != nil && fileProperties.capacity != nil && fileProperties.available != nil && fileProperties.readOnly != nil, "properties real volume metadata")
let nativeProperties = CommanderFileProperties(at: propertyFile, readVolume: { _ in nil })
var nativeVolume = statfs()
try check(statfs(propertyFile.path, &nativeVolume) == 0, "real filesystem metadata fixture unavailable")
try check(nativeProperties.readOnly == (nativeVolume.f_flags & UInt32(MNT_RDONLY) != 0) &&
          nativeProperties.capacity == Int64(exactly: nativeVolume.f_blocks * UInt64(nativeVolume.f_bsize)) &&
          nativeProperties.available != nil, "omitted Foundation values must use the native filesystem report")
print("PASS properties recover filesystem capacity and access mode from statfs when Foundation omits them")
let interruptedProperties = CommanderFileProperties(at: propertyFile, checkAccess: { _, mode in
    errno = mode == R_OK ? ENOTCONN : EIO
    return -1
})
try check(interruptedProperties.size == fileProperties.size && interruptedProperties.permissions == "0640" &&
          interruptedProperties.readable == nil && interruptedProperties.writable == nil,
          "a disconnected rights check keeps independent metadata and reports current access as unknown")
let restrictedProperties = CommanderFileProperties(at: propertyFile, checkAccess: { _, mode in
    errno = mode == R_OK ? EACCES : EROFS
    return -1
})
try check(restrictedProperties.readable == false && restrictedProperties.writable == false,
          "confirmed access denial and read-only filesystem report No")
try check(fileProperties.readable == true && fileProperties.writable == true,
          "successful rights checks report Yes")
print("PASS: properties distinguish confirmed rights from unavailable access checks")
let reboundPath = try write("Properties rebound.txt", "original")
let retainedEntry = fixture.appendingPathComponent("Properties retained.txt")
let originalProperties = CommanderFileProperties(at: reboundPath)
var replacedDuringAccess = false
let reboundProperties = CommanderFileProperties(at: reboundPath, checkAccess: { path, mode in
    if !replacedDuringAccess {
        try! fm.moveItem(at: reboundPath, to: retainedEntry)
        try! Data("different rights and contents".utf8).write(to: reboundPath)
        replacedDuringAccess = true
    }
    return access(path, mode)
})
try check(replacedDuringAccess && reboundProperties.size == originalProperties.size &&
          reboundProperties.permissions == originalProperties.permissions && reboundProperties.modified == originalProperties.modified,
          "properties keep the selected entry's initial size, mode and date when its path changes")
try check(reboundProperties.readable == nil && reboundProperties.writable == nil &&
          reboundProperties.filesystem == nil && reboundProperties.capacity == nil &&
          reboundProperties.available == nil && reboundProperties.readOnly == nil,
          "properties must not mix in permissions or volume data from a replacement")
try check(try String(contentsOf: retainedEntry, encoding: .utf8) == "original" &&
          String(contentsOf: reboundPath, encoding: .utf8) == "different rights and contents",
          "collecting properties must preserve both entries")
print("PASS: properties reject metadata from a replacement pathname")
let typePath = try write("Properties rebound type.txt", "selected file")
let retainedTypePath = fixture.appendingPathComponent("Properties retained type.txt")
let selectedType = CommanderFileProperties(at: typePath, includeLocalizedType: true).localizedTypeDescription
var replacedDuringTypeRead = false
let typeProperties = CommanderFileProperties(at: typePath, includeLocalizedType: true, checkAccess: { path, mode in
    if !replacedDuringTypeRead {
        try! fm.moveItem(at: typePath, to: retainedTypePath)
        try! fm.createDirectory(at: typePath, withIntermediateDirectories: false)
        replacedDuringTypeRead = true
    }
    return access(path, mode)
})
let replacementType = try URL(fileURLWithPath: typePath.path).resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription
try check(replacedDuringTypeRead && selectedType != nil && replacementType != nil && selectedType != replacementType &&
          typeProperties.localizedTypeDescription == nil && typeProperties.size == 13 && !typeProperties.isDirectory,
          "a rebound pathname must not mix the replacement directory type with the selected file's original metadata")
try check(try String(contentsOf: retainedTypePath, encoding: .utf8) == "selected file",
          "collecting the type must preserve the selected file")
print("PASS properties bind the system file type to the same entry as the reported size")
let propertyDirectory = fixture.appendingPathComponent("Properties directory")
try fm.createDirectory(at: propertyDirectory, withIntermediateDirectories: false)
let directoryProperties = CommanderFileProperties(at: propertyDirectory)
try check(directoryProperties.isDirectory && directoryProperties.size == nil, "properties directory inode size is not content size")
do {
    let selected = fixture.appendingPathComponent("Selected size folder", isDirectory: true)
    let original = fixture.appendingPathComponent("Parked size folder", isDirectory: true)
    let replacement = fixture.appendingPathComponent("Replacement size folder", isDirectory: true)
    try fm.createDirectory(at: selected, withIntermediateDirectories: false)
    try fm.createDirectory(at: replacement, withIntermediateDirectories: false)
    let originalBytes = Data(repeating: 7, count: 17), replacementBytes = Data(repeating: 8, count: 71)
    try originalBytes.write(to: selected.appendingPathComponent("Original.bin"))
    try replacementBytes.write(to: replacement.appendingPathComponent("Replacement.bin"))
    let properties = CommanderFileProperties(at: selected)
    let changed = L10n.get("properties_folder_entry_changed")
    try check(properties.canCalculateFolderSize && properties.folderSizeDescription()?.hasPrefix("17 B\n") == true,
              "calculation should report the original folder")

    try fm.moveItem(at: selected, to: original)
    try fm.moveItem(at: replacement, to: selected)
    try check(properties.folderSizeDescription() == changed &&
              CommanderFileProperties(at: selected).folderSizeDescription()?.hasPrefix("71 B\n") == true,
              "an open dialog must not publish the size of a replacement; reopening may select it")
    try fm.moveItem(at: selected, to: replacement)
    try fm.createSymbolicLink(at: selected, withDestinationURL: replacement)
    try check(properties.folderSizeDescription() == changed, "a replacement symlink must not be followed")
    try fm.removeItem(at: selected)
    try fm.moveItem(at: original, to: selected)

    var samples = 0
    var swapError: Error?
    let interrupted = properties.folderSizeDescription(uptime: {
        samples += 1
        if samples == 11 {
            do {
                try fm.moveItem(at: selected, to: original)
                try fm.moveItem(at: replacement, to: selected)
            } catch { swapError = error }
        }
        return 0
    })
    try check(samples >= 11 && swapError == nil && interrupted == changed,
              "changing the folder while reading must discard the scan result")
    try check(try Data(contentsOf: original.appendingPathComponent("Original.bin")) == originalBytes &&
              Data(contentsOf: selected.appendingPathComponent("Replacement.bin")) == replacementBytes,
              "inspection must preserve both entries byte for byte")
    try fm.moveItem(at: selected, to: replacement)
    try fm.moveItem(at: original, to: selected)
    try check(properties.folderSizeDescription()?.hasPrefix("17 B\n") == true,
              "the same saved selection can calculate when the original folder is restored")
    let cancelled = Progress.discreteProgress(totalUnitCount: 1)
    cancelled.cancel()
    try check(properties.folderSizeDescription(cancellation: cancelled) == nil &&
              properties.folderSizeDescription(timeout: -1) == L10n.get("file_info_timeout"),
              "cancellation and timeout must not publish the folder size")
    print("PASS properties calculate the originally opened folder, reject replacement before/during a scan and a symlink, and can retry after restore")
}
let partialPropertiesFolder = fixture.appendingPathComponent("properties-partial-deadline")
try fm.createDirectory(at: partialPropertiesFolder, withIntermediateDirectories: false)
try Data(repeating: 1, count: 17).write(to: partialPropertiesFolder.appendingPathComponent("A.bin"))
try Data(repeating: 2, count: 17).write(to: partialPropertiesFolder.appendingPathComponent("B.bin"))
let partialProperties = CommanderFileProperties(at: partialPropertiesFolder)
var partialPropertySamples = 0
let boundedProperties = partialProperties.folderSizeDescription(uptime: {
    partialPropertySamples += 1
    if partialPropertySamples < 11 { return 0 }
    return partialPropertySamples < 15 ? 9.5 : 10
})
try check(boundedProperties?.contains("17 B") == true &&
          boundedProperties?.contains(L10n.get("folder_size_time_limit")) == true,
          "the properties dialog must retain a verified lower bound at the scan time limit")
print("PASS timed folder properties retain a verified partial size")
let propertyLink = fixture.appendingPathComponent("Properties link")
try fm.createSymbolicLink(at: propertyLink, withDestinationURL: propertyDirectory)
let linkProperties = CommanderFileProperties(at: propertyLink)
try check(linkProperties.isSymbolicLink && !linkProperties.isDirectory && linkProperties.linkTarget == propertyDirectory.path, "properties directory symlink never becomes target directory")
try check(linkProperties.readable == nil && linkProperties.writable == nil, "properties link does not claim target access")
try fm.removeItem(at: propertyDirectory)
let brokenProperties = CommanderFileProperties(at: propertyLink)
try check(brokenProperties.isSymbolicLink && brokenProperties.linkTarget == propertyDirectory.path, "properties broken link is still a reported link")
let missingProperties = CommanderFileProperties(at: fixture.appendingPathComponent("Properties absent"))
try check(missingProperties.size == nil && missingProperties.permissions == nil && missingProperties.readable == nil &&
          missingProperties.readOnly == nil && missingProperties.capacity == nil && missingProperties.available == nil,
          "properties unknown is not zero or false")
let propertiesLanguage = L10n.currentLanguage
L10n.currentLanguage = "de"
try check(linkProperties.extraDescription.contains("Ziel der symbolischen Verknüpfung") && missingProperties.extraDescription.contains("Nicht vom Dateisystem gemeldet"), "properties German labels and unknown")
let unreportedGerman = CommanderFileProperties.supplementalDescription()
try check(unreportedGerman.split(separator: "\n").filter { $0.hasSuffix("Nicht vom Dateisystem gemeldet") }.count == 10 &&
          !unreportedGerman.contains("0 B"), "online German unknown fields should be explicit and not zero")
L10n.currentLanguage = "en"
try check(fileProperties.extraDescription.contains("Filesystem:") && fileProperties.extraDescription.contains("may be synthetic"), "properties English provider caveat")
let unreportedEnglish = CommanderFileProperties.supplementalDescription()
try check(unreportedEnglish.contains("Write permitted (current process): Not reported by filesystem") &&
          unreportedEnglish.contains("Filesystem: Not reported by filesystem") &&
          unreportedEnglish.split(separator: "\n").filter { $0.hasSuffix("Not reported by filesystem") }.count == 10,
          "online properties omitted or invented unreported rights, filesystem and capacity")
L10n.currentLanguage = propertiesLanguage
print("PASS properties: fresh file, directory without scan, link and broken link, unknown metadata, real volume, DE/EN provider caveat")
let archiveMetadata: [CommanderArchiveProperties.Member] = [
    .init(path: "folder/a.txt", directory: false, size: 7, compressed: 5, modified: Date(timeIntervalSince1970: 123456)),
    .init(path: "folder/sub/", directory: true, size: 0, compressed: 0, modified: nil),
    .init(path: "folder/sub/b.txt", directory: false, size: 9, compressed: 6, modified: nil),
    .init(path: "folderish/not-selected.txt", directory: false, size: 999, compressed: 22, modified: nil)]
let archiveFile = try CommanderArchiveProperties(member: "folder/a.txt", directory: false, members: archiveMetadata)
try check(archiveFile.size == 7 && archiveFile.compressed == 5 && archiveFile.modified == Date(timeIntervalSince1970: 123456) && archiveFile.entries == nil, "archive properties selected member not container")
let archiveFolder = try CommanderArchiveProperties(member: "folder", directory: true, members: archiveMetadata)
try check(archiveFolder.size == 16 && archiveFolder.entries == 3 && archiveFolder.compressed == nil, "archive implicit folder bounded prefix and summed contents")
do {
    _ = try CommanderArchiveProperties(member: "missing.txt", directory: false, members: archiveMetadata)
    fatalError("missing archive member must not use stale listing metadata")
} catch {}
do {
    _ = try CommanderArchiveProperties(member: "folder/a.txt", directory: false, members: archiveMetadata + [archiveMetadata[0]])
    fatalError("duplicate archive member must not fabricate unique properties")
} catch {}
do {
    _ = try CommanderArchiveProperties(member: "folder", directory: true, members: [
        .init(path: "folder/a", directory: false, size: Int64.max, compressed: nil, modified: nil),
        .init(path: "folder/b", directory: false, size: 1, compressed: nil, modified: nil)])
    fatalError("archive summed size overflow must fail")
} catch {}
print("PASS archive properties: selected member size/compression/date, implicit directory totals, prefix boundary, stale missing/duplicate refusal, overflow")
let archiveLanguage = L10n.currentLanguage, archiveTimezone = NSTimeZone.default
L10n.currentLanguage = "de"; NSTimeZone.default = TimeZone(identifier: "Europe/Zurich")!
let archiveWallClock = try CommanderArchiveProperties(member: "folder/a.txt", directory: false, members: archiveMetadata, wallClockTimestamp: true)
try check(archiveWallClock.modifiedDescription.contains("10:17:36") && archiveWallClock.extraDescription.contains("eine Zeitzone ist nicht hinterlegt"), "ZIP stored wall-clock timestamp not shifted by viewer timezone")
NSTimeZone.default = archiveTimezone; L10n.currentLanguage = archiveLanguage
print("PASS ZIP stored timestamp remains timezone-neutral with explicit DE caveat")
let archiveRootProperties = try CommanderArchiveProperties(member: "", directory: true, members: archiveMetadata)
try check(archiveRootProperties.size == 1015 && archiveRootProperties.entries == 4, "archive root totals all members without prefix exclusion")
let emptyArchiveProperties = try CommanderArchiveProperties(member: "", directory: true, members: [])
try check(emptyArchiveProperties.size == 0 && emptyArchiveProperties.entries == 0, "valid empty archive root reports true zero")
NSTimeZone.default = TimeZone(identifier: "Europe/Zurich")!
try check(CommanderArchiveProperties.storedZIPColumnDate(Date(timeIntervalSince1970: 123456)) == "1970-01-02 10:17", "ZIP list timestamp remains stored wall clock")
NSTimeZone.default = TimeZone(identifier: "America/New_York")!
try check(CommanderArchiveProperties.storedZIPColumnDate(Date(timeIntervalSince1970: 123456)) == "1970-01-02 10:17", "ZIP list independent of viewer timezone")
NSTimeZone.default = archiveTimezone
print("PASS archive root/empty-root totals and ZIP column timestamps in Zurich/New York")
let aliasTarget = fixture.appendingPathComponent("Tree physical ä 日本語", isDirectory: true)
let aliasLink = fixture.appendingPathComponent("Tree alias", isDirectory: true)
try fm.createDirectory(at: aliasTarget, withIntermediateDirectories: false)
try fm.createSymbolicLink(at: aliasLink, withDestinationURL: aliasTarget)
try check(DesktopInteractionPolicy.treePath(aliasTarget) == DesktopInteractionPolicy.treePath(aliasLink), "tree alias identity")
try check(DesktopInteractionPolicy.treePath(URL(fileURLWithPath: "/private/tmp")) == "/private/tmp", "POSIX tree path must not shorten private/tmp")
try check(DesktopInteractionPolicy.treePath(URL(fileURLWithPath: "/tmp")) == "/private/tmp", "tree path resolves macOS temporary alias")
let absentTree = fixture.appendingPathComponent("Absent directory")
try check(DesktopInteractionPolicy.treePath(absentTree) == absentTree.standardizedFileURL.path, "missing tree path does not invent an identity")
try check(aliasLink.lastPathComponent == "Tree alias", "tree canonicalization never rewrites display URL")
print("PASS tree physical identity: Unicode alias, true private/tmp ancestry, missing fallback and unchanged displayed URL")
try check(DesktopInteractionPolicy.treeListingPath(aliasLink) != DesktopInteractionPolicy.treePath(aliasLink),
          "rendering a tree uses the alias spelling without requiring filesystem resolution")
try check(DesktopInteractionPolicy.treeListingPath(URL(fileURLWithPath: "/Volumes/Absent/./Other/../Grüsse")) == "/Volumes/Absent/Grüsse",
          "tree rendering normalizes a path on an unavailable volume without requiring it to exist")
try check(DesktopInteractionPolicy.treeListingPath(URL(fileURLWithPath: "/")) == "/", "root spelling")
print("PASS tree rendering paths stay lexical before asynchronously resolved navigation")
func mustFail(_ label: String, _ action: () throws -> Void) {
    do { try action(); fatalError("FAIL: expected error: " + label) } catch { }
}

let caseSource = try write("Case-Rename.txt", "case rename exact bytes")
let caseTarget = fixture.appendingPathComponent("case-rename.txt")
try SafeFileOperations.renameEntry(caseSource, to: caseTarget)
try check(try fm.contentsOfDirectory(atPath: fixture.path).contains("case-rename.txt"), "Case-only spelling not published")
try check(try !fm.contentsOfDirectory(atPath: fixture.path).contains("Case-Rename.txt"), "Old case-only spelling remains")
let caseUndo = FileUndoRecord(source: caseSource, destination: caseTarget, replacedBackup: nil)
let reloadedCaseUndo = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(caseUndo))
try reloadedCaseUndo.undo(move: true)
try check(try fm.contentsOfDirectory(atPath: fixture.path).contains("Case-Rename.txt"), "Persisted case-only Undo lost original spelling")
try check(try contents(caseSource) == "case rename exact bytes", "Case-only Undo changed bytes")
let linkedName = fixture.appendingPathComponent("hardlink-collision.txt")
try fm.linkItem(at: caseSource, to: linkedName)
mustFail("Distinct hard link is a collision") { try SafeFileOperations.renameEntry(caseSource, to: linkedName) }
try check(try contents(caseSource) == contents(linkedName), "Hard-link collision lost data")
let occupiedLink = fixture.appendingPathComponent("dangling-collision")
try fm.createSymbolicLink(atPath: occupiedLink.path, withDestinationPath: fixture.appendingPathComponent("absent-target").path)
mustFail("Dangling link is a rename collision") { try SafeFileOperations.renameEntry(caseSource, to: occupiedLink) }
try check(try fm.destinationOfSymbolicLink(atPath: occupiedLink.path).hasSuffix("absent-target"), "Dangling collision replaced")
let caseFolder = fixture.appendingPathComponent("Case-Folder")
try fm.createDirectory(at: caseFolder, withIntermediateDirectories: false)
let caseFolderTarget = fixture.appendingPathComponent("case-folder")
try SafeFileOperations.renameEntry(caseFolder, to: caseFolderTarget)
let folderRenameUndo = FileUndoRecord(source: caseFolder, destination: caseFolderTarget, replacedBackup: nil)
try folderRenameUndo.undo(move: true)
try check(try fm.contentsOfDirectory(atPath: fixture.path).contains("Case-Folder"), "Folder case-only Undo failed")
let caseLink = fixture.appendingPathComponent("Case-Link")
try fm.createSymbolicLink(atPath: caseLink.path, withDestinationPath: "Case-Rename.txt")
let caseLinkTarget = fixture.appendingPathComponent("case-link")
try SafeFileOperations.renameEntry(caseLink, to: caseLinkTarget)
try check(try fm.destinationOfSymbolicLink(atPath: caseLinkTarget.path) == "Case-Rename.txt", "Case-only rename followed link")
print("PASS: atomic case-only file/folder/symlink rename, persisted Undo, hard-link and dangling-link collision preservation")

let emptyFolder = fixture.appendingPathComponent("new-empty-folder", isDirectory: true)
try fm.createDirectory(at: emptyFolder, withIntermediateDirectories: false)
let folderUndo = FileUndoRecord(source: emptyFolder, destination: emptyFolder, replacedBackup: nil, createdDirectory: true)
let reopenedFolderUndo = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(folderUndo))
try check(reopenedFolderUndo.createdDirectory == true, "Created-folder identity survives restart")
try reopenedFolderUndo.undo(move: false)
try check(!fm.fileExists(atPath: emptyFolder.path), "Undo removes the visible created folder")
let changedFolder = fixture.appendingPathComponent("new-changed-folder", isDirectory: true)
try fm.createDirectory(at: changedFolder, withIntermediateDirectories: false)
let changedUndo = FileUndoRecord(source: changedFolder, destination: changedFolder, replacedBackup: nil, createdDirectory: true)
let addedContent = changedFolder.appendingPathComponent("later.txt")
try Data("added afterwards".utf8).write(to: addedContent)
mustFail("Created folder changed before Undo") { try changedUndo.undo(move: false) }
try check(try contents(addedContent) == "added afterwards", "Later folder contents remain untouched")
print("PASS: created-folder Undo survives restart and refuses later content without removing it")

let source = try write("source.txt", "new contents")
let providerFile = try write("provider-proof.txt", "provider bytes")
try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: providerFile.path)
let providerAttributes = try fm.attributesOfItem(atPath: providerFile.path)
let strictProof = try SafeFileOperations.snapshot(providerFile)
let providerProof = try SafeFileOperations.snapshot(providerFile, providerIdentity: true)
let oldProviderFile = fixture.appendingPathComponent("retained-provider-proof.txt")
try fm.moveItem(at: providerFile, to: oldProviderFile)
try Data("provider bytes".utf8).write(to: providerFile)
try fm.setAttributes([.modificationDate: providerAttributes[.modificationDate]!,
                      .posixPermissions: providerAttributes[.posixPermissions]!], ofItemAtPath: providerFile.path)
try check(SafeFileOperations.snapshot(providerFile) != strictProof, "Local proof still rejects a replacement inode")
try check(SafeFileOperations.snapshot(providerFile, providerIdentity: true) == providerProof, "Provider proof accepts identical bytes and metadata after inode refresh")
try Data("changed bytes!".utf8).write(to: providerFile)
try fm.setAttributes([.modificationDate: providerAttributes[.modificationDate]!], ofItemAtPath: providerFile.path)
try check(SafeFileOperations.snapshot(providerFile, providerIdentity: true) != providerProof, "Provider proof rejects changed bytes even with restored timestamp")
try check(SafeFileOperations.providerLocation(fixture.appendingPathComponent("Library/CloudStorage/Account/file"), home: fixture), "Known provider subtree accepted")
try check(!SafeFileOperations.providerLocation(fixture.appendingPathComponent("Library/CloudStorage-other/file"), home: fixture), "Provider name-prefix collision refused")
let iCloudRoot = fixture.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
try fm.createDirectory(at: iCloudRoot, withIntermediateDirectories: true)
let iCloudFile = iCloudRoot.appendingPathComponent("hydrated.txt")
let iCloudBytes = Data("original iCloud bytes".utf8)
try iCloudBytes.write(to: iCloudFile)
func setICloudTime(_ nanoseconds: Int) throws {
    let time = timespec(tv_sec: 1_794_008_798, tv_nsec: nanoseconds)
    var times = [time, time]
    try check(utimensat(AT_FDCWD, iCloudFile.path, &times, 0) == 0, "Set exact test timestamp")
}
try setICloudTime(266_375_867)
let beforeHydration = try SafeFileOperations.snapshot(iCloudFile, providerIdentity: true)
try setICloudTime(266_375_780)
try check(SafeFileOperations.snapshot(iCloudFile, providerIdentity: true) != beforeHydration, "Reproduce the real 87 ns iCloud timestamp difference")
try check(SafeFileOperations.matchesUndoSnapshot(beforeHydration, at: iCloudFile, providerIdentity: true, home: fixture),
          "iCloud rehydration preserves the saved Undo proof")
try check(!SafeFileOperations.matchesUndoSnapshot(beforeHydration, at: iCloudFile, providerIdentity: true, home: fixture.appendingPathComponent("DifferentHome")),
          "Timestamp tolerance stays inside the actual iCloud root")
try setICloudTime(266_372_000)
try check(!SafeFileOperations.matchesUndoSnapshot(beforeHydration, at: iCloudFile, providerIdentity: true, home: fixture),
          "Larger timestamp changes still refuse Undo")
try Data(repeating: 0x41, count: iCloudBytes.count).write(to: iCloudFile)
try setICloudTime(266_375_780)
try check(!SafeFileOperations.matchesUndoSnapshot(beforeHydration, at: iCloudFile, providerIdentity: true, home: fixture),
          "Same-size changed bytes still refuse iCloud Undo")
print("PASS: iCloud timestamp rounding accepts exact old proofs only with matching remaining metadata and content")
let racingFile = try write("racing-proof.txt", String(repeating: "a", count: 131072))
var replacedDuringRead = false
mustFail("provider changes during verification") {
    _ = try SafeFileOperations.snapshot(racingFile, providerIdentity: true, progress: { bytes in
        if bytes > 0 && !replacedDuringRead {
            replacedDuringRead = true
            try! fm.moveItem(at: racingFile, to: fixture.appendingPathComponent("retained-racing-proof"))
            try! Data("replacement".utf8).write(to: racingFile)
        }
    })
}
print("PASS: provider inode refresh preserves content/metadata proofs; local replacement and in-read mutation refused")
let sizeFixture = fixture.appendingPathComponent("size-check")
try fm.createDirectory(at: sizeFixture, withIntermediateDirectories: false)
try Data("visible".utf8).write(to: sizeFixture.appendingPathComponent(".ordinary-hidden"))
let recoveryFixture = sizeFixture.appendingPathComponent(".OpenCommanderJob-" + UUID().uuidString)
try fm.createDirectory(at: recoveryFixture, withIntermediateDirectories: false)
try Data("recovery".utf8).write(to: recoveryFixture.appendingPathComponent("private"))
let similarFile = sizeFixture.appendingPathComponent(".OpenCommanderUndo-" + UUID().uuidString)
try Data("file".utf8).write(to: similarFile)
try check(BoundedFolderSize.bytes(at: sizeFixture) == 19, "Default folder size includes all regular files")
try check(BoundedFolderSize.bytes(at: sizeFixture, excludingRecovery: true) == 11, "UI size excludes private recovery directories, not hidden files or similarly named files")
let retainedMoveFile = sizeFixture.appendingPathComponent(".OpenCommanderMoved-" + UUID().uuidString)
try Data("retained move".utf8).write(to: retainedMoveFile)
try Data("user".utf8).write(to: sizeFixture.appendingPathComponent(".OpenCommanderMoved-not-a-uuid"))
try check(BoundedFolderSize.bytes(at: sizeFixture) == 36, "Default size retains recovery bytes")
try check(BoundedFolderSize.bytes(at: sizeFixture, excludingRecovery: true) == 15, "UI size excludes retained moved files, but not malformed names or ordinary hidden files")
let sizeReport = BoundedFolderSize.report(at: sizeFixture)
try check(sizeReport.complete && sizeReport.bytes == 15 && sizeReport.files == 3 && sizeReport.subfolders == 0,
          "Explicit folder totals include user files and exclude private recovery entries")
print("PASS: folder size excludes internal recovery only")
let missingClipboardSource = fixture.appendingPathComponent("missing-clipboard-source")
let clipboardLink = fixture.appendingPathComponent("broken-clipboard-link")
try fm.createSymbolicLink(at: clipboardLink, withDestinationURL: missingClipboardSource)
try check(SafeFileOperations.clipboardSourcesAvailable([source, clipboardLink]), "clipboard must preserve broken symlink objects")
try check(!SafeFileOperations.clipboardSourcesAvailable([source, missingClipboardSource]), "mixed missing selection silently reduced to existing files")
try check(!SafeFileOperations.clipboardSourcesAvailable([]), "empty selection accepted")
try check(!SafeFileOperations.clipboardSourcesAvailable([URL(string: "https://example.invalid/file")!]), "website treated as a local file")
print("PASS: clipboard sources validated as a complete selection; missing members and web URLs refused, symlink objects retained")
#if os(macOS)
do {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let type = NSPasteboard.PasteboardType("com.opencommander.onedrive-selection")
    let token = Data(UUID().uuidString.utf8)
    pasteboard.clearContents()
    try check(pasteboard.setData(token, forType: type), "Could not write the owned pasteboard marker")
    let prior = CommanderClipboardRevision(changeCount: pasteboard.changeCount, marker: token)
    try check(prior.matches(changeCount: pasteboard.changeCount, marker: pasteboard.data(forType: type)),
              "The original cloud selection must match")
    pasteboard.clearContents()
    try check(pasteboard.setString("owned unrelated fixture", forType: .string), "Could not replace the test pasteboard")
    try check(!prior.matches(changeCount: pasteboard.changeCount, marker: pasteboard.data(forType: type)),
              "An unrelated pasteboard item accepted a cloud cut")
    pasteboard.clearContents()
    try check(pasteboard.setData(token, forType: type), "Could not replay the owned pasteboard marker")
    try check(pasteboard.types?.contains(type) == true && pasteboard.data(forType: type) == token,
              "The previous type-only check must admit this replay")
    try check(!prior.matches(changeCount: pasteboard.changeCount, marker: pasteboard.data(forType: type)),
              "A replayed clipboard marker renewed an old cloud cut")
    try check(!prior.matches(changeCount: prior.changeCount, marker: Data()),
              "The same revision with a different marker must be refused")
    print("PASS: a real isolated macOS pasteboard rejects replayed cloud cut markers")
}
#endif
let target = try write("target.txt", "old contents")
mustFail("partial copy") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: target, replace: true, copy: { _, staging in
        try Data("partial".utf8).write(to: staging)
        throw NSError(domain: "InjectedCopyFailure", code: 1)
    })
}
try check(contents(target) == "old contents", "partial copy leaves previous target in place")
try check(contents(source) == "new contents", "partial copy leaves source in place")

mustFail("publication failure") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: target, replace: true,
                                             publish: { _, _ in throw NSError(domain: "InjectedPublishFailure", code: 1) })
}
try check(contents(target) == "old contents", "previous target restored after publication failure")

let backup = try SafeFileOperations.copyReplacing(source: source, destination: target, replace: true)
try check(backup != nil, "replacement retains old version")
try check(contents(target) == "new contents", "complete replacement published")
let copyRecord = FileUndoRecord(source: source, destination: target, replacedBackup: backup)
let date = try fm.attributesOfItem(atPath: target.path)[.modificationDate] as! Date
try Data("new CONtents".utf8).write(to: target) // Same size.
try fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
mustFail("edited destination") { try copyRecord.undo(move: false) }
try check(contents(target) == "new CONtents", "edited file retained")
try check(contents(backup!) == "old contents", "backup retained after refused undo")

let second = try write("second.txt", "unchanged")
let secondRecord = FileUndoRecord(source: source, destination: second, replacedBackup: nil)
try secondRecord.undo(move: false)
try check(!SafeFileOperations.exists(second), "unchanged copy undone")
try secondRecord.undo(move: false) // Completed records are idempotent during partial batch retries.
try check(secondRecord.completed, "completed record remains completed")
let recoveryFolders = try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix(".OpenCommanderUndo-") }
try check(recoveryFolders.contains { fm.fileExists(atPath: $0.appendingPathComponent("second.txt").path) },
          "undone copy retained for recovery")

let moved = try write("moved.txt", "moved contents")
let original = fixture.appendingPathComponent("original.txt")
let moveRecord = FileUndoRecord(source: original, destination: moved, replacedBackup: nil)
_ = try write("original.txt", "new file at original path")
mustFail("source conflict") { try moveRecord.undo(move: true) }
try check(contents(original) == "new file at original path", "new source file not overwritten")
try check(contents(moved) == "moved contents", "destination retained on conflict")
try fm.removeItem(at: original)
try moveRecord.undo(move: true)
try check(contents(original) == "moved contents", "move can be undone after conflict is resolved")

let retryTarget = try write("retry.txt", "copy")
let retryBackup = fixture.appendingPathComponent("retry-backup.txt")
let missingBackupRecord = FileUndoRecord(source: source, destination: retryTarget, replacedBackup: retryBackup)
var legacyRetryJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(missingBackupRecord)) as! [String: Any]
legacyRetryJSON.removeValue(forKey: "backupVerificationRequired")
legacyRetryJSON.removeValue(forKey: "backupSnapshot")
let retryRecord = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: legacyRetryJSON))
mustFail("missing backup") { try retryRecord.undo(move: false) }
try check(contents(retryTarget) == "copy", "missing backup refuses before removing current target")
_ = try write("retry-backup.txt", "previous")
mustFail("new record with initially unverifiable backup") { try missingBackupRecord.undo(move: false) }
try check(contents(retryTarget) == "copy", "unverified old version must not displace current target")
try retryRecord.undo(move: false)
try check(contents(retryTarget) == "previous", "retry resumes restoration without repeating destination removal")

let folder = fixture.appendingPathComponent("folder")
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
let folderRecord = FileUndoRecord(source: source, destination: folder, replacedBackup: nil)
try Data("added".utf8).write(to: folder.appendingPathComponent("new.txt"))
mustFail("new directory child") { try folderRecord.undo(move: false) }
try check(SafeFileOperations.exists(folder.appendingPathComponent("new.txt")), "added child retained")
print("PASS: staged copy failure, replacement backup, same-size edits, copy undo, recovery, source conflict, move undo, partial retry and added children")

let independentRoot = fixture.appendingPathComponent("independent-recovery", isDirectory: true)
try fm.createDirectory(at: independentRoot, withIntermediateDirectories: false)
let providerTarget = try write("provider-target.txt", "provider old")
let independentBackup = try SafeFileOperations.copyReplacing(source: source, destination: providerTarget,
    replace: true, recoveryRoot: independentRoot)!
try check(independentBackup.path.hasPrefix(independentRoot.path + "/"), "provider backup outside sync staging")
let providerUndo = FileUndoRecord(source: source, destination: providerTarget, replacedBackup: independentBackup)
// Reproduce a provider discarding the on-volume 'previous' during reconciliation.
for directory in try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil) where directory.lastPathComponent.hasPrefix(".OpenCommanderTransfer-") {
    let displaced = directory.appendingPathComponent("previous")
    if SafeFileOperations.exists(displaced) { try fm.removeItem(at: displaced) }
}
let reloadedProviderUndo = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(providerUndo))
try reloadedProviderUndo.undo(move: false)
try check(contents(providerTarget) == "provider old", "independent backup restores despite discarded staging")
try check(contents(independentBackup) == "provider old", "restored previous version remains independently recoverable")
let changedBackupTarget = try write("backup-guard-target.txt", "new")
let changedBackup = try write("backup-guard-previous.txt", "old")
let changedBackupUndo = FileUndoRecord(source: source, destination: changedBackupTarget, replacedBackup: changedBackup)
try Data("externally changed".utf8).write(to: changedBackup)
mustFail("changed backup") { try changedBackupUndo.undo(move: false) }
try check(contents(changedBackupTarget) == "new", "changed backup refuses before current target removal")
print("PASS: independent provider recovery, discarded staging, persisted verified backup and changed-backup refusal before writes")

let lateBackupTarget = try write("undo-late-backup-target.txt", "published")
let lateBackup = try write("undo-late-backup-previous.txt", "original")
let lateBackupUndo = FileUndoRecord(source: source, destination: lateBackupTarget, replacedBackup: lateBackup)
var undoChecks = 0
var changedDuringUndo = false
mustFail("backup edited during target verification") {
    try lateBackupUndo.undo(move: false, checkCancellation: {
        undoChecks += 1
        // The tiny backup is read and verified before checking the target.
        if undoChecks == 4 {
            try Data("modified".utf8).write(to: lateBackup)
            changedDuringUndo = true
        }
    })
}
try check(changedDuringUndo && !lateBackupUndo.completed, "the altered backup completed Undo")
try check(contents(lateBackupTarget) == "published", "the altered backup displaced the published file")
try check(contents(lateBackup) == "modified", "Undo changed an independently edited backup")
try Data("original".utf8).write(to: lateBackup)
try lateBackupUndo.undo(move: false)
try check(contents(lateBackupTarget) == "original", "retry did not restore the original recovery bytes")
print("PASS: backup edited during Undo is refused before publication; corrected retry restores exact bytes")

let largeUndoTarget = try write("undo-copy-cancel-target.txt", "current")
let largeUndoBackup = fixture.appendingPathComponent("undo-copy-cancel-previous.bin")
let largeUndoBytes = Data(repeating: 0xB8, count: 8 * 1024 * 1024)
try largeUndoBytes.write(to: largeUndoBackup)
let largeUndo = FileUndoRecord(source: source, destination: largeUndoTarget, replacedBackup: largeUndoBackup)
let beforeUndoStaging = Set(try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil))
var stoppedAtSize: Int64?
do {
    try largeUndo.undo(move: false, checkCancellation: {
        for stage in try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)
            where stage.lastPathComponent.hasPrefix(".OpenCommanderTransfer-") && !beforeUndoStaging.contains(stage) {
            let payload = stage.appendingPathComponent("previous")
            guard let size = (try? fm.attributesOfItem(atPath: payload.path))?[.size] as? NSNumber,
                  (1..<Int64(largeUndoBytes.count)).contains(size.int64Value) else { continue }
            stoppedAtSize = size.int64Value
            throw CocoaError(.userCancelled)
        }
    })
    fatalError("FAIL: cancelled Undo must stop while copying the backup")
} catch let error as CocoaError where error.code == .userCancelled {}
try check(stoppedAtSize != nil && !largeUndo.completed && contents(largeUndoTarget) == "current",
          "Cancelling the backup copy must preserve the visible destination")
try check(Set(try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)) == beforeUndoStaging,
          "Cancelled Undo must remove its incomplete private copy")
try check(try Data(contentsOf: largeUndoBackup) == largeUndoBytes, "Cancelled Undo changed the recovery backup")
let coldUndo = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(largeUndo))
try coldUndo.undo(move: false)
try check(coldUndo.completed && Data(contentsOf: largeUndoTarget) == largeUndoBytes,
          "The persisted Undo must still restore the exact previous bytes")
print("PASS: Undo cancels during the backup copy and restores exact bytes after reopening")

let providerFailTarget = try write("provider-fail-target.txt", "original provider bytes")
mustFail("independent recovery publication failure") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: providerFailTarget,
        replace: true, recoveryRoot: independentRoot, publish: { _, _ in
            throw NSError(domain: "InjectedPublishFailure", code: 2)
        })
}
try check(contents(providerFailTarget) == "original provider bytes", "independent recovery rollback retains displaced original")
let backupRaceTarget = try write("backup-race-target.txt", "before backup")
mustFail("edit during independent backup") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: backupRaceTarget,
        replace: true, recoveryRoot: independentRoot, copy: { from, to in
            try fm.copyItem(at: from, to: to)
            if from == backupRaceTarget { try Data("edited while backing up".utf8).write(to: from) }
        })
}
try check(contents(backupRaceTarget) == "edited while backing up", "independent backup race refuses before displacement")
print("PASS: independent recovery publication rollback and racing target edit retained before displacement")

let persistedTarget = try write("persisted.txt", "saved")
let persisted = FileUndoRecord(source: source, destination: persistedTarget, replacedBackup: nil)
let reloaded = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(persisted))
try check(reloaded.createdAt == persisted.createdAt, "history timestamp survives restart")
try reloaded.undo(move: false)
try check(!SafeFileOperations.exists(persistedTarget), "saved undo remains operational")
let guardedTarget = try write("persisted-guard.txt", "before")
let guarded = FileUndoRecord(source: source, destination: guardedTarget, replacedBackup: nil)
let guardedReloaded = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(guarded))
try Data("after!".utf8).write(to: guardedTarget)
mustFail("persisted snapshot guard") { try guardedReloaded.undo(move: false) }
try check(contents(guardedTarget) == "after!", "persisted history preserves external changes")
print("PASS: Codable history roundtrip and post-restart conflict protection")

let cancellation = FileOperationCancellation()
let cancelTarget = try write("cancel-target.txt", "old destination")
cancellation.cancel()
mustFail("cancel before transfer") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: cancelTarget, replace: true, copy: cancellation.copy)
}
try check(contents(cancelTarget) == "old destination", "cancel keeps destination")
cancellation.reset()
let nativeCopy = fixture.appendingPathComponent("native-copy.txt")
_ = try SafeFileOperations.copyReplacing(source: source, destination: nativeCopy, replace: false, copy: cancellation.copy)
try check(contents(nativeCopy) == contents(source), "native cancellable copy preserves content")
mustFail("cancel after staging before publish") {
    _ = try SafeFileOperations.copyReplacing(source: source, destination: cancelTarget, replace: true, copy: { from, to in
        try cancellation.copy(from, to)
        cancellation.cancel()
        try cancellation.check()
    })
}
try check(contents(cancelTarget) == "old destination", "cancelled staging does not displace target")
print("PASS: native copy and cancellation preserves existing destination")

cancellation.reset()
let nativeFolder = fixture.appendingPathComponent("native-folder")
let nested = folder.appendingPathComponent("nested")
try fm.createDirectory(at: nested, withIntermediateDirectories: false)
try Data("nested content".utf8).write(to: nested.appendingPathComponent("child.txt"))
try fm.createSymbolicLink(atPath: folder.appendingPathComponent("outside-link").path, withDestinationPath: source.path)
try fm.createSymbolicLink(atPath: folder.appendingPathComponent("dangling-link").path, withDestinationPath: "/nonexistent-opencommander-fixture")
_ = try SafeFileOperations.copyReplacing(source: folder, destination: nativeFolder, replace: false, copy: cancellation.copy)
try check(contents(nativeFolder.appendingPathComponent("nested/child.txt")) == "nested content", "recursive native copy")
try check(fm.destinationOfSymbolicLink(atPath: nativeFolder.appendingPathComponent("outside-link").path) == source.path, "copy does not dereference links")
try check(SafeFileOperations.exists(nativeFolder.appendingPathComponent("dangling-link")), "dangling link copied")
let scannedBytes = try BoundedFolderSize.bytes(at: folder)
try check(scannedBytes == Int64("added".utf8.count + "nested content".utf8.count), "folder scan skips symlink content (actual: \(scannedBytes))")
mustFail("bounded folder entry limit") { _ = try BoundedFolderSize.bytes(at: folder, maximumEntries: 1) }
mustFail("bounded folder timeout") { _ = try BoundedFolderSize.bytes(at: folder, timeout: -1) }
print("PASS: recursive native copy, symlinks and bounded folder metadata")

let fullSizeReport = BoundedFolderSize.report(at: folder)
try check(fullSizeReport.complete && fullSizeReport.bytes == scannedBytes && fullSizeReport.files == 2 &&
          fullSizeReport.subfolders == 1, "interactive folder totals exclude symlinks and the scan root")
let countsLanguage = L10n.currentLanguage
L10n.currentLanguage = "de"
try check(fullSizeReport.summary.contains("Dateien: 2 · Unterordner: 1"), "German folder totals")
L10n.currentLanguage = "en"
try check(fullSizeReport.summary.contains("Files: 2 · Subfolders: 1"), "English folder totals")
L10n.currentLanguage = countsLanguage
let limitedSizeReport = BoundedFolderSize.report(at: folder, maximumEntries: 1)
try check(!limitedSizeReport.complete && limitedSizeReport.limit == "folder_size_entry_limit" && limitedSizeReport.entries == 1, "partial entry-limit report")
let timedSizeReport = BoundedFolderSize.report(at: folder, timeout: -1)
try check(!timedSizeReport.complete && timedSizeReport.limit == "folder_size_time_limit" && timedSizeReport.entries == 0, "monotonic time limit before scanning")
let emptySizeFolder = fixture.appendingPathComponent("size-empty")
try fm.createDirectory(at: emptySizeFolder, withIntermediateDirectories: false)
let emptySizeReport = BoundedFolderSize.report(at: emptySizeFolder)
try check(emptySizeReport.complete && emptySizeReport.bytes == 0 && emptySizeReport.files == 0 &&
          emptySizeReport.subfolders == 0, "an empty folder reports complete zero totals")
var clockReads = 0
let delayedEOF = BoundedFolderSize.report(at: emptySizeFolder, timeout: 10, uptime: {
    clockReads += 1
    return clockReads >= 5 ? 11 : 0
})
try check(!delayedEOF.complete && delayedEOF.limit == "folder_size_time_limit" && delayedEOF.entries == 0,
          "directory enumeration returning EOF after the deadline must not report completion")
let cancelledScan = Progress.discreteProgress(totalUnitCount: 1)
clockReads = 0
let cancelledReport = BoundedFolderSize.report(at: folder, cancellation: cancelledScan, uptime: {
    clockReads += 1
    if clockReads == 5 { cancelledScan.cancel() }
    return 0
})
try check(!cancelledReport.complete && cancelledReport.limit == "history_error_cancelled" &&
          cancelledReport.entries == 0 && cancelledReport.bytes == 0 && clockReads == 5,
          "cancelled folder scans stop without counting the in-flight directory entry")
let linkedRoot = fixture.appendingPathComponent("size-root-link")
try fm.createSymbolicLink(atPath: linkedRoot.path, withDestinationPath: folder.path)
try check(!BoundedFolderSize.report(at: linkedRoot).complete, "folder properties must not follow root symlink")
try check(BoundedFolderSize.report(at: sizeFixture).bytes == 15, "interactive size excludes private recovery directories and retained move files")
let unreadableSize = fixture.appendingPathComponent("size-read-errors")
try fm.createDirectory(at: unreadableSize, withIntermediateDirectories: false)
let deniedSize = unreadableSize.appendingPathComponent("denied")
try fm.createDirectory(at: deniedSize, withIntermediateDirectories: false)
try Data("hidden".utf8).write(to: deniedSize.appendingPathComponent("secret.txt"))
try Data("kept".utf8).write(to: unreadableSize.appendingPathComponent("readable.txt"))
try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: deniedSize.path)
let unreadableReport = BoundedFolderSize.report(at: unreadableSize)
try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedSize.path)
try check(!unreadableReport.complete && unreadableReport.errors > 0 && unreadableReport.bytes == 4 &&
          unreadableReport.files == 1 && unreadableReport.subfolders == 1,
          "partial read failure retains the known file and subfolder totals")
try check(unreadableReport.summary.contains("4"), "partial report includes known size")
print("PASS: interactive folder size reports partial bytes, read errors, entry/time limits and refuses root symlinks")

#if os(macOS)
let hiddenListingFolder = fixture.appendingPathComponent("hidden-browser-fixture", isDirectory: true)
let hiddenListingAlias = fixture.appendingPathComponent("hidden-browser-alias", isDirectory: true)
try fm.createDirectory(at: hiddenListingFolder, withIntermediateDirectories: false)
try fm.createSymbolicLink(at: hiddenListingAlias, withDestinationURL: hiddenListingFolder)
let browserNames: Set<String> = ["Visible.txt", ".hidden", "._Visible.txt", "._Independent.txt"]
for name in browserNames {
    try Data(name.utf8).write(to: hiddenListingFolder.appendingPathComponent(name), options: .withoutOverwriting)
}
for browserRoot in [hiddenListingFolder, hiddenListingAlias] {
    let entries = try NativeDirectoryContents.localBrowserChildren(of: browserRoot)
    precondition(Set((entries ?? []).map(\.lastPathComponent)) == browserNames)
    precondition(entries?.allSatisfy { $0.deletingLastPathComponent().path == browserRoot.path } == true)
}
print("PASS: local browser lists ordinary dot-underscore files and preserves a directory alias")
#endif

for name in ["../escape", "/absolute", "a/../escape", "a/./b", "a//b", "C:/escape", "a\\b", "nul\0name", ""] {
    mustFail("unsafe ZIP name \(name)") {
        var limits = SafeArchiveLimits()
        try limits.include(path: name, size: 1, symbolicLink: false)
    }
}
mustFail("ZIP symlink") {
    var limits = SafeArchiveLimits()
    try limits.include(path: "link", size: 1, symbolicLink: true)
}
mustFail("case insensitive ZIP duplicate") {
    var limits = SafeArchiveLimits()
    try limits.include(path: "Folder/", size: 0, symbolicLink: false)
    try limits.include(path: "folder", size: 0, symbolicLink: false)
}
mustFail("ZIP byte limit") {
    var limits = SafeArchiveLimits()
    try limits.include(path: "big", size: SafeArchiveLimits.maximumBytes, symbolicLink: false)
    try limits.include(path: "extra", size: 1, symbolicLink: false)
}
print("PASS: ZIP traversal, duplicate, symlink and expanded-size safety limits")
var countLimits = SafeArchiveLimits()
for index in 0..<SafeArchiveLimits.maximumEntries {
    try countLimits.include(path: "entry-\(index)", size: 0, symbolicLink: false)
}
mustFail("ZIP 100001st entry") { try countLimits.include(path: "over-limit", size: 0, symbolicLink: false) }
print("PASS: exact ZIP entry boundary accepts100000 and refuses100001 without materializing payloads")
let permissionsTarget = try write("permission-guard.txt", "unchanged content")
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: permissionsTarget.path)
let permissionsRecord = FileUndoRecord(source: source, destination: permissionsTarget, replacedBackup: nil)
try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: permissionsTarget.path)
mustFail("metadata-only external change") { try permissionsRecord.undo(move: false) }
try check(SafeFileOperations.exists(permissionsTarget), "metadata-edited destination retained")
print("PASS: undo protects external permission changes")
try check(DesktopInteractionPolicy.contextSelection(clicked: "b", selected: ["a", "b"]) == ["a", "b"],
          "context action retains existing multi-selection")
try check(DesktopInteractionPolicy.contextSelection(clicked: "c", selected: ["a", "b"]) == ["c"],
          "context action selects an unselected clicked entry")
try check(!DesktopInteractionPolicy.showsExtraction(archiveContext: false, selectedArchives: []), "no extraction without selection")
try check(!DesktopInteractionPolicy.showsExtraction(archiveContext: false, selectedArchives: [false]), "hide extraction for normal file")
try check(!DesktopInteractionPolicy.showsExtraction(archiveContext: false, selectedArchives: [true, false]), "hide extraction for mixed selection")
try check(DesktopInteractionPolicy.showsExtraction(archiveContext: false, selectedArchives: [true]), "show extraction for ZIP")
try check(DesktopInteractionPolicy.showsExtraction(archiveContext: true, selectedArchives: []), "show extraction inside ZIP")
print("PASS: Linux desktop context-selection and ZIP-action parity")
let displayedKeys = ["c", "a", "b", "d"]
let plainSelection = DesktopInteractionPolicy.selection(clicked: "a", visible: displayedKeys, selected: ["a", "d"], anchor: "d", extend: false, toggle: false)
try check(plainSelection.keys == ["a"] && plainSelection.anchor == "a", "plain desktop click replaces selection")
let toggledSelection = DesktopInteractionPolicy.selection(clicked: "d", visible: displayedKeys, selected: ["a", "d"], anchor: "a", extend: false, toggle: true)
try check(toggledSelection.keys == ["a"] && toggledSelection.anchor == "d", "Command click toggles one entry")
let rangeSelection = DesktopInteractionPolicy.selection(clicked: "d", visible: displayedKeys, selected: ["c"], anchor: "a", extend: true, toggle: false)
try check(rangeSelection.keys == ["a", "b", "d"] && rangeSelection.anchor == "a", "Shift uses the visible sorted range and retains its anchor")
let addedRange = DesktopInteractionPolicy.selection(clicked: "d", visible: displayedKeys, selected: ["c"], anchor: "a", extend: true, toggle: true)
try check(addedRange.keys == Set(displayedKeys), "Command Shift adds a range")
let staleAnchor = DesktopInteractionPolicy.selection(clicked: "b", visible: displayedKeys, selected: ["a"], anchor: "removed", extend: true, toggle: false)
try check(staleAnchor.keys == ["b"], "hidden or stale anchors cannot select unrelated entries")
print("PASS: shared desktop plain/Command/Shift selection, sorted ranges and stale-anchor protection")
try check(DesktopInteractionPolicy.adjacentRow(visible: [], selected: [], anchor: nil, forward: true) == nil, "empty list")
try check(DesktopInteractionPolicy.adjacentRow(visible: displayedKeys, selected: ["hidden"], anchor: "hidden", forward: true) == 0, "filtered selection starts at first row")
try check(DesktopInteractionPolicy.adjacentRow(visible: displayedKeys, selected: [], anchor: nil, forward: false) == 3, "backward starts at last row")
try check(DesktopInteractionPolicy.adjacentRow(visible: displayedKeys, selected: ["a", "b"], anchor: "a", forward: true) == 2, "visible active anchor determines next row")
try check(DesktopInteractionPolicy.adjacentRow(visible: displayedKeys, selected: ["a", "b"], anchor: nil, forward: false) == 0, "without anchor use the selection edge")
try check(DesktopInteractionPolicy.adjacentRow(visible: displayedKeys, selected: ["d"], anchor: "d", forward: true) == 3, "forward stops at final row")
print("PASS: desktop arrow selection follows visible order, filters, anchors and list boundaries")
let cloudRecord = CloudOperationRecord(action: "Verschieben", source: "OneDrive online:/Quelle/Grüsse.txt", destination: "OneDrive online:/Ziel/Grüsse.txt")
let cloudData = try JSONEncoder().encode(cloudRecord)
try check(JSONDecoder().decode(CloudOperationRecord.self, from: cloudData) == cloudRecord,
          "cloud history preserves action, Unicode locations and completion date across restart")
print("PASS: persistent cloud audit history round-trip")
let fileDigest = "sha256:" + Data(SHA256.hash(data: Data("fixture".utf8))).base64EncodedString()
let cloudObject = CloudUndoPayload.Object(id: "item-1", name: "Grüsse.txt", path: "/Grüsse.txt", parent: nil,
    parentPath: nil, content: ["": fileDigest])
let cloudUndo = CloudUndoPayload(endpoint: "drive-account-1", account: "account-pin-1", kind: "relocate",
    current: cloudObject, originalName: "Vorher.txt", originalParent: nil, originalParentPath: nil)
try cloudUndo.validate()
let cloudUndoRoundTrip = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(cloudUndo))
try check(cloudUndoRoundTrip == cloudUndo, "persistent cloud Undo proof survives serialization")
let unsafeName = CloudUndoPayload(endpoint: "drive-account-1", account: "account-pin-1", kind: "relocate",
    current: cloudObject, originalName: "../escape", originalParent: nil, originalParentPath: nil)
mustFail("unsafe cloud Undo name") { try unsafeName.validate() }
let unsafePathObject = CloudUndoPayload.Object(id: "item-1", name: "Grüsse.txt", path: "/Grüsse.txt", parent: nil,
    parentPath: nil, content: ["../escape": fileDigest])
let unsafePath = CloudUndoPayload(endpoint: "drive-account-1", account: "account-pin-1", kind: "relocate",
    current: unsafePathObject, originalName: "Vorher.txt", originalParent: nil, originalParentPath: nil)
mustFail("unsafe cloud Undo manifest path") { try unsafePath.validate() }
let invalidDigestObject = CloudUndoPayload.Object(id: "item-1", name: "Grüsse.txt", path: "/Grüsse.txt", parent: nil,
    parentPath: nil, content: ["": "sha256:invalid"])
let invalidDigest = CloudUndoPayload(endpoint: "drive-account-1", account: "account-pin-1", kind: "relocate",
    current: invalidDigestObject, originalName: "Vorher.txt", originalParent: nil, originalParentPath: nil)
mustFail("invalid cloud Undo content proof") { try invalidDigest.validate() }
print("PASS: cloud Undo proof round-trip and unsafe name/path/digest refusal")
let nativeRecoveryName = ".OpenCommander-Recovery-00000000-0000-0000-0000-000000000001.docx"
var nativeGoogle = CloudUndoPayload.Object(id: "native-item", name: nativeRecoveryName, path: "/source/" + nativeRecoveryName,
    parent: nil, parentPath: nil, content: [:])
nativeGoogle.providerID = "provider-document"
var nativeReceipt = CloudUndoPayload(endpoint: "native-google", account: "google-account", kind: "googleNativeRename",
    current: nativeGoogle, originalName: "Google.docx")
nativeReceipt.googleNativeDocumentRevision = Data("""
{"id":"provider-document","title":".OpenCommander-Recovery-00000000-0000-0000-0000-000000000001","mimeType":"application/vnd.google-apps.document","etag":"\\"owned\\"","version":"2","parents":[{"id":"source-parent"}],"labels":{"trashed":false}}
""".utf8)
let plainSource = CloudUndoPayload.SourceRestore(endpoint: "native-google", account: "google-account", recovery: nativeGoogle,
    name: "Google.docx", parent: nil, parentPath: "/source")
var typedSource = plainSource
typedSource.googleNativeUndo = try JSONEncoder().encode(nativeReceipt)
var nativeMove = CloudUndoPayload(endpoint: "dropbox", account: "dropbox-account", kind: "crossMove", current: cloudObject,
    sourceRestore: typedSource)
let decodedNativeMove = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(nativeMove))
try decodedNativeMove.validate()
try check(decodedNativeMove == nativeMove, "native move must carry separate source and export proofs after restart")
nativeMove.sourceRestore = plainSource
mustFail("ordinary cross-cloud move cannot omit the source content manifest") { try nativeMove.validate() }
nativeReceipt = CloudUndoPayload(endpoint: "wrong-account", account: "google-account", kind: "googleNativeRename",
    current: nativeGoogle, originalName: "Google.docx", googleNativeDocumentRevision: nativeReceipt.googleNativeDocumentRevision)
typedSource.googleNativeUndo = try JSONEncoder().encode(nativeReceipt)
nativeMove.sourceRestore = typedSource
mustFail("mismatched native source receipt cannot authorize Undo") { try nativeMove.validate() }
print("PASS: native cross-cloud Undo round-trip binds its source receipt separately from export bytes")
let mixedHistory: [OperationType] = [.copy(files: [permissionsRecord]), .cloud(record: cloudRecord)]
let decodedHistory = try JSONDecoder().decode([OperationType].self, from: JSONEncoder().encode(mixedHistory))
try check(decodedHistory.count == 2, "local and online history coexist")
if case .copy(let files) = decodedHistory[0] {
    try check(files.first?.destination == permissionsTarget, "existing local undo schema preserved")
} else { fatalError("FAIL: local history type changed") }
if case .cloud(let record) = decodedHistory[1] {
    try check(record == cloudRecord, "cloud history restored without local undo paths")
} else { fatalError("FAIL: cloud history type changed") }
print("PASS: mixed local undo and cloud audit history compatibility")

let historyLanguage = L10n.currentLanguage
L10n.currentLanguage = "de"
let localizedRecord = FileUndoRecord(source: source, destination: permissionsTarget, replacedBackup: nil)
localizedRecord.setHistoryError(NSError(domain: NSCocoaErrorDomain, code: 4,
    userInfo: [NSLocalizedDescriptionKey: "The file could not be moved because it does not exist."]))
try check(localizedRecord.historyErrorMessage == L10n.get("history_error_missing"), "OS English does not leak into German history")
let restoredError = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(localizedRecord))
L10n.currentLanguage = "en"
try check(restoredError.historyErrorMessage == L10n.get("history_error_missing"), "Error follows language after persistence")
L10n.currentLanguage = "de"
for (domain, code, key) in [(NSCocoaErrorDomain, 513, "history_error_permission"),
    (NSCocoaErrorDomain, 516, "history_error_exists"), (NSPOSIXErrorDomain, 28, "history_error_space"),
    ("OpenCommander.FileSafety", 1, "undo_changed"), ("Unknown", 7, "history_error_generic")] {
    try check(HistoryFailure(NSError(domain: domain, code: code)).message == L10n.get(key), "Localized error code mapping")
}
for language in ["de", "en"] {
    L10n.currentLanguage = language
    let unsupportedLock = NSError(domain: "OpenCommander.DurableFileCopy", code: 7)
    try check(HistoryFailure.presentation(unsupportedLock) == L10n.get("transfer_metadata_unsupported"),
              "Unsupported stage locking must be reported as a destination limitation")
    let corruptArchive = NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError,
        userInfo: [NSLocalizedDescriptionKey: "English failure /private/SYNTHETIC-SECRET/archive"])
    try check(CommanderArchiveFailure.presentation(corruptArchive) == L10n.get("archive_unreadable"), "Archive failures use app language and explain unsupported encryption")
    try check(CommanderArchiveFailure.presentation(CocoaError(.fileReadNoPermission)) == L10n.get("history_error_permission"), "Archive permission failures stay distinct from corruption")
    try check(CommanderArchiveFailure.presentation(CocoaError(.userCancelled)) == L10n.get("history_error_cancelled"), "Archive cancellation stays distinct")
    try check(CommanderArchiveFailure.presentation(NSError(domain: "OpenCommander.ZIP", code: 1)) == L10n.get("extract_unsafe"), "Archive safety refusal preserves the specific bounds/path explanation")
    let full = NSError(domain: NSCocoaErrorDomain, code: 640,
        userInfo: [NSLocalizedDescriptionKey: "Can't save /private/SYNTHETIC-SECRET/lease because the disk is full"])
    try check(HistoryFailure.presentation(full) == L10n.get("history_error_space"), "cloud alert must follow selected app language")
    try check(!HistoryFailure.presentation(full).contains("SYNTHETIC-SECRET"), "cloud alert leaked configuration path")
    let provider = NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_rate_limited"])
    try check(HistoryFailure.presentation(provider) == L10n.get("cloud_rate_limited"), "provider key localization changed")
}
L10n.currentLanguage = "de"
localizedRecord.lastFailure = nil
localizedRecord.lastError = "English error from an earlier installation"
var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(localizedRecord)) as! [String: Any]
oldJSON.removeValue(forKey: "lastFailure")
let legacyError = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: oldJSON))
try check(legacyError.historyErrorMessage == L10n.get("history_error_legacy"), "Old records remain readable and use German explanation")
L10n.currentLanguage = historyLanguage
print("PASS: history errors follow app language, stable codes, persistence and legacy compatibility")
// Exact vectors from linux/tests/test_formatting.py, including the transitions
// which the old decimal-unit display rounded into ambiguous labels.
let durationVectors: [(TimeInterval, String)] = [
    (0, "0 s"), (59.9, "59 s"), (60, "1 min 0 s"), (3599, "59 min 59 s"),
    (3600, "1 h 0 min 0 s"), (7385, "2 h 3 min 5 s"),
    (90061, "1 Tag 1 h 1 min 1 s"), (172800, "2 Tage 0 h 0 min 0 s"),
    (-10, "0 s"), (.infinity, "—"), (.nan, "—"),
    (86399, "23 h 59 min 59 s"), (86400, "1 Tag 0 h 0 min 0 s")
]
for (seconds, expected) in durationVectors {
    try check(CommanderDuration.format(seconds, german: true) == expected, "Linux duration boundary \(seconds)")
    let english = expected.replacingOccurrences(of: "Tage", with: "days").replacingOccurrences(of: "Tag", with: "day")
    try check(CommanderDuration.format(seconds, german: false) == english, "English duration boundary \(seconds)")
}
try check(CommanderDuration.format(.greatestFiniteMagnitude, german: false).hasSuffix(" s"), "Huge finite duration must not overflow")
print("PASS: exact Linux duration boundaries, German/English days, fractional/negative/nonfinite and huge finite values")

do {
    let language = L10n.currentLanguage
    defer { L10n.currentLanguage = language }
    L10n.currentLanguage = "de-CH"
    try check(L10n.fileSize(0) == "0 Byte" && L10n.fileSize(100) == "100 Byte", "German file sizes use system language")
    L10n.currentLanguage = "en"
    try check(L10n.fileSize(0) == "0 bytes" && L10n.fileSize(100) == "100 bytes", "English file sizes use system language")
    print("PASS: file-size labels follow the selected app language within the same process")
}

let cancelUndoFile = try write("cancel-undo.bin", String(repeating: "x", count: 200_000))
let cancelUndoRecord = FileUndoRecord(source: source, destination: cancelUndoFile, replacedBackup: nil)
var snapshotChecks = 0
do {
    try cancelUndoRecord.undo(move: false, checkCancellation: {
        snapshotChecks += 1
        if snapshotChecks == 4 { throw CocoaError(.userCancelled) }
    })
    fatalError("FAIL: cancelled undo completed")
} catch { try check((error as NSError).code == NSUserCancelledError, "Undo propagates cancellation") }
try check(snapshotChecks == 4 && SafeFileOperations.exists(cancelUndoFile) && !cancelUndoRecord.completed,
          "Cancellation during hashing preserves destination and unfinished record")
try cancelUndoRecord.undo(move: false)
try check(cancelUndoRecord.completed && !SafeFileOperations.exists(cancelUndoFile), "Cancelled undo can be retried safely")
print("PASS: cancellable blockwise undo verification, destination retained and safe retry")

#if os(macOS)
let archivePathRoot = fixture.appendingPathComponent("archive-existing-root", isDirectory: true)
try fm.createDirectory(at: archivePathRoot, withIntermediateDirectories: false)
for spelling in [archivePathRoot, URL(fileURLWithPath: archivePathRoot.path + "/", isDirectory: true)] {
    let child = try SafeArchiveLimits.outputURL(for: "Ordner/Grüsse.txt", in: spelling)
    try check(child.lastPathComponent == "Grüsse.txt" && child.deletingLastPathComponent().lastPathComponent == "Ordner", "Existing archive root and missing Unicode child stay confined")
    for unsafe in ["../Escape", "/Escape", "a/../Escape", "a//Escape", "./Escape", "a\\Escape", "file:Escape"] {
        mustFail("archive output path " + unsafe) { _ = try SafeArchiveLimits.outputURL(for: unsafe, in: spelling) }
    }
}
print("PASS: archive path confinement for existing directory roots, missing Unicode children and unsafe path refusal")
let emptyZIP = fixture.appendingPathComponent("empty.zip")
let emptyZIPBytes = Data([0x50, 0x4b, 0x05, 0x06]) + Data(repeating: 0, count: 18)
try emptyZIPBytes.write(to: emptyZIP, options: .withoutOverwriting)
let emptyZIPOutput = fixture.appendingPathComponent("empty-zip-output")
try check(CommanderNativeArchive.members(emptyZIP).isEmpty, "An empty ZIP is a valid empty listing")
do {
    try CommanderNativeArchive.extract(emptyZIP, to: emptyZIPOutput)
    fatalError("Extraction created an output for an empty ZIP")
} catch CommanderArchiveFailure.empty {}
try check(!SafeFileOperations.exists(emptyZIPOutput), "Empty ZIP extraction left an output directory")
try check(Data(contentsOf: emptyZIP) == emptyZIPBytes, "Empty ZIP extraction changed the archive")
print("PASS empty ZIP remains browseable while extraction reports an empty archive and publishes nothing")
let archiveSource = fixture.appendingPathComponent("archive-source")
try fm.createDirectory(at: archiveSource.appendingPathComponent("Ordner"), withIntermediateDirectories: true)
try Data("Grüsse aus dem Archiv".utf8).write(to: archiveSource.appendingPathComponent("Ordner/Grüsse.txt"))
try Data("other".utf8).write(to: archiveSource.appendingPathComponent("Other.txt"))
for (suffix, options) in [("zip", ["--format=zip", "-cf"]), ("tar", ["-cf"]), ("tgz", ["-czf"]), ("tar.bz2", ["-cjf"]), ("tar.xz", ["-cJf"]), ("7z", ["--format=7zip", "-cf"])] {
    let archive = fixture.appendingPathComponent("native." + suffix)
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = options + [archive.path, "-C", archiveSource.path, "."]
    process.environment = ["PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"]
    try process.run(); process.waitUntilExit()
    try check(process.terminationStatus == 0, "Create native archive fixture: " + suffix)
    let entries = try CommanderNativeArchive.members(archive)
    try check(entries.contains { $0.path == "Ordner/Grüsse.txt" && !$0.directory }, "Unicode native archive listing: " + suffix)
    let output = fixture.appendingPathComponent("extract-" + suffix)
    try CommanderNativeArchive.extract(archive, prefixes: ["Ordner/"], to: output)
    try check(String(contentsOf: output.appendingPathComponent("Ordner/Grüsse.txt"), encoding: .utf8) == "Grüsse aus dem Archiv", "Selected folder extraction: " + suffix)
    try check(!SafeFileOperations.exists(output.appendingPathComponent("Other.txt")), "Unselected file not extracted")
    let originalArchive = try Data(contentsOf: archive)
    let singleOutput = fixture.appendingPathComponent("single-" + suffix)
    try CommanderNativeArchive.extract(archive, prefixes: ["Ordner/Grüsse.txt"], to: singleOutput, maximumBytes: 256 * 1024 * 1024)
    try check(Data(contentsOf: singleOutput.appendingPathComponent("Ordner/Grüsse.txt")) == Data("Grüsse aus dem Archiv".utf8), "Virtual file drag extraction content")
    try check(Data(contentsOf: archive) == originalArchive, "Read-only archive export preserved original bytes")
    let limited = fixture.appendingPathComponent("limited-" + suffix)
    mustFail("preview byte limit") { try CommanderNativeArchive.extract(archive, to: limited, maximumBytes: 1) }
    try check(!SafeFileOperations.exists(limited), "Byte limit leaves no output")
    let cancelled = fixture.appendingPathComponent("cancel-extract-" + suffix)
    mustFail("archive cancellation") { try CommanderNativeArchive.extract(archive, to: cancelled, checkCancellation: { throw CocoaError(.userCancelled) }) }
    try check(!SafeFileOperations.exists(cancelled), "Cancelled extraction leaves no output")
}
print("PASS: native TAR/TGZ/BZ2/XZ/7z listing, Unicode, selection, byte limits and cancellation")

#if OPENCOMMANDER_ZSTD
// Independently compressed with upstream zstd v1.5.7; no external executable
// is used by the decoder. Includes a Unicode file and an empty directory.
let zstdArchive = fixture.appendingPathComponent("native.tar.zst")
let zstdBytes = Data(base64Encoded: "KLUv/WQAJ10RAOZVTDQgTbUNQNEdgCAUBsIKDIA08/jSXSMJzSu6jPMXtm88KGGyoTlUsjdXLmtglAkQgHlVQigFOgBAAEAALIC7ITQl0hRdwJzgAAUA9KZWzAfr0I0mY7mzpRfreLPLB523T+fTo3zRNfzn7u6yY5zuzrZaFxuxtNPhi6Zb1Cpzq3aYNUv36E5h64XWR0YlFSQYuJBgw+U5geBKWdSqHo69Wt1cF20VhyKAGMDMGCaViqSBeQIzP+Y/o/nupIzwKdyralhabJbOQQUUATI9GJSOHnrrgWa6JB+Kg4E0NZAWzd5Ls9ZwMD0YE0nBBOkZIRdn5DNy3vzBrWZ44PBgHX3gWvVaHKqrJ4OhrCRfxgcdwXty/pQuo/j/0AJz6fXe/f30f3mz2yqGWejQsQ5Le/de8ZwMW6gBHilVQQUpKEjKhTHQApGRQITKAxKgUCgOgVCERDiSoCJAEIKEACGACCIOQQIiHElICH6ZCwfl2VBIOHxCY+L1B0B+FCj/4PseAxANf7hSAJgCcCYMABzZgB8sNIB8LwM6h27agFcN8Oswip/2JWnE7va7ghDIDVApFrg1w68LrnjhB1RVm8uBis9ffL6Wp2FAdAZEhQUCFdQ1QBfHog/IKs6YA5xgaFUILB/gbQVz5I9BWW13fjQpBuAvsldgwGzvAA/5FviKKTpAOqhuuMWqWIKuL6+HI98BaxepiXI9V2w1QBerTpjoFnyWJ9oK8LsV4RxLAWcwEkE=")!
try zstdBytes.write(to: zstdArchive)
let zstdEntries = try CommanderNativeArchive.members(zstdArchive)
try check(zstdEntries.contains { $0.path == "Ordner/Grüsse.txt" && !$0.directory }, "Bundled Zstandard Unicode listing")
try check(zstdEntries.contains { $0.path == "Ordner/Empty/" && $0.directory }, "Zstandard empty folder retained")
let zstdOutput = fixture.appendingPathComponent("zstd-output")
try CommanderNativeArchive.extract(zstdArchive, prefixes: ["Ordner/"], to: zstdOutput)
try check(try Data(contentsOf: zstdOutput.appendingPathComponent("Ordner/Grüsse.txt")) == Data("Archive content, Grüße.\n".utf8), "Zstandard exact selected extraction")
try check(try Data(contentsOf: zstdArchive) == zstdBytes, "Zstandard source unchanged")
let disguisedZstd = fixture.appendingPathComponent("zstandard-disguised.tar")
try zstdBytes.write(to: disguisedZstd)
try check(try CommanderNativeArchive.members(disguisedZstd) == zstdEntries, "Zstandard detected by content, not extension")
print("PASS: bundled TAR.ZST listing/extraction, Unicode, empty folders and disguised filename without external helper")

func rawZstdFrame(_ data: Data) -> Data {
    precondition(data.count <= 128 * 1024)
    var result = Data([0x28, 0xB5, 0x2F, 0xFD, 0xA0])
    var length = UInt32(data.count).littleEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    let block = UInt32(data.count << 3) | 1 // final raw block
    result.append(contentsOf: [UInt8(block & 255), UInt8((block >> 8) & 255), UInt8((block >> 16) & 255)])
    result.append(data)
    return result
}
let zstdStream = fixture.appendingPathComponent("concatenated.zst")
let zstdPayload = Data((0..<120_000).map { UInt8($0 % 251) })
try (rawZstdFrame(zstdPayload) + rawZstdFrame(Data("tail".utf8))).write(to: zstdStream)
let decodedZstd = try CommanderNativeArchive.decodedZstandard(zstdStream)!
try check(try Data(contentsOf: decodedZstd) == zstdPayload + Data("tail".utf8), "Zstandard streaming chunks and concatenated frames exact")
try fm.removeItem(at: decodedZstd)
func zstdStaging() throws -> Set<String> {
    Set(try fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path).filter { $0.hasPrefix("OpenCommander-Zstd-") && $0.hasSuffix(".tar") })
}
let zstdStagingBefore = try zstdStaging()
mustFail("Zstandard decompression output limit") { _ = try CommanderNativeArchive.decodedZstandard(zstdStream, maximumBytes: 1024) }
var zstdCancelChecks = 0
mustFail("Zstandard in-flight cancellation") {
    _ = try CommanderNativeArchive.decodedZstandard(zstdStream, checkCancellation: {
        zstdCancelChecks += 1
        if zstdCancelChecks == 5 { throw CocoaError(.userCancelled) }
    })
}
try check(zstdCancelChecks == 5, "Zstandard cancellation reached a streaming boundary")
let truncatedZstd = fixture.appendingPathComponent("truncated.zst")
try zstdBytes.dropLast().write(to: truncatedZstd)
mustFail("Truncated Zstandard") { _ = try CommanderNativeArchive.members(truncatedZstd) }
let hugeWindowZstd = fixture.appendingPathComponent("huge-window.zst")
try Data([0x28, 0xB5, 0x2F, 0xFD, 0xA0, 0, 0, 0, 8, 1, 0, 0]).write(to: hugeWindowZstd)
mustFail("Zstandard 128-MiB history window") { _ = try CommanderNativeArchive.decodedZstandard(hugeWindowZstd) }
try check(try zstdStaging() == zstdStagingBefore, "Zstandard failure/cancel staging removed")
print("PASS: Zstandard bounded streaming, concatenated frames, truncation, output/window limits, cancellation and cleanup")
#endif

func tarHeader(_ path: String, type: UInt8 = 48, link: String = "", size: UInt64 = 0) -> Data {
    var header = [UInt8](repeating: 0, count: 512)
    func field(_ offset: Int, _ value: String) {
        let bytes = Array(value.utf8); precondition(offset + bytes.count < 512)
        header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }
    field(0, path); field(100, "0000644"); field(108, "0000000"); field(116, "0000000")
    field(124, String(format: "%011llo", size)); field(136, "00000000000")
    header.replaceSubrange(148..<156, with: [UInt8](repeating: 32, count: 8))
    header[156] = type; field(157, link); field(257, "ustar"); field(263, "00")
    field(148, String(format: "%06o", header.reduce(0) { $0 + Int($1) }) + "\0 ")
    return Data(header)
}
func unsafeTar(_ name: String, entries: [(String, UInt8, String)]) throws -> URL {
    var tar = Data()
    for (path, type, link) in entries { tar.append(tarHeader(path, type: type, link: link)) }
    tar.append(Data(repeating: 0, count: 1024))
    let url = fixture.appendingPathComponent(name + ".tar"); try tar.write(to: url); return url
}
for (name, entries) in [
    ("traversal", [("../outside.txt", UInt8(48), "")]),
    ("absolute", [("/outside.txt", UInt8(48), "")]),
    ("symlink", [("link", UInt8(50), "../outside")]),
    ("hardlink", [("link", UInt8(49), "outside")]),
    ("fifo", [("pipe", UInt8(54), "")]),
    ("character-device", [("device", UInt8(51), "")]),
    ("block-device", [("device", UInt8(52), "")]),
    ("duplicate", [("same.txt", UInt8(48), ""), ("same.txt", UInt8(48), "")]),
    ("case-collision", [("Same.txt", UInt8(48), ""), ("same.txt", UInt8(48), "")])
] {
    let archive = try unsafeTar(name, entries: entries)
    mustFail("unsafe native archive " + name) { _ = try CommanderNativeArchive.members(archive) }
    let output = fixture.appendingPathComponent("unsafe-output-" + name)
    mustFail("unsafe extraction " + name) { try CommanderNativeArchive.extract(archive, to: output) }
    try check(!SafeFileOperations.exists(output), "Unsafe archive is rejected before output creation")
}
print("PASS: native archive traversal, absolute paths, links, special files and duplicate/case-collision refusal")
let previewLimit = SafeArchiveLimits.maximumPreviewBytes
let oversizedPreview = fixture.appendingPathComponent("oversized-preview.tar")
let previewOutput = fixture.appendingPathComponent("archive-preview-output")
// A declaration-only fixture proves the size error wins before attempting to
// consume the missing member payload, with no temporary output to clean up.
try tarHeader("large.txt", size: previewLimit + 1).write(to: oversizedPreview)
do {
    try CommanderNativeArchive.extract(oversizedPreview, prefixes: ["large.txt"], to: previewOutput, maximumBytes: previewLimit)
    fatalError("Oversized preview accepted")
} catch {
    try check((error as? CocoaError)?.code == .fileReadTooLarge, "Oversized preview must refuse at the header")
}
try check(!SafeFileOperations.exists(previewOutput), "Oversized preview created output")
let overArchiveBudget = fixture.appendingPathComponent("over-archive-budget.tar")
try tarHeader("large.txt", size: SafeArchiveLimits.maximumBytes + 1).write(to: overArchiveBudget)
do {
    try CommanderNativeArchive.extract(overArchiveBudget, to: previewOutput)
    fatalError("Oversized archive accepted")
} catch {
    try check((error as NSError).domain == "OpenCommander.ZIP", "Archive byte-limit refusal must come from archive safety")
}
try check(!SafeFileOperations.exists(previewOutput), "Oversized archive created output")
print("PASS: native TAR declared 128 MiB + 1 preview and 4 GiB + 1 archive refused before reading payload or creating output")
let protectedZIP = fixture.appendingPathComponent("Protected.zip")
let protectedZIPBytes = Data(base64Encoded: "UEsDBAoACQAAAGBHWV3JozvvRgAAADoAAAAKABwAU2VjcmV0LnR4dFVUCQADw7bdasO23Wp1eAsAAQT1AQAABAAAAADEiX+SqhbmYihCCim0CiNdRijEbb5bIgv+Q6uvxuP+3SNz08AocHvyWlvqhURgm2wcG3H18pvCWonP+T1l0lyiEAqf8w6TUEsHCMmjO+9GAAAAOgAAAFBLAQIeAwoACQAAAGBHWV3JozvvRgAAADoAAAAKABgAAAAAAAEAAACkgQAAAABTZWNyZXQudHh0VVQFAAPDtt1qdXgLAAEE9QEAAAQAAAAAUEsFBgAAAAABAAEAUAAAAJoAAAAAAA==")!
try protectedZIPBytes.write(to: protectedZIP)
mustFail("encrypted ZIP preflight must not silently omit its member") { _ = try CommanderNativeArchive.members(protectedZIP) }
let protectedOutput = fixture.appendingPathComponent("protected-output")
mustFail("encrypted ZIP extraction refused before creating output") { try CommanderNativeArchive.extract(protectedZIP, to: protectedOutput) }
try check(!SafeFileOperations.exists(protectedOutput), "Encrypted ZIP publishes no partial directory")
try check(try Data(contentsOf: protectedZIP) == protectedZIPBytes, "Encrypted ZIP unchanged")
print("PASS: real ZipCrypto ZIP rejected in preflight/extraction without password prompts, output or source mutation")

func officeExport(_ name: String, order: [String]) throws -> URL {
    let destination = fixture.appendingPathComponent(name + ".docx")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = ["--format=zip", "-cf", destination.path, "-C", archiveSource.path] + order
    process.environment = ["PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"]
    try process.run(); process.waitUntilExit()
    try check(process.terminationStatus == 0, "Create owned document ZIP fixture")
    return destination
}
let exportedFile = archiveSource.appendingPathComponent("Other.txt")
let firstExport = try officeExport("first-export", order: ["Other.txt", "Ordner/Grüsse.txt"])
try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: exportedFile.path)
let secondExport = try officeExport("second-export", order: ["Ordner/Grüsse.txt", "Other.txt"])
let baselineExport = try CommanderNativeArchive.zipContentProof(firstExport, maximumBytes: 1024, checkCancellation: {})
let equivalentExport = try CommanderNativeArchive.zipContentProof(secondExport, maximumBytes: 1024, checkCancellation: {})
try check(try Data(contentsOf: firstExport) != Data(contentsOf: secondExport) &&
          baselineExport.count == 2 && baselineExport == equivalentExport, "ZIP proof compares complete entries across packaging changes")
try Data("changed bytes".utf8).write(to: exportedFile)
let editedExport = try officeExport("edited-export", order: ["Ordner/Grüsse.txt", "Other.txt"])
let editedProof = try CommanderNativeArchive.zipContentProof(editedExport, maximumBytes: 1024, checkCancellation: {})
try check(baselineExport != editedProof, "Content changes must remain visible")
for (archive, limit) in [(firstExport, UInt64(1)), (fixture.appendingPathComponent("native.tar"), 1024), (protectedZIP, 1024)] {
    mustFail("document ZIP refusal") { _ = try CommanderNativeArchive.zipContentProof(archive, maximumBytes: limit, checkCancellation: {}) }
}
print("PASS: document ZIP compares every entry across repackaging and refuses changed, oversized, non-ZIP and encrypted inputs")

// RAR5 stored fixture from libarchive v3.7.2, also used by the Linux parity tests.
// https://raw.githubusercontent.com/libarchive/libarchive/v3.7.2/libarchive/test/test_read_format_rar5_stored.rar.uu
// Copyright (c) 2003-2018 <author(s)>
// All rights reserved.
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
// 1. Redistributions of source code must retain the above copyright notice,
//    this list of conditions and the following disclaimer in this position
//    and unchanged.
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the documentation
//    and/or other materials provided with the distribution.
// THIS SOFTWARE IS PROVIDED BY THE AUTHOR(S) ``AS IS'' AND ANY EXPRESS OR
// IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
// OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
// IN NO EVENT SHALL THE AUTHOR(S) BE LIABLE FOR ANY DIRECT, INDIRECT,
// INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
// NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
// THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
let rar = fixture.appendingPathComponent("stored.rar")
try Data(base64Encoded: "UmFyIRoHAQAzkrXlCgEFBgAFAQGAgAA4MAZjLAIDC50ABJ0ApIMCtEOglYAAAQ5oZWxsb3dvcmxkLnR4dAoDE34Oq1tW6Q4aaGVsbG8gbGliYXJjaGl2ZSB0ZXN0IHN1aXRlIQodd1ZRAwUEAA==")!.write(to: rar)
let rarMembers = try CommanderNativeArchive.members(rar)
try check(rarMembers.count == 1 && rarMembers[0].path == "helloworld.txt" && rarMembers[0].size == 29, "Real Linux RAR5 fixture lists identically")
let rarOutput = fixture.appendingPathComponent("rar-output")
try CommanderNativeArchive.extract(rar, to: rarOutput)
try check(contents(rarOutput.appendingPathComponent("helloworld.txt")) == "hello libarchive test suite!\n", "Real RAR5 payload extracted")
print("PASS: real Linux RAR5 fixture listing and extraction")
let onlineDisplayRecord = FileUndoRecord(source: fixture.appendingPathComponent("temporary-download"), destination: fixture.appendingPathComponent("display-target"), replacedBackup: nil)
onlineDisplayRecord.displaySource = "OneDrive online:/QA/File.txt"
let displayData = try JSONEncoder().encode(onlineDisplayRecord)
try check(JSONDecoder().decode(FileUndoRecord.self, from: displayData).displaySource == onlineDisplayRecord.displaySource, "online history display source survives restart")
var legacyDisplay = try JSONSerialization.jsonObject(with: displayData) as! [String: Any]
legacyDisplay.removeValue(forKey: "displaySource")
let legacyDisplayRecord = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: legacyDisplay))
try check(legacyDisplayRecord.displaySource == nil, "older histories remain readable")
print("PASS: logical online history source persists without changing local Undo paths; legacy records remain readable")
let dragFolder = URL(fileURLWithPath: "/synthetic/Folder")
let dragSource = URL(fileURLWithPath: "/synthetic/File.txt")
try check(!CommanderDropPolicy.accepts([(dragFolder, true)], target: dragFolder), "drop onto self refused")
try check(!CommanderDropPolicy.accepts([(dragFolder, true)], target: dragFolder.appendingPathComponent("Child")), "descendant drop refused")
try check(!CommanderDropPolicy.accepts([(dragSource, false)], target: dragSource.deletingLastPathComponent()), "same-parent no-op refused")
try check(CommanderDropPolicy.accepts([(dragFolder, true)], target: URL(fileURLWithPath: "/synthetic/FolderElse")), "name prefix is not a descendant")
try check(CommanderDropPolicy.accepts([(dragSource, false)], target: URL(fileURLWithPath: "/target")), "ordinary target accepted")
try check(!CommanderDropPolicy.accepts([], target: URL(fileURLWithPath: "/target")), "empty drag refused")
try check(!CommanderDropPolicy.accepts([(URL(fileURLWithPath: "/"), true)], target: URL(fileURLWithPath: "/target")), "root-descendant drop refused")
print("PASS: pointer-time drop policy rejects self, descendant, same-parent and empty targets without filesystem access")
#endif

// Provider wrappers and low-space failures must preserve actionable diagnostics.
try check(MobileStorageIssue.key(for: NSError(domain: "ProviderWrapper", code: 99, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])) == "mobile_error_space", "Nested ENOSPC classification")
try check(MobileStorageIssue.key(for: CocoaError(.fileReadNoPermission)) == "mobile_error_permission", "Permission recovery classification")
try check(MobileStorageIssue.key(for: POSIXError(.EROFS)) == "mobile_error_readonly", "Read-only recovery classification")
try check(MobileStorageIssue.key(for: CocoaError(.fileReadNoSuchFile)) == "mobile_error_missing", "Missing folder classification")
try check(MobileStorageIssue.key(for: URLError(.notConnectedToInternet)) == "mobile_error_network", "Offline classification")
let limitedSource = try write("limited-source", "new complete contents")
let limitedDestination = try write("limited-destination", "original destination")
for injected in [POSIXError(.ENOSPC) as Error, CocoaError(.userCancelled) as Error] {
    mustFail("injected low storage or interrupted copy") {
        _ = try SafeFileOperations.copyReplacing(source: limitedSource, destination: limitedDestination, replace: true, copy: { _, stage in
            try Data("partial".utf8).write(to: stage)
            throw injected
        })
    }
    try check(contents(limitedDestination) == "original destination", "Failed copy preserves prior destination")
    try check(contents(limitedSource) == "new complete contents", "Failed copy preserves source")
}
let token = FileOperationCancellation()
token.cancel()
mustFail("cancelled copy") { try token.copy(limitedSource, fixture.appendingPathComponent("cancelled-result")) }
token.reset()
let retried = fixture.appendingPathComponent("retry-result")
try token.copy(limitedSource, retried)
try check(contents(retried) == "new complete contents", "Retry succeeds after cancellation")
print("PASS: mobile provider diagnostics, low-storage/cancel rollback, untouched source and successful retry")

// Finder file promises publish a new name only after a complete staged copy.
let promiseSource = fixture.appendingPathComponent("PromiseSource", isDirectory: true)
let promiseTarget = fixture.appendingPathComponent("PromiseTarget", isDirectory: true)
try FileManager.default.createDirectory(at: promiseSource, withIntermediateDirectories: false)
let promisedMember = promiseSource.appendingPathComponent("Grüße.txt")
try Data("complete export".utf8).write(to: promisedMember)
let beforePromise = Set(try FileManager.default.contentsOfDirectory(atPath: fixture.path))
mustFail("interrupted folder promise") {
    _ = try SafeFileOperations.copyReplacing(source: promiseSource, destination: promiseTarget, replace: false, copy: { _, partial in
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
        try Data("partial".utf8).write(to: partial.appendingPathComponent("Grüße.txt"))
        throw POSIXError(.ENOSPC)
    })
}
try check(Set(try FileManager.default.contentsOfDirectory(atPath: fixture.path)) == beforePromise,
          "An incomplete promise exposed its public name or left staging")
_ = try SafeFileOperations.copyReplacing(source: promiseSource, destination: promiseTarget, replace: false)
let exportedMember = promiseTarget.appendingPathComponent("Grüße.txt")
try check(contents(exportedMember) == "complete export", "Retried promise must preserve the full member")
try Data("unrelated target".utf8).write(to: exportedMember)
mustFail("existing Finder target") {
    _ = try SafeFileOperations.copyReplacing(source: promiseSource, destination: promiseTarget, replace: false)
}
try check(contents(exportedMember) == "unrelated target" && contents(promisedMember) == "complete export",
          "A destination collision must preserve both the exported target and its source")
print("PASS: Finder promise publishes only complete folders and preserves an occupied destination")

// Exercise the real Darwin copyfile callback after data has reached staging.
// A bounded, non-sparse source prevents an instant sparse-file copy from racing the observer.
let streamingSource = fixture.appendingPathComponent("streaming-source")
try Data("source-start".utf8).write(to: streamingSource)
let streamingHandle = try FileHandle(forWritingTo: streamingSource)
let streamingBlock = Data(repeating: 0x35, count: 1024 * 1024)
try streamingHandle.seek(toOffset: 12)
for _ in 0..<256 { try streamingHandle.write(contentsOf: streamingBlock) }
try streamingHandle.seek(toOffset: 256 * 1024 * 1024 + 12)
try streamingHandle.write(contentsOf: Data([0x7f]))
try streamingHandle.close()
let streamingToken = FileOperationCancellation()
let retainedStagingBefore = Set(try FileManager.default.contentsOfDirectory(atPath: fixture.path).filter { $0.hasPrefix(".OpenCommanderTransfer-") })
let observedProgress = DispatchSemaphore(value: 0)
let observerFinished = DispatchSemaphore(value: 0)
do {
    _ = try SafeFileOperations.copyReplacing(source: streamingSource, destination: limitedDestination, replace: true, copy: { source, stage in
        DispatchQueue.global(qos: .userInitiated).async {
            defer { observerFinished.signal() }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let size = (try? FileManager.default.attributesOfItem(atPath: stage.path)[.size]) as? NSNumber,
                   size.int64Value >= 64 * 1024 {
                    observedProgress.signal()
                    streamingToken.cancel()
                    return
                }
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        try streamingToken.copy(source, stage)
    })
    fatalError("In-flight copy was not cancelled")
} catch {
    try check(MobileStorageIssue.key(for: error) == "history_error_cancelled", "In-flight cancellation reports cancellation")
}
try check(observerFinished.wait(timeout: .now() + 12) == .success, "Copy observer finished")
try check(observedProgress.wait(timeout: .now()) == .success, "Cancellation happened after staging data existed")
try check(contents(limitedDestination) == "original destination", "In-flight cancel preserves existing destination")
try check(Set(FileManager.default.contentsOfDirectory(atPath: fixture.path).filter { $0.hasPrefix(".OpenCommanderTransfer-") }) == retainedStagingBefore, "Cancelled copy removes its staging and preserves previous recovery files")
let streamingReader = try FileHandle(forReadingFrom: streamingSource)
try check(streamingReader.read(upToCount: 12) == Data("source-start".utf8), "Cancelled source prefix unchanged")
try streamingReader.seek(toOffset: 256 * 1024 * 1024 + 12)
try check(streamingReader.read(upToCount: 1) == Data([0x7f]), "Cancelled source suffix unchanged")
try streamingReader.close()
print("PASS: real in-flight copy cancellation after staging writes, original destination/source preserved, staging removed")

let utc = TimeZone(secondsFromGMT: 0)!
let providerStamp = "2026-11-04T17:49:54Z"
let germanProviderDate = CommanderFileProperties.onlineModifiedDescription(providerStamp, language: "de", timeZone: utc)
let expectedProviderFormatter = DateFormatter()
expectedProviderFormatter.locale = Locale(identifier: "de"); expectedProviderFormatter.timeZone = utc
expectedProviderFormatter.dateStyle = .medium; expectedProviderFormatter.timeStyle = .medium
let expectedProviderInstant = Date(timeIntervalSince1970: 1793814594)
try check(germanProviderDate == expectedProviderFormatter.string(from: expectedProviderInstant), "online properties use local properties language and time styles")
try check(CommanderFileProperties.onlineModifiedDescription("2026-11-04T18:49:54+01:00", language: "de", timeZone: utc) == germanProviderDate, "provider offset describes same instant")
try check(CommanderFileProperties.onlineModifiedDescription("2026-11-04T17:49:54.000Z", language: "de", timeZone: utc) == germanProviderDate, "fractional provider timestamps")
try check(CommanderFileProperties.onlineModifiedDescription(providerStamp, language: "en", timeZone: utc) != germanProviderDate, "language changes rerender provider timestamp")
try check(CommanderFileProperties.onlineModifiedDescription("not a date", language: "de", timeZone: utc) == L10n.get("properties_unknown"), "invalid provider date is unknown rather than fabricated/raw data")
try check(CommanderFileProperties.onlineModifiedDescription(nil) == L10n.get("properties_unknown"), "missing provider date is unknown")
print("PASS online properties timestamps: selected language, time zone/offset, fractional seconds, missing and invalid input")
let partialByteReport = BoundedFolderSize.Report(bytes: 21, entries: 3, errors: 1)
try check(partialByteReport.summary.contains("21 B") && !partialByteReport.summary.contains("21 bytes"), "partial folder summary uses same byte units as local properties")
print("PASS partial folder-size report uses consistent byte units independent of system language")
