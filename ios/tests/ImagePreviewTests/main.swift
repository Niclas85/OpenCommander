import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

let fm = FileManager.default
precondition(!ThumbnailInputPolicy.permits(size: -1))
precondition(ThumbnailInputPolicy.permits(size: 0))
precondition(ThumbnailInputPolicy.permits(size: 32 * 1024 * 1024))
precondition(!ThumbnailInputPolicy.permits(size: 32 * 1024 * 1024 + 1))
precondition(!ThumbnailInputPolicy.permits(size: Int64.max))
print("PASS thumbnail inputs reject unknown/oversized size and accept exact32MiB boundary")
for position in [0.0, 1, 5] { precondition(!MediaPlaybackPolicy.shouldRestart(position: position, duration: 6)) }
for position in [5.96, 6, 7] { precondition(MediaPlaybackPolicy.shouldRestart(position: position, duration: 6)) }
for duration in [0.0, -1, .nan, .infinity] { precondition(!MediaPlaybackPolicy.shouldRestart(position: 6, duration: duration)) }
for position in [-1.0, .nan, .infinity] { precondition(!MediaPlaybackPolicy.shouldRestart(position: position, duration: 6)) }
precondition(!MediaPlaybackPolicy.shouldRestart(position: 0, duration: 0.01))
precondition(MediaPlaybackPolicy.shouldRestart(position: 0.00995, duration: 0.01))
print("PASS playback replay policy: end/tolerance, short media, normal pause, unknown/invalid duration")
for (fraction, expected) in [(-1.0, 0.0), (0.25, 45), (0.5, 90), (0.75, 135), (1.2, 180)] {
    precondition(MediaPlaybackPolicy.seekTime(fraction: fraction, duration: 180) == expected)
}
for invalid in [Double.nan, .infinity, -.infinity] {
    precondition(MediaPlaybackPolicy.seekTime(fraction: invalid, duration: 180) == nil)
    precondition(MediaPlaybackPolicy.seekTime(fraction: 0.5, duration: invalid) == nil)
}
precondition(MediaPlaybackPolicy.seekTime(fraction: 0.5, duration: 0) == nil)
precondition(MediaPlaybackPolicy.timeLabel(90) == "01:30")
precondition(MediaPlaybackPolicy.timeLabel(3661.4) == "1:01:01")
print("PASS video timeline seeks, boundaries and time formatting")
let fixture = fm.temporaryDirectory.appendingPathComponent("OpenCommander-ImageTests-" + UUID().uuidString)
try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
defer { if !CommandLine.arguments.contains("--keep-fixture") { try? fm.removeItem(at: fixture) } }
do {
    let file = fixture.appendingPathComponent("Current.bmp")
    let replacement = fixture.appendingPathComponent("Next.bmp")
    let alias = fixture.appendingPathComponent("Alias.bmp")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let original = Data(repeating: 17, count: 4096)
    let updated = Data(repeating: 23, count: original.count)
    let size = Int64(original.count)
    try original.write(to: file)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    let initial = LocalThumbnailCacheKey.read(at: file, listedSize: size)
    precondition(initial != nil && initial == LocalThumbnailCacheKey.read(at: file, listedSize: size))
    try fm.createSymbolicLink(at: alias, withDestinationURL: file)
    precondition(LocalThumbnailCacheKey.read(at: alias, listedSize: size) == nil)
    precondition(LocalThumbnailCacheKey.read(at: file, listedSize: size + 1) == nil)

    try updated.write(to: replacement)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: replacement.path)
    precondition(rename(replacement.path, file.path) == 0)
    let afterReplace = LocalThumbnailCacheKey.read(at: file, listedSize: size)
    let attrs = try fm.attributesOfItem(atPath: file.path)
    precondition(attrs[.modificationDate] as? Date == date && attrs[.size] as? Int64 == size)
    precondition(afterReplace != nil && afterReplace != initial)

    let handle = try FileHandle(forWritingTo: file)
    try handle.write(contentsOf: original)
    try handle.close()
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    let afterRewrite = LocalThumbnailCacheKey.read(at: file, listedSize: size)
    precondition(afterRewrite != nil && afterRewrite != afterReplace)
    print("PASS local thumbnail cache distinguishes replacement and in-place rewrite at identical path, size and modification time")
}
do {
    let file = fixture.appendingPathComponent("Mounted.png")
    let unrelated = fixture.appendingPathComponent("Keep.png")
    let original = Data(repeating: 11, count: 4096)
    let updated = Data(repeating: 31, count: original.count)
    let size = Int64(original.count)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try updated.write(to: unrelated)
    try original.write(to: file)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    let version = LocalThumbnailCacheKey.read(at: file, listedSize: size)! as String

    var resources: PreviewTemporaryFiles? = PreviewTemporaryFiles()
    let snapshot = try ImagePreviewLoader.mountedThumbnailSnapshot(at: file, listedSize: size,
                                                                  version: version, bypassReadCache: true, retainedBy: resources!)
    precondition(snapshot != file && snapshot.pathExtension == "png")
    func expectRefused(_ version: String) throws {
        do {
            _ = try ImagePreviewLoader.mountedThumbnailSnapshot(at: file, listedSize: size,
                                                               version: version, retainedBy: resources!)
            preconditionFailure("unverified thumbnail input was admitted")
        } catch ImagePreviewLoader.PreviewError.unsupportedFile {}
    }
    let fd = open(file.path, O_RDWR | O_CLOEXEC)
    precondition(fd >= 0)
    precondition(ftruncate(fd, off_t(ThumbnailInputPolicy.maximumBytes + 1)) == 0)
    try expectRefused(version)
    precondition(ftruncate(fd, off_t(size)) == 0)
    precondition(updated.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == size)
    precondition(close(fd) == 0)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    try expectRefused(version)
    let newVersion = LocalThumbnailCacheKey.read(at: file, listedSize: size)! as String
    let refreshed = try ImagePreviewLoader.smbThumbnailSnapshot(at: file, listedSize: size,
                                                                listedVersion: version, retainedBy: resources!)
    let refreshedBytes = try Data(contentsOf: refreshed.url)
    precondition(refreshed.version == newVersion && refreshedBytes == updated)
    let replacement = fixture.appendingPathComponent("NewMounted.png")
    try original.write(to: replacement)
    precondition(rename(replacement.path, file.path) == 0)
    do {
        _ = try ImagePreviewLoader.smbThumbnailSnapshot(at: file, listedSize: size,
                                                         listedVersion: newVersion, retainedBy: resources!)
        preconditionFailure("thumbnail accepted a replacement with a different file identity")
    } catch ImagePreviewLoader.PreviewError.unsupportedFile {}
    print("PASS SMB thumbnail refresh accepts changed metadata only for the same file and bounded snapshot")
    try fm.removeItem(at: file)
    precondition(mkfifo(file.path, 0o600) == 0)
    try expectRefused(newVersion)
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: unrelated)
    try expectRefused(newVersion)
    let snapshotBytes = try Data(contentsOf: snapshot)
    let unrelatedBytes = try Data(contentsOf: unrelated)
    precondition(snapshotBytes == original && unrelatedBytes == updated)
    resources = nil
    precondition(!fm.fileExists(atPath: snapshot.deletingLastPathComponent().path))
    print("PASS mounted thumbnail snapshot retains the listed bytes; growth, rewrite, FIFO and symbolic pathname replacement are refused")
}
do {
    let source = fixture.appendingPathComponent("source.PNG"), destination = fixture.appendingPathComponent("destination.png")
    precondition(HistoryThumbnailInput.candidates(source: source, destination: destination) == [destination, source])
    precondition(HistoryThumbnailInput.candidates(source: source, destination: source) == [source])
    precondition(HistoryThumbnailInput.candidates(source: URL(string: "https://example.invalid/photo.png")!, destination: destination).isEmpty)
    precondition(HistoryThumbnailInput.candidates(source: URL(string: "cloud://account/photo.png")!, destination: destination).isEmpty)
    precondition(HistoryThumbnailInput.candidates(source: fixture.appendingPathComponent("text.txt"), destination: fixture.appendingPathComponent("copy.txt")).isEmpty)
    precondition(!HistoryThumbnailInput.isMaterializedRegularFile(destination))
    precondition(!HistoryThumbnailInput.isMaterializedRegularFile(fixture))
    try Data("own structural thumbnail candidate".utf8).write(to: source)
    precondition(HistoryThumbnailInput.isMaterializedRegularFile(source))
    let link = fixture.appendingPathComponent("alias.png")
    try fm.createSymbolicLink(at: link, withDestinationURL: source)
    precondition(!HistoryThumbnailInput.isMaterializedRegularFile(link))
    let pipe = fixture.appendingPathComponent("pipe.png")
    precondition(mkfifo(pipe.path, 0o600) == 0)
    precondition(!HistoryThumbnailInput.isMaterializedRegularFile(pipe))
    let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    precondition(fd >= 0)
    precondition(ftruncate(fd, off_t(ThumbnailInputPolicy.maximumBytes)) == 0)
    precondition(HistoryThumbnailInput.isMaterializedRegularFile(destination))
    precondition(ftruncate(fd, off_t(ThumbnailInputPolicy.maximumBytes + 1)) == 0)
    precondition(!HistoryThumbnailInput.isMaterializedRegularFile(destination)); close(fd)
    print("PASS History media input: destination/source fallback, no online URLs or duplicate candidates; missing/directory/symlink/FIFO and oversized files refused without reading content")
}
let textFixture = fixture.appendingPathComponent("Preview.txt")
func verifyText(_ data: Data, expected: String?, truncated: Bool = false) throws {
    try data.write(to: textFixture)
    switch try BoundedTextPreviewLoader.load(at: textFixture) {
    case .text(let text, let wasTruncated):
        precondition(expected == text && truncated == wasTruncated)
    case .unsupported: precondition(expected == nil)
    }
    let unchanged = try Data(contentsOf: textFixture)
    precondition(unchanged == data)
}
try verifyText(Data(), expected: "")
try verifyText(Data("Grüße 日本語 👋\n".utf8), expected: "Grüße 日本語 👋\n")
let textLimit = BoundedTextPreviewLoader.maximumBytes
let asciiLimit = Data(repeating: 65, count: textLimit)
try verifyText(asciiLimit, expected: String(repeating: "A", count: textLimit))
try verifyText(asciiLimit + Data("NOT DISPLAYED".utf8), expected: String(repeating: "A", count: textLimit), truncated: true)
for character in ["ü", "€", "👋"] {
    let prefix = Data(repeating: 65, count: textLimit - 1)
    try verifyText(prefix + Data(character.utf8) + Data("tail".utf8), expected: String(repeating: "A", count: textLimit - 1), truncated: true)
}
try verifyText(Data([65, 0, 66]), expected: nil)
try verifyText(Data([65, 0xFF, 66]), expected: nil)
try verifyText(Data(repeating: 65, count: textLimit - 1) + Data([0xFF, 65]), expected: nil)
try verifyText(Data(repeating: 65, count: textLimit - 1) + Data([0xE2, 65]), expected: nil)
try verifyText(Data(repeating: 65, count: textLimit - 2) + Data([0xE0, 0x80, 0x80]), expected: nil)
try verifyText(Data(repeating: 65, count: textLimit - 1) + Data([0xF4, 0x90]), expected: nil)
try verifyText(Data(repeating: 65, count: textLimit - 3) + Data("👋tail".utf8),
               expected: String(repeating: "A", count: textLimit - 3), truncated: true)
do {
    try asciiLimit.write(to: textFixture)
    var checks = 0
    _ = try BoundedTextPreviewLoader.load(at: textFixture, checkCancellation: {
        checks += 1
        if checks == 3 { throw CocoaError(.userCancelled) }
    })
    fatalError("Cancellation during a bounded text read was ignored")
} catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.userCancelled.rawValue {
    let unchanged = try Data(contentsOf: textFixture)
    precondition(unchanged == asciiLimit)
}
let fifo = fixture.appendingPathComponent("Pipe.txt")
precondition(mkfifo(fifo.path, 0o600) == 0)
if case .unsupported = try BoundedTextPreviewLoader.load(at: fifo) {} else { fatalError("FIFO accepted") }
if case .unsupported = try BoundedTextPreviewLoader.load(at: fixture) {} else { fatalError("Directory accepted") }
do {
    _ = try BoundedTextPreviewLoader.load(at: fixture.appendingPathComponent("Missing.txt"))
    fatalError("Missing text accepted")
} catch {
    let failure = error as NSError
    precondition(failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOENT))
}
precondition(BoundedTextPreviewLoader.isCandidate(textFixture))
precondition(BoundedTextPreviewLoader.isCandidate(fixture.appendingPathComponent(".gitignore")))
precondition(BoundedTextPreviewLoader.isCandidate(fixture.appendingPathComponent("Guide.opencommander-unknown-format")))
precondition(!BoundedTextPreviewLoader.isCandidate(fixture.appendingPathComponent("Document.pdf")))
precondition(!BoundedTextPreviewLoader.isCandidate(fixture.appendingPathComponent("Document.docx")))
precondition(!BoundedTextPreviewLoader.isCandidate(fixture.appendingPathComponent("Document.rtf")))
print("PASS bounded text routes unregistered filenames, rejects malformed boundary fragments, cancels reads, and keeps rich document routing")
print("PASS bounded text: Unicode, empty/exact/over-limit, UTF-8 split, binary, invalid encoding, FIFO, directory, missing file, unchanged sources and PDF routing")
let previewBase = fm.temporaryDirectory.appendingPathComponent("OpenCommanderPreview", isDirectory: true)
try fm.createDirectory(at: previewBase, withIntermediateDirectories: true)
let owned = previewBase.appendingPathComponent(UUID().uuidString, isDirectory: true)
let neighbor = previewBase.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: owned, withIntermediateDirectories: false)
try fm.createDirectory(at: neighbor, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: neighbor) }
try Data("own temporary bytes".utf8).write(to: owned.appendingPathComponent("image.bin"))
var previewFiles: PreviewTemporaryFiles? = PreviewTemporaryFiles()
previewFiles!.retainCreatedRoot(owned)
previewFiles!.retainCreatedRoot(owned)
previewFiles!.retainCreatedRoot(fixture) // Never delete a physical/provider source.
previewFiles!.retainCreatedRoot(previewBase) // Never delete the shared parent.
precondition(fm.fileExists(atPath: owned.path))
previewFiles = nil
precondition(!fm.fileExists(atPath: owned.path) && fm.fileExists(atPath: neighbor.path) && fm.fileExists(atPath: fixture.path))
print("PASS preview lifetime removes only explicitly owned UUID root, retains source/shared parent/neighbor")
let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.setFillColor(CGColor(red: 0.15, green: 0.6, blue: 0.9, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.15, alpha: 1))
context.fill(CGRect(x: 30, y: 25, width: 140, height: 50))
let source = context.makeImage()!
let boundedFixture = fixture.appendingPathComponent("Bounded.png")
for count in [0, 16, 17] {
    let bytes = Data(repeating: 65, count: count)
    try bytes.write(to: boundedFixture)
    do {
        let actual = try ImagePreviewLoader.boundedData(at: boundedFixture, limit: 16)
        precondition(count <= 16 && actual == bytes)
    } catch ImagePreviewLoader.PreviewError.tooLarge { precondition(count > 16) }
    let unchanged = try Data(contentsOf: boundedFixture)
    precondition(unchanged == bytes)
}
let sparse = fixture.appendingPathComponent("Oversized.png")
precondition(fm.createFile(atPath: sparse.path, contents: nil))
let sparseHandle = try FileHandle(forWritingTo: sparse)
try sparseHandle.truncate(atOffset: UInt64(ImagePreviewLoader.maximumBytes + 1))
try sparseHandle.close()
do {
    _ = try ImagePreviewLoader.load(at: sparse, maximumPixelSize: Int.max)
    fatalError("Oversized image accepted")
} catch ImagePreviewLoader.PreviewError.tooLarge {}
let sparseSize = try fm.attributesOfItem(atPath: sparse.path)[.size] as! NSNumber
precondition(sparseSize.intValue == ImagePreviewLoader.maximumBytes + 1)
for url in [fifo, fixture] {
    do {
        _ = try ImagePreviewLoader.boundedData(at: url)
        fatalError("Special file accepted")
    } catch ImagePreviewLoader.PreviewError.unsupportedFile {}
}
print("PASS image input: empty/exact/over-limit, sparse 128 MiB+1 rejection, FIFO/directory refusal, unchanged sources")
let vector = fixture.appendingPathComponent("Vector.svg")
let vectorBytes = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"32\" height=\"16\"><rect width=\"32\" height=\"16\" fill=\"blue\"/></svg>".utf8)
try vectorBytes.write(to: vector)
var vectorLease: PreviewTemporaryFiles? = PreviewTemporaryFiles()
let vectorSnapshot = try ImagePreviewLoader.vectorSnapshot(at: vector, coordinator: NSFileCoordinator(), temporaryRoot: { root in
    vectorLease?.retainCreatedRoot(root)
})
let snapshotBeforeChange = try Data(contentsOf: vectorSnapshot)
precondition(snapshotBeforeChange == vectorBytes)
try Data("changed source".utf8).write(to: vector)
let snapshotAfterChange = try Data(contentsOf: vectorSnapshot)
precondition(snapshotAfterChange == vectorBytes)
vectorLease = nil
precondition(!fm.fileExists(atPath: vectorSnapshot.deletingLastPathComponent().path))
do {
    _ = try ImagePreviewLoader.vectorSnapshot(at: sparse, coordinator: NSFileCoordinator(), temporaryRoot: { _ in fatalError("Oversize vector allocated snapshot") })
    fatalError("Oversize vector snapshot accepted")
} catch ImagePreviewLoader.PreviewError.tooLarge {}
print("PASS bounded vector snapshot is immutable, owned root cleans on release, oversized source refused before snapshot")
for (name, type) in [("01-Test.JPG", UTType.jpeg), ("02-Grüße.PNG", UTType.png)] {
    let url = fixture.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, source, nil)
    precondition(CGImageDestinationFinalize(destination))
    let thumbnail = try ImagePreviewLoader.load(at: url, maximumPixelSize: 64)
    precondition(thumbnail.width == 64 && thumbnail.height == 32)
    print("PASS \(type.identifier): coordinated read and bounded thumbnail")
}
let corrupt = fixture.appendingPathComponent("03-Corrupt.png")
try Data("not an image".utf8).write(to: corrupt)
do {
    _ = try ImagePreviewLoader.load(at: corrupt, maximumPixelSize: 64)
    fatalError("Corrupt file accepted")
} catch ImagePreviewLoader.PreviewError.invalidImage {
    print("PASS corrupt image distinguished from access/provider failure")
}
do {
    _ = try ImagePreviewLoader.load(at: fixture.appendingPathComponent("Missing.jpg"), maximumPixelSize: 64)
    fatalError("Missing file accepted")
} catch {
    precondition(!(error is ImagePreviewLoader.PreviewError))
    print("PASS missing-file error preserved")
}
let marker = NSError(domain: "OpenCommander.ImagePreviewTests", code: 77)
do {
    _ = try ImagePreviewLoader.load(at: corrupt, maximumPixelSize: 64, prepareURL: { _ in throw marker })
    fatalError("Preparation error swallowed")
} catch {
    precondition((error as NSError).domain == marker.domain && (error as NSError).code == 77)
    print("PASS preparation/extraction failure preserved")
}
// Exercise the extraction hook without requiring ZIPFoundation in this small test.
let prepared = try ImagePreviewLoader.load(at: corrupt, maximumPixelSize: 64, prepareURL: { _ in
    fixture.appendingPathComponent("02-Grüße.PNG")
})
precondition(prepared.width == 64)
print("PASS decoding uses prepared URL inside coordinated access")
var preparedOversizedSource = false
do {
    _ = try ImagePreviewLoader.load(at: sparse, maximumPixelSize: 64, prepareURL: { url in
        preparedOversizedSource = true; return url
    })
    fatalError("Oversized physical preflight accepted")
} catch ImagePreviewLoader.PreviewError.tooLarge {}
precondition(!preparedOversizedSource)
// A large archive's container size is not its member image's input size.
let smallMember = try ImagePreviewLoader.load(at: sparse, maximumPixelSize: 64, preflightSource: false, prepareURL: { _ in
    fixture.appendingPathComponent("02-Grüße.PNG")
})
precondition(smallMember.width == 64)
print("PASS physical size preflight precedes preparation; archive container does not block small prepared member")
do {
    struct InterruptedRead: Error {}
    let input = fixture.appendingPathComponent("Cancel.svg")
    let bytes = Data(repeating: 32, count: 512 * 1024)
    try bytes.write(to: input, options: .withoutOverwriting)
    var checks = 0
    var temporaryRoot: URL?
    do {
        _ = try ImagePreviewLoader.vectorSnapshot(at: input, coordinator: NSFileCoordinator(),
            checkCancellation: {
                checks += 1
                if checks == 5 { throw InterruptedRead() }
            }, temporaryRoot: { temporaryRoot = $0 })
        fatalError("A cancelled vector read produced a preview")
    } catch is InterruptedRead {}
    precondition(checks == 5 && temporaryRoot == nil)
    let original = try Data(contentsOf: input)
    precondition(original == bytes)
    let imageURL = fixture.appendingPathComponent("02-Grüße.PNG")
    var cancelled = false
    do {
        _ = try ImagePreviewLoader.load(at: imageURL, maximumPixelSize: 64, checkCancellation: {
            if cancelled { throw InterruptedRead() }
        }, prepareURL: { url in
            cancelled = true
            return url
        })
        fatalError("Cancelled preparation continued into raster decoding")
    } catch is InterruptedRead {}
    let next = try ImagePreviewLoader.load(at: imageURL, maximumPixelSize: 64)
    precondition(next.width == 64)
    print("PASS synchronous preview cancellation stops vector reads and raster decoding; next preview decodes")
}
do {
    let input = fixture.appendingPathComponent("02-Grüße.PNG")
    let gate = DispatchSemaphore(value: 0)
    let (events, continuation) = AsyncStream<Bool>.makeStream()
    let pending = Task {
        try await ImagePreviewLoader.loadThumbnail(at: input, prepareURL: { url in
            continuation.yield(false)
            let released = gate.wait(timeout: .now() + 5)
            continuation.yield(released == .success && Task.isCancelled)
            continuation.finish()
            return url
        })
    }
    var observed = events.makeAsyncIterator()
    let started = await observed.next()
    precondition(started == false)
    pending.cancel()
    gate.signal()
    let workerCancelled = await observed.next()
    precondition(workerCancelled == true)
    do {
        _ = try await pending.value
        fatalError("Cancelled online thumbnail published a result")
    } catch is CancellationError {}
    let next = try await ImagePreviewLoader.loadThumbnail(at: input)
    precondition(next.width == 64)
    print("PASS online thumbnail cancellation reaches active decode worker before reading; next thumbnail decodes")
}
do {
    let input = fixture.appendingPathComponent("02-Grüße.PNG")
    let padded = fixture.appendingPathComponent("ThumbnailByteBoundary.png")
    try fm.copyItem(at: input, to: padded)
    let writer = try FileHandle(forWritingTo: padded)
    defer { try? writer.close() }
    let boundary = UInt64(ThumbnailInputPolicy.maximumBytes)
    try writer.truncate(atOffset: boundary)
    let atLimit = try await ImagePreviewLoader.loadThumbnail(at: padded)
    precondition(atLimit.width == 64)
    try writer.truncate(atOffset: boundary + 1)
    do {
        _ = try await ImagePreviewLoader.loadThumbnail(at: padded, prepareURL: { _ in
            preconditionFailure("Oversized thumbnail reached coordinated preparation")
        })
        preconditionFailure("Thumbnail accepted more than 32 MiB")
    } catch ImagePreviewLoader.PreviewError.tooLarge {}
    do {
        _ = try await ImagePreviewLoader.loadThumbnail(at: input, prepareURL: { _ in padded })
        preconditionFailure("Thumbnail accepted a larger source after preparation")
    } catch ImagePreviewLoader.PreviewError.tooLarge {}
    let foreground = try ImagePreviewLoader.load(at: padded, maximumPixelSize: 64)
    precondition(foreground.width == 64)
    print("PASS thumbnail decoder accepts 32 MiB and rejects 32 MiB + 1 both before and after preparation; foreground preview keeps its own limit")
}
let wideContext = CGContext(data: nil, width: 5000, height: 10, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let wideURL = fixture.appendingPathComponent("Wide.png")
let wideDestination = CGImageDestinationCreateWithURL(wideURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(wideDestination, wideContext.makeImage()!, nil)
precondition(CGImageDestinationFinalize(wideDestination))
let capped = try ImagePreviewLoader.load(at: wideURL, maximumPixelSize: Int.max)
precondition(capped.width == 4096 && capped.height <= 4096)
let minimum = try ImagePreviewLoader.load(at: wideURL, maximumPixelSize: -1)
precondition(minimum.width == 1 && minimum.height == 1)
print("PASS decoder output dimension clamps excessive and negative requests")

@MainActor func verifyThumbnailScheduling() async throws {
    let scheduler = ThumbnailWorkQueue.online
    let first = UUID(), second = UUID(), waiting = UUID(), cancelled = UUID()
    var started: [UUID] = []
    var suspended: [UUID: CheckedContinuation<Void, Never>] = [:]
    var cancellationObserved = false
    func enqueueThumbnail(_ id: UUID, configuration: String) {
        scheduler.enqueue(id, configuration: configuration) {
            started.append(id)
            await withCheckedContinuation { suspended[id] = $0 }
            if id == first { cancellationObserved = Task.isCancelled }
        }
    }
    func spinUntil(_ condition: () -> Bool) async throws {
        let deadline = DispatchTime.now() + 3
        while !condition(), DispatchTime.now() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(condition())
    }
    enqueueThumbnail(first, configuration: "A")
    enqueueThumbnail(waiting, configuration: "A")
    enqueueThumbnail(second, configuration: "B")
    enqueueThumbnail(cancelled, configuration: "C")
    try await spinUntil { suspended.count == 2 }
    precondition(Set(started) == Set([first, second]))
    scheduler.cancel(first)
    scheduler.cancel(cancelled)
    let fileList = ThumbnailWorkQueue.fileList(isRemote: false)
    let mounted = ThumbnailWorkQueue.fileList(isRemote: true)
    let networkRow = UUID()
    mounted.enqueue(networkRow, isMountedRemote: true) {
        started.append(networkRow)
        await withCheckedContinuation { suspended[networkRow] = $0 }
    }
    var fileListStarted = false
    fileList.enqueue(UUID()) { fileListStarted = true }
    try await spinUntil { fileListStarted }
    try await Task.sleep(nanoseconds: 50_000_000)
    precondition(started.count == 2)
    suspended.removeValue(forKey: first)?.resume()
    try await spinUntil { suspended[waiting] != nil }
    precondition(cancellationObserved && !started.contains(cancelled) && suspended[networkRow] == nil)
    suspended.removeValue(forKey: second)?.resume()
    try await spinUntil { suspended[networkRow] != nil }
    suspended.removeValue(forKey: networkRow)?.resume()
    suspended.removeValue(forKey: waiting)?.resume()
    print("PASS direct and mounted online thumbnails share two slots while local file list work continues independently")

    started.removeAll()
    let jobs = (0..<6).map { _ in UUID() }
    for id in jobs {
        fileList.enqueue(id) {
            started.append(id)
            await withCheckedContinuation { suspended[id] = $0 }
        }
    }
    try await spinUntil { suspended.count == 2 }
    precondition(Set(started) == Set(jobs.prefix(2)))
    for id in jobs[1...3] { fileList.cancel(id) }
    suspended.removeValue(forKey: jobs[0])?.resume()
    try await spinUntil { suspended[jobs[4]] != nil }
    precondition(suspended[jobs[5]] == nil)
    suspended.removeValue(forKey: jobs[1])?.resume()
    try await spinUntil { suspended[jobs[5]] != nil }
    precondition(Set(started) == Set([jobs[0], jobs[1], jobs[4], jobs[5]]))
    for id in jobs.suffix(2) { suspended.removeValue(forKey: id)?.resume() }
    print("PASS file list thumbnails keep two slots and skip rows scrolled away before dispatch")

    let combined = ThumbnailWorkQueue()
    let firstSMB = UUID(), nextSMB = UUID(), cloud = UUID()
    var firstSMBExited = false
    var nextSMBStarted = false
    var cloudStarted = false
    var heldSMB: CheckedContinuation<Void, Never>?
    combined.enqueue(firstSMB, configuration: "Mount A", isMountedRemote: true) {
        await withCheckedContinuation { heldSMB = $0 }
        firstSMBExited = true
    }
    combined.enqueue(nextSMB, configuration: "Mount B", isMountedRemote: true) { nextSMBStarted = true }
    combined.enqueue(cloud, configuration: "/private/tmp/provider.conf") { cloudStarted = true }
    try await spinUntil { heldSMB != nil && cloudStarted }
    precondition(!nextSMBStarted)
    combined.cancel(firstSMB)
    try await Task.sleep(nanoseconds: 50_000_000)
    precondition(!nextSMBStarted && !firstSMBExited)
    heldSMB?.resume()
    try await spinUntil { nextSMBStarted }
    precondition(firstSMBExited)
    print("PASS a held mount thumbnail keeps other mounts queued and leaves a slot for direct cloud until it exits")
}
try await verifyThumbnailScheduling()

do {
    let largeVideo = fixture.appendingPathComponent("large.mp4")
    let bytes = ThumbnailInputPolicy.maximumBytes + 1
    try Data().write(to: largeVideo)
    let handle = try FileHandle(forWritingTo: largeVideo)
    try handle.truncate(atOffset: UInt64(bytes))
    try handle.close()
    precondition(ThumbnailInputPolicy.permitsFileList(size: bytes, isImage: false, isVideo: true, isRemote: false))
    precondition(!ThumbnailInputPolicy.permitsFileList(size: bytes, isImage: false, isVideo: true, isRemote: true))
    precondition(!ThumbnailInputPolicy.permitsFileList(size: -1, isImage: false, isVideo: true, isRemote: false))
    precondition(LocalThumbnailCacheKey.read(at: largeVideo, listedSize: bytes, localVideo: true) != nil)
    precondition(LocalThumbnailCacheKey.read(at: largeVideo, listedSize: bytes) == nil)
    let link = fixture.appendingPathComponent("alias.mp4")
    try fm.createSymbolicLink(at: link, withDestinationURL: largeVideo)
    precondition(LocalThumbnailCacheKey.read(at: link, listedSize: bytes, localVideo: true) == nil)
    print("PASS large local video keys without relaxing image, remote or symlink guards")
}
let thumbnailBoundary = ThumbnailInputPolicy.maximumBytes
precondition(ThumbnailInputPolicy.permitsFileList(size: thumbnailBoundary, isImage: true, isVideo: false, isRemote: true))
precondition(!ThumbnailInputPolicy.permitsFileList(size: thumbnailBoundary + 1, isImage: true, isVideo: false, isRemote: true))
precondition(!ThumbnailInputPolicy.permitsFileList(size: 1, isImage: false, isVideo: true, isRemote: true))
precondition(ThumbnailInputPolicy.permitsFileList(size: 1, isImage: false, isVideo: true, isRemote: false))
precondition(!ThumbnailInputPolicy.permitsFileList(size: 1, isImage: false, isVideo: false, isRemote: false))
print("PASS automatic file list thumbnails keep bounded images on remote storage and videos on local storage")
if let index = CommandLine.arguments.firstIndex(of: "--read-image"), CommandLine.arguments.indices.contains(index + 1) {
    do {
        let image = try ImagePreviewLoader.load(at: URL(fileURLWithPath: CommandLine.arguments[index + 1]), maximumPixelSize: 512)
        print("LIVE image decoded: \(image.width) × \(image.height)")
    } catch {
        let failure = error as NSError
        print("LIVE BLOCKED: domain=\(failure.domain) code=\(failure.code)")
    }
}
if CommandLine.arguments.contains("--keep-fixture") { print("FIXTURE \(fixture.path)") }
