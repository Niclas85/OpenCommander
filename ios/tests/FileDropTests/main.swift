import Foundation
import UniformTypeIdentifiers

func check(_ value: Bool) { precondition(value) }

for flags in 0..<8 {
    check(FileDropAction.useOpenDirectory(internalDrag: true, samePane: false, modifiers: flags) == (flags & 4 == 0))
    check(!FileDropAction.useOpenDirectory(internalDrag: true, samePane: true, modifiers: flags))
    check(!FileDropAction.useOpenDirectory(internalDrag: false, samePane: false, modifiers: flags))
}
print("PASS cross-pane background, Shift folder targeting, same-pane and external drops")
for moveMode in [false, true] {
    for allowsMove in [false, true] {
        for archive in [false, true] {
            check(FileDropAction.resolve(modifiers: 1, moveMode: moveMode, allowsMove: allowsMove, archive: archive) == .copy)
            check(FileDropAction.resolve(modifiers: 3, moveMode: moveMode, allowsMove: allowsMove, archive: archive) == .forbidden)
            check(FileDropAction.resolve(modifiers: 2, moveMode: moveMode, allowsMove: allowsMove, archive: archive) == (archive ? .copy : allowsMove ? .move : .forbidden))
            check(FileDropAction.resolve(modifiers: 0, moveMode: moveMode, allowsMove: allowsMove, archive: archive) == (!archive && moveMode && allowsMove ? .move : .copy))
        }
    }
}
print("PASS 32 drag modifier policy combinations: Option, Command, link rejection, archive safety, source move permission")
check(FileDropAction.externalMove(modifiers: 0, moveMode: true))
check(!FileDropAction.externalMove(modifiers: 0, moveMode: false))
check(!FileDropAction.externalMove(modifiers: 1, moveMode: true))
check(!FileDropAction.externalMove(modifiers: 3, moveMode: true))
check(FileDropAction.externalMove(modifiers: 2, moveMode: false))
print("PASS explicit external Move survives copy-only transport; Option remains non-destructive")

let fm = FileManager.default
let locationToken = NSItemProvider()
locationToken.registerDataRepresentation(forTypeIdentifier: FileDropTransfer.locationReorderType, visibility: .ownProcess) { completion in
    completion(Data([1]), nil); return nil
}
precondition(!FileDropTransfer.canLoad(locationToken))
print("PASS location reorder token is never accepted as file/text content")
let root = fm.temporaryDirectory.appendingPathComponent("OpenCommander-DropTests-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }
let source = root.appendingPathComponent("Grüsse-文件.txt")
let bytes = Data("external drag payload\n".utf8)
try bytes.write(to: source)
let folder = root.appendingPathComponent("Folder", isDirectory: true)
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
try bytes.write(to: folder.appendingPathComponent("child.txt"))

func loaded(_ providers: [NSItemProvider], destination: FileDropDestination? = nil) throws -> FileDropBatch {
    var result: Result<FileDropBatch, Error>?
    FileDropTransfer.load(providers, destination: destination) { result = $0 }
    let deadline = Date(timeIntervalSinceNow: 10)
    while result == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    guard let result else { fatalError("Item provider test timed out") }
    return try result.get()
}

let exported = FileDropTransfer.provider(for: source)
precondition(FileDropTransfer.canLoad(exported))
precondition(exported.hasRepresentationConforming(toTypeIdentifier: UTType.plainText.identifier, fileOptions: .openInPlace))
let batch = try loaded([exported, FileDropTransfer.provider(for: folder), exported])
defer { batch.releaseResources() }
precondition(batch.items.count == 2 && batch.items.allSatisfy(\.isOriginal))
try check(Data(contentsOf: batch.items[0].url) == bytes)
precondition(fm.fileExists(atPath: batch.items[1].url.appendingPathComponent("child.txt").path))
print("PASS original file/folder export and import, Unicode, stable order, duplicate removal")

let symlink = root.appendingPathComponent("Link.txt")
let dangling = root.appendingPathComponent("Broken.txt")
let parentAlias = root.appendingPathComponent("FolderAlias")
try fm.createSymbolicLink(at: symlink, withDestinationURL: source)
try fm.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("Missing.txt"))
try fm.createSymbolicLink(at: parentAlias, withDestinationURL: folder)
let child = folder.appendingPathComponent("child.txt")
let aliasedChild = parentAlias.appendingPathComponent("child.txt")
let linkBatch = try loaded([source, symlink, dangling, child, aliasedChild].map(FileDropTransfer.provider(for:)))
defer { linkBatch.releaseResources() }
check(linkBatch.items.map(\.url.lastPathComponent) == [source, symlink, dangling, child].map(\.lastPathComponent))
check(linkBatch.items.allSatisfy(\.isOriginal))
try check(fm.destinationOfSymbolicLink(atPath: linkBatch.items[1].url.path) == source.path)
try check(fm.destinationOfSymbolicLink(atPath: linkBatch.items[2].url.path).hasSuffix("/Missing.txt"))
print("PASS file-URL drag preserves links as distinct entries and deduplicates only aliases of the same entry")

let promise = NSItemProvider()
promise.suggestedName = "../../escape.txt"
promise.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [], visibility: .all) { completion in
    completion(source, false, nil)
    return nil
}
var staged: URL?
do {
    let result = try loaded([promise])
    defer { result.releaseResources() }
    precondition(result.items.count == 1 && !result.items[0].isOriginal)
    staged = result.stagingDirectory
    precondition(!result.items[0].url.lastPathComponent.isEmpty)
    try check(Data(contentsOf: result.items[0].url) == bytes)
    precondition(result.items[0].url.path.hasPrefix(result.stagingDirectory!.path + "/"))
}
precondition(!fm.fileExists(atPath: staged!.path))
try check(Data(contentsOf: source) == bytes)
print("PASS promised file staging, unsafe-name rejection, owned cleanup preserves source")

let directoryPromise = NSItemProvider()
directoryPromise.registerFileRepresentation(forTypeIdentifier: UTType.folder.identifier, fileOptions: [], visibility: .all) { completion in
    completion(folder, false, nil)
    return nil
}
let directoryBatch = try loaded([directoryPromise])
defer { directoryBatch.releaseResources() }
precondition(!directoryBatch.items[0].isOriginal)
try check(Data(contentsOf: directoryBatch.items[0].url.appendingPathComponent("child.txt")) == bytes)
print("PASS promised directories preserve their contents")

let spacedName = "  Pru\u{0308}fung.txt  "
let exactNamePromise = FileDropTransfer.materializingProvider(name: spacedName, type: .plainText) { staging, _ in
    let file = staging.appendingPathComponent("Transport.txt")
    try bytes.write(to: file)
    return file
}
let exactNameBatch = try loaded([exactNamePromise])
defer { exactNameBatch.releaseResources() }
precondition(exactNameBatch.items[0].url.lastPathComponent.utf8.elementsEqual(spacedName.utf8),
             "promised filename was changed during staging")
check(!exactNameBatch.items[0].isOriginal)
try check(Data(contentsOf: exactNameBatch.items[0].url) == bytes)

let namedFolderPromise = FileDropTransfer.materializingProvider(name: "Report", type: .folder) { staging, _ in
    let folder = staging.appendingPathComponent("Transport.v1", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try bytes.write(to: folder.appendingPathComponent("proof.txt"))
    return folder
}
let namedFolderBatch = try loaded([namedFolderPromise])
defer { namedFolderBatch.releaseResources() }
precondition(namedFolderBatch.items[0].url.lastPathComponent == "Report",
             "promised folder gained a transport extension")
check(!namedFolderBatch.items[0].isOriginal)
try check(Data(contentsOf: namedFolderBatch.items[0].url.appendingPathComponent("proof.txt")) == bytes)
print("PASS promised filenames retain exact whitespace and Unicode; directory names do not inherit transport extensions")

let webLink = NSItemProvider(object: URL(string: "https://example.com/")! as NSURL)
precondition(!FileDropTransfer.canLoad(webLink))
let empty = NSItemProvider()
precondition(!FileDropTransfer.canLoad(empty))
do {
    _ = try loaded([empty])
    fatalError("An empty provider was accepted")
} catch FileDropTransfer.Failure.unsupportedRepresentation {}
let broken = NSItemProvider()
broken.registerFileRepresentation(forTypeIdentifier: UTType.data.identifier, fileOptions: [], visibility: .all) { completion in
    completion(nil, false, FileDropTransfer.error("injected failure"))
    return nil
}
do {
    _ = try loaded([exported, broken])
    fatalError("Expected all-or-nothing preparation failure")
} catch { precondition(fm.fileExists(atPath: source.path)) }
print("PASS web URLs/unsupported providers rejected; partial provider failure preserves originals")
precondition(FileDropTransfer.safeName("photo", fallback: "image.png") == "photo.png")
precondition(FileDropTransfer.safeName("..", fallback: "safe.txt") == "safe.txt")
precondition(FileDropTransfer.safeName(".com.apple.Foundation.NSItemProvider.ABC.png", fallback: ".com.apple.Foundation.NSItemProvider.ABC.png") == "Dropped File.png")
precondition(FileDropTransfer.safeName("_com.apple.Foundation.NSItemProvider.ABC.png", fallback: "_NSItemProvider.ABC.png") == "Dropped File.png")
precondition(FileDropTransfer.safeName("Photo", fallback: "_com.apple.Foundation.NSItemProvider.ABC.png") == "Photo.png")
precondition(FileDropTransfer.safeName("_Photo.png", fallback: "_Photo.png") == "_Photo.png")
do {
    let namedOriginal = root.appendingPathComponent("_com.apple.Foundation.NSItemProvider.Own.png")
    try bytes.write(to: namedOriginal, options: .withoutOverwriting)
    let namedBatch = try loaded([FileDropTransfer.provider(for: namedOriginal)])
    defer { namedBatch.releaseResources() }
    precondition(namedBatch.items.count == 1 && namedBatch.items[0].isOriginal)
    precondition(namedBatch.items[0].url.lastPathComponent == namedOriginal.lastPathComponent)
}
precondition(FileDropTransfer.safeName("Photo", fallback: ".com.apple.Foundation.NSItemProvider.ABC.png") == "Photo.png")
precondition(FileDropTransfer.safeName(".notes.txt", fallback: "random.txt") == ".notes.txt")
precondition(FileDropTransfer.safeName("../bad", fallback: "bad\\name.txt") == "Dropped File.txt")
print("PASS browser promise transport names become visible files; suggested names and intentional hidden names retained")
print("PASS extension preservation and traversal protection")

let rawURL = NSItemProvider()
rawURL.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
    completion(Data(source.absoluteString.utf8), nil)
    return nil
}
let rawBatch = try loaded([rawURL])
defer { rawBatch.releaseResources() }
precondition(rawBatch.items[0].isOriginal)
try check(Data(contentsOf: rawBatch.items[0].url) == bytes)
print("PASS raw external file-URL representation")

let mixedProvider = NSItemProvider()
mixedProvider.suggestedName = "Fallback 日本語.txt"
let missingOriginal = root.appendingPathComponent("Missing original.txt")
mixedProvider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
    completion(Data(missingOriginal.absoluteString.utf8), nil); return nil
}
mixedProvider.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [], visibility: .all) { completion in
    completion(source, false, nil); return nil
}
let mixedBatch = try loaded([mixedProvider])
defer { mixedBatch.releaseResources() }
check(mixedBatch.items.count == 1 && !mixedBatch.items[0].isOriginal)
check(mixedBatch.items[0].url.lastPathComponent == "Fallback 日本語.txt")
try check(Data(contentsOf: mixedBatch.items[0].url) == bytes)
check(!fm.fileExists(atPath: missingOriginal.path))
print("PASS an unavailable original URL falls back to exact promised bytes without granting Move")

let alternativePromise = NSItemProvider()
alternativePromise.suggestedName = "Alternative.txt"
alternativePromise.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { completion in
    completion(nil, false, CocoaError(.fileReadNoSuchFile)); return nil
}
alternativePromise.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [], visibility: .all) { completion in
    completion(source, false, nil); return nil
}
let alternativeBatch = try loaded([alternativePromise])
defer { alternativeBatch.releaseResources() }
check(alternativeBatch.items.count == 1 && !alternativeBatch.items[0].isOriginal)
check(alternativeBatch.items[0].url.lastPathComponent == "Alternative.txt")
try check(Data(contentsOf: alternativeBatch.items[0].url) == bytes)
print("PASS unavailable external file representation falls back to the next offered type as a copy")

let expiredPromise = NSItemProvider()
expiredPromise.suggestedName = "ExpiredFallback.txt"
expiredPromise.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [.openInPlace], visibility: .all) { completion in
    completion(missingOriginal, true, nil); return nil
}
expiredPromise.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [], visibility: .all) { completion in
    completion(source, false, nil); return nil
}
let expiredBatch = try loaded([expiredPromise])
defer { expiredBatch.releaseResources() }
check(expiredBatch.items.count == 1 && !expiredBatch.items[0].isOriginal)
try check(Data(contentsOf: expiredBatch.items[0].url) == bytes)
try check(Data(contentsOf: source) == bytes)
print("PASS expired in-place representation falls back without move authority")

let extensionless = root.appendingPathComponent("UnbekannterDateityp")
try bytes.write(to: extensionless)
let unknownProvider = FileDropTransfer.provider(for: extensionless)
precondition(unknownProvider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
let unknownBatch = try loaded([unknownProvider])
defer { unknownBatch.releaseResources() }
precondition(unknownBatch.items[0].isOriginal)
try check(Data(contentsOf: unknownBatch.items[0].url) == bytes)
print("PASS extensionless files export explicit file URLs and remain readable")

var virtualRoot: URL?
let virtual = FileDropTransfer.materializingProvider(name: "Archiv.txt", type: .plainText) { staging, _ in
    virtualRoot = staging
    let output = staging.appendingPathComponent("Archiv.txt")
    try bytes.write(to: output)
    return output
}
precondition(!virtual.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
let virtualBatch = try loaded([virtual])
precondition(!virtualBatch.items[0].isOriginal)
try check(Data(contentsOf: virtualBatch.items[0].url) == bytes)
virtualBatch.releaseResources()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
precondition(virtualRoot != nil && !fm.fileExists(atPath: virtualRoot!.path))
let escaping = FileDropTransfer.materializingProvider(name: "Unsafe.txt", type: .plainText) { _, _ in source }
do { _ = try loaded([escaping]); fatalError("Virtual provider escaped staging") } catch {}
try check(Data(contentsOf: source) == bytes)
print("PASS virtual read-only provider, copied bytes, owned cleanup and staging escape rejection")
let virtualFolder = FileDropTransfer.materializingProvider(name: "Ordner", type: .folder) { staging, _ in
    let output = staging.appendingPathComponent("Ordner")
    try fm.createDirectory(at: output, withIntermediateDirectories: false)
    try bytes.write(to: output.appendingPathComponent("nested.txt"))
    return output
}
let virtualFolderBatch = try loaded([virtualFolder])
try check(Data(contentsOf: virtualFolderBatch.items[0].url.appendingPathComponent("nested.txt")) == bytes)
precondition(!virtualFolderBatch.items[0].isOriginal)
virtualFolderBatch.releaseResources()
print("PASS virtual folders preserve directory structure through in-process staging")

var cancelledRoot: URL?
let cancelledVirtual = FileDropTransfer.materializingProvider(name: "Cancelled.txt", type: .plainText) { staging, progress in
    cancelledRoot = staging
    let output = staging.appendingPathComponent("Cancelled.txt")
    try bytes.write(to: output)
    progress.cancel()
    return output
}
do { _ = try loaded([cancelledVirtual]); fatalError("Cancelled extraction was published") } catch {}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
precondition(cancelledRoot != nil && !fm.fileExists(atPath: cancelledRoot!.path))
try check(Data(contentsOf: source) == bytes)
print("PASS cancelled virtual extraction publishes nothing and cleans only owned staging")

let target = root.appendingPathComponent("DropHere", isDirectory: true)
let originalTarget = root.appendingPathComponent("Original", isDirectory: true)
try fm.createDirectory(at: target, withIntermediateDirectories: false)
let destination = FileDropDestination(target)!
try bytes.write(to: target.appendingPathComponent("original.txt"))
check(destination.isCurrent)
let replacementPromise = FileDropTransfer.materializingProvider(name: "Promised.txt", type: .plainText) { staging, _ in
    try fm.moveItem(at: target, to: originalTarget)
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    try bytes.write(to: target.appendingPathComponent("sentinel.txt"))
    let promised = staging.appendingPathComponent("Promised.txt")
    try bytes.write(to: promised)
    return promised
}
do {
    _ = try loaded([replacementPromise], destination: destination)
    fatalError("A promise was accepted for a replaced directory")
} catch FileDropTransfer.Failure.destinationChanged {}
try check(fm.contentsOfDirectory(atPath: target.path) == ["sentinel.txt"])
try check(Data(contentsOf: originalTarget.appendingPathComponent("original.txt")) == bytes)
check(!destination.isCurrent)
try fm.removeItem(at: target)
try fm.moveItem(at: originalTarget, to: target)
check(destination.isCurrent)
let restoredBatch = try loaded([exported], destination: destination)
check(restoredBatch.items.count == 1)
restoredBatch.releaseResources()
print("PASS delayed drop rejects a replaced destination and accepts the restored directory")

let selectedOriginal = root.appendingPathComponent("Selected drop.txt")
let movedOriginal = root.appendingPathComponent("Renamed original.txt")
let replacementBytes = Data("independent replacement at the selected name\n".utf8)
try bytes.write(to: selectedOriginal)
let replacesFirstSource = FileDropTransfer.materializingProvider(name: "Later.txt", type: .plainText) { staging, _ in
    try fm.moveItem(at: selectedOriginal, to: movedOriginal)
    try replacementBytes.write(to: selectedOriginal)
    let later = staging.appendingPathComponent("Later.txt")
    try bytes.write(to: later)
    return later
}
do {
    _ = try loaded([FileDropTransfer.provider(for: selectedOriginal), replacesFirstSource])
    fatalError("A drop accepted a replacement at the selected source path")
} catch FileDropTransfer.Failure.sourceChanged {}
try check(Data(contentsOf: selectedOriginal) == replacementBytes)
try check(Data(contentsOf: movedOriginal) == bytes)
print("PASS delayed multiselection drop refuses replaced original source and preserves both files")

let slow = NSItemProvider()
slow.registerFileRepresentation(forTypeIdentifier: UTType.data.identifier, fileOptions: [], visibility: .all) { completion in
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { completion(source, false, nil) }
    return nil
}
var completions = 0
FileDropTransfer.load([slow], timeout: 0.01) { result in
    completions += 1
    guard case .failure(let error) = result,
          case .timedOut? = error as? FileDropTransfer.Failure else {
        fatalError("Expected a typed drop timeout")
    }
}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
precondition(completions == 1)
try check(Data(contentsOf: source) == bytes)
print("PASS slow-provider timeout, late callback ignored, original preserved")

let producerEntered = DispatchSemaphore(value: 0), producerStopped = DispatchSemaphore(value: 0)
let stalledVirtual = FileDropTransfer.materializingProvider(name: "Stalled.txt", type: .plainText) { _, progress in
    producerEntered.signal()
    let deadline = Date(timeIntervalSinceNow: 3)
    while !progress.isCancelled && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    if progress.isCancelled { producerStopped.signal() }
    throw CocoaError(.userCancelled)
}
var timeouts = 0
FileDropTransfer.load([stalledVirtual], timeout: 0.2) { result in
    timeouts += 1
    if case .success = result { fatalError("Timed-out virtual file was delivered") }
}
check(producerEntered.wait(timeout: .now() + 1) == .success)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
check(producerStopped.wait(timeout: .now() + 1) == .success && timeouts == 1)
print("PASS an expired drop cancels its active producer rather than continuing materialization")
