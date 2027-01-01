import Foundation
import Darwin

let fm = FileManager.default
let fixture = fm.temporaryDirectory.appendingPathComponent("OpenCommander-CloudTests-" + UUID().uuidString)
try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: fixture) } // Only this test-owned local fixture.

func directory(_ relative: String) throws -> URL {
    let url = fixture.appendingPathComponent(relative)
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: " + message) }
}

var localVolume = statfs()
check(statfs(fixture.path, &localVolume) == 0, "could not identify the owned fixture's filesystem")
let localMountPath = withUnsafeBytes(of: &localVolume.f_mntonname) {
    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
}
check(!HostFileSystem.isBrowsableVolumeRoot(at: fixture), "a regular directory is not a volume root")
check(!HostFileSystem.isBrowsableVolumeRoot(at: fixture.appendingPathComponent("Missing")),
      "an inaccessible path is not a browsable mount point")
check(HostFileSystem.isBrowsableVolumeRoot(at: URL(fileURLWithPath: localMountPath, isDirectory: true)) ==
      (localVolume.f_flags & UInt32(MNT_DONTBROWSE) == 0),
      "only visible mount roots should skip the pane's size calculation")
print("PASS pane volume-root classification uses the selected path")

let composed = "Grüsse\u{00E9}.txt"
let decomposed = "Grüssee\u{0301}.txt"
let ext4Entries: [(name: String, inode: ino_t)] = [(composed, 60), (decomposed, 61)]
let byteInodes: [Data: ino_t] = [Data(composed.utf8): 60, Data(decomposed.utf8): 61]
check(NativeDirectoryContents.namesHaveDistinctVerifiedInodes(ext4Entries) { byteInodes[Data($0.utf8)] },
      "ext4 names with separate byte-exact inodes must be usable")
check(!NativeDirectoryContents.namesHaveDistinctVerifiedInodes(ext4Entries) { _ in 60 },
      "an ext4 driver returning the same inode for both spellings must be rejected")
check(!NativeDirectoryContents.namesHaveDistinctVerifiedInodes(ext4Entries) { byteInodes[Data($0.utf8)] == 60 ? 61 : 60 },
      "inodes reported by lookup must match the names in the ext4 directory")
check(!NativeDirectoryContents.namesHaveDistinctVerifiedInodes(ext4Entries) { _ in nil },
      "lookup failure must leave the ext4 names blocked")
check(!NativeDirectoryContents.namesHaveDistinctVerifiedInodes([(composed, 60), (decomposed, 60)]) { _ in 60 },
      "shared inodes cannot prove separate ext4 name lookup")
print("PASS ext4 equivalent names require distinct byte-exact inode lookups")

let firstMount = try directory("MountFirst"), secondMount = try directory("MountSecond")
let previousMounts: [HostFileSystem.StorageLocation] = [
    .init(name: "Disk", url: firstMount, kind: .externalDrive),
    .init(name: "Share", url: secondMount, kind: .networkShare),
    .init(name: "Cloud", url: fixture, kind: .cloudStorage)
]
let renamedShare = HostFileSystem.StorageLocation(name: "Renamed Share", url: secondMount, kind: .networkShare)
let disconnected = HostFileSystem.disconnectedMounts(previous: previousMounts, current: [renamedShare])
check(disconnected.map(\.preferencePath) == [previousMounts[0].preferencePath],
      "mount removal must ignore name changes and File Provider discovery")
print("PASS removed mount identified; renamed mount and cloud discovery changes ignored")
let mountAlias = fixture.appendingPathComponent("DisplayAlias", isDirectory: true)
try fm.createSymbolicLink(at: mountAlias, withDestinationURL: firstMount)
check(HostFileSystem.mountedStorageLocations(in: fixture.resolvingSymlinksInPath()).isEmpty,
      "ordinary directories or aliases were discovered as mounted volumes")
print("PASS kernel mount discovery ignores ordinary folders and symlink aliases")
if CommandLine.arguments.count == 3,
   ["--ntfs-place-mounted", "--ntfs-place-detached", "--ntfs-place-readonly"].contains(CommandLine.arguments[1]) {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
    let temp = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
    check(root.deletingLastPathComponent().path == temp.path &&
          root.lastPathComponent.hasPrefix("OpenCommander-MacUITest-NTFSLocation-"), "unexpected NTFS mount fixture")
    let mount = root.appendingPathComponent("Native-NTFS-Proof", isDirectory: true)
    let standardDirectory = URL(fileURLWithPath: "/Volumes", isDirectory: true)
    let locations = HostFileSystem.mountedStorageLocations(in: standardDirectory, includeUserMountedDisks: true)
    let location = locations.first { $0.url.resolvingSymlinksInPath().path == mount.path }
    if CommandLine.arguments[1] == "--ntfs-place-mounted" {
        guard let location, location.kind == .externalDrive else { fatalError("User-mounted NTFS volume was not discovered") }
        check(!location.name.isEmpty && location.externalProvider == nil, "NTFS display name or classification invalid")
        let bytes = try Data(contentsOf: location.url.appendingPathComponent("OwnLocationProof.txt"))
        check(bytes == Data("OpenCommander NTFS location test\n".utf8), "discovered path opened the wrong filesystem")
        let metadata = DesktopLocationOpenMetadata.read(location.url)
        check(metadata?.writable == true && metadata?.status.contains(" · NTFS · ") == true,
              "Writable FSKit volume status did not identify NTFS")
        print("PASS writable user-mounted NTFS outside /Volumes appears as an external drive and opens exact content")
    } else if CommandLine.arguments[1] == "--ntfs-place-readonly" {
        guard let location, location.kind == .externalDrive else { fatalError("Read-only NTFS mount was not discovered") }
        let directoryMode = try fm.attributesOfItem(atPath: mount.path)[.posixPermissions] as? NSNumber
        let proof = mount.appendingPathComponent("HELLO.TXT")
        let fileMode = try fm.attributesOfItem(atPath: proof.path)[.posixPermissions] as? NSNumber
        check(directoryMode?.intValue == 0o555 && fileMode?.intValue == 0o444, "FSKit reported writable POSIX modes")
        let metadata = DesktopLocationOpenMetadata.read(location.url)
        check(metadata?.writable == false && metadata?.status.contains(" · NTFS · ") == true,
              "Read-only FSKit volume was displayed as writable")
        let bytes = try Data(contentsOf: proof)
        check(bytes == Data("Hello NTFS!\r\n".utf8), "Read-only NTFS data changed")
        let probe = mount.appendingPathComponent("OC-Readonly-Direct.txt")
        let descriptor = open(probe.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        let failure = errno
        if descriptor >= 0 { close(descriptor) }
        check(descriptor < 0 && (failure == EROFS || failure == EACCES), "Read-only NTFS accepted file creation")
        print("PASS read-only FSKit location, exact data, nonwritable modes and write refusal")
    } else {
        check(location == nil && fm.fileExists(atPath: mount.path), "detached NTFS location survived as a plain directory")
        print("PASS detached NTFS is removed from locations while its former directory remains")
    }
}
let config = fixture.appendingPathComponent("rclone.conf")
try Data("[qa]\ntype = drive\ntoken = synthetic-ignored\n[other]\ntype = dropbox\n".utf8).write(to: config)
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
let rcloneArgs = ["/usr/local/bin/rclone", "nfsmount", "qa:folder", mountAlias.path, "--config", config.path, "--read-only"]
let metadata = ExternalRclonePlaces.Invocation(rcloneArgs, hasRcloneEnvironment: false)
check(metadata?.provider() == "drive" && metadata?.mountPath == mountAlias.standardizedFileURL.path,
      "exact private remote metadata was not recognized")
let globalArgs = [rcloneArgs[0], "--log-file", "mount", "--config=" + config.path,
                  "nfsmount", "qa:folder", mountAlias.path, "--poll-interval=30s"]
check(ExternalRclonePlaces.Invocation(globalArgs, hasRcloneEnvironment: false)?.provider() == "drive",
      "global mount options or an option value equal to the command confused provider detection")
for bandwidth in [["--bwlimit", "64k"], ["--bwlimit=1M:64k"]] {
    check(ExternalRclonePlaces.Invocation(globalArgs + bandwidth, hasRcloneEnvironment: false)?.provider() == "drive",
          "a bandwidth limit must not hide a recognized rclone provider")
}
let iCloudConfig = fixture.appendingPathComponent("icloud.conf")
let iCloudArgs = Array(rcloneArgs.prefix(5)) + [iCloudConfig.path, "--read-only"]
let iCloudMount = ExternalRclonePlaces.Invocation(iCloudArgs, hasRcloneEnvironment: false)
for (settings, expected) in [("", "iclouddrive" as String?), ("service = drive\n", "iclouddrive"),
                             ("service = photos\n", nil), ("service =\n", nil),
                             ("service = photos\nservice = drive\n", nil)] {
    try Data(("[qa]\ntype = iclouddrive\n" + settings + "[other]\nservice = photos\n").utf8).write(to: iCloudConfig)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: iCloudConfig.path)
    check(iCloudMount?.provider() == expected, "external iCloud mount did not distinguish Drive from a different service")
}
print("PASS external iCloud mount uses only the selected Drive service")
let cache = fixture.appendingPathComponent("VerificationCache", isDirectory: true)
let dataCache = cache.appendingPathComponent("vfs/qa", isDirectory: true)
let metadataCache = cache.appendingPathComponent("vfsMeta/qa", isDirectory: true)
for folder in [dataCache, metadataCache] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
let proofArgs = [rcloneArgs[0], "nfsmount", "qa:", mountAlias.path, "--config", config.path,
                 "--vfs-cache-mode=full", "--cache-dir", cache.path]
let invocation = ExternalRclonePlaces.Invocation(proofArgs, hasRcloneEnvironment: false)
let beforeCache = invocation?.googleReadback(relativePath: "Proof.txt")
let serveArgs = [rcloneArgs[0], "serve", "nfs", "qa:", "--config", config.path,
                 "--addr", "127.0.0.1:12345", "--vfs-cache-mode=full", "--cache-dir", cache.path]
let served = ExternalRclonePlaces.Invocation(serveArgs, hasRcloneEnvironment: false)
check(served?.provider() == "drive" && served?.serverPort == 12345 && served?.mountPath == nil &&
      served?.googleReadback(relativePath: "Proof.txt") == nil,
      "explicit local server metadata bypassed the display-only boundary")
for replacement in ["0.0.0.0:12345", "127.0.0.1:0", "127.0.0.1:65536", "127.0.0.1:012345"] {
    var invalid = serveArgs
    invalid[invalid.firstIndex(of: "127.0.0.1:12345")!] = replacement
    check(ExternalRclonePlaces.Invocation(invalid, hasRcloneEnvironment: false) == nil,
          "ambiguous, non-loopback or invalid NFS endpoint was accepted")
}
check(ExternalRclonePlaces.Invocation(serveArgs + ["--addr=127.0.0.1:23456"], hasRcloneEnvironment: false) == nil,
      "duplicate NFS listener options were accepted")
print("PASS explicit local rclone NFS accepts one fixed loopback endpoint for display only")
guard let configPath = realpath(config.path, nil) else { fatalError("Cannot resolve private test config") }
let physicalConfigPath = String(cString: configPath)
free(configPath)
check(beforeCache != nil && beforeCache?.config == physicalConfigPath &&
      beforeCache?.relativePath == "Proof.txt", "owned full cache did not bind the exact Google path")
let localBytes = dataCache.appendingPathComponent("Proof.txt")
try Data([0x42]).write(to: localBytes, options: .withoutOverwriting)
check(invocation?.googleReadback(relativePath: "Proof.txt") == nil, "existing local bytes let provider proof through")
try fm.removeItem(at: localBytes)
check(invocation?.googleReadback(relativePath: "Proof.txt") != beforeCache,
      "a transient local write did not change the cache-directory stamps")
let localMetadata = metadataCache.appendingPathComponent("Proof.txt")
try fm.createSymbolicLink(at: localMetadata, withDestinationURL: localBytes)
check(invocation?.googleReadback(relativePath: "Proof.txt") == nil, "dangling cache metadata did not block provider proof")
try fm.removeItem(at: localMetadata)
check(ExternalRclonePlaces.Invocation(rcloneArgs, hasRcloneEnvironment: false)?.googleReadback(relativePath: "Proof.txt") == nil &&
      ExternalRclonePlaces.Invocation(proofArgs + ["--vfs-cache-mode=off"], hasRcloneEnvironment: false)?
          .googleReadback(relativePath: "Proof.txt") == nil &&
      invocation?.googleReadback(relativePath: "../Proof.txt") == nil,
      "unsupported or ambiguous cache scope was accepted")
print("PASS Drive checksum scope rejects existing or transient cache writes, symlinks, traversal and ambiguous settings")
let earlyOverride = [rcloneArgs[0], "--drive-root-folder-id=other"] + rcloneArgs.dropFirst()
check(ExternalRclonePlaces.Invocation(earlyOverride, hasRcloneEnvironment: false) == nil,
      "namespace override before the mount command was accepted")
check(ExternalRclonePlaces.Invocation(rcloneArgs + ["--drive-root-folder-id=other"], hasRcloneEnvironment: false) == nil &&
      ExternalRclonePlaces.Invocation(rcloneArgs, hasRcloneEnvironment: true) == nil,
      "unsafe namespace override was accepted")
for override in [["--dropbox-root-namespace", "123"], ["--onedrive-drive-id=other"], ["--drive-team-drive=other"],
                 ["--config", config.path], ["--config=" + config.path]] {
    check(ExternalRclonePlaces.Invocation(rcloneArgs + override, hasRcloneEnvironment: false) == nil,
          "provider or config override was accepted: " + override[0])
}
try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: config.path)
check(metadata?.provider() == nil, "non-private config was read for provider detection")
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
let configLink = fixture.appendingPathComponent("linked.conf")
try fm.createSymbolicLink(at: configLink, withDestinationURL: config)
let linked = ExternalRclonePlaces.Invocation(Array(rcloneArgs.prefix(5)) + [configLink.path], hasRcloneEnvironment: false)
check(linked?.provider() == nil, "configuration symlink was followed")
let hardLink = fixture.appendingPathComponent("hardlinked.conf")
try fm.linkItem(at: config, to: hardLink)
check(metadata?.provider() == nil, "shared inode was read for provider detection")
try fm.removeItem(at: hardLink)
let pipe = fixture.appendingPathComponent("pipe.conf")
check(mkfifo(pipe.path, 0o600) == 0, "could not create owned FIFO")
let fifo = ExternalRclonePlaces.Invocation(Array(rcloneArgs.prefix(5)) + [pipe.path], hasRcloneEnvironment: false)
check(fifo?.provider() == nil && metadata?.provider() == "drive", "special file was accepted or legitimate private config was refused")
let portableBin = fixture.appendingPathComponent("bin", isDirectory: true)
let xdg = fixture.appendingPathComponent("xdg", isDirectory: true)
let home = fixture.appendingPathComponent("home", isDirectory: true)
let portableConfig = portableBin.appendingPathComponent("rclone.conf")
let standardConfig = home.appendingPathComponent(".config/rclone/rclone.conf")
let xdgConfig = xdg.appendingPathComponent("rclone/rclone.conf")
let legacyConfig = home.appendingPathComponent(".rclone.conf")
for file in [portableConfig, standardConfig, xdgConfig] {
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
}
func writeConfig(_ file: URL, type: String) throws {
    try Data("[qa]\ntype = \(type)\n".utf8).write(to: file)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}
let defaults = ExternalRclonePlaces.Invocation(Array(rcloneArgs.prefix(4)), hasRcloneEnvironment: false,
    executable: portableBin.appendingPathComponent("rclone").path, home: home.path, xdgConfigHome: xdg.path)
try writeConfig(legacyConfig, type: "drive")
check(defaults?.provider() == "drive", "legacy configuration was not found")
try writeConfig(standardConfig, type: "dropbox")
check(defaults?.provider() == "dropbox", "standard configuration was not found")
try writeConfig(xdgConfig, type: "onedrive")
check(defaults?.provider() == "onedrive", "XDG configuration did not override the standard file")
try writeConfig(portableConfig, type: "iclouddrive")
check(defaults?.provider() == "iclouddrive", "portable configuration did not override XDG")
try fm.removeItem(at: portableConfig)
try fm.createSymbolicLink(at: portableConfig, withDestinationURL: config)
check(defaults?.provider() == nil, "an unsafe higher-priority file must prevent fallback to a different account")
print("PASS rclone default configuration order and refusal of unsafe higher-priority metadata")
do {
    let standard = fixture.appendingPathComponent("Volumes", isDirectory: true)
    let outside = fixture.appendingPathComponent("Other", isDirectory: true)
    let owned = outside.appendingPathComponent("OwnedDrive").standardizedFileURL.path
    let unknown = outside.appendingPathComponent("UnknownDrive").standardizedFileURL.path
    let otherUser = outside.appendingPathComponent("OtherUser").standardizedFileURL.path
    let ordinary = standard.appendingPathComponent("OrdinaryDrive").standardizedFileURL.path
    func mount(_ path: String, owner: uid_t) -> statfs {
        var result = statfs()
        result.f_owner = owner
        withUnsafeMutableBytes(of: &result.f_mntonname) { bytes in
            for (offset, value) in path.utf8.enumerated() { bytes[offset] = value }
        }
        withUnsafeMutableBytes(of: &result.f_fstypename) { bytes in
            for (offset, value) in "macfuse".utf8.enumerated() { bytes[offset] = value }
        }
        return result
    }
    let kernelMounts = [mount(owned, owner: geteuid()), mount(unknown, owner: geteuid()),
                        mount(otherUser, owner: geteuid() ^ 1), mount(ordinary, owner: geteuid())]
    kernelMounts.withUnsafeBufferPointer { mounts in
        let detected = HostFileSystem.storageLocations(in: standard, mounts: mounts, includeUserCloudMounts: true,
                                                       includeUserMountedDisks: false) { candidates in
            check(candidates == Set([owned, unknown, ordinary].map { Data($0.utf8) }),
                  "other user's external mount reached provider detection")
            return [Data(owned.utf8): "onedrive"]
        }
        check(detected.map { $0.url.path } == [owned, ordinary] && detected.first?.externalProvider == "onedrive",
              "external FUSE place was omitted or an unidentified mount escaped the normal directory")
        let restricted = HostFileSystem.storageLocations(in: standard, mounts: mounts, includeUserCloudMounts: false,
                                                         includeUserMountedDisks: false) { candidates in
            check(candidates == [Data(ordinary.utf8)], "external cloud discovery was not disabled")
            return [:]
        }
        check(restricted.map { $0.url.path } == [ordinary], "standard-directory discovery changed")
    }
    let composed = standard.path + "/Caf\u{00e9}"
    let decomposed = standard.path + "/Cafe\u{0301}"
    let spellingMounts = [mount(composed, owner: geteuid()), mount(decomposed, owner: geteuid())]
    spellingMounts.withUnsafeBufferPointer { mounts in
        let providers = [Data(composed.utf8): "drive", Data(decomposed.utf8): "dropbox"]
        let detected = HostFileSystem.storageLocations(in: standard, mounts: mounts, includeUserCloudMounts: true,
                                                       includeUserMountedDisks: false) { candidates in
            check(candidates == Set(providers.keys), "rclone provider lookup merged byte-distinct mount roots")
            return providers
        }
        let spellings = detected.map { Data($0.url.lastPathComponent.utf8) }
        check(spellings == [Data("Caf\u{00e9}".utf8), Data("Cafe\u{0301}".utf8)] &&
              detected.map(\.externalProvider) == ["drive", "dropbox"],
              "kernel mount discovery merged distinct Unicode mount paths")
    }
    print("PASS external FUSE places require a recognized provider and the current user")
}
if CommandLine.arguments.count == 3, ["--rclone-mount-pair", "--rclone-mount-providers"].contains(CommandLine.arguments[1]) {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
    check(root.deletingLastPathComponent().path == URL(fileURLWithPath: "/private/tmp", isDirectory: true).standardizedFileURL.path &&
          root.lastPathComponent.hasPrefix("OpenCommander-RclonePair-"), "unexpected mount fixture")
    final class Discovery: @unchecked Sendable {
        var locations: [HostFileSystem.StorageLocation] = []
    }
    func discover() -> [HostFileSystem.StorageLocation] {
        let result = Discovery()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            result.locations = HostFileSystem.mountedStorageLocations(in: root, includeUserCloudMounts: true)
            done.signal()
        }
        done.wait()
        return result.locations
    }
    let mounts = discover()
    var providers = [("First", "drive"), ("Second", "dropbox")]
    if CommandLine.arguments[1] == "--rclone-mount-providers" {
        providers += [("Third", "onedrive"), ("Fourth", "iclouddrive")]
    }
    for (name, provider) in providers {
        let expected = root.appendingPathComponent(name).path
        guard let location = mounts.first(where: { $0.url.path == expected }) else { fatalError("missing mount " + name) }
        check(location.externalProvider == provider, "incorrect provider for " + name)
        let contents = try Data(contentsOf: location.url.appendingPathComponent("proof.txt"))
        check(contents == Data(name.utf8), "mount opened the wrong export")
        let menuEntry = location.url.appendingPathComponent("proof.txt")
        let menu = HostFileSystem.cloudMenuSelection(for: [menuEntry], locations: mounts)
        check(menu?.provider == provider && menu?.paths == ["/proof.txt"] &&
              HostFileSystem.isUnaliasedCloudMenuEntry(menuEntry), "mounted cloud path uses the discovered provider")
        let remoteConfig = location.url.appendingPathComponent("rclone.conf")
        let invocation = ExternalRclonePlaces.Invocation(["/usr/local/bin/rclone", "nfsmount", "fixture:", location.url.path,
                                                          "--config", remoteConfig.path], hasRcloneEnvironment: false)
        check(fm.fileExists(atPath: remoteConfig.path) && invocation != nil && invocation?.provider() == nil,
              "configuration on the mounted export was accepted for " + name)
    }
    print("PASS simultaneous rclone mounts retain their own provider and readable export")
    print("PASS configurations on the real mounted exports cannot supply a provider identity")
    if CommandLine.arguments[1] == "--rclone-mount-providers" {
        let config = root.appendingPathComponent("Portable/rclone.conf")
        let original = try Data(contentsOf: config)
        check(original == Data("[fixture]\ntype = iclouddrive\n".utf8), "unexpected fourth mount configuration")
        try Data("[fixture]\ntype = iclouddrive\nservice = photos\n".utf8).write(to: config)
        let refreshed = discover()
        let mountedPhoto = root.appendingPathComponent("Fourth/proof.txt")
        let photoContents = try Data(contentsOf: mountedPhoto)
        try original.write(to: config)
        check(photoContents == Data("Fourth".utf8) &&
              HostFileSystem.cloudMenuSelection(for: [mountedPhoto], locations: refreshed) == nil,
              "external Photos export received iCloud Drive actions or stopped being readable")
        for (name, provider) in providers.dropLast() {
            let path = root.appendingPathComponent(name).path
            check(refreshed.first(where: { $0.url.path == path })?.externalProvider == provider,
                  "changing the iCloud service affected a separate mount")
        }
        print("PASS changing one real mounted export to Photos removes its Drive actions without affecting other mounts")
    }
}
if CommandLine.arguments.count == 2 {
    let remote = URL(fileURLWithPath: CommandLine.arguments[1])
    let mount = remote.deletingLastPathComponent(), root = mount.deletingLastPathComponent()
    check(remote.lastPathComponent == "rclone.conf" && mount.lastPathComponent == "Mount" &&
          root.lastPathComponent.hasPrefix("OpenCommander-NFSMetadata-") &&
          root.deletingLastPathComponent().path == "/private/tmp", "unexpected NFS metadata fixture")
    let candidate = ExternalRclonePlaces.Invocation(Array(rcloneArgs.prefix(5)) + [remote.path], hasRcloneEnvironment: false)
    var volume = statfs()
    check(statfs(mount.path, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) == 0,
          "fixture is not on a nonlocal volume")
    check(candidate != nil && candidate?.provider() == nil, "provider detection accepted configuration from a mounted export")
    print("PASS external rclone metadata rejects configuration on a real loopback NFS mount")
}
print("PASS external rclone display metadata is exact, private and rejects namespace overrides and configuration symlinks")
let resolvedMountPath = mountAlias.resolvingSymlinksInPath().standardizedFileURL.path
let preparedMount = HostFileSystem.StorageLocation(name: "Offline NAS", url: mountAlias, kind: .networkShare,
    resolvedPreferencePath: resolvedMountPath)
try fm.removeItem(at: mountAlias)
try fm.createSymbolicLink(at: mountAlias, withDestinationURL: secondMount)
check(preparedMount.preferencePath == resolvedMountPath, "display re-resolved a changed/offline mount rather than keeping its discovery key")
let nextMount = HostFileSystem.StorageLocation(name: "Next discovery", url: mountAlias, kind: .networkShare,
    resolvedPreferencePath: mountAlias.resolvingSymlinksInPath().standardizedFileURL.path)
check(nextMount.preferencePath != preparedMount.preferencePath, "new discovery failed to update canonical preference key")
try fm.removeItem(at: mountAlias)
check(preparedMount.preferencePath == resolvedMountPath, "offline display lost canonical preference key")
let missingMount = HostFileSystem.StorageLocation(name: "Legacy NAS", url: mountAlias, kind: .networkShare)
check(missingMount.preferencePath == mountAlias.standardizedFileURL.path, "legacy display key requires mount access")
print("PASS location display keeps immutable discovery identity through alias retarget/offline; fresh discovery updates it; legacy snapshot stays readable")
let google = try directory("Library/CloudStorage/GoogleDrive-test@example.invalid")
let myDrive = try directory("Library/CloudStorage/GoogleDrive-test@example.invalid/Meine Ablage")
let oneDrive = try directory("Library/CloudStorage/OneDrive-Personal")
let sharedOneDrive = try directory("Library/CloudStorage/OneDrive-FreigegebeneBibliotheken–oneDrive")
check(HostFileSystem.cloudClientName(for: oneDrive) == "OneDrive", "OneDrive provider recovery action")
check(HostFileSystem.cloudClientName(for: google) == "Google Drive", "Google provider recovery action")
let unavailableNAS = URL(fileURLWithPath: "/Volumes/Offline NAS/OneDrive-Personal/../Unreachable", isDirectory: true)
check(HostFileSystem.cloudClientName(for: unavailableNAS) == nil,
      "A removed provider path component must not add recovery actions to a NAS folder")
let unavailableCloud = URL(fileURLWithPath: "/Volumes/Offline NAS/../GoogleDrive-account/./My Drive", isDirectory: true)
check(HostFileSystem.cloudClientName(for: unavailableCloud) == "Google Drive",
      "An offline provider path retains its recovery action after lexical normalization")
print("PASS provider recovery labels use normalized path components")
check(!HostFileSystem.usesRemoteDirectoryListing(fixture, resolvedPath: nil, home: fixture),
      "Local folders keep a listing worker when remote I/O is waiting")
check(HostFileSystem.usesRemoteDirectoryListing(google, resolvedPath: nil, home: fixture),
      "Mounted File Provider folders use the remote listing workers")
check(HostFileSystem.usesRemoteDirectoryListing(fixture, resolvedPath: oneDrive.path, home: fixture),
      "A known resolved path selects the remote workers even for a local alias")
print("PASS directory listing routes local folders, cloud roots and known aliases separately")
let settingsSuite = "OpenCommander-Locations-Test-" + UUID().uuidString
let isolatedDefaults = UserDefaults(suiteName: settingsSuite)!
defer { isolatedDefaults.removePersistentDomain(forName: settingsSuite) }
let preference = DesktopLocationPreference(path: oneDrive.path, name: "My renamed drive", enabled: false, custom: true)
DesktopLocationPreferences.save([preference], to: isolatedDefaults)
let restoredPreferences = DesktopLocationPreferences.load(from: isolatedDefaults)
check(restoredPreferences.count == 1 && restoredPreferences[0].name == "My renamed drive" && !restoredPreferences[0].enabled,
      "Location names, visibility and custom shortcuts persist")
let coordinatedName = try HostFileSystem.coordinatedRead(at: oneDrive) { $0.lastPathComponent }
check(coordinatedName == oneDrive.lastPathComponent, "Coordinated archive input uses the granted URL")
print("PASS persisted location configuration and coordinated provider input")
let barA = DesktopLocationPreference(path: "/synthetic/A", name: "Renamed A", enabled: true, custom: true, bookmark: Data([1,2,3]), visibilityConfigured: true)
let barB = DesktopLocationPreference(path: "/synthetic/B", name: "B", enabled: true, custom: false)
let hiddenBar = DesktopLocationPreference(path: "/synthetic/hidden", name: "Hidden", enabled: false, custom: true)
let discoveredBar = DesktopLocationPreference(path: "/synthetic/new-drive", name: "New drive", enabled: true, custom: false)
let movedBar = DesktopLocationPreferences.reordered([barA, hiddenBar, barB], visible: [barA, barB, discoveredBar], source: barB.path, target: barA.path, before: true)!
check(movedBar.map(\.path) == [barB.path, barA.path, hiddenBar.path, discoveredBar.path], "visible reorder preserves hidden and newly discovered entries")
check(movedBar[1].name == barA.name && movedBar[1].bookmark == barA.bookmark && movedBar[1].custom && movedBar[1].visibilityConfigured == true && !movedBar[2].enabled, "reorder lost bookmark/name/visibility metadata")
let movedBack = DesktopLocationPreferences.reordered(movedBar, visible: [barB, barA, discoveredBar], source: barB.path, target: barA.path, before: false)!
check(movedBack.map(\.path) == [barA.path, barB.path, hiddenBar.path, discoveredBar.path], "right reorder failed")
check(DesktopLocationPreferences.reordered(movedBar, visible: [barB, barA], source: "/not-a-location", target: barA.path, before: true) == nil, "file/foreign source became a location")
check(DesktopLocationPreferences.reordered(movedBar, visible: [barA, barA], source: barB.path, target: barA.path, before: true) == nil, "ambiguous location reorder accepted")
check(DesktopLocationPreferences.reordered(movedBar, visible: [barB, barA], source: barA.path, target: barA.path, before: true) == nil, "self reorder mutates preferences")
DesktopLocationPreferences.save(movedBar, to: isolatedDefaults)
check(DesktopLocationPreferences.load(from: isolatedDefaults).map(\.path) == movedBar.map(\.path), "bar order lost after reopening preferences")
print("PASS location-bar reorder: left/right, hidden and discovered entries, bookmark/name retention, foreign/duplicate/self refusal and restart persistence")
check(HostFileSystem.isDisabledProvider(NSError(domain: "NSFileProviderErrorDomain", code: -2011)), "Disabled OneDrive domain is diagnosed")
check(!HostFileSystem.isDisabledProvider(NSError(domain: "NSFileProviderErrorDomain", code: -2012)), "Transient error is not falsely reported as disabled")
do {
    _ = try HostFileSystem.coordinatedRead(at: oneDrive) { _ -> String in throw CocoaError(.fileReadNoPermission) }
    fatalError("FAIL: provider errors must propagate")
} catch { check((error as NSError).code == CocoaError.fileReadNoPermission.rawValue, "coordinated error retained") }
_ = try directory("Library/CloudStorage/OneDrive-Company")
_ = try directory("Library/CloudStorage/Dropbox-Personal")
_ = try directory("Library/CloudStorage/AnotherProvider-Account")
_ = try directory("Library/Mobile Documents/com~apple~CloudDocs")
_ = try directory("OneDrive - Legacy Company")
let archived = try directory("Library/CloudStorage/GoogleDrive-test@example.invalid (old)")
_ = try directory("Library/CloudStorage/GoogleDrive-test@example.invalid (09.09.26 08:32)")
try Data().write(to: archived.appendingPathComponent(".drive_fs_ignore_preserved_domain"))
try fm.createSymbolicLink(at: fixture.appendingPathComponent("OneDrive"), withDestinationURL: oneDrive)
try fm.createSymbolicLink(at: fixture.appendingPathComponent("Google Drive"), withDestinationURL: google)
try fm.createSymbolicLink(at: fixture.appendingPathComponent("Library/CloudStorage/BrokenProvider"),
    withDestinationURL: fixture.appendingPathComponent("missing"))
try Data().write(to: fixture.appendingPathComponent("Library/CloudStorage/not-a-folder"))

let locations = HostFileSystem.cloudStorageLocations(in: fixture)
check(locations.count == 10, "all providers, multiple accounts, legacy and iCloud discovered")
check(locations.filter { $0.url == oneDrive.standardizedFileURL }.count == 1, "OneDrive link deduplicated")
check(locations.filter { $0.name.hasPrefix("Google Drive —") }.count == 3, "Google account plus archives")
check(locations.last?.isLocalArchive == true, "preserved domain distinguished and sorted last")
check(locations.filter { $0.isLocalArchive }.count == 2, "marked and dated preserved domains are archived")
check(locations.filter { $0.isLocalArchive }.allSatisfy { !$0.visibleByDefault }, "archives hidden by default")
check(locations.filter { !$0.isLocalArchive }.allSatisfy { $0.visibleByDefault }, "healthy provider folders visible")
check(locations.first { $0.url == google.standardizedFileURL }?.syncManagementApplication == "Google Drive",
      "live Google Drive routes to the sync client")
check(locations.first { $0.url == oneDrive.standardizedFileURL }?.syncManagementApplication == "OneDrive",
      "live OneDrive routes to the sync client")
check(locations.first { $0.syncProvider == "iclouddrive" }?.syncManagementApplication == "iCloud Drive",
      "iCloud Drive routes to system settings")
check(locations.filter { $0.isLocalArchive || $0.syncProvider == nil }.allSatisfy { $0.syncManagementApplication == nil },
      "local archives and unclassified folders do not offer sync management")
do {
    let isRemovable = { HostFileSystem.isRemovableGoogleDriveArchive($0, in: fixture) }
    let datedCopy = fixture.appendingPathComponent("Library/CloudStorage/GoogleDrive-test@example.invalid (09.09.26 08:32)")
    check(isRemovable(archived), "marked Google Drive archive is eligible for Trash")
    check(!isRemovable(google) && !isRemovable(datedCopy), "live Google Drive and date-only copy are protected")
    let link = fixture.appendingPathComponent("Library/CloudStorage/GoogleDrive-ArchiveLink")
    try fm.createSymbolicLink(at: link, withDestinationURL: archived)
    defer { try? fm.removeItem(at: link) }
    check(!isRemovable(link), "a symlink to a marked archive is protected")
    let markerLink = datedCopy.appendingPathComponent(".drive_fs_ignore_preserved_domain")
    try fm.createSymbolicLink(at: markerLink, withDestinationURL: archived.appendingPathComponent(markerLink.lastPathComponent))
    defer { try? fm.removeItem(at: markerLink) }
    check(!isRemovable(datedCopy), "a symlink marker is not accepted as archive proof")
    let outside = try directory("GoogleDrive-outside-cloud-storage")
    try Data().write(to: outside.appendingPathComponent(markerLink.lastPathComponent))
    defer { try? fm.removeItem(at: outside) }
    check(!isRemovable(outside), "folder with a marker outside CloudStorage is protected")
}
print("PASS local cloud removal routing: marked Google archives only; live providers use sync management")
let iCloud = try directory("Library/Mobile Documents/com~apple~CloudDocs")
let cloudNested = try directory("Library/Mobile Documents/com~apple~CloudDocs/Prüfung")
let cloudFile = cloudNested.appendingPathComponent("Grüezi 日本語.txt")
try Data("own cloud menu test".utf8).write(to: cloudFile)
let currentCloud = HostFileSystem.cloudMenuSelection(for: [cloudFile, cloudNested], locations: locations)
check(currentCloud?.provider == "iclouddrive" && currentCloud?.paths == ["/Prüfung/Grüezi 日本語.txt", "/Prüfung"],
      "provider-relative paths preserve Unicode and selection order")
check(HostFileSystem.cloudMenuSelection(for: [iCloud], locations: locations)?.paths == ["/"], "cloud root path")
check(HostFileSystem.cloudMenuSelection(for: [cloudFile, myDrive], locations: locations) == nil,
      "selection across providers has no common menu")
check(HostFileSystem.cloudMenuSelection(for: [oneDrive, sharedOneDrive], locations: locations) == nil,
      "separate accounts of the same provider cannot share a path menu")
check(HostFileSystem.cloudMenuSelection(for: [archived], locations: locations) == nil &&
      HostFileSystem.cloudMenuSelection(for: [fixture.appendingPathComponent("Library/CloudStorage/AnotherProvider-Account")],
                                         locations: locations) == nil,
      "local cloud archives and unrecognized providers cannot claim online paths")
let cloudRootSibling = URL(fileURLWithPath: iCloud.path + "-unrelated/example.txt")
check(HostFileSystem.cloudMenuSelection(for: [cloudRootSibling], locations: locations) == nil,
      "provider-root matching uses complete path components")
let nestedMount = HostFileSystem.StorageLocation(name: "Other volume", url: cloudNested, kind: .networkShare)
check(HostFileSystem.cloudMenuSelection(for: [cloudFile], locations: locations + [nestedMount]) == nil,
      "a nested unclassified mount does not inherit the parent's provider")
let composedRoot = URL.nativeFileURL("/Volumes/Cloud Caf\u{00e9}", isDirectory: true)
let decomposedRoot = URL.nativeFileURL("/Volumes/Cloud Cafe\u{0301}", isDirectory: true)
let composedChild = composedRoot.appendingNativePath("Gr\u{00fc}sse.txt")
let decomposedChild = decomposedRoot.appendingNativePath("Gru\u{0308}sse.txt")
let spellingLocations: [HostFileSystem.StorageLocation] = [
    .init(name: "Drive A", url: composedRoot, kind: .networkShare, externalProvider: "drive"),
    .init(name: "Drive B", url: decomposedRoot, kind: .networkShare, externalProvider: "dropbox")
]
let exactMenu = HostFileSystem.cloudMenuSelection(for: [composedChild], locations: spellingLocations.reversed())
check(exactMenu?.provider == "drive" && exactMenu?.paths.first?.utf8.elementsEqual("/Gr\u{00fc}sse.txt".utf8) == true,
      "online path copy preserves the selected native spelling and provider across equivalent Unicode roots")
check(HostFileSystem.cloudMenuSelection(for: [composedChild, decomposedChild], locations: spellingLocations) == nil,
      "a selection across byte-distinct mount roots cannot share one provider menu")
check(HostFileSystem.cloudMenuSelection(for: [decomposedChild], locations: [spellingLocations[0]]) == nil,
      "an equivalent Unicode spelling cannot claim ownership by another mount root")
let nativeCloudFile = cloudNested.appendingNativePath("B\u{00e4}r.txt")
let nativeFile = open(nativeCloudFile.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
check(nativeFile >= 0, "could not create the exact Unicode filesystem fixture")
close(nativeFile)
let nativePath = HostFileSystem.cloudMenuSelection(for: [nativeCloudFile], locations: locations)?.paths.first
check(HostFileSystem.isUnaliasedCloudMenuEntry(nativeCloudFile) &&
      nativePath?.split(separator: "/").last?.utf8.elementsEqual("B\u{00e4}r.txt".utf8) == true,
      "an existing unaliased file retains its exact name in the provider path")
print("PASS mounted online paths preserve native Unicode bytes and distinguish equivalent root spellings")
let link = iCloud.appendingPathComponent("Test directory shortcut")
try fm.createSymbolicLink(at: link, withDestinationURL: cloudNested)
check(HostFileSystem.isUnaliasedCloudMenuEntry(cloudFile) &&
      !HostFileSystem.isUnaliasedCloudMenuEntry(link) &&
      !HostFileSystem.isUnaliasedCloudMenuEntry(link.appendingPathComponent(cloudFile.lastPathComponent)),
      "cloud path copy refuses links and paths through symlinked folders")
print("PASS cloud context paths on known sync roots, preserving Unicode and rejecting foreign, archived or aliased entries")
HostFileSystem.noteProviderAccess(oneDrive, error: NSError(domain: "NSFileProviderErrorDomain", code: -2011), home: fixture, defaults: isolatedDefaults)
check(HostFileSystem.cloudStorageLocations(in: fixture, providerDefaults: isolatedDefaults).first { $0.url.standardizedFileURL.path == oneDrive.resolvingSymlinksInPath().standardizedFileURL.path }?.isDisabled == true,
    "Known disabled account is hidden without enumerating its contents during discovery")
check(HostFileSystem.cloudMenuSelection(for: [oneDrive],
      locations: HostFileSystem.cloudStorageLocations(in: fixture, providerDefaults: isolatedDefaults)) == nil,
      "disabled account has no online path")
HostFileSystem.noteProviderAccess(oneDrive, error: NSError(domain: "NSFileProviderErrorDomain", code: -2012), home: fixture, defaults: isolatedDefaults)
check(HostFileSystem.cloudStorageLocations(in: fixture, providerDefaults: isolatedDefaults).first { $0.url.standardizedFileURL.path == oneDrive.resolvingSymlinksInPath().standardizedFileURL.path }?.isDisabled == true,
    "Transient errors do not overwrite the known disabled state")
HostFileSystem.noteProviderAccess(oneDrive, error: nil, home: fixture, defaults: isolatedDefaults)
check(HostFileSystem.cloudStorageLocations(in: fixture, providerDefaults: isolatedDefaults).first { $0.url.standardizedFileURL.path == oneDrive.resolvingSymlinksInPath().standardizedFileURL.path }?.isDisabled == false,
    "Successful provider access makes its location available again")
print("PASS provider discovery avoids coordinated content enumeration and preserves bounded disabled-account state")
let disabledLocation = HostFileSystem.StorageLocation(name: "OneDrive", url: oneDrive,
    kind: .cloudStorage, isDisabled: true)
check(!disabledLocation.visibleByDefault, "disabled provider hidden by default")
check(locations.first { $0.url == sharedOneDrive.resolvingSymlinksInPath().standardizedFileURL }?.name == L10n.get("onedrive_shared_local"),
      "shared library has a meaningful local label")
let onlinePreference = DesktopLocationPreference(path: DesktopLocationPreferences.oneDriveOnlinePath,
    name: "Meine Online-Dateien", enabled: false, custom: false)
DesktopLocationPreferences.save([onlinePreference], to: isolatedDefaults)
check(DesktopLocationPreferences.load(from: isolatedDefaults).first?.name == "Meine Online-Dateien",
      "online location name persists")
check(DesktopLocationPreferences.load(from: isolatedDefaults).first?.enabled == false,
      "online location visibility persists")
var explicitPreference = onlinePreference
explicitPreference.visibilityConfigured = true
DesktopLocationPreferences.save([explicitPreference], to: isolatedDefaults)
check(DesktopLocationPreferences.load(from: isolatedDefaults).first?.visibilityConfigured == true,
      "explicit visibility choice persists")
print("PASS discovery: Google Drive, OneDrive multi-account, iCloud, third-party, legacy, links and archives")
let customDropbox = try directory("Custom Sync/Dropbox")
_ = try directory(".dropbox")
let accountInfo = try JSONSerialization.data(withJSONObject: ["personal": ["path": customDropbox.path]])
try accountInfo.write(to: fixture.appendingPathComponent(".dropbox/info.json"))
check(HostFileSystem.cloudStorageLocations(in: fixture).contains { $0.url == customDropbox.standardizedFileURL },
      "custom Dropbox sync path discovered")
print("PASS Dropbox moved sync folder")

check(HostFileSystem.isCloudStorage(myDrive, home: fixture), "Google child recognized")
check(HostFileSystem.isCloudStorage(fixture.appendingPathComponent("OneDrive/child"), home: fixture), "linked child recognized")
check(HostFileSystem.isCloudStorage(fixture.appendingPathComponent("OneDrive - Legacy Company/child"), home: fixture), "legacy recognized")
check(!HostFileSystem.isCloudStorage(fixture.appendingPathComponent("Library/CloudStorageOther"), home: fixture), "path boundary respected")
check(!HostFileSystem.isCloudStorage(fixture.appendingPathComponent("Documents"), home: fixture), "local not mistaken for cloud")
print("PASS cloud path classification and component boundaries")

let googleTrashItem = myDrive.appendingPathComponent("Grüße.txt")
let trashCandidate = { HostFileSystem.syncedCloudTrashTarget($0, home: fixture) }
check(trashCandidate(googleTrashItem)?.provider == "drive", "live Google Drive item can use its provider trash")
check(trashCandidate(fixture.appendingPathComponent("Google Drive/Meine Ablage/Grüße.txt"))?.url.path == googleTrashItem.path,
      "Google Drive alias resolves to the same provider item")
check(trashCandidate(google) == nil && trashCandidate(myDrive) == nil, "Google Drive account and top-level folders are protected")
check(trashCandidate(archived.appendingPathComponent("Meine Ablage/file")) == nil, "preserved domains do not use the provider trash")
check(trashCandidate(fixture.appendingPathComponent("Library/CloudStorage/GoogleDrive-test@example.invalid (09.09.26 08:32)/Meine Ablage/file")) == nil,
      "date-stamped copies do not use the provider trash")
let microsoftItem = oneDrive.appendingPathComponent("report.txt")
check(trashCandidate(microsoftItem)?.provider == "onedrive" &&
      trashCandidate(microsoftItem)?.domainRoot.path == oneDrive.resolvingSymlinksInPath().path,
      "OneDrive files use the same verified account root")
check(trashCandidate(sharedOneDrive.appendingPathComponent("Shared Library")) == nil &&
      trashCandidate(sharedOneDrive.appendingPathComponent("Shared Library/report.txt"))?.provider == "onedrive",
      "shared library roots are protected but their contents use OneDrive trash")
check(trashCandidate(fixture.appendingPathComponent("Library/CloudStorage/Dropbox-Personal/report.txt"))?.provider == "dropbox",
      "synced Dropbox item can use its provider trash")
let iCloudRoot = fixture.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
check(trashCandidate(iCloudRoot.appendingPathComponent("report.txt"))?.provider == "iclouddrive",
      "synced iCloud Drive item can use its provider trash")
check(trashCandidate(iCloudRoot.appendingPathComponent("Desktop", isDirectory: true)) == nil &&
      trashCandidate(iCloudRoot.appendingPathComponent("Documents", isDirectory: true)) == nil,
      "iCloud Drive protects macOS-managed top-level folders")
check(trashCandidate(oneDrive) == nil && trashCandidate(iCloudRoot) == nil &&
      trashCandidate(fixture.appendingPathComponent("Library/CloudStorage/pCloud/report.txt")) == nil,
      "account roots and unknown sync providers cannot use this path")
check(trashCandidate(fixture.appendingPathComponent("Library/CloudStorageOther/GoogleDrive-lookalike/Meine Ablage/file")) == nil,
      "similar local paths cannot use the provider trash")
print("PASS sync trash routing for Google Drive, OneDrive, Dropbox and iCloud protects provider roots and archives")

try Data("fixture, not user content".utf8).write(to: myDrive.appendingPathComponent("Grüße.txt"))
try Data().write(to: myDrive.appendingPathComponent(".hidden"))
let child = myDrive.appendingPathComponent("Ordner")
try fm.createDirectory(at: child, withIntermediateDirectories: false)
let visible = try HostFileSystem.directoryContents(at: myDrive, showHidden: false)
check(visible.count == 2, "visible entries")
check(HostFileSystem.isDirectory(child), "metadata recognizes directory")
check(!HostFileSystem.isDirectory(myDrive.appendingPathComponent("Grüße.txt")), "file is not directory")
let all = try HostFileSystem.directoryContents(at: myDrive, showHidden: true)
check(all.count == 3, "show hidden honored")
let empty = try HostFileSystem.directoryContents(at: child, showHidden: false)
check(empty.isEmpty, "empty directory succeeds")
do {
    _ = try HostFileSystem.directoryContents(at: fixture.appendingPathComponent("missing"), showHidden: false)
    fatalError("FAIL: missing folder was reported as empty")
} catch { print("PASS missing-directory error remains distinguishable from empty") }
print("PASS Unicode listing, metadata, hidden files and empty directory")

let directoryAlias = fixture.appendingPathComponent("Alias-Grüsse", isDirectory: true)
try fm.createSymbolicLink(at: directoryAlias, withDestinationURL: myDrive)
let aliasEntries = try HostFileSystem.directoryContents(at: directoryAlias, showHidden: false)
check(Set(aliasEntries.map(\.lastPathComponent)) == Set(visible.map(\.lastPathComponent)), "alias has the same visible children")
check(aliasEntries.allSatisfy { $0.deletingLastPathComponent().path == directoryAlias.path }, "children keep the alias as their parent")
let aliasAll = try HostFileSystem.directoryContents(at: directoryAlias, showHidden: true)
check(aliasAll.contains { $0.lastPathComponent == ".hidden" }, "alias honors the hidden filter")
let invalidAlias = fixture.appendingPathComponent("Missing-Alias", isDirectory: true)
try fm.createSymbolicLink(at: invalidAlias, withDestinationURL: fixture.appendingPathComponent("Not-Created"))
do {
    _ = try HostFileSystem.directoryContents(at: invalidAlias, showHidden: false)
    fatalError("FAIL: dangling alias was reported as an empty directory")
} catch {}
print("PASS terminal directory symlink lists exact children, keeps navigation spelling and reports dangling target")

// A coordinated write to a synthetic local folder verifies presenter delivery.
let notification = DispatchSemaphore(value: 0)
let observer = CloudDirectoryObserver(url: myDrive) { notification.signal() }
var coordinationError: NSError?
NSFileCoordinator().coordinate(writingItemAt: myDrive, options: [], error: &coordinationError) { coordinatedURL in
    try! Data("observer fixture".utf8).write(to: coordinatedURL.appendingPathComponent("observer.txt"))
}
check(coordinationError == nil, "coordinated fixture access")
var notificationResult = notification.wait(timeout: .now())
let deadline = Date().addingTimeInterval(5)
while notificationResult != .success && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    notificationResult = notification.wait(timeout: .now())
}
observer.stop()
check(notificationResult == .success, "presenter receives directory change")
print("PASS directory change observer and explicit deregistration")

// Opt-in, READ-ONLY metadata inspection of this Mac; never read file contents,
// recursively scan, create or delete anything in a real cloud folder.
if CommandLine.arguments.contains("--live-read-only") {
    for location in HostFileSystem.cloudStorageLocations(in: HostFileSystem.homeDirectory) {
        let children = try HostFileSystem.directoryContents(at: location.url, showHidden: false)
        let provider = location.name.hasPrefix("Google Drive") ? "Google Drive" : location.name
        print("LIVE \(provider) archive=\(location.isLocalArchive) entries=\(children.count)")
        if provider == "Google Drive", !location.isLocalArchive {
            for child in children where HostFileSystem.isDirectory(child) {
                let nested = try HostFileSystem.directoryContents(at: child, showHidden: false)
                print("LIVE Google Drive top-level directory entries=\(nested.count)")
            }
        }
    }
}

#if os(macOS)
// Network bookmark resolution is independent of the UI/main queue and stale
// completions must release their own scope rather than revive removed places.
final class BookmarkEvents {
    private let lock = NSLock()
    private var events: [String] = []
    func add(_ value: String) { lock.lock(); events.append(value); lock.unlock() }
    func count(_ value: String) -> Int { lock.lock(); defer { lock.unlock() }; return events.filter { $0 == value }.count }
}
func pumpBookmarks(_ reason: String, until predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !predicate() && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    check(predicate(), reason)
}
do {
    let events = BookmarkEvents(), blocked = DispatchSemaphore(value: 0)
    let slowURL = fixture.appendingPathComponent("Slow"), fastURL = fixture.appendingPathComponent("Fast")
    let replacedURL = fixture.appendingPathComponent("Replaced")
    let slow = DesktopLocationPreference(path: slowURL.path, name: "Slow", enabled: true, custom: true, bookmark: Data([1]))
    let fast = DesktopLocationPreference(path: fastURL.path, name: "Fast", enabled: true, custom: true, bookmark: Data([2]))
    var replacement = slow; replacement.bookmark = Data([3])
    let cache = DesktopLocationBookmarkCache(resolve: { data in
        check(!Thread.isMainThread, "Bookmark resolver ran on main thread")
        events.add("resolve-\(data[0])")
        if data == Data([1]) { blocked.wait(); return slowURL }
        return data == Data([2]) ? fastURL : replacedURL
    }, start: { url in events.add("start-" + url.lastPathComponent); return true },
       stop: { url in events.add("stop-" + url.lastPathComponent) })
    var callbacks = 0
    cache.prepare([slow, fast]) { _, _ in callbacks += 1 }
    check(cache.isPreparing(slow) && cache.isPreparing(fast), "Initial pending state absent")
    pumpBookmarks("Unrelated bookmark stalled behind blocked resolver") { cache.url(for: fast) == fastURL }
    check(cache.isPreparing(slow) && callbacks == 1, "Blocked bookmark incorrectly became ready")
    cache.prepare([replacement, fast]) { _, _ in callbacks += 1 }
    pumpBookmarks("Changed bookmark never resolved") { cache.url(for: replacement) == replacedURL }
    check(cache.url(for: slow) == nil, "Old bookmark acquired replacement authority")
    blocked.signal()
    pumpBookmarks("Discarded stale completion leaked its granted scope") { events.count("stop-Slow") == 1 }
    check(callbacks == 2 && cache.url(for: replacement) == replacedURL, "Stale completion replaced current bookmark or rerendered")
    cache.prepare([replacement, fast]) { _, _ in callbacks += 1 }
    check(events.count("resolve-2") == 1 && events.count("resolve-3") == 1, "Drawing repeatedly resolves ready bookmarks")
    cache.prepare([]) { _, _ in callbacks += 1 }
    check(events.count("stop-Fast") == 1 && events.count("stop-Replaced") == 1, "Removed bookmarks retain scope")
    print("PASS bookmark background resolution, independent readiness, changed-binding/stale-result refusal, no redraw probes and balanced scope release")
}
do {
    let folder = try directory("BookmarkTarget")
    let data = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    let entry = DesktopLocationPreference(path: folder.path, name: "Actual bookmark", enabled: true, custom: true, bookmark: data)
    let cache = DesktopLocationBookmarkCache()
    cache.prepare([entry]) { _, _ in }
    pumpBookmarks("Real local bookmark failed background resolution") { cache.url(for: entry) != nil }
    check(cache.url(for: entry)?.standardizedFileURL == folder.standardizedFileURL, "Actual bookmark changed target")
    let events = BookmarkEvents()
    let bad = DesktopLocationPreference(path: folder.path, name: "Invalid", enabled: true, custom: true, bookmark: Data([255]))
    let failed = DesktopLocationBookmarkCache(resolve: { _ in events.add("attempt"); throw CocoaError(.fileReadCorruptFile) })
    failed.prepare([bad]) { _, _ in }
    pumpBookmarks("Failed bookmark remains preparing") { !failed.isPreparing(bad) }
    failed.prepare([bad]) { _, _ in }
    check(events.count("attempt") == 1 && failed.url(for: bad) == nil, "Failure acquired authority or retried during rendering")
    failed.retryFailures(); failed.prepare([bad]) { _, _ in }
    pumpBookmarks("Explicit failure retry never finished") { !failed.isPreparing(bad) }
    check(events.count("attempt") == 2, "Explicit reload did not retry failure")
    print("PASS actual Foundation bookmark resolves exact local directory; corrupt bookmarks have no cached authority and retry only on reload")
}
#endif

#if os(macOS)
do {
    let slowGate = DispatchSemaphore(value: 0), events = BookmarkEvents()
    let slow = fixture.appendingPathComponent("OpenSlow"), fast = fixture.appendingPathComponent("OpenFast")
    let other = fixture.appendingPathComponent("OpenOther")
    let metadata = DesktopLocationOpenMetadata(treePath: fast.path, volumeName: "Fixture", volumeFormat: "APFS", writable: true)
    let preparation = DesktopLocationPreparation(read: { _ in
        check(!Thread.isMainThread, "Opening location reads metadata on UI thread")
        return metadata
    })
    var results: [String] = []
    preparation.prepare(slot: "left", read: { () -> DesktopTypedPathTarget in
        check(!Thread.isMainThread, "Typed path lookup must run off the UI thread")
        events.add("slowStarted"); slowGate.wait(); events.add("slowExited")
        return .directory(treePath: slow.path)
    }, isCurrent: { true }) { _ in results.append("old-left") }
    pumpBookmarks("Slow preparation never started") { events.count("slowStarted") == 1 }
    preparation.prepare(slot: "left", url: fast, isCurrent: { true }) { _ in results.append("new-left") }
    preparation.prepare(slot: "right", url: other, isCurrent: { true }) { _ in results.append("right") }
    pumpBookmarks("Slow open blocks latest or independent pane") { results.count == 2 }
    check(Set(results) == Set(["new-left", "right"]), "Outdated request navigated a pane")
    slowGate.signal()
    pumpBookmarks("Slow reader never exited") { events.count("slowExited") == 1 }
    // A current request with a changed navigation revision must be discarded
    // after the real background result returns, even without a newer request.
    let revisionGate = DispatchSemaphore(value: 0)
    var revision = UUID(), revisionChecks = 0
    let captured = revision
    let changed = DesktopLocationPreparation(read: { _ in revisionGate.wait(); return metadata })
    changed.prepare(slot: "left", url: fast, isCurrent: { revisionChecks += 1; return revision == captured }) { _ in results.append("changed-revision") }
    revision = UUID(); revisionGate.signal()
    pumpBookmarks("Revision acceptance guard never ran") { revisionChecks == 1 }
    check(Set(results) == Set(["new-left", "right"]) && results.count == 2, "Old result overwrote changed navigation")
    print("PASS location preparation off UI thread, independent panes/latest request and changed-navigation refusal")
}
do {
    let gate = DispatchSemaphore(value: 0), events = BookmarkEvents()
    let preparation = DesktopLocationPreparation()
    var timedOut = false
    var opened: [String] = []
    preparation.prepare(slot: "left", read: {
        gate.wait()
        events.add("readFinished")
        return "stalled"
    }, isCurrent: { true }, timeout: 0.1, onTimeout: {
        timedOut = true
    }) { opened.append($0) }
    pumpBookmarks("A blocked path did not time out") { timedOut }
    preparation.prepare(slot: "left", read: { "local" }, isCurrent: { true }) { opened.append($0) }
    pumpBookmarks("Local navigation failed after a path timeout") { opened == ["local"] }
    gate.signal()
    pumpBookmarks("Stalled metadata reader never finished") { events.count("readFinished") == 1 }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    check(opened == ["local"], "A timed-out lookup replaced the local destination")
    print("PASS blocked path times out, local navigation continues, late metadata is discarded")
}
do {
    let folder = try directory("OpenMetadataTarget")
    let alias = fixture.appendingPathComponent("OpenMetadataAlias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
    guard let direct = DesktopLocationOpenMetadata.read(folder), let viaAlias = DesktopLocationOpenMetadata.read(alias) else { fatalError("Missing real folder metadata") }
    check(direct.treePath == viaAlias.treePath, "Prepared tree identity fails actual directory symlink")
    check(DesktopLocationOpenMetadata.read(fixture.appendingPathComponent("NeverCreated")) == nil, "Missing directory accepted")
    let file = fixture.appendingPathComponent("NotAFolder.txt"); try Data("sentinel".utf8).write(to: file)
    check(DesktopLocationOpenMetadata.read(file) == nil && (try? Data(contentsOf: file)) == Data("sentinel".utf8), "Regular file accepted or altered")
    let destination = folder.appendingPathComponent("Removed.txt", isDirectory: false)
    check(DesktopLocationOpenMetadata.navigationFolder(folder, openContainingFolderIfNeeded: true)?.1.treePath == direct.treePath,
          "Opening a completed folder navigated to its parent")
    for child in [file, destination] {
        let parent = DesktopLocationOpenMetadata.read(child.deletingLastPathComponent())?.treePath
        check(parent != nil &&
              DesktopLocationOpenMetadata.navigationFolder(child, openContainingFolderIfNeeded: true)?.1.treePath == parent,
              "A regular file or removed destination should open its containing folder")
    }
    check(DesktopLocationOpenMetadata.navigationFolder(file, openContainingFolderIfNeeded: false) == nil &&
          DesktopLocationOpenMetadata.navigationFolder(destination.appendingPathComponent("Missing.txt"), openContainingFolderIfNeeded: true) == nil,
          "Normal folder navigation or an unavailable containing folder was accepted")
    func typed(_ url: URL) -> DesktopTypedPathTarget {
        DesktopTypedPathTarget.read(url, supportsArchive: { $0.hasSuffix(".zip") })
    }
    let archive = fixture.appendingPathComponent("OpenMetadataArchive.zip")
    try Data().write(to: archive)
    check(typed(file) == .notFolder && typed(fixture.appendingPathComponent("Missing.zip")) == .missing,
          "Typed missing and unsupported targets stay distinct")
    check(typed(alias) == .directory(treePath: direct.treePath) && typed(archive) == .archive,
          "Typed directory symlink and archive remain navigable")
    print("PASS typed path preserves alias tree identity, archive handling and missing or unsupported diagnoses")
    let savedFolder = DesktopPreparedFolder.saved(visitedPath: alias.path, storedPath: folder.path, bookmark: nil)
    check(savedFolder?.url.path == alias.path && savedFolder?.treePath == direct.treePath,
          "Startup preserves the visited alias spelling and prepared tree identity")
    let missing = fixture.appendingPathComponent("OfflineStartup").path
    let fallback = DesktopPreparedFolder.saved(visitedPath: missing, storedPath: folder.path, bookmark: Data("invalid bookmark".utf8))
    check(fallback?.url.path == folder.path && fallback?.renewedBookmark == nil,
          "Startup can use a valid stored path when the bookmarked volume is unavailable")
    check(DesktopPreparedFolder.saved(visitedPath: missing, storedPath: nil, bookmark: nil) == nil &&
          DesktopPreparedFolder.requested(file, isOpenable: HostFileSystem.isDirectory) == nil,
          "Missing saved paths and requested regular files cannot be treated as directories")
    print("PASS startup folder preparation preserves visited aliases, valid fallbacks and unavailable paths")
    let oldLanguage = L10n.currentLanguage
    let ntfs = DesktopLocationOpenMetadata(treePath: folder.path, volumeName: "Fixture", volumeFormat: "NTFS", writable: false)
    L10n.currentLanguage = "de"; let german = ntfs.status
    L10n.currentLanguage = "en"; let english = ntfs.status
    check(german != english && german.contains("Fixture") && english.contains("Fixture") && english.contains("NTFS"), "Prepared metadata freezes previous language")
    for description in ["openntfs", "OPENNTFS2", "Unknown (openntfs)", "Unbekannt (OpenNTFS2)"] {
        let mounted = DesktopLocationOpenMetadata(treePath: folder.path, volumeName: "Fixture",
                                                  volumeFormat: description, writable: true)
        check(mounted.status == L10n.get("volume_status", "Fixture", "NTFS", L10n.get("volume_read_write")),
              "FSKit NTFS alias leaked into the writable volume status")
    }
    L10n.currentLanguage = oldLanguage
    print("PASS actual directory and symlink preparation, missing/non-directory refusal, unchanged source and dynamic localized NTFS status")
}
#endif

let originalGrant = "/synthetic/Grant-A", resolvedGrant = URL(fileURLWithPath: "/synthetic/Resolved", isDirectory: true)
check(DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/synthetic/Grant-A/Child", isDirectory: true), originalPath: originalGrant, resolvedURL: resolvedGrant), "Original grant child not eligible for refresh")
check(DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/synthetic/Resolved/Child", isDirectory: true), originalPath: originalGrant, resolvedURL: resolvedGrant), "Resolved grant child not eligible for refresh")
check(!DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/synthetic/Grant-AB/Child", isDirectory: true), originalPath: originalGrant, resolvedURL: resolvedGrant), "Sibling prefix receives refresh")
check(!DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/synthetic/Grant-A/../Elsewhere", isDirectory: true), originalPath: originalGrant, resolvedURL: resolvedGrant), "Escaped child receives refresh")
let cachedMount = URL(fileURLWithPath: "/private/tmp/Synthetic-Unreachable-SMB", isDirectory: true)
check(DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/tmp/Synthetic-Unreachable-SMB/./Child", isDirectory: true),
        originalPath: cachedMount.path, resolvedURL: cachedMount), "Cached mount and Darwin alias do not match")
check(!DesktopLocationPreferences.containsDirectory(URL(fileURLWithPath: "/tmp/Synthetic-Unreachable-SMB-Other", isDirectory: true),
        originalPath: cachedMount.path, resolvedURL: cachedMount), "Neighbour mount was classified as detached")
print("PASS restored-grant refresh covers original/resolved children and refuses sibling prefixes/escaped paths without filesystem probes")

let languageSuite = "OpenCommander-LanguagePreferenceTests-" + UUID().uuidString
let languageDefaults = UserDefaults(suiteName: languageSuite)!
let inheritedLanguagePreference = languageDefaults.stringArray(forKey: "AppleLanguages")
defer { languageDefaults.removePersistentDomain(forName: languageSuite) }
L10n.saveLanguagePreference("de-CH", to: languageDefaults)
check(languageDefaults.string(forKey: "language") == "de-CH" && languageDefaults.stringArray(forKey: "AppleLanguages") == ["de"], "App/native language preference diverges")
L10n.saveLanguagePreference("zh-TW", to: languageDefaults)
check(languageDefaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"], "Native language differs from app's supported Chinese variant")
L10n.saveLanguagePreference("", to: languageDefaults)
check(languageDefaults.string(forKey: "language") == "" && languageDefaults.persistentDomain(forName: languageSuite)?["AppleLanguages"] == nil && languageDefaults.stringArray(forKey: "AppleLanguages") == inheritedLanguagePreference, "System-language selection retains app override")
print("PASS selected language persists native app preference, regional mapping and system-language reset in isolated defaults")

do {
    let key = String(repeating: "a", count: 64)
    let proof = ICloudBackendPathProof(version: 1, namespace: "icloud:" + key, components: ["QA"],
        itemID: "FOLDER::com.apple.CloudDocs::test", parentID: ICloudBackendPathProof.rootID, directory: true, etag: "rev")
    try proof.validate(requestedPath: "QA")
    let parent = try proof.storageRoot(configurationIdentity: key, entry: true)
    let child = try parent.scopes(relative: "New.svg")
    check(child.count == 1 && child.first?.components == ["QA", "New.svg"] &&
          child.first?.namespace == proof.namespace, "iCloud creation must reserve only the new child")
    check((try? parent.scopes(relative: "../outside")) == nil, "iCloud child cannot escape verified directory")
    print("PASS iCloud new child reservation uses verified parent without requiring a child ID")
}
