#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import CryptoKit

/// Cloud transport reuses the existing pane, read-back verification, recursive
/// tools and transfer mechanics rather than opening a second cloud-only window.
@MainActor final class CloudFileClient: CommanderOnlineClient {
    let profile: CloudConnection
    var clientID: String { "cloud:" + profile.id }
    private var retainedMove: String?
    var moveBackupLocation: String? { retainedMove ?? core.moveBackupLocation }
    var transferProgress: ((String, Int64, Int64) -> Void)? {
        get { core.transferProgress }
        set { core.transferProgress = newValue }
    }
    var uploadPublication: RemoteFileClient.UploadPublication? {
        get { core.uploadPublication }
        set { core.uploadPublication = newValue }
    }
    typealias Transport = (String, Data, String, String, String?, URL?, @escaping (Data?, NSError?) -> Void) -> Void
    private let transport: Transport
    private let cancelTransport: (String) -> Void
    private final class BackgroundRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var active = Set<String>()
        func start(_ id: String) { _ = lock.withLock { active.insert(id) } }
        func finish(_ id: String) -> Bool { lock.withLock { active.remove(id) != nil } }
    }
    private let backgroundRequests: BackgroundRequests?
    private let reads = SharedDirectoryReads<(OnlineBrowserListing, Int)>()
    private struct Cached {
        let at: Date
        let elapsed: TimeInterval
        let items: [OneDriveItem]
        let hidesNameCollisions: Bool
    }
    private var cached: [String: Cached] = [:]
    private var cooldowns: [String: (TimeInterval, NSError)] = [:]
    private final class ReadState { var revision = 0 }
    private var readState = ReadState()
    private var localReadRevision = -1
    private var listingRevision: Int {
        get { readState.revision }
        set { readState.revision = newValue }
    }
    private let clock: () -> Date
    private let monotonicNow: () -> TimeInterval
    private let wait: (TimeInterval) async throws -> Void
    private let listingTimeout: TimeInterval
    private let configurationIdentity: () async throws -> String
    private var boundConfiguration: String?
    private final class WeakClient { weak var value: CloudFileClient?; init(_ value: CloudFileClient) { self.value = value } }
    private static var browsers: [String: WeakClient] = [:]
    private final class WeakReadState {
        let profile: CloudConnection
        weak var value: ReadState?
        init(_ profile: CloudConnection, _ value: ReadState) { self.profile = profile; self.value = value }
    }
    private static var readStates: [String: WeakReadState] = [:]
    private static func sameStorageConfiguration(_ a: CloudConnection, _ b: CloudConnection) -> Bool {
        a.id == b.id && a.kind == b.kind && a.remote == b.remote && a.root == b.root && a.configPath == b.configPath
    }
    static func browserClient(_ profile: CloudConnection, make: (() -> CloudFileClient)? = nil) -> CloudFileClient {
        if let client = browsers[profile.id]?.value, client.profile == profile { return client }
        browsers = browsers.filter { $0.value.value != nil }
        readStates = readStates.filter { $0.value.value != nil }
        let client = make?() ?? CloudFileClient(profile)
        precondition(client.profile == profile)
        if let saved = readStates[profile.id], sameStorageConfiguration(saved.profile, profile), let state = saved.value { client.readState = state }
        readStates[profile.id] = WeakReadState(profile, client.readState)
        browsers[profile.id] = WeakClient(client); return client
    }
    /// Each job owns callbacks, recovery location, cancellation and caches.
    /// Only the family read epoch is shared, so peer writes cannot revive a
    /// stale cached listing. Credentials remain in the existing pinned bridge.
    func independentTransferClient() -> CloudFileClient {
        let client = CloudFileClient(profile, transport: transport, cancel: cancelTransport,
            clock: clock, monotonicNow: monotonicNow, wait: wait, listingTimeout: listingTimeout,
            configurationIdentity: configurationIdentity, observesBackgroundAuthorization: true)
        client.readState = readState
        return client
    }
    private lazy var core: RemoteFileClient = {
        let reference = RemoteConnection(id: profile.id, name: profile.name, scheme: "ftp", host: "cloud.invalid", port: 21, user: "cloud", root: "/", keyPath: "")
        return RemoteFileClient(reference, transport: { [weak self] id, _, _, operation, path, destination, local, completion in
            guard let self else { completion(nil, CloudConnection.failure("cloud_backend_unavailable")); return }
            do {
                let opcode = RcloneCommandPlan.downloadOperations.contains(operation) ? operation :
                    ["list": "list", "upload": "upload", "mkdir": "mkdir", "rename": "rename", "delete": "deletefile", "rmdir": "rmdir"][operation]
                guard let opcode else { throw CloudConnection.failure("cloud_invalid") }
                let relative = try Self.relative(path), target = try destination.map(Self.relative)
                let connection = try JSONEncoder().encode(self.profile)
                let writing = operation != "list" && !RcloneCommandPlan.downloadOperations.contains(operation)
                if writing { self.invalidate() }
                self.send(id, connection, opcode, relative, target, local) { [weak self] data, error in
                    Task { @MainActor in
                        if writing { self?.invalidate() }
                        if let error { completion(nil, error); return }
                        if operation == "list", data == nil {
                            completion(nil, CloudConnection.failure("cloud_limit"))
                            return
                        }
                        completion(data ?? Data(), nil)
                    }
                }
            } catch { completion(nil, error as NSError) }
        }, cancel: cancelTransport, password: { nil }, validName: CloudConnection.validName,
            validPath: { (try? Self.relative($0)) != nil }, describePath: { [profile] in profile.name + ":" + $0 },
            allowsNativeExport: profile.kind == "drive", usesRclone: true,
            decodeDirectory: { [kind = profile.kind] in
                try Self.decodeRcloneDirectory($0, includeICloudRevision: kind == "iclouddrive")
            })
    }()
    private nonisolated static func decodeRcloneDirectory(_ data: Data, includeICloudRevision: Bool) throws -> [RemoteDirectoryItem] {
        try Task.checkCancellation()
        guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
        let items = try JSONDecoder().decode([RcloneListingItem].self, from: data)
        guard items.count <= 100_000 else { throw CloudConnection.failure("cloud_invalid_listing") }
        var names = Set<String>()
        var ambiguous = Set<String>()
        for item in items {
            try Task.checkCancellation()
            let key = OneDriveConflictNames.key(item.Name)
            if !names.insert(key).inserted { ambiguous.insert(key) }
        }
        return try items.map { item in
            try Task.checkCancellation()
            try item.validate()
            guard item.Path == item.Name else { throw CloudConnection.failure("cloud_invalid_listing") }
            let collision = ambiguous.contains(OneDriveConflictNames.key(item.Name))
            let revision = try item.listingVersion(includeICloudRevision: includeICloudRevision)
            // A native Google document can report -1 before export.
            return RemoteDirectoryItem(name: item.Name, directory: item.IsDir, size: item.Size,
                modified: item.ModTime ?? "", unsafe: collision, fingerprint: revision,
                nameCollision: collision, providerID: item.ID,
                hasContentHash: item.Hashes?.values.contains(where: { !$0.isEmpty }) == true,
                providerRevision: includeICloudRevision && !item.IsDir ? item.Metadata?.iCloudETag : nil)
        }
    }
    init(_ profile: CloudConnection, transport: Transport? = nil, cancel: ((String) -> Void)? = nil,
         clock: @escaping () -> Date = Date.init,
         monotonicNow: (() -> TimeInterval)? = nil,
         wait: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
         listingTimeout: TimeInterval = 30,
         configurationIdentity: (() async throws -> String)? = nil, observesBackgroundAuthorization: Bool = false) {
        self.profile = profile; self.clock = clock; self.wait = wait
        // The cache timestamp is displayed to the user. Cooldowns and cache
        // age use elapsed time, including sleep, so clock corrections don't
        // change when the next provider call is allowed.
        let origin = ContinuousClock.now
        self.monotonicNow = monotonicNow ?? {
            let elapsed = origin.duration(to: .now).components
            return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
        }
        self.listingTimeout = listingTimeout
        if let configurationIdentity { self.configurationIdentity = configurationIdentity }
        else if transport != nil {
            // Dependency-injected test transports never read a real config.
            self.configurationIdentity = { "injected:" + profile.id }
        } else {
#if targetEnvironment(macCatalyst)
            self.configurationIdentity = {
                guard let bridge = DesktopBridge.shared else { throw CloudConnection.failure("cloud_backend_unavailable") }
                let data = try JSONEncoder().encode(profile)
                let cancellation = Progress(totalUnitCount: 0)
                let identity: String = try await withTaskCancellationHandler(operation: {
                    try Task.checkCancellation()
                    return try await withCheckedThrowingContinuation { continuation in
                        bridge.cloudIdentity(data, cancellation: cancellation) { identity, error in
                            if let error { continuation.resume(throwing: error) }
                            else if let identity { continuation.resume(returning: identity) }
                            else { continuation.resume(throwing: CloudConnection.failure("cloud_config_changed")) }
                        }
                    }
                }, onCancel: { cancellation.cancel() })
                try Task.checkCancellation()
                return identity
            }
#else
            self.configurationIdentity = { try await Task.detached { try CloudConfigurationValidator.identity(profile) }.value }
#endif
        }
        let observations = observesBackgroundAuthorization ? BackgroundRequests() : nil
        backgroundRequests = observations
        let cancelRequest: (String) -> Void
#if targetEnvironment(macCatalyst)
        self.transport = transport ?? { id, connection, operation, path, destination, local, completion in
            guard let bridge = DesktopBridge.shared else { completion(nil, CloudConnection.failure("cloud_backend_unavailable")); return }
            bridge.cloudOperation(id, connection: connection, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
        }
        cancelRequest = cancel ?? { DesktopBridge.shared?.cancelCloudOperation($0) }
#else
        self.transport = transport ?? { _, _, _, _, _, _, completion in completion(nil, CloudConnection.failure("cloud_backend_unavailable")) }
        cancelRequest = cancel ?? { _ in }
#endif
        cancelTransport = { id in
            _ = observations?.finish(id)
            cancelRequest(id)
        }
    }
    private func send(_ id: String, _ connection: Data, _ operation: String, _ path: String,
                      _ destination: String?, _ local: URL?, completion: @escaping (Data?, NSError?) -> Void) {
        guard let backgroundRequests else {
            transport(id, connection, operation, path, destination, local, completion)
            return
        }
        let revision = listingRevision
        backgroundRequests.start(id)
        // The cancellation handler may have run just before registration.
        if Task.isCancelled { _ = backgroundRequests.finish(id) }
        transport(id, connection, operation, path, destination, local) { [weak self] data, error in
            Task { @MainActor in
                if backgroundRequests.finish(id), let self, self.listingRevision == revision,
                   let error, HistoryFailure(error).accountAction == .signIn {
                    self.retireDisplayReads()
                    NotificationCenter.default.post(name: OneDriveClient.listingChanged, object: self.clientID,
                        userInfo: ["accessError": error])
                }
                completion(data, error)
            }
        }
    }
    private static func relative(_ path: String) throws -> String {
        guard path.hasPrefix("/") else { throw CloudConnection.failure("cloud_invalid") }
        let relative = String(path.dropFirst())
        guard CloudConnection.validRelative(relative) else { throw CloudConnection.failure("cloud_invalid") }
        return relative
    }
    private func retireDisplayReads(preserving key: String? = nil) {
        listingRevision += 1; cached.removeAll(); cooldowns.removeAll()
        localReadRevision = listingRevision
        reads.invalidate(except: key)
    }
    private func invalidate(preserving key: String? = nil) {
        retireDisplayReads(preserving: key)
        NotificationCenter.default.post(name: OneDriveClient.listingChanged, object: clientID)
    }
    private func synchronizeDisplayReads() {
        guard localReadRevision != listingRevision else { return }
        cached.removeAll(); cooldowns.removeAll(); reads.invalidate()
        localReadRevision = listingRevision
    }
    func validFileName(_ name: String) -> Bool { CloudConnection.validName(name) }
    func accountIdentity() async throws -> String {
        clientID + ":" + (try await configurationIdentity())
    }
    /// Queue admission uses actual provider storage, not this UI profile UUID.
    /// Other providers need their own resolver; never invent a fallback ID.
    func capacity() async throws -> CloudCapacity {
        let (bytes, _) = try await readStorageProof(operation: "capacity", path: "", expectedAccount: nil, limit: 65536)
        return try JSONDecoder().decode(CloudCapacity.self, from: bytes)
    }

    func storageRoot(expectedAccount: String? = nil) async throws -> CloudStorageRoot {
        try await resolveStorage(operation: "storage", path: "", expectedAccount: expectedAccount)
    }
    /// Actual API entry, including a verified absent final name. All existing
    /// ancestors are resolved; an unresolved shortcut is never a guessed path.
    func storageEntry(_ path: String, expectedAccount: String? = nil) async throws -> CloudStorageRoot {
        guard CloudConnection.validRelative(path), path.utf8.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
        let value = try await resolveStorage(operation: "storage-entry", path: path, expectedAccount: expectedAccount)
        guard path.isEmpty || value.entryExists != nil else { throw CloudConnection.failure("cloud_invalid_listing") }
        return value
    }
    private func resolveStorage(operation: String, path: String, expectedAccount: String?) async throws -> CloudStorageRoot {
        guard let prefix = ["drive": "gdrive:", "onedrive": "onedrive:", "dropbox": "dropbox:", "iclouddrive": "icloud:"][profile.kind] else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let (bytes, identity) = try await readStorageProof(operation: operation, path: path, expectedAccount: expectedAccount, limit: 512 * 1024)
        guard let result = try? JSONDecoder().decode(CloudStorageRoot.self, from: bytes) else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        try result.validate()
        guard result.namespace.hasPrefix(prefix), result.configurationIdentity == identity else {
            throw CloudConnection.failure("cloud_config_changed")
        }
        return result
    }
    func iCloudTreeProof(_ path: String, expectedAccount: String) async throws -> ICloudBackendTreeProof.Bound {
        guard profile.kind == "iclouddrive", !path.isEmpty, ICloudBackendPathProof.validPath(path) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let fullPath = [profile.root, path].filter { !$0.isEmpty }.joined(separator: "/")
        guard ICloudBackendPathProof.validPath(fullPath) else { throw CloudConnection.failure("cloud_invalid") }
        let (bytes, identity) = try await readStorageProof(operation: "storage-tree", path: path, expectedAccount: expectedAccount,
            limit: ICloudBackendTreeProof.maximumOutput)
        guard let bound = try? JSONDecoder().decode(ICloudBackendTreeProof.Bound.self, from: bytes) else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        try bound.tree.validate(requestedPath: fullPath)
        guard bound.configurationIdentity == identity else { throw CloudConnection.failure("cloud_config_changed") }
        return bound
    }
    private func readStorageProof(operation: String, path: String, expectedAccount: String?, limit: Int) async throws -> (Data, String) {
        let before = try await configurationIdentity()
        guard expectedAccount == nil || expectedAccount == clientID + ":" + before else {
            throw CloudConnection.failure("cloud_undo_account")
        }
        try Task.checkCancellation()
        let id = UUID().uuidString, connection = try JSONEncoder().encode(profile), cancel = cancelTransport
        let bytes: Data = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                send(id, connection, operation, path, nil, nil) { data, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
        }, onCancel: { cancel(id) })
        try Task.checkCancellation()
        guard bytes.count <= limit else { throw CloudConnection.failure("cloud_limit") }
        guard try await configurationIdentity() == before else { throw CloudConnection.failure("cloud_config_changed") }
        try Task.checkCancellation()
        return (bytes, before)
    }
    func persistentPath(_ id: String?) throws -> String? { try core.persistentPath(id) }
    private func sharingIdentity(for item: OneDriveItem) -> (objectID: String, version: String)? {
        guard ["drive", "onedrive", "dropbox"].contains(profile.kind), item.canShare,
              let id = item.providerID, !id.isEmpty, let version = item.eTag, !version.isEmpty else { return nil }
        return (id, version)
    }
    func supportsSharingLink(for item: OneDriveItem) -> Bool { sharingIdentity(for: item) != nil }
    /// Call only after explicit public-link confirmation in the browser UI.
    /// No retries or automatic clipboard/browser handoff after publication.
    func createPublicShareLink(_ item: OneDriveItem, confirmedAccount: String) async throws -> URL {
        guard let (id, version) = sharingIdentity(for: item) else { throw CloudConnection.failure("cloud_share_selection") }
        guard !confirmedAccount.isEmpty else { throw CloudConnection.failure("cloud_share_selection") }
        let account = try await accountIdentity()
        guard confirmedAccount == account else { throw CloudConnection.failure("cloud_config_changed") }
        let current = try await core.metadata(item.id)
        guard current.canShare, current.eTag == version, current.providerID == id,
              current.name == item.name, current.isFolder == item.isFolder,
              let path = try core.persistentPath(item.id) else { throw CloudConnection.failure("cloud_changed") }
        let relativePath = try Self.relative(path)
        guard !relativePath.isEmpty else { throw CloudConnection.failure("cloud_share_selection") }
        let proof = try await storageEntry(relativePath)
        let objectID = profile.kind == "onedrive" ? try OneDriveEntryBackendProof.itemID(id, proof: proof) : id
        guard proof.entryExists == true, proof.entryIsDirectory == item.isFolder,
              objectID == proof.entryProviderID else {
            throw CloudConnection.failure("cloud_changed")
        }
        guard account == clientID + ":" + proof.configurationIdentity,
              try await accountIdentity() == account else { throw CloudConnection.failure("cloud_config_changed") }
        try Task.checkCancellation()
        let requestID = UUID().uuidString, connection = try JSONEncoder().encode(profile), cancellation = cancelTransport
        let selection = CloudShareTarget(configurationIdentity: proof.configurationIdentity,
            objectID: objectID, isDirectory: item.isFolder)
        let target = String(decoding: try JSONEncoder().encode(selection), as: UTF8.self)
        let data: Data = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                // Link requests use the destination field for the confirmation proof.
                send(requestID, connection, "link", relativePath, target, nil) { data, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
        }, onCancel: { cancellation(requestID) })
        try Task.checkCancellation()
        return try Self.sharingURL(data, kind: profile.kind)
    }
    static func sharingURL(_ data: Data, kind: String) throws -> URL {
        guard data.count <= 8192, let text = String(data: data, encoding: .utf8),
              let value = text.split(whereSeparator: \.isNewline).last,
              let url = CloudConnection.trustedSharingURL(String(value).trimmingCharacters(in: .whitespaces), kind: kind) else {
            // A rejected receipt does not undo the provider mutation.
            throw OneDriveFailure.message(L10n.get("cloud_request_failed") + "\n" + L10n.get("cloud_share_cancel_warning"))
        }
        return url
    }
    func restoreReference(_ id: String?, path: String?) async throws -> OneDriveItem { try await core.restoreReference(id, path: path) }
    func children(of id: String?) async throws -> [OneDriveItem] { try await core.children(of: id) }
    func browserListing(of id: String?) async throws -> OnlineBrowserListing {
        try Task.checkCancellation()
        // The root and a retained alias can refer to the same directory.
        // Use the exact provider path for sharing, cache and retry limits.
        let path = try core.logicalPath(id)
        let key = Data(path.utf8).base64EncodedString()
        synchronizeDisplayReads()
        let revision = listingRevision
        let (listing, deliveryRevision) = try await reads.value(for: key) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.prepareDisplayListing(path, key: key, revision: revision)
        }
        try requireCurrentListing(deliveryRevision)
        guard try core.logicalPath(id).utf8.elementsEqual(path.utf8) else { throw CancellationError() }
        return listing
    }
    private func prepareDisplayListing(_ path: String, key: String, revision: Int) async throws -> (OnlineBrowserListing, Int) {
        // Identity lookup uses the same configuration lock as provider I/O.
        // Join the shared read first so another pane cannot queue behind it.
        try requireCurrentListing(revision)
        guard listingTimeout.isFinite, listingTimeout > 0 else {
            throw CloudProviderErrors.temporary("cloud_timeout")
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(listingTimeout))
        let identity: String
        do {
            identity = try await displayConfigurationIdentity(until: deadline)
        } catch {
            try requireCurrentListing(revision)
            // Waiting for a transfer's configuration lock is a retryable
            // read error. A listing-change notification would trigger a new
            // refresh and reset the pane's automatic retry budget.
            if CloudProviderErrors.cooldown(error) == nil { invalidate(preserving: key) }
            throw error
        }
        try requireCurrentListing(revision)
        if let boundConfiguration, boundConfiguration != identity {
            // Retire other in-flight generations without discarding the read
            // that established the fresh identity for these waiters.
            invalidate(preserving: key)
        }
        boundConfiguration = identity
        let deliveryRevision = listingRevision
        let now = monotonicNow()
        if let (until, error) = cooldowns[key], until > now {
            return (try fallback(key, error: error, until: until, now: now), deliveryRevision)
        }
        return (try await displayRead(path, key: key, until: deadline), deliveryRevision)
    }
    private func fallback(_ key: String, error: NSError, until: TimeInterval, now: TimeInterval) throws -> OnlineBrowserListing {
        let remaining = max(0, until - now)
        let failure = CloudProviderErrors.temporary(error.localizedDescription, cooldown: remaining)
        guard let stored = usableCachedListing(for: key, now: now) else {
            throw failure
        }
        return OnlineBrowserListing(items: stored.items, cachedAt: stored.at, warning: nil,
            warningKey: error.localizedDescription, retryAfter: remaining, staleFailure: failure,
            hidesNameCollisions: stored.hidesNameCollisions)
    }
    private func usableCachedListing(for key: String, now: TimeInterval) -> Cached? {
        guard let stored = cached[key], now - stored.elapsed < 300 else { return nil }
        return stored
    }
    private func displayRead(_ path: String, key: String, until deadline: ContinuousClock.Instant) async throws -> OnlineBrowserListing {
        let revision = listingRevision
        // Verify the account before delivering either a fresh or dated list,
        // even when the provider consumed its entire read budget.
        let providerDeadline = deadline.advanced(by: .seconds(-min(1, listingTimeout / 10)))
        for attempt in 0..<3 {
            try requireCurrentListing(revision)
            let listing: (items: [OneDriveItem], hidesNameCollisions: Bool)
            do {
                listing = try await timedRead(path, deadline: providerDeadline)
            } catch {
                try await checkConfiguration(revision: revision, key: key, until: deadline)
                let value = CloudProviderErrors.temporaryTransportFailure(error) ?? (error as NSError)
                guard let delay = CloudProviderErrors.cooldown(value) else {
                    if HistoryFailure(error).accountAction == .signIn {
                        retireDisplayReads(preserving: key)
                    } else {
                        cached.removeValue(forKey: key); cooldowns.removeValue(forKey: key)
                    }
                    throw error
                }
                let retryWait = pow(2.0, Double(attempt + 1))
                let now = monotonicNow()
                if CloudProviderErrors.hasProviderCooldown(value) || usableCachedListing(for: key, now: now) != nil || attempt == 2 ||
                    providerDeadline <= ContinuousClock.now.advanced(by: .seconds(retryWait)) {
                    let until = now + delay
                    cooldowns[key] = (until, value)
                    return try fallback(key, error: value, until: until, now: now)
                }
                try await wait(retryWait)
                continue
            }
            try await checkConfiguration(revision: revision, key: key, until: deadline)
            let timestamp = clock()
            let elapsed = monotonicNow()
            try requireCurrentListing(revision)
            cached[key] = Cached(at: timestamp, elapsed: elapsed, items: listing.items,
                                 hidesNameCollisions: listing.hidesNameCollisions)
            cooldowns.removeValue(forKey: key)
            while cached.count > 32,
                  let oldest = cached.min(by: { $0.value.elapsed < $1.value.elapsed })?.key {
                cached.removeValue(forKey: oldest)
            }
            return OnlineBrowserListing(items: listing.items, cachedAt: nil, warning: nil,
                warningKey: listing.hidesNameCollisions ? "cloud_ambiguous_names_hidden" : nil)
        }
        throw CloudProviderErrors.temporary("cloud_timeout")
    }
    private func requireCurrentListing(_ revision: Int) throws {
        try Task.checkCancellation()
        guard listingRevision == revision else { throw CancellationError() }
    }
    private func displayConfigurationIdentity(until deadline: ContinuousClock.Instant) async throws -> String {
        do {
            return try await DirectoryReadDeadline.read(until: deadline) {
                try await self.configurationIdentity()
            }
        } catch DirectoryReadDeadline.elapsed {
            // The lock deadline cannot interrupt a blocked filesystem call.
            // Discard its eventual reply and never serve cache without a pin.
            throw CloudProviderErrors.temporary("cloud_timeout")
        }
    }
    private func checkConfiguration(revision: Int, key: String, until deadline: ContinuousClock.Instant) async throws {
        try requireCurrentListing(revision)
        let identity: String
        do { identity = try await displayConfigurationIdentity(until: deadline) }
        catch {
            try requireCurrentListing(revision)
            cached.removeAll(); cooldowns.removeAll(); throw error
        }
        try requireCurrentListing(revision)
        guard identity == boundConfiguration else {
            retireDisplayReads(preserving: key)
            boundConfiguration = identity
            throw CloudConnection.failure("cloud_config_changed")
        }
    }
    private func timedRead(_ path: String, deadline: ContinuousClock.Instant) async throws -> (items: [OneDriveItem], hidesNameCollisions: Bool) {
        do {
            return try await DirectoryReadDeadline.read(until: deadline) {
                try await self.core.displayChildren(at: path)
            }
        } catch DirectoryReadDeadline.elapsed {
            throw CloudProviderErrors.temporary("cloud_timeout")
        }
    }
    // Resolve one explicit grant, never enumerate a partial directory for a tool.
    // Drive's fresh browser list excludes ALL members of every collision group.
    func mcpGrantRoot(named name: String) async throws -> OneDriveItem {
        let rows = profile.kind == "drive" ? try await core.children(of: nil) : try await core.toolChildren(of: nil)
        let key = OneDriveConflictNames.key(name)
        let matches = rows.filter { OneDriveConflictNames.key($0.name) == key }
        guard matches.count == 1, let item = matches.first, item.name == name,
              item.isFolder, !item.isOnlineLink, item.deleted == nil else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        return item
    }
    func toolChildren(of id: String?) async throws -> [OneDriveItem] { try await core.toolChildren(of: id) }
    func folderSizeChildren(of id: String) async throws -> [OneDriveItem?] { try await core.folderSizeChildren(of: id) }
    func metadata(_ id: String?) async throws -> OneDriveItem { try await core.metadata(id) }
    func createFolder(_ name: String, parent: String?) async throws { try await core.createFolder(name, parent: parent) }
    func validateDestination(_ parent: String?, excluding itemID: String) async throws { try await core.validateDestination(parent, excluding: itemID) }
    func isGoogleNativeDocument(_ item: OneDriveItem) -> Bool {
        profile.kind == "drive" && !item.isFolder && item.root == nil && item.deleted == nil && item.remoteItem == nil &&
            item.size == nil && item.providerID.map(GoogleNativeDocumentRevision.validID) == true
    }
    func observeGoogleNativeDocument(_ item: OneDriveItem, configuration expectedIdentity: String? = nil) async throws -> GoogleNativeDocumentRevision {
        try await observeGoogleRelocationItem(item, configuration: expectedIdentity, directory: false)
    }
    private func observeGoogleRelocationItem(_ item: OneDriveItem, configuration expectedIdentity: String?,
                                             directory: Bool) async throws -> GoogleNativeDocumentRevision {
        guard (directory ? profile.kind == "drive" && item.isFolder : isGoogleNativeDocument(item)),
              let objectID = item.providerID, let version = item.eTag else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let path = try Self.relative(core.logicalPath(item.id))
        guard (path as NSString).lastPathComponent == item.name else { throw CloudConnection.failure("cloud_changed") }
        let identity = try await configurationIdentity()
        guard expectedIdentity.map({ $0 == identity }) != false else { throw CloudConnection.failure("cloud_config_changed") }
        var request = GoogleNativeDocumentRename(configurationIdentity: identity,
            objectID: objectID, destinationName: item.name, listingVersion: version, expectedRevision: nil)
        if directory { request.directory = true }
        request.observationOnly = true
        let revision = try await renameGoogleNativeDocument(path: path, request: request)
        guard !revision.labels.trashed, directory ? item.name == revision.title : item.name.hasPrefix(revision.title + ".") else {
            throw CloudConnection.failure("cloud_changed")
        }
        return revision
    }
    private func googleDirectorySignature(_ directory: OneDriveItem, identity: String) async throws -> Data {
        struct Document: Encodable {
            let title: String
            let mimeType: String
            let etag: String
            let parent: String
            let modifiedDate: String
        }
        struct Entry: Encodable {
            let path: String
            let id: String
            let listing: String
            let folder: Bool
            var content: [String: String]? = nil
            var document: Document? = nil
        }
        guard let rootID = directory.providerID else { throw CloudConnection.failure("cloud_changed") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var hash = SHA256()
        var seen = Set([rootID])
        func capture(_ folder: OneDriveItem, relative: String, depth: Int) async throws {
            guard depth < 100 else { throw CloudConnection.failure("cloud_limit") }
            var names = Set<String>()
            let children = try await toolChildren(of: folder.id).sorted { $0.name < $1.name }
            for child in children {
                try Task.checkCancellation()
                let path = relative.isEmpty ? child.name : relative + "/" + child.name
                guard seen.count < 100_000, path.utf8.count <= 4096,
                      CloudConnection.validName(child.name), names.insert(OneDriveConflictNames.key(child.name)).inserted,
                      let id = child.providerID, GoogleNativeDocumentRevision.validID(id), seen.insert(id).inserted,
                      let tag = child.eTag, child.remoteItem == nil, child.deleted == nil, child.root == nil else {
                    throw CloudConnection.failure("cloud_changed")
                }
                var entry = Entry(path: path, id: id, listing: tag, folder: child.isFolder)
                if isGoogleNativeDocument(child) {
                    let revision = try await observeGoogleNativeDocument(child, configuration: identity)
                    guard let parent = revision.parents.first?.id, parent == folder.providerID,
                          let modifiedDate = revision.modifiedDate else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    entry.content = try await googleDirectoryExportProof(child)
                    let confirmed = try await observeGoogleNativeDocument(child, configuration: identity)
                    guard revision.sameExportMetadata(as: confirmed) else { throw CloudConnection.failure("cloud_changed") }
                    // Drive can advance a descendant's numeric revision during
                    // a parent-folder move. Bind its native metadata and the
                    // actual export instead of relying on that counter alone.
                    entry.document = Document(title: revision.title, mimeType: revision.mimeType,
                        etag: revision.etag, parent: parent, modifiedDate: modifiedDate)
                } else if !child.isFolder {
                    entry.content = try await verifiedFileSnapshot(child).1
                }
                hash.update(data: try encoder.encode(entry))
                hash.update(data: Data([10]))
                if child.isFolder { try await capture(child, relative: path, depth: depth + 1) }
            }
        }
        try await capture(directory, relative: "", depth: 0)
        return Data(hash.finalize())
    }
    private func googleDirectoryExportProof(_ item: OneDriveItem) async throws -> [String: String] {
        let exported = try await download(item)
        let temporary = exported.deletingLastPathComponent()
        let prefix = "OpenCommander-Remote-"
        guard temporary.deletingLastPathComponent().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path,
              temporary.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(temporary.lastPathComponent.dropFirst(prefix.count))) != nil else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let suffix = (item.name as NSString).pathExtension.lowercased()
        if ["docx", "xlsx", "pptx", "odt", "ods", "odp", "odg"].contains(suffix) {
            let worker = Task.detached {
                try CommanderNativeArchive.zipContentProof(exported, maximumBytes: 256 * 1024 * 1024,
                                                            checkCancellation: Task.checkCancellation)
            }
            let parts = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            return Dictionary(uniqueKeysWithValues: parts.map { ($0.key.base64EncodedString(), $0.value.base64EncodedString()) })
        }
        return try await RemoteContent.snapshotAsync(exported)
    }
    private func renameGoogleNativeDocument(path: String, request: GoogleNativeDocumentRename) async throws -> GoogleNativeDocumentRevision {
        try request.validate()
        let id = UUID().uuidString, connection = try JSONEncoder().encode(profile)
        let target = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let cancellation = cancelTransport
        try Task.checkCancellation()
        let changesListing = request.observationOnly != true
        if changesListing { invalidate() }
        defer { if changesListing { invalidate() } }
        let data: Data = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                send(id, connection, "google-native-rename", path, target, nil) { data, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
        }, onCancel: { cancellation(id) })
        guard data.count <= 8192 else { throw CloudConnection.failure("cloud_limit") }
        return try GoogleNativeDocumentRevision.decode(data, id: request.objectID, directory: request.directory == true)
    }
    struct GoogleNativeRelocationIntent: Codable {
        let endpoint: String
        let account: String
        let sourcePath: String
        let sourceReference: String
        let request: GoogleNativeDocumentRename
        var directorySignature: Data? = nil
        var directoryRecoveryDeletion: Bool? = nil
        var isDirectory: Bool { request.directory == true }
        var destinationParentPath: String {
            request.folderMove?.destinationParentPath ?? (sourcePath as NSString).deletingLastPathComponent
        }
        var validRecoveryDeletion: Bool {
            guard directoryRecoveryDeletion == true else { return true }
            let prefix = ".OpenCommander-Recovery-"
            return isDirectory && request.folderMove == nil && request.destinationName.hasPrefix(prefix) &&
                UUID(uuidString: String(request.destinationName.dropFirst(prefix.count))) != nil
        }
    }
    func renameGoogleNativeDocument(_ item: OneDriveItem, to name: String) async throws -> CloudUndoPayload {
        let intent = try await prepareGoogleNativeRelocation(item, to: name, parentPath: nil, expectedParentID: nil)
        return try await executeGoogleNativeRelocation(intent)
    }
    func moveGoogleNativeDocument(_ item: OneDriveItem, to name: String, parentPath: String,
                                  expectedParentID: String?) async throws -> CloudUndoPayload {
        let intent = try await prepareGoogleNativeRelocation(item, to: name, parentPath: parentPath,
                                                             expectedParentID: expectedParentID)
        return try await executeGoogleNativeRelocation(intent)
    }
    func prepareGoogleDirectoryRecoveryDelete(_ item: OneDriveItem) async throws -> GoogleNativeRelocationIntent {
        guard profile.kind == "drive", item.isFolder else { throw CloudConnection.failure("cloud_invalid") }
        let name = ".OpenCommander-Recovery-" + UUID().uuidString
        var intent = try await prepareGoogleNativeRelocation(item, to: name, parentPath: nil, expectedParentID: nil)
        intent.directoryRecoveryDeletion = true
        return intent
    }
    func recycleGoogleNativeDirectory(_ item: OneDriveItem) async throws -> CloudUndoPayload {
        retainedMove = nil
        let intent = try await prepareGoogleDirectoryRecoveryDelete(item)
        let payload = try await executeGoogleNativeRelocation(intent)
        if let path = payload.current.path { retainedMove = profile.name + ":" + path }
        return payload
    }
    func prepareGoogleNativeRelocation(_ item: OneDriveItem, to name: String, parentPath: String?,
                                       expectedParentID: String?) async throws -> GoogleNativeRelocationIntent {
        let directory = profile.kind == "drive" && item.isFolder
        guard directory || isGoogleNativeDocument(item), let objectID = item.providerID, let version = item.eTag,
              CloudConnection.validName(name) else { throw CloudConnection.failure("cloud_invalid") }
        let original = try Self.relative(core.logicalPath(item.id))
        guard (original as NSString).lastPathComponent == item.name else { throw CloudConnection.failure("cloud_changed") }
        let parent = (original as NSString).deletingLastPathComponent
        let destinationParent = try parentPath.map(Self.relative) ?? parent
        guard name != item.name || parent != destinationParent else { throw CloudConnection.failure("cloud_invalid") }
        let identity = try await configurationIdentity()
        let account = clientID + ":" + identity
        let revisionBeforeMove = try await observeGoogleRelocationItem(item, configuration: identity, directory: directory)
        var request = GoogleNativeDocumentRename(configurationIdentity: identity, objectID: objectID,
            destinationName: name, listingVersion: version, expectedRevision: revisionBeforeMove)
        if directory { request.directory = true }
        if parent != destinationParent {
            func parentProof(_ path: String) async throws -> CloudStorageRoot {
                if path.isEmpty { return try await storageRoot(expectedAccount: account) }
                return try await storageEntry(path, expectedAccount: account)
            }
            let sourceProof = try await parentProof(parent)
            let destinationProof = try await parentProof(destinationParent)
            guard let sourceID = sourceProof.directoryProviderID, let destinationID = destinationProof.directoryProviderID,
                  revisionBeforeMove.parents.map(\.id) == [sourceID],
                  expectedParentID.map({ $0 == destinationID }) != false,
                  sourceProof.namespace == destinationProof.namespace else { throw CloudConnection.failure("cloud_changed") }
            request.folderMove = .init(sourceParentID: sourceID, destinationParentID: destinationID,
                                       destinationParentPath: destinationParent)
        }
        try request.validate()
        let signature = directory ? try await googleDirectorySignature(item, identity: identity) : nil
        return .init(endpoint: clientID, account: account, sourcePath: original, sourceReference: item.id, request: request,
                     directorySignature: signature)
    }
    func executeGoogleNativeRelocation(_ intent: GoogleNativeRelocationIntent) async throws -> CloudUndoPayload {
        let request = intent.request
        try request.validate()
        guard intent.validRecoveryDeletion, intent.endpoint == clientID, intent.account == clientID + ":" + request.configurationIdentity,
              try await configurationIdentity() == request.configurationIdentity else {
            throw CloudConnection.failure("cloud_config_changed")
        }
        let original = intent.sourcePath
        let originalName = (original as NSString).lastPathComponent
        let parent = (original as NSString).deletingLastPathComponent
        guard original.utf8.count <= 4096, CloudConnection.validRelative(original),
              CloudConnection.validName(originalName), !intent.sourceReference.isEmpty,
              intent.sourceReference.utf8.count <= 4096, request.observationOnly != true,
              let expected = request.expectedRevision, request.listingVersion != nil,
              intent.isDirectory ? intent.directorySignature?.count == 32 : intent.directorySignature == nil,
              (intent.isDirectory ? originalName == expected.title : originalName.hasPrefix(expected.title + ".")),
              request.folderMove.map({ $0.sourceParentID == expected.parents.first?.id && $0.destinationParentPath != parent }) != false else {
            throw CloudConnection.failure("cloud_invalid")
        }
        if let signature = intent.directorySignature {
            let folder = try await restoreReference(nil, path: "/" + original)
            guard folder.isFolder, folder.providerID == expected.id,
                  try await googleDirectorySignature(folder, identity: request.configurationIdentity) == signature else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        let revision = try await renameGoogleNativeDocument(path: original, request: request)
        if intent.isDirectory {
            guard let receipt = try await reconcileGoogleNativeRelocation(intent) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return receipt
        }
        return try googleNativeRelocationReceipt(intent, revision: revision)
    }
    private func googleRelocationEntries(in parent: String, named names: Set<String>) async throws -> [String: OneDriveItem] {
        let reference = parent.isEmpty ? nil : try await restoreReference(nil, path: "/" + parent).id
        let expectedKeys = Set(names.map(OneDriveConflictNames.key))
        var observedKeys = Set<String>()
        var entries: [String: OneDriveItem] = [:]
        for item in try await toolChildren(of: reference) {
            let key = OneDriveConflictNames.key(item.name)
            guard expectedKeys.contains(key) else { continue }
            guard names.contains(item.name), observedKeys.insert(key).inserted else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            entries[item.name] = item
        }
        return entries
    }
    /// Called after a request may have reached Drive. Resolve the two pinned
    /// folder paths and observe the native object without attempting a write.
    func reconcileGoogleNativeRelocation(_ intent: GoogleNativeRelocationIntent) async throws -> CloudUndoPayload? {
        let request = intent.request
        try request.validate()
        guard intent.validRecoveryDeletion, intent.endpoint == clientID, intent.account == clientID + ":" + request.configurationIdentity,
              try await configurationIdentity() == request.configurationIdentity,
              intent.isDirectory ? intent.directorySignature?.count == 32 : intent.directorySignature == nil,
              request.folderMove != nil || intent.isDirectory, let original = request.expectedRevision,
              let destinationParentID = request.folderMove?.destinationParentID ?? original.parents.first?.id else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let sourceName = (intent.sourcePath as NSString).lastPathComponent
        let sourceParentPath = (intent.sourcePath as NSString).deletingLastPathComponent
        let targetParentPath = intent.destinationParentPath
        let source: OneDriveItem?, target: OneDriveItem?
        if sourceParentPath == targetParentPath {
            let entries = try await googleRelocationEntries(in: sourceParentPath, named: [sourceName, request.destinationName])
            source = entries[sourceName]
            target = entries[request.destinationName]
        } else {
            source = try await googleRelocationEntries(in: sourceParentPath, named: [sourceName])[sourceName]
            target = try await googleRelocationEntries(in: targetParentPath, named: [request.destinationName])[request.destinationName]
        }
        if let source, source.providerID == original.id, target?.providerID != original.id {
            let actual = try await observeGoogleRelocationItem(source, configuration: request.configurationIdentity,
                                                               directory: intent.isDirectory)
            guard original.matchesServerRevision(actual) else { throw CloudConnection.failure("cloud_undo_changed") }
            return nil
        }
        guard source == nil, let target, target.providerID == original.id,
              let date = original.modifiedDate,
              intent.isDirectory ? sourceName == original.title : sourceName.hasPrefix(original.title + ".")
        else { throw CloudConnection.failure("cloud_undo_changed") }
        let suffix = String(sourceName.dropFirst(original.title.count))
        let actual = try await observeGoogleRelocationItem(target, configuration: request.configurationIdentity,
                                                           directory: intent.isDirectory)
        // A relocation is one conditional metadata change. Another revision,
        // modified content, a different object, or a substituted path cannot
        // corroborate this specific lost response.
        guard request.destinationName == actual.title + suffix, actual.parents.map(\.id) == [destinationParentID],
              actual.mimeType == original.mimeType, actual.modifiedDate == date,
              actual.isNextVersion(after: original),
              intent.isDirectory || actual.etag != original.etag || actual.title == original.title else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        if let signature = intent.directorySignature {
            guard try await googleDirectorySignature(target, identity: request.configurationIdentity) == signature,
                  try await observeGoogleRelocationItem(target, configuration: request.configurationIdentity,
                                                        directory: true) == actual else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        return try googleNativeRelocationReceipt(intent, revision: actual)
    }
    private func googleNativeRelocationReceipt(_ intent: GoogleNativeRelocationIntent,
                                               revision: GoogleNativeDocumentRevision) throws -> CloudUndoPayload {
        let request = intent.request
        let originalName = (intent.sourcePath as NSString).lastPathComponent
        let path = "/" + [intent.destinationParentPath, request.destinationName]
            .filter { !$0.isEmpty }.joined(separator: "/")
        var current = CloudUndoPayload.Object(id: intent.sourceReference, name: request.destinationName, path: path,
                                             parent: nil, parentPath: nil, content: [:])
        current.providerID = request.objectID
        var payload = CloudUndoPayload(endpoint: intent.endpoint, account: intent.account,
            kind: "googleNativeRename", current: current, originalName: originalName)
        if let move = request.folderMove {
            payload.originalParent = move.sourceParentID
            payload.originalParentPath = "/" + (intent.sourcePath as NSString).deletingLastPathComponent
        }
        payload.googleNativeDocumentRevision = try JSONEncoder().encode(revision)
        payload.googleDirectorySignature = intent.directorySignature
        try payload.validate()
        return payload
    }
    func recycleGoogleNativeDocument(_ item: OneDriveItem) async throws -> CloudUndoPayload {
        retainedMove = nil
        let intent = GoogleNativeRetention(nonce: UUID(), account: try await accountIdentity(),
            path: try core.logicalPath(item.id), original: try await observeGoogleNativeDocument(item))
        guard let payload = try await retainGoogleNativeDocument(intent) else { throw CloudConnection.failure("cloud_changed") }
        if let path = payload.current.path { retainedMove = profile.name + ":" + path }
        return payload
    }
    struct GoogleNativeRetention: Codable, Equatable {
        let nonce: UUID
        let account: String
        let path: String
        let original: GoogleNativeDocumentRevision
    }
    /// Reconciles a previously issued retention intent using the same Google
    /// object. A caller recovering a lost reply can forbid a new mutation.
    func retainGoogleNativeDocument(_ intent: GoogleNativeRetention, mayMutate: Bool = true) async throws -> CloudUndoPayload? {
        let path = try Self.relative(intent.path)
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let extensionName = (name as NSString).pathExtension
        let recoveryTitle = ".OpenCommander-Recovery-" + intent.nonce.uuidString
        let recoveryName = recoveryTitle + "." + extensionName
        guard profile.kind == "drive", !extensionName.isEmpty, CloudConnection.validName(name),
              CloudConnection.validName(recoveryName), name.hasPrefix(intent.original.title + "."),
              !intent.original.labels.trashed,
              OneDriveConflictNames.key(name) != OneDriveConflictNames.key(recoveryName) else {
            throw CloudConnection.failure("cloud_changed")
        }
        try intent.original.validate(id: intent.original.id)
        let identity = try await configurationIdentity()
        guard intent.account == clientID + ":" + identity else { throw CloudConnection.failure("cloud_undo_account") }
        let storage = try await (parent.isEmpty ? storageRoot(expectedAccount: intent.account) :
            storageEntry(parent, expectedAccount: intent.account))
        guard storage.directoryProviderID == intent.original.parents.first?.id else { throw CloudConnection.failure("cloud_changed") }
        let parentID = parent.isEmpty ? nil : try await restoreReference(nil, path: "/" + parent).id
        let listing = try await toolChildren(of: parentID)
        func select(_ alias: String) throws -> OneDriveItem? {
            let matches = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(alias) }
            guard matches.count <= 1, matches.first.map({ $0.name == alias }) != false else {
                throw CloudConnection.failure("cloud_changed")
            }
            return matches.first
        }
        let visible = try select(name)
        let item: OneDriveItem, retained: GoogleNativeDocumentRevision
        if let recovery = try select(recoveryName) {
            guard visible == nil, recovery.providerID == intent.original.id else {
                throw CloudConnection.failure("cloud_changed")
            }
            item = recovery
            retained = try await observeGoogleNativeDocument(recovery)
        } else {
            guard let visible, isGoogleNativeDocument(visible), visible.providerID == intent.original.id else {
                throw CloudConnection.failure("cloud_changed")
            }
            if !mayMutate {
                // Cancel only needs to know whether retention happened.
                // The exact native ID is still visible at the original path
                // in the verified parent. A later edit does not require a write.
                return nil
            }
            item = visible
            let request = GoogleNativeDocumentRename(configurationIdentity: identity, objectID: intent.original.id,
                destinationName: recoveryName, listingVersion: nil, expectedRevision: intent.original)
            retained = try await renameGoogleNativeDocument(path: path, request: request)
        }
        guard retained.title == recoveryTitle, retained.mimeType == intent.original.mimeType,
              retained.parents == intent.original.parents, retained.etag != intent.original.etag,
              retained.version != intent.original.version, !retained.labels.trashed else {
            throw CloudConnection.failure("cloud_changed")
        }
        let recoveryPath = "/" + [parent, recoveryName].filter { !$0.isEmpty }.joined(separator: "/")
        var object = CloudUndoPayload.Object(id: item.id, name: recoveryName, path: recoveryPath,
            parent: nil, parentPath: nil, content: [:])
        object.providerID = retained.id
        var payload = CloudUndoPayload(endpoint: clientID, account: intent.account,
            kind: "googleNativeRename", current: object, originalName: name)
        payload.googleNativeDocumentRevision = try JSONEncoder().encode(retained)
        try payload.validate()
        return payload
    }
    /// Verify the displaced directory before touching either public name.
    /// When retrying Undo, the old target might already be restored.
    func googleDirectoryBackupIsRestored(_ payload: CloudUndoPayload, allowRestored: Bool) async throws -> Bool {
        try payload.validate()
        guard profile.kind == "drive", payload.kind == "googleNativeRename", payload.endpoint == clientID,
              payload.googleDisplacedDirectory == nil, payload.originalParent == nil,
              let digest = payload.googleDirectorySignature, let revision = payload.googleNativeDocumentRevision,
              let objectID = payload.current.providerID, let path = payload.current.path, let name = payload.originalName else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let identity = try await configurationIdentity()
        guard payload.account == clientID + ":" + identity else { throw CloudConnection.failure("cloud_undo_account") }
        let expected = try GoogleNativeDocumentRevision.decode(revision, id: objectID, directory: true)
        let parent = (try Self.relative(path) as NSString).deletingLastPathComponent
        let entries = try await googleRelocationEntries(in: parent, named: [payload.current.name, name])
        let restored = entries[payload.current.name] == nil
        guard !restored || allowRestored,
              let item = entries[restored ? name : payload.current.name], item.isFolder, item.providerID == objectID else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let observed = try await observeGoogleRelocationItem(item, configuration: identity, directory: true)
        guard observed.parents == expected.parents, observed.modifiedDate == expected.modifiedDate,
              restored ? observed.isNextVersion(after: expected) : observed == expected,
              try await googleDirectorySignature(item, identity: identity) == digest else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return restored
    }
    func undoGoogleNativeRename(_ payload: CloudUndoPayload, checkRestoredSource: Bool = false) async throws {
        try payload.validate()
        if let previous = payload.googleDisplacedDirectory?.first {
            let restored = try await googleDirectoryBackupIsRestored(previous, allowRestored: true)
            var source = payload
            source.googleDisplacedDirectory = nil
            try await undoGoogleRelocation(source, restoredBeside: restored ? previous.current.providerID : nil)
            try await undoGoogleRelocation(previous)
            return
        }
        try await undoGoogleRelocation(payload, checkRestoredSource: checkRestoredSource)
    }
    private func undoGoogleRelocation(_ payload: CloudUndoPayload, checkRestoredSource: Bool = false,
                                      restoredBeside previousID: String? = nil) async throws {
        try payload.validate()
        guard profile.kind == "drive", payload.kind == "googleNativeRename", payload.endpoint == clientID,
              let revision = payload.googleNativeDocumentRevision, let objectID = payload.current.providerID,
              let path = payload.current.path, let name = payload.originalName else { throw CloudConnection.failure("cloud_undo_changed") }
        let identity = try await configurationIdentity()
        guard payload.account == clientID + ":" + identity else { throw CloudConnection.failure("cloud_undo_account") }
        let expected = try GoogleNativeDocumentRevision.decode(revision, id: objectID,
                                                               directory: payload.googleDirectorySignature != nil)
        let relative = try Self.relative(path)
        if let signature = payload.googleDirectorySignature {
            guard let sourceParent = payload.originalParent ?? expected.parents.first?.id else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let currentParent = (relative as NSString).deletingLastPathComponent
            let sourcePath = try payload.originalParentPath.map(Self.relative) ?? currentParent
            let current: OneDriveItem?, restored: OneDriveItem?
            if sourcePath == currentParent {
                let siblings = try await googleRelocationEntries(in: currentParent, named: [payload.current.name, name])
                current = siblings[payload.current.name]
                restored = siblings[name]
            } else {
                current = try await googleRelocationEntries(in: currentParent, named: [payload.current.name])[payload.current.name]
                restored = try await googleRelocationEntries(in: sourcePath, named: [name])[name]
            }
            if let current, current.providerID == expected.id {
                guard current.isFolder, restored == nil else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                let reverse = try await prepareGoogleNativeRelocation(current, to: name, parentPath: "/" + sourcePath,
                                                                      expectedParentID: sourceParent)
                guard reverse.request.expectedRevision == expected, reverse.directorySignature == signature else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                _ = try await executeGoogleNativeRelocation(reverse)
            } else {
                guard current == nil || (previousID != nil && current?.providerID == previousID),
                      let folder = restored, folder.isFolder, folder.providerID == expected.id else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                let observed = try await observeGoogleRelocationItem(folder, configuration: identity, directory: true)
                guard observed.parents.first?.id == sourceParent, observed.modifiedDate == expected.modifiedDate,
                      observed.isNextVersion(after: expected),
                      try await googleDirectorySignature(folder, identity: identity) == signature else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
            }
            return
        }
        if checkRestoredSource {
            guard payload.originalParent == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            let parent = (relative as NSString).deletingLastPathComponent
            let parentID = parent.isEmpty ? nil : try await restoreReference(nil, path: "/" + parent).id
            let entries = try await toolChildren(of: parentID)
            let restored = entries.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }
            if !restored.isEmpty {
                guard restored.count == 1, restored[0].name == name, restored[0].providerID == objectID,
                      !entries.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(payload.current.name) }) else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                let actual = try await observeGoogleNativeDocument(restored[0])
                guard actual.parents == expected.parents, actual.mimeType == expected.mimeType,
                      name.hasPrefix(actual.title + "."), actual.etag != expected.etag else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                return
            }
        }
        var request = GoogleNativeDocumentRename(configurationIdentity: identity, objectID: objectID,
            destinationName: name, listingVersion: nil, expectedRevision: expected)
        if let originalParent = payload.originalParent, let originalPath = payload.originalParentPath {
            request.folderMove = .init(sourceParentID: expected.parents[0].id, destinationParentID: originalParent,
                                       destinationParentPath: try Self.relative(originalPath))
        }
        _ = try await renameGoogleNativeDocument(path: relative, request: request)
    }
    func rename(_ item: OneDriveItem, to name: String) async throws {
        let parent = try await core.metadata(item.id).parentReference?.id
        try await move(item, parent: parent, name: name)
    }
    var supportsProviderRelocation: Bool { profile.kind == "dropbox" || profile.kind == "drive" }
    func move(_ item: OneDriveItem, parent: String?, name: String?) async throws {
        try await moveRecoverably(item, parent: parent, name: name, checkpoint: nil)
    }
    func moveRecoverably(_ item: OneDriveItem, parent: String?, name: String?, checkpoint: UUID?,
                         expectedContent: [String: String]? = nil) async throws {
        try await moveRecoverably(item, parent: parent, name: name, checkpoint: checkpoint,
                                  expectedContent: expectedContent) { _ in () }
    }
    func moveRecoverably<Verification>(_ item: OneDriveItem, parent: String?, name: String?, checkpoint: UUID?,
                                      expectedContent: [String: String]?,
                                      verifyDestination: (OneDriveItem) async throws -> Verification) async throws -> Verification {
        retainedMove = nil
        try await core.validateDestination(parent, excluding: item.id)
        guard let version = item.eTag else { throw CloudConnection.failure("cloud_changed") }
        let current: OneDriveItem
        let snapshot: [String: String]
        if item.isFolder {
            current = try await core.metadata(item.id)
            guard current.eTag == version, current.providerID == item.providerID else { throw CloudConnection.failure("cloud_changed") }
            snapshot = try await core.remoteSnapshot(item)
        } else {
            (current, snapshot) = try await core.verifiedFileSnapshot(item)
        }
        guard expectedContent.map({ $0 == snapshot }) != false else { throw CloudConnection.failure("cloud_changed") }
        let originalProviderID = current.providerID
        let requiresOriginalID = profile.kind == "dropbox" || checkpoint != nil || expectedContent != nil
        if requiresOriginalID, originalProviderID == nil {
            throw CloudConnection.failure("cloud_changed")
        }
        let original = try Self.relative(core.logicalPath(item.id))
        let oldParent = current.parentReference?.id
        let base = (original as NSString).deletingLastPathComponent
        let backupName = ".OpenCommander-Recovery-" + (checkpoint ?? UUID()).uuidString
        let backupPath = [base, backupName].filter { !$0.isEmpty }.joined(separator: "/")
        let backupOperation = current.isFolder ? "copytree" : "copy"
        var savedBackup: OneDriveItem?
        if checkpoint != nil {
            let matches = try await core.toolChildren(of: oldParent).filter {
                OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(backupName)
            }
            guard matches.count <= 1, matches.first.map({ $0.name == backupName && $0.providerID != originalProviderID }) != false else {
                throw CloudConnection.failure("cloud_changed")
            }
            savedBackup = matches.first
            if let existing = savedBackup {
                let partial = try await core.remoteSnapshot(existing)
                if partial != snapshot {
                    // A lost response can leave a subset of the directory.
                    // Only add missing entries; the immutable copy command
                    // and the full readback still protect existing content.
                    guard current.isFolder, existing.isFolder, partial[""] == "directory",
                          partial.allSatisfy({ snapshot[$0.key] == $0.value }) else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    savedBackup = nil
                }
            }
        }
        if savedBackup == nil {
            if current.isFolder, snapshot == ["": "directory"] {
                // A recursive copy can report success without creating an empty root.
                try await core.createFolder(backupName, parent: oldParent)
            } else {
                let id = UUID().uuidString, data = try JSONEncoder().encode(profile), cancellation = cancelTransport
                try await withTaskCancellationHandler(operation: {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        send(id, data, backupOperation, original, backupPath, nil) { _, error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                        }
                    }
                }, onCancel: { cancellation(id) })
            }
            savedBackup = try await core.children(of: oldParent).first(where: { $0.name == backupName })
        }
        retainedMove = profile.name + ":/" + backupPath
        guard let backup = savedBackup,
              try await core.remoteSnapshot(backup) == snapshot else { throw CloudConnection.failure("cloud_changed") }
        try await core.move(item, parent: parent, name: name)
        let moved = try await core.metadata(item.id)
        guard !requiresOriginalID || moved.providerID == originalProviderID else { throw CloudConnection.failure("cloud_changed") }
        let verified = try await verifyDestination(moved)
        // Run the byte proof after the caller's destination identity check.
        guard try await core.remoteSnapshot(moved) == snapshot else { throw CloudConnection.failure("cloud_changed") }
        invalidate()
        return verified
    }
    func recycle(_ item: OneDriveItem) async throws {
        retainedMove = nil
        // A cloud backend may implement move as copy-and-delete. Verify the
        // recoverable original, including every descendant, before and after
        // relocating it. Unsupported native exports fail before any mutation.
        let snapshot = try await core.remoteSnapshot(item)
        do {
            try await core.recycleUnchanged(item, snapshot: snapshot)
            retainedMove = core.moveBackupLocation
        } catch { retainedMove = core.moveBackupLocation; throw error }
    }
    func moveToProviderTrash(_ item: OneDriveItem, expectedConfiguration: String? = nil) async throws {
        guard item.root == nil, item.deleted == nil, !item.isOnlineLink,
              let version = item.eTag, let providerID = item.providerID,
              CloudTrashSelection.validProviderID(providerID) else {
            throw CloudConnection.failure("cloud_changed")
        }
        let path = try Self.relative(core.logicalPath(item.id))
        guard !path.isEmpty, path.split(separator: "/").last.map(String.init) == item.name else {
            throw CloudConnection.failure("cloud_changed")
        }
        let identity = try await configurationIdentity()
        guard expectedConfiguration == nil || expectedConfiguration == identity else { throw CloudConnection.failure("cloud_config_changed") }
        let target = CloudTrashSelection(configurationIdentity: identity, providerID: providerID,
                                         version: version, directory: item.isFolder)
        let request = try JSONEncoder().encode(profile)
        let proof = String(decoding: try JSONEncoder().encode(target), as: UTF8.self)
        let id = UUID().uuidString, cancel = cancelTransport
        try Task.checkCancellation()
        invalidate()
        defer { invalidate() }
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                send(id, request, "provider-trash", path, proof, nil) { _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
        }, onCancel: { cancel(id) })
    }
    func upload(_ url: URL, parent: String?) async throws { try await core.upload(url, parent: parent) }
    func uploadTreeLeaf(_ url: URL, parent: String?, tree: UUID) async throws {
        try await core.upload(url, parent: parent, temporaryPrefix: CloudTreeUploadNames.temporaryPrefix(tree))
    }
    // The upload journal has already verified the owned private object's ID,
    // bytes and physical parent. Publishing that object must preserve its ID;
    // an ordinary user Move would also create a redundant recovery copy.
    func publishOwnedUpload(_ item: OneDriveItem, parent: String?, name: String) async throws {
        try await core.move(item, parent: parent, name: name)
        invalidate()
    }
    func uploadTree(_ url: URL, parent: String?) async throws { try await core.uploadTree(url, parent: parent) }
    func download(_ item: OneDriveItem) async throws -> URL { try await core.download(item) }
    func downloadListedVersion(_ item: OneDriveItem) async throws -> URL { try await core.downloadListedVersion(item) }
    func downloadPreview(_ item: OneDriveItem, limits: OnlinePreviewLimits) async throws -> URL { try await core.downloadPreview(item, limits: limits) }
    func downloadTree(_ item: OneDriveItem) async throws -> URL { try await core.downloadTree(item) }
    func downloadTree(_ item: OneDriveItem, matching version: [String: String],
                      progress: ((Int64, Int) -> Void)? = nil,
                      checkpoint: (any CloudFolderDownloadStaging)? = nil) async throws -> URL {
        var remaining = version
        let payload = try await core.downloadTree(item, progress: progress, checkpoint: checkpoint) { entry, path in
            guard let expected = remaining.removeValue(forKey: path), let revision = entry.eTag,
                  try CommanderReadOnlySnapshot.entryVersion(entry, revision: revision, providerID: entry.providerID) == expected else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        guard remaining.isEmpty else {
            if checkpoint == nil { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return payload
    }
    func verifiedFileSnapshot(_ item: OneDriveItem) async throws -> (OneDriveItem, [String: String]) {
        try await core.verifiedFileSnapshot(item)
    }
    func verifiedListedFileSnapshot(_ item: OneDriveItem) async throws -> (OneDriveItem, [String: String]) {
        try await core.verifiedListedFileSnapshot(item)
    }
    func remoteSnapshot(_ item: OneDriveItem) async throws -> [String: String] { try await core.remoteSnapshot(item) }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String]) async throws { try await core.recycleUnchanged(item, snapshot: snapshot) }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String], recoveryName: String) async throws {
        try await core.recycleUnchanged(item, snapshot: snapshot, recoveryName: recoveryName)
    }
    func hasSavedLogin() throws -> Bool { try profile.validate(); return true }
    func beginLogin() async throws -> OneDriveDeviceCode { throw CloudConnection.failure("cloud_setup_required") }
    func completeLogin(_ code: OneDriveDeviceCode) async throws { throw CloudConnection.failure("cloud_setup_required") }
    func disconnect() throws { invalidate() }
}

/// Resolve each start/retry from current saved settings. No browser instance,
/// credential, login UI or previous job's recovery state is owned by the queue.
@MainActor final class CommanderTransferClientFactory {
    private let clouds: () -> [CloudConnection]
    private let remotes: () -> [RemoteConnection]
    private let nativeID: () -> String
    private let cloudBrowser: @MainActor (CloudConnection) -> CloudFileClient
    private let nativeBrowser: @MainActor (String) -> OneDriveClient
    init(clouds: @escaping () -> [CloudConnection] = CloudConnection.load,
         remotes: @escaping () -> [RemoteConnection] = RemoteConnection.load,
         nativeID: @escaping () -> String = {
             UserDefaults.commander.string(forKey: "OneDriveApplicationClientID") ?? Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID") as? String ?? ""
         }, cloudBrowser: @escaping @MainActor (CloudConnection) -> CloudFileClient = { CloudFileClient.browserClient($0) },
         nativeBrowser: @escaping @MainActor (String) -> OneDriveClient = { OneDriveClient.browserClient(clientID: $0) }) {
        self.clouds = clouds; self.remotes = remotes; self.nativeID = nativeID
        self.cloudBrowser = cloudBrowser; self.nativeBrowser = nativeBrowser
    }
    func client(_ endpoint: String) throws -> any CommanderOnlineClient {
        if endpoint.hasPrefix("cloud:") {
            let values = clouds()
            guard values.count <= 100 else { throw CloudConnection.failure("cloud_undo_account") }
            let matches = values.filter { "cloud:" + $0.id == endpoint }
            guard matches.count == 1, let profile = matches.first else { throw CloudConnection.failure("cloud_undo_account") }
            try profile.validate()
            return cloudBrowser(profile).independentTransferClient()
        }
        if endpoint.hasPrefix("remote:") {
            let values = remotes()
            guard values.count <= 100 else { throw CloudConnection.failure("cloud_undo_account") }
            let matches = values.filter { "remote:" + $0.id == endpoint }
            guard matches.count == 1, let profile = matches.first else { throw CloudConnection.failure("cloud_undo_account") }
            try profile.validate()
            return RemoteFileClient(profile)
        }
        guard OneDriveClient.validClientID(endpoint), endpoint == nativeID() else { throw CloudConnection.failure("cloud_undo_account") }
        return nativeBrowser(endpoint).independentTransferClient()
    }
}

#endif
