// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin
func check(_ condition: Bool, file: StaticString = #fileID, line: UInt = #line) {
    precondition(condition, file: file, line: line)
}

// A small bulk buffer forces the kernel to resume at a directory cookie.
func directoryPage(_ descriptor: Int32) throws -> Int {
    var request = attrlist()
    request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    request.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_NAME)
    var buffer = [UInt64](repeating: 0, count: 128)
    let count = buffer.withUnsafeMutableBytes { bytes in
        getattrlistbulk(descriptor, &request, bytes.baseAddress!, bytes.count, 0)
    }
    guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return Int(count)
}

// Only run inside the private image mount created by test-fskit.sh.
let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
precondition(root.lastPathComponent == "mount" && root.deletingLastPathComponent().lastPathComponent.hasPrefix("fskit-fixture."))
var fs = statfs()
precondition(statfs(root.path, &fs) == 0)
let kind = withUnsafePointer(to: &fs.f_fstypename) {
    $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
}
// FSKit exposes the volume's fileSystemTypeName, not the framework name.
precondition(kind == "openntfs", "Expected OpenCommander NTFS mount, got \(kind)")
let mountPoint = withUnsafePointer(to: &fs.f_mntonname) {
    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
}
precondition(URL(fileURLWithPath: mountPoint).resolvingSymlinksInPath() == root, "Test directory must be the mount root")
let fm = FileManager.default
let folder = root.appendingPathComponent("OpenCommander-Test-" + UUID().uuidString)
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
let file = folder.appendingPathComponent("Grüsse-文件.txt")
let payload = Data("OpenCommander → FSKit → NTFS-3G\n".utf8)
try payload.write(to: file)
try check(Data(contentsOf: file) == payload)
check(try fm.contentsOfDirectory(atPath: root.path).contains(folder.lastPathComponent))
check(try fm.contentsOfDirectory(atPath: folder.path).contains("Grüsse-文件.txt"))
try check(Data(contentsOf: folder.appendingPathComponent("grüsse-文件.TXT")) == payload)
let mixed = folder.appendingPathComponent("MiXeD-Name.TxT")
try payload.write(to: mixed)
let caseRenamed = folder.appendingPathComponent("mIxEd-NAME.txt")
try fm.moveItem(at: mixed, to: caseRenamed)
let displayedNames = try fm.contentsOfDirectory(atPath: folder.path)
check(displayedNames.contains("mIxEd-NAME.txt") && !displayedNames.contains("MiXeD-Name.TxT"))
try check(Data(contentsOf: folder.appendingPathComponent("MIXED-NAME.TXT")) == payload)
print("PASS FSKit exact case-preserving listing, case-insensitive access and case-only rename")
let unicodeCaseOriginal = folder.appendingPathComponent("Δ.txt")
let unicodeCaseRenamed = folder.appendingPathComponent("δ.txt")
try payload.write(to: unicodeCaseOriginal)
let originalIdentity = try fm.attributesOfItem(atPath: unicodeCaseOriginal.path)[.systemFileNumber] as? NSNumber
check(originalIdentity != nil)
// Exercise the driver's rename operation. The app's guarded fallback for
// RENAME_EXCL is tested separately in the queue integration suite.
if rename(unicodeCaseOriginal.path, unicodeCaseRenamed.path) != 0 {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
let unicodeCaseNames = try fm.contentsOfDirectory(atPath: folder.path)
precondition(unicodeCaseNames.contains("δ.txt") && !unicodeCaseNames.contains("Δ.txt"),
             "Unicode case-only rename did not update the stored NTFS name")
let renamedIdentity = try fm.attributesOfItem(atPath: unicodeCaseRenamed.path)[.systemFileNumber] as? NSNumber
check(renamedIdentity == originalIdentity)
try check(Data(contentsOf: unicodeCaseRenamed) == payload)
print("PASS FSKit Unicode case-only rename preserves identity and contents")

let link = folder.appendingPathComponent("relative-link")
let storedLinkTarget = "./" + file.lastPathComponent
check(symlink(storedLinkTarget, link.path) == 0)
var linkStat = stat()
check(lstat(link.path, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK)
check(linkStat.st_size == storedLinkTarget.utf8.count)
var linkBytes = [UInt8](repeating: 0, count: Int(PATH_MAX))
let linkLength = linkBytes.withUnsafeMutableBytes { bytes in
    readlink(link.path, bytes.baseAddress!, bytes.count)
}
check(linkLength == storedLinkTarget.utf8.count)
check(linkBytes.prefix(linkLength).elementsEqual(storedLinkTarget.utf8))
try check(Data(contentsOf: link) == payload)
let renamedLink = folder.appendingPathComponent("renamed-link")
check(rename(link.path, renamedLink.path) == 0)
check(unlink(renamedLink.path) == 0)
try check(Data(contentsOf: file) == payload)
print("PASS FSKit relative symlink target, byte readback, link traversal, rename and unlink")

let hardlinkSource = folder.appendingPathComponent("hardlink-source.txt")
try payload.write(to: hardlinkSource)
let claimName = "com.opencommander.publication-claim"
let claim = Data((0..<69).map(UInt8.init))
check(claim.withUnsafeBytes {
    setxattr(hardlinkSource.path, claimName, $0.baseAddress, $0.count, 0, XATTR_CREATE)
} == 0)
// The native claim is limited to one name. Ordinary metadata must still
// round-trip through the same macOS mechanism used by earlier builds.
let ordinaryName = "com.opencommander.mounted-test-ordinary"
check(payload.withUnsafeBytes {
    setxattr(hardlinkSource.path, ordinaryName, $0.baseAddress, $0.count, 0, XATTR_CREATE)
} == 0)
var ordinaryReadback = Data(count: payload.count)
let ordinaryLength = ordinaryReadback.withUnsafeMutableBytes {
    getxattr(hardlinkSource.path, ordinaryName, $0.baseAddress, $0.count, 0, 0)
}
check(ordinaryLength == payload.count && ordinaryReadback == payload)
check(removexattr(hardlinkSource.path, ordinaryName, 0) == 0)
let hardlinkDestination = folder.appendingPathComponent("hardlink-destination.txt")
check(Darwin.link(hardlinkSource.path, hardlinkDestination.path) == 0)
var sourceStat = stat()
var aliasStat = stat()
check(lstat(hardlinkSource.path, &sourceStat) == 0 && lstat(hardlinkDestination.path, &aliasStat) == 0)
check(sourceStat.st_ino == aliasStat.st_ino && sourceStat.st_nlink == 2 && aliasStat.st_nlink == 2)
let collision = folder.appendingPathComponent("HARDLINK-DESTINATION.TXT")
check(Darwin.link(hardlinkSource.path, collision.path) == -1 && errno == EEXIST)
check(rename(hardlinkSource.path, hardlinkDestination.path) == 0)
check(lstat(hardlinkSource.path, &sourceStat) == 0 && sourceStat.st_nlink == 2)
check(unlink(hardlinkSource.path) == 0)
check(lstat(hardlinkDestination.path, &aliasStat) == 0 && aliasStat.st_nlink == 1)
try check(Data(contentsOf: hardlinkDestination) == payload)
var claimReadback = Data(count: claim.count)
let claimLength = claimReadback.withUnsafeMutableBytes {
    getxattr(hardlinkDestination.path, claimName, $0.baseAddress, $0.count, 0, 0)
}
check(claimLength == claim.count && claimReadback == claim)
check(removexattr(hardlinkDestination.path, claimName, 0) == 0)
check(getxattr(hardlinkDestination.path, claimName, nil, 0, 0, 0) == -1 && errno == ENOATTR)
check(unlink(hardlinkDestination.path) == 0)

let symbolicSource = folder.appendingPathComponent("symbolic-source")
let symbolicAlias = folder.appendingPathComponent("symbolic-alias")
check(symlink(storedLinkTarget, symbolicSource.path) == 0)
check(claim.withUnsafeBytes {
    setxattr(symbolicSource.path, claimName, $0.baseAddress, $0.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
} == 0)
check(linkat(AT_FDCWD, symbolicSource.path, AT_FDCWD, symbolicAlias.path, 0) == 0)
check(lstat(symbolicSource.path, &sourceStat) == 0 && lstat(symbolicAlias.path, &aliasStat) == 0)
check((aliasStat.st_mode & S_IFMT) == S_IFLNK && aliasStat.st_ino == sourceStat.st_ino)
check(unlink(symbolicSource.path) == 0)
let aliasTargetLength = linkBytes.withUnsafeMutableBytes { bytes in
    readlink(symbolicAlias.path, bytes.baseAddress!, bytes.count)
}
check(aliasTargetLength == storedLinkTarget.utf8.count)
check(linkBytes.prefix(aliasTargetLength).elementsEqual(storedLinkTarget.utf8))
let symbolicClaimLength = claimReadback.withUnsafeMutableBytes {
    getxattr(symbolicAlias.path, claimName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
}
check(symbolicClaimLength == claim.count && claimReadback == claim)
check(getxattr(file.path, claimName, nil, 0, 0, 0) == -1 && errno == ENOATTR)
check(unlink(symbolicAlias.path) == 0)
print("PASS FSKit no-replace hardlink, same-inode rename, native claim on aliases and ordinary metadata")

let dated = folder.appendingPathComponent("Zeitstempel.txt")
try payload.write(to: dated)
let birth = Date(timeIntervalSince1970: 1_234_567_890)
try fm.setAttributes([.creationDate: birth], ofItemAtPath: dated.path)
var exactTimes = [timespec(tv_sec: 1_600_000_000, tv_nsec: 123_456_700),
                  timespec(tv_sec: 1_500_000_001, tv_nsec: 456_789_100)]
check(exactTimes.withUnsafeBufferPointer { utimensat(AT_FDCWD, dated.path, $0.baseAddress, 0) } == 0)
var datedStat = stat()
check(lstat(dated.path, &datedStat) == 0)
check(datedStat.st_atimespec.tv_sec == exactTimes[0].tv_sec && datedStat.st_atimespec.tv_nsec == exactTimes[0].tv_nsec)
check(datedStat.st_mtimespec.tv_sec == exactTimes[1].tv_sec && datedStat.st_mtimespec.tv_nsec == exactTimes[1].tv_nsec)
check(datedStat.st_birthtimespec.tv_sec == 1_234_567_890)
let datedCopy = folder.appendingPathComponent("Zeitstempel-Kopie.txt")
try fm.copyItem(at: dated, to: datedCopy)
check(lstat(datedCopy.path, &datedStat) == 0)
check(datedStat.st_mtimespec.tv_sec == exactTimes[1].tv_sec && datedStat.st_mtimespec.tv_nsec == exactTimes[1].tv_nsec)
try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_500_000_003)], ofItemAtPath: folder.path)
check(lstat(folder.path, &datedStat) == 0 && datedStat.st_mtimespec.tv_sec == 1_500_000_003)
print("PASS FSKit timestamps: exact access/modify precision, creation date, copy preservation and directory updates")
let large = folder.appendingPathComponent("large.bin")
let bytes = Data((0..<(2 * 1024 * 1024 + 17)).map { UInt8($0 % 251) })
try bytes.write(to: large)
try check(Data(contentsOf: large) == bytes)
let copy = folder.appendingPathComponent("copy.bin")
try fm.copyItem(at: large, to: copy)
try check(Data(contentsOf: copy) == bytes)
let renamed = folder.appendingPathComponent("renamed.bin")
try fm.moveItem(at: copy, to: renamed)
precondition(!fm.fileExists(atPath: copy.path))
try payload.write(to: renamed, options: .atomic)
try check(Data(contentsOf: renamed) == payload)
try fm.removeItem(at: renamed)
precondition(!fm.fileExists(atPath: renamed.path))
let handle = try FileHandle(forUpdating: large)
try handle.truncate(atOffset: 517)
try handle.synchronize()
try handle.close()
try check(Data(contentsOf: large) == bytes.prefix(517))
print("PASS FSKit mount: Unicode, create, read/write, copy, rename, replace, delete, truncate, fsync")
let paged = folder.appendingPathComponent("Paged")
try fm.createDirectory(at: paged, withIntermediateDirectories: false)
let names = (0..<120).map { String(format: "Prüfung-%03d-日本語.txt", $0) }
for name in names { try payload.write(to: paged.appendingPathComponent(name)) }
try check(Set(fm.contentsOfDirectory(atPath: paged.path)) == Set(names))
let sibling = folder.appendingPathComponent("Unrelated")
try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
func countDirectoryPages(betweenPages: () throws -> Void) throws -> Int {
    let descriptor = open(paged.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    var seen = try directoryPage(descriptor)
    check(seen > 0 && seen < names.count)
    try betweenPages()
    while true {
        let count = try directoryPage(descriptor)
        if count == 0 { return seen }
        seen += count
        check(seen <= 2 * names.count)
    }
}
// The raw syscall can include AppleDouble entries hidden by FileManager.
let uninterrupted = try countDirectoryPages {}
check(uninterrupted >= names.count)
let interrupted = try countDirectoryPages {
    try payload.write(to: sibling.appendingPathComponent("CreatedBetweenPages.txt"))
}
precondition(interrupted == uninterrupted, "An unrelated directory update truncated the paged NTFS listing")
try check(Set(fm.contentsOfDirectory(atPath: paged.path)) == Set(names))
print("PASS FSKit directory paging survives an unrelated directory update")
print("Retained test directory: \(folder.path)")
