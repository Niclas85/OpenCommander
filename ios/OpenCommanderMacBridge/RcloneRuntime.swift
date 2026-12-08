#if os(macOS)
import Foundation
import CryptoKit
import Darwin
import Security

/// Bounded native child processes. No shell, inherited rclone credentials,
/// stderr logging, or user-controlled executable path.
final class RcloneProcessRunner {
#if DEBUG
    static let qaHTTPStatusKey = "OpenCommanderQAHTTPStatus"
#endif
    private let argumentHelper: URL?
    init(argumentHelper: URL? = nil) {
        let bundled = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("OpenCommanderCloudArguments")
        self.argumentHelper = argumentHelper ?? bundled.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }
    private let lock = NSLock()
    private var processes: [String: Process] = [:]
    private var cancelled = Set<String>()
    private var shuttingDown = false
    /// Closing the host must also stop pending browser authorization listeners.
    /// Otherwise an orphan can retain the loopback port after the app has quit.
    func shutdown() {
        lock.lock()
        shuttingDown = true
        cancelled.formUnion(processes.keys)
        let active = Array(processes.values)
        lock.unlock()
        for process in active where process.isRunning { process.terminate() }
        let deadline = DispatchTime.now() + 1
        while active.contains(where: { $0.isRunning }) && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        for process in active where process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
    }
    func cancel(_ id: String) {
        lock.lock(); cancelled.insert(id); let process = processes[id]; lock.unlock()
        if process?.isRunning == true { process?.terminate() }
    }
    func check(_ id: String) throws {
        lock.lock(); let stopped = shuttingDown || cancelled.contains(id); lock.unlock()
        if stopped { throw CancellationError() }
    }
    func finish(_ id: String) { lock.lock(); cancelled.remove(id); lock.unlock() }
    func run(_ executable: URL, _ arguments: [String], id: String, timeout: TimeInterval = 60,
             maximumOutput: Int = 32 * 1024 * 1024, input: Data? = nil, environment: [String: String] = [:],
             browser: ((URL) -> Void)? = nil, setupKind: String? = nil, didLaunch: (() -> Void)? = nil) throws -> Data {
        guard timeout.isFinite, timeout > 0, timeout <= 86400,
              (input?.count ?? 0) <= 16384, environment.allSatisfy({ key, value in
            key.hasPrefix("RCLONE_") && key.range(of: #"^[A-Z0-9_]+$"#, options: .regularExpression) != nil && value.utf8.count <= 16384 && !value.contains("\0")
        }) else { throw CloudConnection.failure("cloud_invalid") }
        let process = Process(), pipe = Pipe(), errorPipe = Pipe()
        if Bundle.main.bundleIdentifier == "com.github.niklaus85.OpenCommander", argumentHelper == nil {
            throw CloudConnection.failure("cloud_backend_unavailable")
        }
        let inputPipe = input == nil ? nil : Pipe()
        process.executableURL = executable; process.arguments = arguments
        process.standardOutput = pipe; process.standardError = errorPipe
        if let inputPipe { process.standardInput = inputPipe } else { process.standardInput = FileHandle.nullDevice }
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
        process.environment?.merge(environment) { _, new in new }
        if let argumentHelper {
            let payload = try JSONSerialization.data(withJSONObject: [executable.path, arguments])
            let encoded = payload.base64EncodedString()
            guard encoded.utf8.count <= 512 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            process.executableURL = argumentHelper
            process.arguments = []
            process.environment?["OPENCOMMANDER_CLOUD_ARGV"] = encoded
            if browser != nil { process.environment?["OPENCOMMANDER_CLOUD_AUTHORIZATION"] = "1" }
        }
        lock.lock()
        if shuttingDown || cancelled.contains(id) { lock.unlock(); throw CancellationError() }
        processes[id] = process
        do { try process.run() } catch { processes.removeValue(forKey: id); lock.unlock(); throw error }
        lock.unlock()
        didLaunch?()
        let errorOutput = RuntimeErrorOutput()
        let errorFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            defer { errorFinished.signal() }
            var browserSent = false
            // Foundation's counted read can wait for the buffer to fill or EOF.
            // OAuth writes a short URL and then waits for browser authorization:
            // use a pipe read that returns immediately when any bytes arrive.
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(errorPipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                let chunk = Data(buffer.prefix(count))
                errorOutput.append(chunk)
                if !browserSent, let browser, let url = CloudSetupQuestion.browserURL(errorOutput.data) {
                    browserSent = true; browser(url)
                }
            }
        }
        if let input, let inputPipe {
            do { try inputPipe.fileHandleForWriting.write(contentsOf: input); try inputPipe.fileHandleForWriting.close() }
            catch { if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }; process.waitUntilExit(); throw CloudConnection.failure("cloud_request_failed") }
        }
        defer { lock.lock(); processes.removeValue(forKey: id); lock.unlock() }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        // Calendar changes must not shorten or extend a running request.
        let deadline = DispatchTime.now() + timeout
        let timeoutState = RuntimeFlag()
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard process.isRunning else { return }
            let expired = DispatchTime.now() >= deadline
            if expired || (try? self?.check(id)) == nil {
                if expired { timeoutState.set() }
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        timer.resume(); defer { timer.cancel() }
        var output = Data()
        do {
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard chunk.count <= maximumOutput - output.count else { throw CloudConnection.failure("cloud_limit") }
                output.append(chunk)
            }
        } catch {
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit(); throw error
        }
        process.waitUntilExit(); try check(id)
        _ = errorFinished.wait(timeout: .now() + 1)
        guard !timeoutState.value else {
            if setupKind != nil { throw CloudConnection.failure("cloud_setup_expired") }
            throw CloudProviderErrors.temporary("cloud_timeout")
        }
        guard process.terminationStatus == 0 else {
            if let setupKind {
                let detail = String(decoding: errorOutput.data, as: UTF8.self)
                if let retry = CloudSetupQuestion.retryRejectedICloudCode(
                    kind: setupKind, state: environment["RCLONE_STATE"], detail: detail
                ) {
                    return try JSONEncoder().encode(retry)
                }
                throw CloudSetupQuestion.loginFailure(kind: setupKind, detail: detail)
            }
            let data = errorOutput.data
            let classified = CloudProviderErrors.classify(data)
            let failure = classified.localizedDescription == "cloud_login_incomplete"
                ? CloudConnection.failure("cloud_session_expired")
                : classified
#if DEBUG
            if CommanderRuntimeHooks.isMacUITestHost,
               ProcessInfo.processInfo.arguments.contains("--mac-parity-cloud-error-trace") {
                let detail = String(decoding: data.prefix(16 * 1024), as: UTF8.self)
                if let range = detail.range(of: #"(?i)(?:googleapi: error |http(?:/[0-9.]+)?(?: status)?[ :]+)[45][0-9]{2}\b"#, options: .regularExpression),
                   let status = Int(detail[range].suffix(3)) {
                    var info = failure.userInfo; info[Self.qaHTTPStatusKey] = status
                    throw NSError(domain: failure.domain, code: failure.code, userInfo: info)
                }
            }
#endif
            throw failure
        }
        return output
    }
}

private final class RuntimeErrorOutput {
    private let lock = NSLock()
    private var storage = Data()
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        storage.append(data.prefix(max(0, 16 * 1024 - storage.count)))
    }
}

private final class RuntimeFlag {
    private let lock = NSLock(); private var state = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return state }
    func set() { lock.lock(); state = true; lock.unlock() }
}

/// Downloads only from the official HTTPS host, enforces a disk/response limit,
/// validates the ZIP SHA-256, then atomically installs an app-private executable.
final class RcloneRuntime {
    enum Flavor { case standard, iCloud, iCloudProof }
    static let iCloudExecutableName = CloudConnection.iCloudRuntimeExecutableName
    static let iCloudSigningIdentifier = "com.github.niklaus85.OpenCommander.ICloudRclone"

    static func bundledICloudExecutable(in directory: URL?, required: Bool, verify: (URL) throws -> Void) throws -> URL? {
        let url = directory?.appendingPathComponent(iCloudExecutableName)
        if let url {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_mode & 0o022 == 0,
                      info.st_size > 0, info.st_size <= 128 * 1024 * 1024,
                      FileManager.default.isExecutableFile(atPath: url.path) else {
                    throw CloudConnection.failure("cloud_runtime_unsafe")
                }
                try verify(url)
                return url
            }
            guard errno == ENOENT else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        }
        guard !required else { throw CloudConnection.failure("cloud_backend_unavailable") }
        return nil
    }

    private static func verifyICloudSignature(_ url: URL) throws {
        var host: SecCode?, hostStatic: SecStaticCode?, signingInfo: CFDictionary?
        var helper: SecStaticCode?, requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecCodeCopySelf([], &host) == errSecSuccess, let host,
              SecCodeCopyStaticCode(host, [], &hostStatic) == errSecSuccess, let hostStatic,
              SecCodeCopySigningInformation(hostStatic, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess,
              let team = (signingInfo as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: #"\A[A-Z0-9]{10}\z"#, options: .regularExpression) != nil,
              SecRequirementCreateWithString("anchor apple generic and identifier \"\(iCloudSigningIdentifier)\" and certificate leaf[subject.OU] = \"\(team)\"" as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &helper) == errSecSuccess, let helper,
              SecStaticCodeCheckValidity(helper, flags, requirement) == errSecSuccess else {
            throw CloudConnection.failure("cloud_runtime_unsafe")
        }
    }
    private static let installation = NSLock()
    // Process-local only: invalidate on replacement, writes (including restored
    // mtime), permissions or owner changes. Never cache remote content proofs.
    private struct BinaryIdentity: Equatable {
        let device: dev_t, inode: ino_t, size: off_t
        let mode: mode_t, owner: uid_t, group: gid_t
        let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; size = value.st_size
            mode = value.st_mode; owner = value.st_uid; group = value.st_gid
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
        }
    }
    // Access is serialized by installation, including across bridge requests.
    private static var verifiedBinaries: [String: (BinaryIdentity, String)] = [:]
#if CLOUD_RUNTIME_TESTS
    private(set) var binaryVerificationCount = 0
    var fetchFixture: ((URL, URL) throws -> Void)?
#endif
    private func binaryIdentity(_ url: URL) throws -> BinaryIdentity {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_uid == geteuid(), value.st_mode & 0o022 == 0,
              value.st_size > 0, value.st_size <= 128 * 1024 * 1024 else {
            throw CloudConnection.failure("cloud_runtime_unsafe")
        }
        return BinaryIdentity(value)
    }
    private func installedDigest(_ marker: URL) throws -> String {
        let descriptor = open(marker.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0, info.st_size == 64,
              let data = try handle.read(upToCount: 65), data.count == 64,
              data.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CloudConnection.failure("cloud_runtime_unsafe")
        }
        return String(decoding: data, as: UTF8.self)
    }
    let root: URL
    let runner: RcloneProcessRunner
    var status: ((String) -> Void)?
    init(root: URL? = nil, runner: RcloneProcessRunner) {
        self.runner = runner
        let profileDirectory = CommanderProfile.alternate?.directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OpenCommander", isDirectory: true)
        self.root = root ?? profileDirectory.appendingPathComponent("Runtime", isDirectory: true)
    }
    private func privateDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
            url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        guard chmod(url.path, 0o700) == 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
    }
    private func acquireInstallationLock(id: String) throws -> (lock: Int32, directory: Int32) {
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let name = "install.lock"
        let lock = openat(directory, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else {
            close(directory)
            throw CloudConnection.failure("cloud_runtime_unsafe")
        }
        do {
            var info = stat()
            guard fstat(lock, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1 else {
                throw CloudConnection.failure("cloud_runtime_unsafe")
            }
            while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                if code == EINTR { continue }
                guard code == EWOULDBLOCK || code == EAGAIN else { throw CloudConnection.failure("cloud_runtime_unsafe") }
                try runner.check(id)
                Thread.sleep(forTimeInterval: 0.05)
            }
            try runner.check(id)
            var openedRoot = stat(), namedRoot = stat(), namedLock = stat()
            guard fstat(directory, &openedRoot) == 0, lstat(root.path, &namedRoot) == 0,
                  namedRoot.st_dev == openedRoot.st_dev, namedRoot.st_ino == openedRoot.st_ino,
                  fstatat(directory, name, &namedLock, AT_SYMLINK_NOFOLLOW) == 0,
                  namedLock.st_dev == info.st_dev, namedLock.st_ino == info.st_ino,
                  namedLock.st_uid == geteuid(), namedLock.st_mode & 0o077 == 0, namedLock.st_nlink == 1 else {
                throw CloudConnection.failure("cloud_runtime_unsafe")
            }
            return (lock, directory)
        } catch {
            close(lock); close(directory)
            throw error
        }
    }
    private func reclaimInterruptedDownloads(in directory: Int32, id: String) throws {
        let prefix = "download-"
        let expectedFiles: Set<String> = ["version", "checksums", "runtime.zip", "rclone"]
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try runner.check(id)
            guard let uuid = UUID(uuidString: String(name.dropFirst(prefix.count))),
                  name == prefix + uuid.uuidString else { continue }
            let stage = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard stage >= 0 else { continue }
            defer { close(stage) }
            var opened = stat()
            guard fstat(stage, &opened) == 0, opened.st_uid == geteuid(), opened.st_mode & 0o077 == 0,
                  let files = try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(name).path),
                  Set(files).isSubset(of: expectedFiles) else { continue }
            func stageIsStillNamed() -> Bool {
                var named = stat()
                return fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0 &&
                    named.st_dev == opened.st_dev && named.st_ino == opened.st_ino
            }
            guard stageIsStillNamed(), files.allSatisfy({ file in
                var info = stat()
                return fstatat(stage, file, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
                    info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() &&
                    info.st_nlink == 1 && info.st_mode & 0o022 == 0
            }) else { continue }
            for file in files { _ = unlinkat(stage, file, 0) }
            if stageIsStillNamed() { _ = unlinkat(directory, name, AT_REMOVEDIR) }
        }
    }
    static func hash(_ file: URL, limit: Int64 = 128 * 1024 * 1024) throws -> String {
        var info = stat()
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit else { throw CloudConnection.failure("cloud_limit") }
        var hash = SHA256(), count: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            count += Int64(chunk.count); guard count <= limit else { throw CloudConnection.failure("cloud_limit") }
            hash.update(data: chunk)
        }
        guard count == info.st_size else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    func executable(id: String, flavor: Flavor = .standard) throws -> URL {
        try runner.check(id)
        if flavor != .standard {
            if let helper = try Self.bundledICloudExecutable(in: Bundle.main.executableURL?.deletingLastPathComponent(),
                required: flavor == .iCloudProof, verify: Self.verifyICloudSignature) { return helper }
        }
        while !Self.installation.try() { try runner.check(id); Thread.sleep(forTimeInterval: 0.05) }
        defer { Self.installation.unlock() }
        try runner.check(id); try privateDirectory(root)
        // A second app process may browse this same profile while an install
        // is preparing its digest and executable.
        let lease = try acquireInstallationLock(id: id)
        defer { close(lease.directory); close(lease.lock) }
        let binary = root.appendingPathComponent("rclone"), marker = root.appendingPathComponent("binary-sha256.txt")
        let hasBinary = FileManager.default.isExecutableFile(atPath: binary.path)
        // The lease excludes another installer, including another process with
        // the same profile. A process crash may have bypassed staging cleanup.
        if !hasBinary || Self.verifiedBinaries[binary.path] == nil {
            try reclaimInterruptedDownloads(in: lease.directory, id: id)
        }
        if hasBinary {
            let identity = try binaryIdentity(binary)
            let expected = try installedDigest(marker)
            if let verifiedBinary = Self.verifiedBinaries[binary.path], verifiedBinary.0 == identity, verifiedBinary.1 == expected { return binary }
#if CLOUD_RUNTIME_TESTS
            binaryVerificationCount += 1
#endif
            guard try Self.hash(binary) == expected, try binaryIdentity(binary) == identity else {
                Self.verifiedBinaries.removeValue(forKey: binary.path)
                throw CloudConnection.failure("cloud_runtime_unsafe")
            }
            Self.verifiedBinaries[binary.path] = (identity, expected)
            return binary
        }
        let temp = root.appendingPathComponent("download-" + UUID().uuidString, isDirectory: true)
        try privateDirectory(temp); defer { try? FileManager.default.removeItem(at: temp) }
        status?("cloud_runtime_metadata")
        let versionData = try fetch(URL(string: "https://downloads.rclone.org/version.txt")!, to: temp.appendingPathComponent("version"), id: id, limit: 2 * 1024 * 1024)
        let version = String(decoding: versionData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^rclone v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let release = String(version.dropFirst(7))
        let numbers = release.dropFirst().split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 3, !numbers.lexicographicallyPrecedes([1, 75, 2]) else { throw CloudConnection.failure("cloud_runtime_unsafe") }
#if arch(arm64)
        let architecture = "arm64"
#else
        let architecture = "amd64"
#endif
        let name = "rclone-\(release)-osx-\(architecture)", base = "https://downloads.rclone.org/\(release)/"
        let checksum = try fetch(URL(string: base + "SHA256SUMS")!, to: temp.appendingPathComponent("checksums"), id: id, limit: 2 * 1024 * 1024)
        let expected = String(decoding: checksum, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "*")) == name + ".zip" else { return nil }
            return String(parts[0])
        }
        guard expected.count == 1, expected[0].range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let archive = temp.appendingPathComponent("runtime.zip")
        status?("cloud_runtime_download")
        _ = try fetch(URL(string: base + name + ".zip")!, to: archive, id: id, limit: 128 * 1024 * 1024, read: false)
        status?("cloud_runtime_verify")
        guard try Self.hash(archive) == expected[0].lowercased() else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        status?("cloud_runtime_extract")
        let extracted = try runner.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", archive.path, name + "/rclone"], id: id, timeout: 30, maximumOutput: 128 * 1024 * 1024)
        let candidate = temp.appendingPathComponent("rclone")
        try extracted.write(to: candidate, options: .withoutOverwriting); guard chmod(candidate.path, 0o700) == 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        try runner.check(id)
        let found = try runner.run(candidate, ["version"], id: id, timeout: 10, maximumOutput: 64 * 1024)
        guard String(decoding: found, as: UTF8.self).hasPrefix(version + "\n") else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        let license = try runner.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", archive.path, name + "/README.txt"], id: id, timeout: 10, maximumOutput: 8 * 1024 * 1024)
        let digest = try Self.hash(candidate)
        try runner.check(id)
        try license.write(to: root.appendingPathComponent("rclone-README.txt"), options: .atomic)
        try Data(digest.utf8).write(to: marker, options: .atomic)
        guard rename(candidate.path, binary.path) == 0 else { throw CloudConnection.failure("cloud_runtime_unsafe") }
        return binary
    }
    private func fetch(_ url: URL, to destination: URL, id: String, limit: Int64, read: Bool = true) throws -> Data {
#if CLOUD_RUNTIME_TESTS
        if let fetchFixture {
            try fetchFixture(url, destination)
            return read ? try Data(contentsOf: destination) : Data()
        }
#endif
        let fetch = RuntimeDownload(destination: destination, limit: limit)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: url); task.resume()
        let deadline = DispatchTime.now() + 305
        while fetch.done.wait(timeout: .now() + 0.1) != .success {
            do { try runner.check(id); guard DispatchTime.now() < deadline else { throw CloudConnection.failure("cloud_timeout") } }
            catch { task.cancel(); throw error }
        }
        if let error = fetch.error { throw error }
        guard FileManager.default.fileExists(atPath: destination.path) else { throw CloudConnection.failure("cloud_request_failed") }
        return read ? try Data(contentsOf: destination) : Data()
    }
}

private final class RuntimeDownload: NSObject, URLSessionDownloadDelegate {
    let destination: URL; let limit: Int64; let done = DispatchSemaphore(value: 0)
    var error: Error?
    init(destination: URL, limit: Int64) { self.destination = destination; self.limit = limit }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" && request.url?.host == "downloads.rclone.org" ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { error = CloudConnection.failure("cloud_limit"); downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                response.url?.scheme == "https", response.url?.host == "downloads.rclone.org",
                let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, Int64(size) <= limit else { throw CloudConnection.failure("cloud_runtime_unsafe") }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch { self.error = error }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if self.error == nil { self.error = error }; done.signal()
    }
}
#endif
