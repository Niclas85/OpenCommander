import Foundation
import CFNetwork
import Security
import CryptoKit
import UniformTypeIdentifiers

@MainActor protocol CloudFolderDownloadStaging {
    var payload: URL { get }
    func verifyVersion(_ item: OneDriveItem, path: String, providerID: String) throws -> String
    func visitDirectory(_ url: URL, path: String) throws
    func restoreFile(_ url: URL, path: String) async throws -> Int64?
    func retainFile(_ source: URL, at url: URL, path: String) async throws -> Int64
}

struct OneDriveItem: Decodable {
    struct Marker: Decodable {}
    struct File: Decodable { var mimeType: String? = nil }
    struct Folder: Decodable { let childCount: Int? }
    struct ParentReference: Decodable { let id: String?; var driveId: String? = nil }
    let id: String
    let name: String
    let size: Int64?
    let folder: Folder?
    let lastModifiedDateTime: String?
    let eTag: String?
    var parentReference: ParentReference? = nil
    var root: [String: String]? = nil
    var cTag: String? = nil
    var deleted: Marker? = nil
    var remoteItem: Marker? = nil
    var file: File? = nil
    var createdDateTime: String? = nil
    // Server object identity for path-backed cloud transports, never a UI alias.
    var providerID: String? = nil
    // Path-backed listings can supply a synthetic tag derived from dates and size.
    var thumbnailVersionIsMetadataOnly: Bool? = nil
    var providerRevision: String? = nil
    var isFolder: Bool { folder != nil }
    var canReceiveDrop: Bool { isFolder && deleted == nil && remoteItem == nil }
    var isOnlineLink: Bool {
        // rclone Drive joins the target and shortcut IDs with a tab.
        remoteItem != nil || providerID?.contains("\t") == true || name.lowercased().hasSuffix(".rclonelink")
    }
    var canCalculateFolderSize: Bool { isFolder && deleted == nil && !isOnlineLink }
    var thumbnailVersion: String? { cTag ?? eTag ?? lastModifiedDateTime }
    var thumbnailCacheVersion: String? {
        guard thumbnailVersionIsMetadataOnly != true else { return nil }
        if let cTag, !cTag.isEmpty { return cTag }
        if let eTag, !eTag.isEmpty { return eTag }
        return nil
    }
    func matchesContentSelection(_ listed: OneDriveItem) -> Bool {
        guard id == listed.id, name == listed.name, !isFolder, !listed.isFolder,
              size == listed.size, providerID == listed.providerID,
              let expected = listed.cTag ?? listed.eTag else { return false }
        return (listed.cTag == nil ? eTag : cTag) == expected
    }
    var canShare: Bool {
        root == nil && deleted == nil && !isOnlineLink && !name.isEmpty
    }

    func canShareFromMenu(selectedIDs: Set<String>) -> Bool {
        canShare && selectedIDs == [id]
    }

    var nativeShareDriveID: String? {
        guard canShare, OneDriveStorageResolver.validID(id), eTag?.isEmpty == false,
              let drive = parentReference?.driveId, OneDriveStorageResolver.validID(drive),
              let parent = parentReference?.id, OneDriveStorageResolver.validID(parent) else { return nil }
        return drive
    }

    func matchesPropertiesEntry(_ current: Self) -> Bool {
        guard id == current.id, name == current.name, isFolder == current.isFolder,
              deleted == nil, current.deleted == nil,
              providerID.map({ $0 == current.providerID }) != false else { return false }
        if let parent = parentReference?.id, let currentParent = current.parentReference?.id, parent != currentParent { return false }
        if let drive = parentReference?.driveId, let currentDrive = current.parentReference?.driveId, drive != currentDrive { return false }
        return true
    }
}

enum OnlineDisplayPolicy {
    private static let dateLock = NSLock()
    private static let fractionalParser: ISO8601DateFormatter = {
        let value = ISO8601DateFormatter(); value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return value
    }()
    private static let wholeParser = ISO8601DateFormatter()
    private static let columnFormatter: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.calendar = Calendar(identifier: .gregorian)
        value.timeZone = .autoupdatingCurrent
        value.dateFormat = "yyyy-MM-dd HH:mm"
        return value
    }()
    static func visible(_ name: String, hidden: Bool) -> Bool { hidden || !name.hasPrefix(".") }
    static func localDate(_ date: Date) -> String {
        dateLock.lock(); defer { dateLock.unlock() }
        return columnFormatter.string(from: date)
    }
    static func modifiedDate(_ value: String?) -> String {
        guard let value, value.utf8.count <= 64 else { return "—" }
        dateLock.lock(); defer { dateLock.unlock() }
        guard let date = fractionalParser.date(from: value) ?? wholeParser.date(from: value) else { return "—" }
        return columnFormatter.string(from: date)
    }
}

struct OneDriveDeviceCode: Decodable {
    let device_code: String
    let user_code: String
    let verification_uri: String
    let expires_in: Int
    let interval: Int?
    var session: UUID? = nil
    var expiry: ContinuousClock.Instant? = nil

    private enum CodingKeys: String, CodingKey {
        case device_code, user_code, verification_uri, expires_in, interval
    }

    var verificationURL: URL? {
        guard let components = URLComponents(string: verification_uri),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host == "microsoft.com" || host.hasSuffix(".microsoft.com"),
              components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil else { return nil }
        return components.url
    }
}

enum OneDriveFailure: LocalizedError, CustomNSError {
    case message(String)
    case signInRequired
    case nameConflict
    case temporarilyUnavailable(Int, retryAfter: TimeInterval = 10)
    case listingConnection(retryAfter: TimeInterval)
    static var errorDomain: String { HistoryFailure.oneDriveDomain }
    var errorCode: Int {
        switch self {
        case .message: return 0
        case .signInRequired: return 401
        case .nameConflict: return 409
        case .temporarilyUnavailable(let status, _): return status
        case .listingConnection: return NSURLErrorNotConnectedToInternet
        }
    }
    var errorUserInfo: [String: Any] {
        errorDescription.map { [NSLocalizedDescriptionKey: $0] } ?? [:]
    }
    var listingRetryAfter: TimeInterval? {
        switch self {
        case .temporarilyUnavailable(_, let delay), .listingConnection(let delay): return delay
        default: return nil
        }
    }
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        let german = L10n.resolvedLanguage(L10n.currentLanguage) == "de"
        if case .signInRequired = self {
            return HistoryFailure.oneDriveSignInMessage
        }
        if case .temporarilyUnavailable(let status, _) = self {
            return german ? "OneDrive ist momentan nicht verfügbar oder begrenzt die Abfragen (HTTP \(status)). Bitte etwas warten und erneut laden. Schreibaktionen wurden nicht automatisch wiederholt."
                : "OneDrive is temporarily unavailable or limiting requests (HTTP \(status)). Wait and reload. Changes were not automatically retried."
        }
        if case .listingConnection = self { return L10n.get("cloud_request_failed") }
        return german ? "Am OneDrive-Ziel ist bereits ein Element mit diesem Namen vorhanden. Die vorhandene Datei wurde nicht ersetzt. Aktualisiere den Ordner und wähle beim Kopieren ‚Beide behalten‘ oder ‚Überspringen‘. Bei Ordnern können bereits kopierte Teile vorhanden sein."
            : "An item with this name already exists in OneDrive. The existing file was not replaced. Refresh the folder and choose Keep Both or Skip when copying. A folder transfer may already have copied some items."
    }
}

enum OneDriveConflictNames {
    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
    }
    static func available(_ name: String, folder: Bool, existing: [String]) -> String {
        let names = Set(existing.map(key))
        guard names.contains(key(name)) else { return name }
        let ext = folder ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var index = 2
        while true {
            let number = " (\(index))"
            let suffix = number + (ext.isEmpty ? "" : "." + ext)
            // An unusually long extension may itself occupy the entire name
            // budget. In that case number the bounded whole name instead.
            let candidate = suffix.count >= 255
                ? String(name.prefix(255 - number.count)) + number
                : String(stem.prefix(255 - suffix.count)) + suffix
            if !names.contains(key(candidate)) { return candidate }
            index += 1
        }
    }
}

protocol OneDriveTokenStore {
    func prepareForLogin() throws
    func read(clientID: String) throws -> String?
    func write(_ token: String?, clientID: String) throws
}

extension OneDriveTokenStore {
    func prepareForLogin() throws {}
}

private class OneDriveRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = OneDriveClient.allowedRedirect(from: task.originalRequest?.url, to: request.url)
        completionHandler(allowed ? request : nil)
    }
}

struct OneDriveKeychain: OneDriveTokenStore {
#if targetEnvironment(macCatalyst)
    private static let applicationIdentifier: String? = {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        for key in ["application-identifier", "com.apple.application-identifier"] {
            if let identifier = SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? String,
               !identifier.isEmpty, !identifier.contains("*") { return identifier }
        }
        return nil
    }()
#endif

    func prepareForLogin() throws {
#if targetEnvironment(macCatalyst)
        // A locally re-signed preview can launch without a Keychain identity.
        // Detect that before starting a device sign-in it cannot save.
        guard Self.applicationIdentifier != nil else { throw Self.failure(errSecMissingEntitlement) }
#endif
    }

    private static func failure(_ status: OSStatus) -> Error {
        if status == errSecInteractionNotAllowed || status == errSecNotAvailable {
            return CloudProviderErrors.temporary("cloud_keychain_waiting")
        }
        let german = L10n.resolvedLanguage(L10n.currentLanguage) == "de"
        if status == errSecMissingEntitlement {
            return OneDriveFailure.message(german
                ? "Diese OpenCommander-Version hat keinen Schlüsselbundzugriff. Öffne die offiziell installierte App unter «Programme» und verbinde OneDrive dort."
                : "This build of OpenCommander cannot access Keychain. Open the official app in Applications and connect OneDrive there.")
        }
        return OneDriveFailure.message(german
            ? "OpenCommander konnte auf die OneDrive-Anmeldung im Schlüsselbund nicht zugreifen (Fehler \(status))."
            : "OpenCommander could not access the OneDrive sign-in in Keychain (error \(status)).")
    }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: CommanderProfile.alternate.map { $0.namespace + ".OneDrive" } ?? "OpenCommander.OneDrive",
         kSecAttrAccount as String: id]
    }
    func read(clientID: String) throws -> String? {
        var q = query(clientID)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.failure(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw Self.failure(errSecDecode)
        }
        return value
    }
    func write(_ token: String?, clientID: String) throws {
        let q = query(clientID)
        guard let token else {
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Self.failure(status)
            }
            return
        }
        let data = Data(token.utf8)
        let attributes = [kSecValueData as String: data] as CFDictionary
        var status = SecItemUpdate(q as CFDictionary, attributes)
        if status == errSecItemNotFound {
            var insertion = q
            insertion[kSecValueData as String] = data
            insertion[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
#if targetEnvironment(macCatalyst)
            // Store new items in the signed app's private group. Reads and
            // updates continue to find existing items in entitled groups.
            insertion[kSecAttrAccessGroup as String] = Self.applicationIdentifier
#endif
            status = SecItemAdd(insertion as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(q as CFDictionary, attributes)
            }
        }
        guard status == errSecSuccess else { throw Self.failure(status) }
    }
}

/// Public-client OAuth. No browser cookies, passwords or client secrets are read.
/// Refresh credentials stay in Keychain; Graph bearer tokens are sent only to graph.microsoft.com.
@MainActor protocol CommanderOnlineClient: AnyObject {
    var clientID: String { get }
    var moveBackupLocation: String? { get }
    func accountIdentity() async throws -> String
    func persistentPath(_ id: String?) throws -> String?
    func restoreReference(_ id: String?, path: String?) async throws -> OneDriveItem
    func validFileName(_ name: String) -> Bool
    func children(of id: String?) async throws -> [OneDriveItem]
    func browserListing(of id: String?) async throws -> OnlineBrowserListing
    func toolChildren(of id: String?) async throws -> [OneDriveItem]
    // A nil row contributes a read error without exposing it for traversal.
    func folderSizeChildren(of id: String) async throws -> [OneDriveItem?]
    func metadata(_ id: String?) async throws -> OneDriveItem
    func createFolder(_ name: String, parent: String?) async throws
    func rename(_ item: OneDriveItem, to name: String) async throws
    func move(_ item: OneDriveItem, parent: String?, name: String?) async throws
    func recycle(_ item: OneDriveItem) async throws
    func validateDestination(_ parent: String?, excluding itemID: String) async throws
    func upload(_ url: URL, parent: String?) async throws
    func uploadTree(_ url: URL, parent: String?) async throws
    func resumePendingUpload(_ url: URL, parent: String?) async throws -> Bool
    func download(_ item: OneDriveItem) async throws -> URL
    func downloadListedVersion(_ item: OneDriveItem) async throws -> URL
    func downloadPreview(_ item: OneDriveItem, limits: OnlinePreviewLimits) async throws -> URL
    func downloadTree(_ item: OneDriveItem) async throws -> URL
    func remoteSnapshot(_ item: OneDriveItem) async throws -> [String: String]
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String]) async throws
    func hasSavedLogin() throws -> Bool
    func beginLogin() async throws -> OneDriveDeviceCode
    func completeLogin(_ code: OneDriveDeviceCode) async throws
    func disconnect() throws
}
extension CommanderOnlineClient {
    func freshNavigationChildren(of id: String?) async throws -> [OneDriveItem] {
        let listing = try await browserListing(of: id)
        try Task.checkCancellation()
        guard listing.cachedAt == nil else {
            throw listing.staleFailure ?? CloudProviderErrors.temporary("cloud_temporarily_unavailable", cooldown: listing.retryAfter)
        }
        return listing.items
    }
    func savedFolder(named name: String, under parent: String?) async throws -> (folder: OneDriveItem, siblings: [OneDriveItem]) {
        let siblings = try await freshNavigationChildren(of: parent)
        let matches = siblings.filter { $0.name == name }
        guard matches.count == 1, let folder = matches.first, folder.canReceiveDrop else {
            throw CloudConnection.failure("cloud_saved_folder_missing")
        }
        return (folder, siblings)
    }
    func downloadListedVersion(_ item: OneDriveItem) async throws -> URL {
        guard try await metadata(item.id).matchesContentSelection(item) else {
            throw CloudConnection.failure("cloud_changed")
        }
        let url = try await download(item)
        do {
            guard try await metadata(item.id).matchesContentSelection(item) else {
                throw CloudConnection.failure("cloud_changed")
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw error
        }
    }
    func downloadPreview(_ item: OneDriveItem, limits: OnlinePreviewLimits) async throws -> URL {
        try limits.validate(item.size)
        return try await limits.run { limits in
            let url = try await (limits.requiresListedVersion ? self.downloadListedVersion(item) : self.download(item))
            do {
                try limits.validate(Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1))
                return url
            }
            catch { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); throw error }
        }
    }
    func resumePendingUpload(_ url: URL, parent: String?) async throws -> Bool { false }
    func accountIdentity() async throws -> String { clientID + ":" + (try await metadata(nil)).id }
    func persistentPath(_ id: String?) throws -> String? { nil }
    func restoreReference(_ id: String?, path: String?) async throws -> OneDriveItem { try await metadata(id) }
    func validFileName(_ name: String) -> Bool { OneDriveClient.validName(name) }
    func browserListing(of id: String?) async throws -> OnlineBrowserListing {
        OnlineBrowserListing(items: try await children(of: id), cachedAt: nil, warning: nil)
    }
    func toolChildren(of id: String?) async throws -> [OneDriveItem] { try await children(of: id) }
    func folderSizeChildren(of id: String) async throws -> [OneDriveItem?] { try await toolChildren(of: id).map(Optional.some) }
    var moveBackupLocation: String? { nil }
    func metadata() async throws -> OneDriveItem { try await metadata(nil) }
    func children() async throws -> [OneDriveItem] { try await children(of: nil) }
}

struct OnlineBrowserListing {
    let items: [OneDriveItem]
    let cachedAt: Date?
    let warning: String?
    var warningKey: String? = nil
    var retryAfter: TimeInterval? = nil
    var staleFailure: Error? = nil
    var hidesNameCollisions = false

    var displayWarning: String? {
        let primary = warningKey.map { L10n.get($0) } ?? warning
        guard hidesNameCollisions, warningKey != "cloud_ambiguous_names_hidden" else { return primary }
        return [primary, L10n.get("cloud_ambiguous_names_hidden")].compactMap { $0 }.joined(separator: "\n")
    }
}

/// Preview-only budgets never restrict normal copy, move or export operations.
enum OnlineFileOpenIntent {
    case preview, open, chooseApplication

    static func isMedia(_ item: OneDriveItem) -> Bool {
        guard !item.isFolder,
              let type = UTType(filenameExtension: (item.name as NSString).pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio)
    }

    func opensSavedCopy(_ item: OneDriveItem) -> Bool {
        self == .chooseApplication || (self == .open && !Self.isMedia(item))
    }

    @MainActor func download(_ item: OneDriveItem, using client: any CommanderOnlineClient,
                             previewLimits: OnlinePreviewLimits) async throws -> URL {
        if opensSavedCopy(item) { return try await client.download(item) }
        return try await client.downloadPreview(item, limits: previewLimits)
    }
}

struct OnlinePreviewLimits: Sendable {
    typealias Progress = @Sendable (Int64, Int64) -> Void
    let maximumBytes: Int64
    let timeout: TimeInterval
    let stallTimeout: TimeInterval
    var reportProgress: Progress? = nil
    var isThumbnail = false
    var requiresListedVersion = false
    var reportFailure: (@MainActor @Sendable (Error) -> Void)? = nil
    static func forName(_ name: String) -> Self {
        let fileExtension = (name as NSString).pathExtension.lowercased()
        let image = UTType(filenameExtension: fileExtension)?.conforms(to: .image) == true
        return Self(maximumBytes: Int64(image ? 128 : 2048) * 1024 * 1024,
                    timeout: image ? 180 : 900, stallTimeout: 30)
    }
    func validate(_ size: Int64?) throws {
        if let size, size > maximumBytes {
            throw OneDriveFailure.message(String(format: L10n.get("preview_size_limit"), maximumBytes / (1024 * 1024)))
        }
    }
    @MainActor func run(_ operation: @escaping @MainActor (Self) async throws -> URL) async throws -> URL {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout <= Double(Int32.max) else { throw OnlinePreviewRequest.timeoutFailure }
        let deadline = ContinuousClock.now.advanced(by: .seconds(max(0.001, timeout)))
        let request = OnlinePreviewRequest(waitsForTransport: isThumbnail)
        var activeLimits = self
        activeLimits.reportFailure = { [weak request] error in request?.finish(.failure(error)) }
        return try await request.result(until: deadline) { [activeLimits] in
            try await operation(activeLimits)
        }
    }
}

/// The preview can close while a provider still owns its temporary download.
/// Only the winning result is handed to the pane. A late result is discarded
/// after the provider returns, when its staging directory is no longer in use.
@MainActor private final class OnlinePreviewRequest {
    private let waitsForTransport: Bool
    private var waiting: CheckedContinuation<Result<URL, Error>, Never>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    init(waitsForTransport: Bool) {
        self.waitsForTransport = waitsForTransport
    }

    static var timeoutFailure: OneDriveFailure {
        .message(L10n.get("preview_timeout"))
    }

    func result(until deadline: ContinuousClock.Instant,
                operation: @escaping @MainActor () async throws -> URL) async throws -> URL {
        let result: Result<URL, Error> = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .failure(CancellationError()))
                    return
                }
                waiting = continuation
                worker = Task {
                    defer { worker = nil }
                    do {
                        try Task.checkCancellation()
                        let url = try await operation()
                        if ContinuousClock.now >= deadline {
                            Self.discard(url)
                            finish(.failure(Self.timeoutFailure))
                        } else {
                            finish(.success(url))
                        }
                    } catch { finish(.failure(error)) }
                }
                timer = Task {
                    do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                    finish(.failure(Self.timeoutFailure))
                }
            }
        }, onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        })
        // A background thumbnail occupies a shared slot until its transport
        // has stopped. Foreground previews can report their result earlier.
        if waitsForTransport { await worker?.value }
        let url = try result.get()
        if Task.isCancelled {
            Self.discard(url)
            throw CancellationError()
        }
        return url
    }

    func finish(_ result: Result<URL, Error>) {
        guard let waiting else {
            if case .success(let url) = result { Self.discard(url) }
            return
        }
        self.waiting = nil
        worker?.cancel()
        if !waitsForTransport { worker = nil }
        timer?.cancel(); timer = nil
        waiting.resume(returning: result)
    }

    private static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private final class OneDrivePreviewDownloadGuard: OneDriveRedirectGuard, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limits: OnlinePreviewLimits
    private let listedBytes: Int64?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    // URLSession delivers these callbacks on the session's serial delegate queue.
    private var staged: (URL, URLResponse)?
    private var validationError: Error?

    init(_ limits: OnlinePreviewLimits, listedBytes: Int64?) {
        self.limits = limits
        self.listedBytes = listedBytes
    }

    func download(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        // Use a session delegate and no completion-handler download API so
        // Foundation delivers the download progress and byte-budget callbacks.
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let transfer = OneDriveMeasuredDownload()
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                transfer.start(session.downloadTask(with: request))
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard validationError == nil else { return }
        do {
            try limits.validate(max(totalBytesWritten, totalBytesExpectedToWrite))
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (listedBytes ?? 0)
            if total > 0 { limits.reportProgress?(min(totalBytesWritten, total - 1), total) }
        } catch {
            validationError = error
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard validationError == nil else { return }
        do {
            try limits.validate(Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1))
            guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
            let retained = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDrive-Body-" + UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: retained)
            staged = (retained, response)
        } catch {
            validationError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = lock.withLock {
            let waiting = self.continuation
            self.continuation = nil
            return waiting
        }
        if let error = validationError ?? error {
            if let staged { try? FileManager.default.removeItem(at: staged.0) }
            continuation?.resume(throwing: error)
        } else if let staged {
            continuation?.resume(returning: staged)
        } else {
            continuation?.resume(throwing: URLError(.badServerResponse))
        }
        staged = nil
    }
}

private final class OneDriveMeasuredDownload: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cancelled = false

    var bytes: Int64 { lock.withLock { task?.countOfBytesReceived ?? 0 } }

    func start(_ task: URLSessionDownloadTask) {
        lock.withLock {
            self.task = task
            if cancelled { task.cancel() }
            else { task.resume() }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            task?.cancel()
        }
    }
}

@MainActor final class OneDriveClient: CommanderOnlineClient {
    static let listingChanged = Notification.Name("OpenCommander.OneDriveListingChanged")
    let clientID: String
    private let session: URLSession
    private let store: OneDriveTokenStore
    private let downloadPreviewFile: (URL, OnlinePreviewLimits, Int64?) async throws -> (URL, URLResponse)
    private let retrySleep: (TimeInterval) async throws -> Void
    private let monotonicNow: () -> TimeInterval
    private final class Authentication {
        var accessToken: String?
        var expiresAt = Date.distantPast
        var sessionGeneration = UUID()
        var loginInProgress = false
        var refreshTask: Task<String, Error>?
        var refreshID: UUID?
        var refreshCooldown: (generation: UUID, status: Int, until: TimeInterval)?
        var readRevision = 0
        var listingRoot: (id: String, session: UUID)?
        var recycledItems: [String: (session: UUID, until: TimeInterval)] = [:]
    }
    private var authentication = Authentication()
    private let suppliedDownload: ((URL) async throws -> (URL, URLResponse))?
    private var accessToken: String? { get { authentication.accessToken } set { authentication.accessToken = newValue } }
    private var expiresAt: Date { get { authentication.expiresAt } set { authentication.expiresAt = newValue } }
    private var sessionGeneration: UUID { get { authentication.sessionGeneration } set { authentication.sessionGeneration = newValue } }
    private var loginInProgress: Bool { get { authentication.loginInProgress } set { authentication.loginInProgress = newValue } }
    private var refreshTask: Task<String, Error>? { get { authentication.refreshTask } set { authentication.refreshTask = newValue } }
    private var refreshID: UUID? { get { authentication.refreshID } set { authentication.refreshID = newValue } }
    private var localReadRevision = -1
    private var reportsBackgroundAuthorizationLoss = false
    private let readTimeout: TimeInterval
    // Calendar time is presentation only. Cache age and retry budgets must not
    // change when the user's clock is corrected while a request is in flight.
    private var listingCache: [String: (items: [OneDriveItem], date: Date, elapsed: TimeInterval)] = [:]
    private let sharedListings = SharedDirectoryReads<[OneDriveItem]>()
    private final class WeakClient { weak var value: OneDriveClient?; init(_ value: OneDriveClient) { self.value = value } }
    private final class WeakAuthentication {
        weak var value: Authentication?
        init(_ value: Authentication) { self.value = value }
    }
    private static var browserClients: [String: WeakClient] = [:]
    private static var browserAuthentications: [String: WeakAuthentication] = [:]
    static func browserClient(clientID: String, make: (() -> OneDriveClient)? = nil) -> OneDriveClient {
        if let client = browserClients[clientID]?.value { return client }
        browserClients = browserClients.filter { $0.value.value != nil }
        browserAuthentications = browserAuthentications.filter { $0.value.value != nil }
        let client = make?() ?? OneDriveClient(clientID: clientID)
        precondition(client.clientID == clientID)
        if let shared = browserAuthentications[clientID]?.value { client.authentication = shared }
        else { browserAuthentications[clientID] = WeakAuthentication(client.authentication) }
        browserClients[clientID] = WeakClient(client)
        return client
    }
    private enum ListingInterruption {
        case http(Int), connection
    }
    private var listingCooldown: [String: (until: TimeInterval, reason: ListingInterruption)] = [:]
    /// Transfers get independent recovery/cancellation/cache state while sharing
    /// the existing Keychain-backed authentication and one refresh operation.
    func independentTransferClient() -> OneDriveClient {
        let value = OneDriveClient(clientID: clientID, session: session, store: store,
            downloadFile: suppliedDownload, retrySleep: retrySleep, monotonicNow: monotonicNow, readTimeout: readTimeout)
        value.authentication = authentication
        value.reportsBackgroundAuthorizationLoss = true
        // This is persistent host configuration, not a worker's active session.
        value.uploadSessionDirectory = uploadSessionDirectory
        value.nativeUndoDirectory = nativeUndoDirectory
        return value
    }
    private func invalidateDisplayReads() {
        authentication.readRevision += 1
        localReadRevision = authentication.readRevision
        sharedListings.invalidate(); listingCache.removeAll(); listingCooldown.removeAll()
    }
    private func invalidateAuthorizationViews(notifySignIn: Bool) {
        // Preserve the requesting listing so it can deliver the typed error.
        authentication.listingRoot = nil
        authentication.readRevision += 1
        if notifySignIn && reportsBackgroundAuthorizationLoss {
            NotificationCenter.default.post(name: Self.listingChanged, object: clientID,
                userInfo: ["accessError": OneDriveFailure.signInRequired])
        }
    }
    private func synchronizeDisplayReads() {
        if localReadRevision != authentication.readRevision {
            sharedListings.invalidate(); listingCache.removeAll(); listingCooldown.removeAll()
            localReadRevision = authentication.readRevision
        }
    }
    private var verifiedListingRootID: String? {
        guard let root = authentication.listingRoot, root.session == sessionGeneration else { return nil }
        return root.id
    }
    private let authority = "https://login.microsoftonline.com/common/oauth2/v2.0/"
    /// Per-worker callback, never shared with authentication or another pane.
    var transferProgress: ((String, Int64, Int64) -> Void)?
    private let graph = "https://graph.microsoft.com/v1.0"
    private let scopes = "Files.ReadWrite offline_access"
    private struct Tokens: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
    }
    private struct OAuthError: Decodable { let error: String }
    private struct Page: Decodable {
        let value: [OneDriveItem]
        let next: String?
        enum CodingKeys: String, CodingKey { case value; case next = "@odata.nextLink" }
    }

    init(clientID: String, session: URLSession? = nil, store: OneDriveTokenStore = OneDriveKeychain(),
         downloadFile: ((URL) async throws -> (URL, URLResponse))? = nil,
         retrySleep: @escaping (TimeInterval) async throws -> Void = { seconds in
             try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
         }, monotonicNow: @escaping () -> TimeInterval = {
             TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
         }, readTimeout: TimeInterval = 30) {
        self.clientID = clientID; self.store = store; self.suppliedDownload = downloadFile
        self.retrySleep = retrySleep
        self.monotonicNow = monotonicNow
        self.readTimeout = readTimeout
        if let session { self.session = session }
        else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = 60
            self.session = URLSession(configuration: configuration, delegate: OneDriveRedirectGuard(), delegateQueue: nil)
        }
        let transport = self.session
        self.downloadPreviewFile = { url, limits, listedBytes in
            // Preserve dependency injection; its result is still size-checked.
            if let downloadFile { return try await downloadFile(url) }
            let delegate = OneDrivePreviewDownloadGuard(limits, listedBytes: listedBytes)
            var request = URLRequest(url: url); request.timeoutInterval = limits.stallTimeout
            return try await delegate.download(request, configuration: transport.configuration)
        }
    }
    nonisolated static func allowedRedirect(from source: URL?, to destination: URL?) -> Bool {
        guard let source, let destination, destination.scheme == "https",
              destination.user == nil, destination.password == nil else { return false }
        // A confirmation authorizes one createLink request for the verified item.
        if source.host == "graph.microsoft.com", source.path.hasSuffix("/createLink") { return false }
        if source.host == "graph.microsoft.com" || source.host == "login.microsoftonline.com" {
            return destination.host == source.host && destination.port == source.port
        }
        return true // Preauthenticated content downloads carry no bearer token or OAuth body.
    }
    static func validClientID(_ value: String) -> Bool { UUID(uuidString: value) != nil }
    nonisolated static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.count <= 255 &&
        !name.contains(where: { "\\/:*?\"<>|".contains($0) || $0.isNewline || $0.asciiValue.map { $0 < 32 } == true }) &&
        !name.hasSuffix(".") && !name.hasSuffix(" ")
    }
    private func form(_ values: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return Data(values.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
    }
    private func post(_ path: String, values: [String: String], until deadline: ContinuousClock.Instant? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: authority + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(values)
        let result: (Data, URLResponse)
        if let deadline {
            result = try await readResponse(for: request, until: deadline, timeoutFailure: Self.invalidDeviceCode)
        } else {
            result = try await session.data(for: request)
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else { throw OneDriveFailure.message("Invalid Microsoft response.") }
        return (data, http)
    }
    func beginLogin() async throws -> OneDriveDeviceCode {
        try store.prepareForLogin()
        sessionGeneration = UUID(); refreshTask?.cancel(); refreshTask = nil; refreshID = nil
        let expected = sessionGeneration
        loginInProgress = true
        invalidateDisplayReads()
        do {
            guard Self.validClientID(clientID) else { throw CloudConnection.failure("cloud_oauth_client_invalid") }
            let (data, http) = try await post("devicecode", values: ["client_id": clientID, "scope": scopes])
            try Task.checkCancellation()
            guard sessionGeneration == expected else { throw CancellationError() }
            guard http.statusCode == 200 else { throw oauthFailure(data) }
            var code = try JSONDecoder().decode(OneDriveDeviceCode.self, from: data)
            guard code.verificationURL != nil else { throw OneDriveFailure.message(L10n.get("cloud_setup_browser_failed")) }
            code.session = expected
            code.expiry = ContinuousClock.now.advanced(by: .seconds(max(0, code.expires_in)))
            return code
        } catch {
            if sessionGeneration == expected { loginInProgress = false }
            throw error
        }
    }
    func completeLogin(_ code: OneDriveDeviceCode) async throws {
        let expected = sessionGeneration
        guard code.session == nil || code.session == expected else { throw CancellationError() }
        defer { if sessionGeneration == expected { loginInProgress = false } }
        let clock = ContinuousClock()
        let deadline = code.expiry ?? clock.now.advanced(by: .seconds(max(0, code.expires_in)))
        var interval = max(1, code.interval ?? 5)
        var transportRetries = 0
        while clock.now < deadline {
            let nextPoll = min(clock.now.advanced(by: .seconds(interval)), deadline)
            try await clock.sleep(until: nextPoll)
            try Task.checkCancellation()
            guard sessionGeneration == expected else { throw CancellationError() }
            guard clock.now < deadline else { break }
            let data: Data
            let http: HTTPURLResponse
            do {
                (data, http) = try await post("token", values: ["client_id": clientID,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": code.device_code], until: deadline)
            } catch {
                try Task.checkCancellation()
                guard sessionGeneration == expected else { throw CancellationError() }
                guard clock.now < deadline else { throw Self.invalidDeviceCode }
                // Retry only device-code polling, never file mutations or refresh-token
                // rotation. Keep the server interval and a bounded total retry budget.
                let failure = error as NSError
                let transient = failure.domain == NSURLErrorDomain && [
                    NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                    NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost
                ].contains(failure.code)
                guard transient, transportRetries < 3 else { throw error }
                transportRetries += 1
                continue
            }
            try Task.checkCancellation()
            guard sessionGeneration == expected else { throw CancellationError() }
            guard clock.now < deadline else { throw Self.invalidDeviceCode }
            if http.statusCode == 200 {
                _ = try await accept(data, expected: expected, replacing: nil)
                guard sessionGeneration == expected else { throw CancellationError() }
                sessionGeneration = UUID(); loginInProgress = false
                invalidateDisplayReads()
                NotificationCenter.default.post(name: Self.listingChanged, object: clientID, userInfo: ["accountChanged": true])
                return
            }
            let reason = try? JSONDecoder().decode(OAuthError.self, from: data)
            if reason?.error == "authorization_pending" { continue }
            if reason?.error == "slow_down" { interval += 5; continue }
            throw oauthFailure(data)
        }
        throw Self.invalidDeviceCode
    }
    private func accept(_ data: Data, expected: UUID, replacing previous: String?) async throws -> String {
        let token = try JSONDecoder().decode(Tokens.self, from: data)
        guard !token.access_token.isEmpty, token.expires_in > 0 else { throw OneDriveFailure.message("Invalid Microsoft token response.") }
        let refresh = token.refresh_token.flatMap { $0.isEmpty ? nil : $0 }
        guard refresh != nil || previous != nil else {
            throw OneDriveFailure.message("Microsoft did not grant offline access. Please reconnect.")
        }
        let expiry = Date().addingTimeInterval(TimeInterval(token.expires_in) - 60)
        // The device code may already have been consumed and the refresh token
        // rotated. Retry only the local Keychain operation.
        var retryDelays = [0.5, 1.0, 2.0, 4.0, 8.0].makeIterator()
        while true {
            try Task.checkCancellation()
            guard sessionGeneration == expected else { throw CancellationError() }
            do {
                if let previous, try store.read(clientID: clientID) != previous {
                    throw CancellationError()
                }
                if let refresh { try store.write(refresh, clientID: clientID) }
                accessToken = token.access_token
                expiresAt = expiry
                return token.access_token
            } catch let error as NSError where error.domain == "OpenCommander.Cloud" &&
                error.localizedDescription == "cloud_keychain_waiting" {
                guard let delay = retryDelays.next() else { throw error }
                try await retrySleep(delay)
            }
        }
    }
    private func oauthFailure(_ data: Data) -> Error {
        switch (try? JSONDecoder().decode(OAuthError.self, from: data))?.error {
        case "access_denied", "authorization_declined":
            return CloudConnection.failure("cloud_oauth_denied")
        case "expired_token", "bad_verification_code":
            return Self.invalidDeviceCode
        case "invalid_client", "unauthorized_client":
            return CloudConnection.failure("cloud_oauth_client_invalid")
        default:
            return CloudConnection.failure("cloud_request_failed")
        }
    }
    private static var invalidDeviceCode: OneDriveFailure {
        // Expiry of a new login attempt does not revoke a saved account.
        .message(L10n.resolvedLanguage(L10n.currentLanguage) == "de"
            ? "Der Microsoft-Anmeldecode ist ungültig oder abgelaufen. Starte die Anmeldung erneut."
            : "The Microsoft sign-in code is invalid or has expired. Start a new sign-in.")
    }
    private func bearer(readDeadline: TimeInterval? = nil) async throws -> String {
        guard !loginInProgress else { throw OneDriveFailure.message("Please finish Microsoft sign-in before accessing files.") }
        if let accessToken, expiresAt > Date() { return accessToken }
        if let readDeadline {
            do {
                // The read stops waiting at its own deadline. The shared refresh
                // can still finish and persist a rotated token for other readers.
                return try await DirectoryReadDeadline.read(within: readDeadline - monotonicNow()) {
                    try await self.bearer()
                }
            } catch DirectoryReadDeadline.elapsed {
                throw CloudConnection.failure("cloud_timeout")
            }
        }
        if let refreshTask { return try await refreshTask.value }
        let identifier = UUID(), expected = sessionGeneration
        let refreshTask = Task { @MainActor in try await self.refreshBearer(expected: expected) }
        self.refreshTask = refreshTask; refreshID = identifier
        defer { if refreshID == identifier { self.refreshTask = nil; refreshID = nil } }
        return try await refreshTask.value
    }
    private func refreshBearer(expected: UUID) async throws -> String {
        try Task.checkCancellation()
        guard sessionGeneration == expected, !loginInProgress else { throw CancellationError() }
        if let cooldown = authentication.refreshCooldown, cooldown.generation == expected {
            let remaining = cooldown.until - monotonicNow()
            if remaining > 0 { throw OneDriveFailure.temporarilyUnavailable(cooldown.status, retryAfter: remaining) }
        }
        authentication.refreshCooldown = nil
        guard let refresh = try store.read(clientID: clientID) else {
            invalidateAuthorizationViews(notifySignIn: true)
            throw OneDriveFailure.signInRequired
        }
        let (data, http) = try await post("token", values: ["client_id": clientID,
            "grant_type": "refresh_token", "refresh_token": refresh, "scope": scopes])
        try Task.checkCancellation()
        guard sessionGeneration == expected else { throw CancellationError() }
        guard http.statusCode == 200 else {
            // Ignore a reply for a credential replaced while the request was in flight.
            guard try store.read(clientID: clientID) == refresh else { throw CancellationError() }
            if Self.retryableHTTPStatuses.contains(http.statusCode) {
                let delay = CloudProviderErrors.retryAfter(http.value(forHTTPHeaderField: "Retry-After")) ?? 10
                authentication.refreshCooldown = (expected, http.statusCode, monotonicNow() + max(10, delay))
                throw Self.temporaryHTTPFailure(http)
            }
            if (try? JSONDecoder().decode(OAuthError.self, from: data))?.error == "invalid_grant" {
                try store.write(nil, clientID: clientID)
                invalidateAuthorizationViews(notifySignIn: true)
                throw OneDriveFailure.signInRequired
            }
            throw oauthFailure(data)
        }
        let bearer = try await accept(data, expected: expected, replacing: refresh)
        guard sessionGeneration == expected else { throw CancellationError() }
        return bearer
    }
    func disconnect() throws {
        sessionGeneration = UUID(); loginInProgress = false; refreshTask?.cancel(); refreshTask = nil; refreshID = nil
        invalidateDisplayReads()
        try store.write(nil, clientID: clientID)
        accessToken = nil; expiresAt = .distantPast
        listingCache.removeAll(); listingCooldown.removeAll()
        NotificationCenter.default.post(name: Self.listingChanged, object: clientID, userInfo: ["accountChanged": true])
    }
    func hasSavedLogin() throws -> Bool { try store.read(clientID: clientID) != nil }
    private func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
    }
    private func itemPath(_ id: String?) -> String { id.map { "/me/drive/items/" + component($0) } ?? "/me/drive/root" }
    static func safeGraphURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "graph.microsoft.com" && url.port == nil &&
        url.user == nil && url.password == nil && url.path.hasPrefix("/v1.0/")
    }
    private func request(_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json", matching: String? = nil, allowMissingEntry: Bool = false, readDeadline: TimeInterval? = nil, expectedStatus: Int? = nil,
                         willSend: (() -> Void)? = nil) async throws -> Data {
        let expectedSession = sessionGeneration
        defer { if method != "GET" { invalidateDisplayReads(); NotificationCenter.default.post(name: Self.listingChanged, object: clientID) } }
        guard let url = URL(string: path.hasPrefix("https:") ? path : graph + path), Self.safeGraphURL(url) else {
            throw OneDriveFailure.message("Refused an unexpected OneDrive API address.")
        }
        let started = monotonicNow()
        let deadline = min(started + readTimeout, readDeadline ?? .infinity)
        if method == "GET", deadline <= started { throw CloudConnection.failure("cloud_timeout") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method; request.httpBody = body
        var token = try await bearer(readDeadline: method == "GET" ? deadline : nil)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let matching { request.setValue(matching, forHTTPHeaderField: "If-Match") }
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        // Even an unsuccessful response can follow a completed server mutation.
        if method != "GET" { invalidateDisplayReads() }
        var retriedAuthorization = false
        for attempt in 0..<3 {
        try Task.checkCancellation()
        guard sessionGeneration == expectedSession else { throw CancellationError() }
        // Only reads are replayable. A failed mutation may already have taken effect.
        if method == "GET" {
            let remaining = deadline - monotonicNow()
            guard remaining > 0 else { throw CloudConnection.failure("cloud_timeout") }
            request.timeoutInterval = remaining
        }
        willSend?()
        let (data, response) = try await (method == "GET" ? readResponse(for: request) : session.data(for: request))
        try Task.checkCancellation()
        guard sessionGeneration == expectedSession else { throw CancellationError() }
        if method == "GET", monotonicNow() >= deadline { throw CloudConnection.failure("cloud_timeout") }
        guard let http = response as? HTTPURLResponse else { throw OneDriveFailure.message("Invalid OneDrive response.") }
        if (200..<300).contains(http.statusCode) {
            guard expectedStatus == nil || expectedStatus == http.statusCode else {
                // A generic 2xx is not proof that an exclusive creation happened.
                // In particular, do not adopt an existing object returned as200.
                throw CloudConnection.failure("cloud_changed")
            }
            return data
        }
        let retryableResponse = Self.retryableHTTPStatuses.contains(http.statusCode) &&
            (method == "GET" || http.statusCode != 500)
        if method == "GET", attempt < 2, retryableResponse {
            let delay = CloudProviderErrors.retryAfter(http.value(forHTTPHeaderField: "Retry-After")) ?? TimeInterval(2 << attempt)
            if delay < deadline - monotonicNow() {
                try await retrySleep(delay)
                try Task.checkCancellation()
                if monotonicNow() < deadline { continue }
            }
        }
            if allowMissingEntry && method == "GET" && http.statusCode == 404 && url.path.contains("/items/") && url.path.contains(":/"),
               data.count <= 1024 * 1024, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = object["error"] as? [String: Any], (error["code"] as? String)?.lowercased() == "itemnotfound" {
                throw OneDriveStorageResolver.LookupMissing.notFound
            }
            if http.statusCode == 401 {
                // Another request may have refreshed the shared bearer while
                // this reply was in flight. Only the current bearer can be
                // invalidated, and only reads can be replayed.
                if let current = accessToken, current != token, expiresAt > Date() {
                    guard method == "GET" else { throw CloudConnection.failure("cloud_request_failed") }
                    guard attempt < 2 else { throw CancellationError() }
                    token = current
                    request.setValue("Bearer " + current, forHTTPHeaderField: "Authorization")
                    continue
                }
                if accessToken == token {
                    accessToken = nil; expiresAt = .distantPast
                }
                if method == "GET", !retriedAuthorization, attempt < 2 {
                    retriedAuthorization = true
                    token = try await bearer(readDeadline: deadline)
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    continue
                }
                // Graph rejected an access token, not the saved login. Reads
                // can retry after a pause. Never replay mutations here.
                invalidateAuthorizationViews(notifySignIn: false)
                throw CloudProviderErrors.temporary("cloud_onedrive_session_waiting")
            }
            if http.statusCode == 409 { throw OneDriveFailure.nameConflict }
            try Self.checkPermissionAndQuota(http.statusCode)
            if retryableResponse {
                throw Self.temporaryHTTPFailure(http)
            }
            throw NSError(domain: "OpenCommander.Cloud", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "cloud_request_failed"])
        }
        throw OneDriveFailure.message("OneDrive read retry budget exhausted.")
    }
    private func readResponse(for request: URLRequest, until deadline: ContinuousClock.Instant? = nil,
                              timeoutFailure: Error? = nil) async throws -> (Data, URLResponse) {
        // URLSession's request timeout can reset when more bytes arrive.
        // The watchdog also limits responses that keep trickling in.
        let clock = ContinuousClock()
        let timeoutAt = deadline ?? clock.now.advanced(by: .seconds(request.timeoutInterval))
        let failure = timeoutFailure ?? CloudConnection.failure("cloud_timeout")
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { [session] in try await session.data(for: request) }
            group.addTask {
                try await clock.sleep(until: timeoutAt)
                throw failure
            }
            defer { group.cancelAll() }
            guard let response = try await group.next() else { throw CancellationError() }
            return response
        }
    }
    private static func checkPermissionAndQuota(_ status: Int) throws {
        switch status {
        case 403:
            throw NSError(domain: "OpenCommander.Cloud", code: status,
                          userInfo: [NSLocalizedDescriptionKey: "history_error_permission"])
        case 507:
            throw POSIXError(.EDQUOT)
        default:
            break
        }
    }

    private static let retryableHTTPStatuses: Set<Int> = [429, 500, 502, 503, 504]

    private static func temporaryHTTPFailure(_ response: HTTPURLResponse) -> OneDriveFailure {
        let delay = CloudProviderErrors.retryAfter(response.value(forHTTPHeaderField: "Retry-After")) ?? 10
        return .temporarilyUnavailable(response.statusCode, retryAfter: max(10, delay))
    }

    private static func checkUploadSessionResponse(_ response: HTTPURLResponse) throws {
        try checkPermissionAndQuota(response.statusCode)
        if retryableHTTPStatuses.contains(response.statusCode) {
            // A failed reply may follow an accepted fragment. Leave the
            // checkpoint intact and let the next attempt ask for the offset.
            throw temporaryHTTPFailure(response)
        }
    }

    func children(of id: String? = nil) async throws -> [OneDriveItem] {
        // Listings also feed durable ownership/Undo records. Graph omits fields
        // excluded by $select, so retain the actual parent and safety facets.
        // A continuation page uses the same deadline as the first request.
        let deadline = monotonicNow() + readTimeout
        let listingSession = sessionGeneration
        var expectedParent = id ?? verifiedListingRootID
        var next: String? = itemPath(id) + "/children?$select=id,name,size,file,folder,lastModifiedDateTime,eTag,cTag,parentReference,root,deleted,remoteItem&$top=200"
        var visited = Set<String>()
        var itemIDs = Set<String>()
        var result: [OneDriveItem] = []
        while let path = next {
            // A malformed server can return unique continuation links forever,
            // including pages that do not advance the entry count.
            guard visited.count < 1_000 else { throw CloudConnection.failure("cloud_invalid_listing") }
            guard visited.insert(path).inserted else { throw OneDriveFailure.message("OneDrive returned a repeated page.") }
            guard sessionGeneration == listingSession else { throw CancellationError() }
            let page = try JSONDecoder().decode(Page.self, from: try await request(path, readDeadline: deadline))
            guard sessionGeneration == listingSession else { throw CancellationError() }
            guard page.value.count <= 100_000 - result.count else { throw CloudConnection.failure("cloud_invalid_listing") }
            for item in page.value {
                guard !item.id.isEmpty, itemIDs.insert(item.id).inserted else {
                    throw CloudConnection.failure("cloud_invalid_listing")
                }
                if let parent = item.parentReference?.id {
                    guard !parent.isEmpty, expectedParent == nil || expectedParent == parent else {
                        throw CloudConnection.failure("cloud_invalid_listing")
                    }
                    expectedParent = parent
                }
            }
            result += page.value; next = page.next
            try Task.checkCancellation()
        }
        let unprocessed = result
        let sorted: [OneDriveItem]
        do {
            sorted = try await DirectoryReadDeadline.read(within: deadline - monotonicNow()) {
                try await Self.sortChildren(unprocessed)
            }
        } catch DirectoryReadDeadline.elapsed {
            throw CloudConnection.failure("cloud_timeout")
        }
        guard sessionGeneration == listingSession else { throw CancellationError() }
        // Root metadata can arrive from the other pane while this request is
        // pending. Validate the observed parent against the verified root.
        if id == nil, let root = verifiedListingRootID, let expectedParent, expectedParent != root {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        guard monotonicNow() < deadline else { throw CloudConnection.failure("cloud_timeout") }
        return sorted
    }
    nonisolated static func sortChildren(_ items: [OneDriveItem]) async throws -> [OneDriveItem] {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try items.sorted { left, right in
                try Task.checkCancellation()
                if left.isFolder != right.isFolder { return left.isFolder }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }
        let sorted = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return sorted
    }
    /// Stale data is available only to display-only navigation, never to mutations,
    /// recursive tools or version checks. No account content is persisted to disk.
    func browserListing(of id: String?) async throws -> OnlineBrowserListing {
        try Task.checkCancellation()
        synchronizeDisplayReads()
        let revision = authentication.readRevision
        let verifiedRootID = verifiedListingRootID
        let listingID = verifiedRootID == id ? nil : id
        let key = normalizedListingKey(listingID ?? "")
        let alternateKey = listingID == nil ? verifiedRootID : nil
        let now = monotonicNow()
        listingCache = listingCache.filter { now - $0.value.elapsed < 300 }
        listingCooldown = listingCooldown.filter { $0.value.until > now }
        if let cooldown = listingCooldown[key] {
            return try unavailableListing(for: key, reason: cooldown.reason, until: cooldown.until, now: now)
        }
        do {
            let fetched = try await sharedListings.value(for: key, joining: alternateKey) {
                try await self.children(of: listingID)
            }
            try Task.checkCancellation()
            guard authentication.readRevision == revision else { throw CancellationError() }
            pruneRecycledItems()
            let items = fetched.filter { $0.deleted == nil && authentication.recycledItems[$0.id] == nil }
            let cacheKey = normalizedListingKey(key)
            if listingCache.count >= 32, listingCache[cacheKey] == nil,
               let oldest = listingCache.min(by: { $0.value.elapsed < $1.value.elapsed })?.key { listingCache.removeValue(forKey: oldest) }
            listingCache[cacheKey] = (items, Date(), monotonicNow())
            return OnlineBrowserListing(items: items, cachedAt: nil, warning: nil)
        } catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
            return try deferListing(for: key, reason: .http(status), delay: delay, revision: revision)
        } catch let error as NSError where Self.isListingConnectionFailure(error) {
            return try deferListing(for: key, reason: .connection, delay: 10, revision: revision)
        } catch let error as NSError where error.domain == "OpenCommander.Cloud" &&
                                           error.code == 1 && error.localizedDescription == "cloud_timeout" {
            return try deferListing(for: key, reason: .connection, delay: 10, revision: revision)
        } catch is CancellationError {
            // Navigation cancels a waiter, not the account's last good listing.
            throw CancellationError()
        } catch OneDriveFailure.signInRequired {
            listingCache.removeAll()
            listingCooldown.removeAll()
            throw OneDriveFailure.signInRequired
        } catch {
            // Authentication/permission failures must not reveal a cached listing.
            let cacheKey = normalizedListingKey(key)
            listingCache.removeValue(forKey: cacheKey)
            throw error
        }
    }
    private func normalizedListingKey(_ key: String) -> String {
        guard let rootID = verifiedListingRootID, key.isEmpty || key == rootID else { return key }
        // A listing or outage can finish before metadata proves the explicit
        // ID is the account root. Keep the same snapshot and retry deadline.
        if let previous = listingCache.removeValue(forKey: rootID),
           listingCache[""].map({ $0.elapsed < previous.elapsed }) ?? true {
            listingCache[""] = previous
        }
        if let previous = listingCooldown.removeValue(forKey: rootID),
           listingCooldown[""].map({ $0.until < previous.until }) ?? true {
            listingCooldown[""] = previous
        }
        return ""
    }
    private static func isListingConnectionFailure(_ error: NSError) -> Bool {
        if error.domain == kCFErrorDomainCFNetwork as String {
            return error.code == CFNetworkErrors.cfErrorHTTPSProxyConnectionFailure.rawValue
        }
        guard error.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: error.code) {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .networkConnectionLost, .notConnectedToInternet: return true
        default: return false
        }
    }
    private func deferListing(for requestedKey: String, reason: ListingInterruption, delay: TimeInterval, revision: Int) throws -> OnlineBrowserListing {
        try Task.checkCancellation()
        guard authentication.readRevision == revision else { throw CancellationError() }
        let key = normalizedListingKey(requestedKey)
        let now = monotonicNow()
        let cooldown = listingCooldown[key] ?? (until: now + delay, reason: reason)
        listingCooldown[key] = cooldown
        return try unavailableListing(for: key, reason: cooldown.reason, until: cooldown.until, now: now)
    }
    private func unavailableListing(for key: String, reason: ListingInterruption, until: TimeInterval, now: TimeInterval) throws -> OnlineBrowserListing {
        let remaining = max(0, until - now)
        let failure: OneDriveFailure
        let warningKey: String?
        switch reason {
        case .http(let status):
            failure = .temporarilyUnavailable(status, retryAfter: remaining)
            warningKey = nil
        case .connection:
            failure = .listingConnection(retryAfter: remaining)
            warningKey = "cloud_request_failed"
        }
        guard let cache = listingCache[key], now - cache.elapsed < 300 else { throw failure }
        return OnlineBrowserListing(items: cache.items, cachedAt: cache.date,
            warning: warningKey == nil ? failure.localizedDescription : nil, warningKey: warningKey, retryAfter: remaining,
            staleFailure: failure)
    }
    func createFolder(_ name: String, parent: String?) async throws {
        guard Self.validName(name) else { throw OneDriveFailure.message("Invalid OneDrive name.") }
        let data = try JSONSerialization.data(withJSONObject: ["name": name, "folder": [:], "@microsoft.graph.conflictBehavior": "fail"] as [String: Any])
        _ = try await request(itemPath(parent) + "/children", method: "POST", body: data)
    }
    /// The returned provider ID is the creation receipt, not a later name lookup.
    /// Callers can persist it before uploading descendants. Missing/ambiguous
    /// responses retain recovery data; this mutation is never automatically replayed.
    func createOwnedFolder(_ name: String, parent: String?) async throws -> OneDriveItem {
        let expectedSession = sessionGeneration
        let receipt = try await createFolderReceipt(name, parent: parent, expectedAccount: nil)
        let after = try await metadata(nil)
        guard sessionGeneration == expectedSession, after.id == receipt.root, after.isFolder, after.root != nil, after.deleted == nil,
              after.remoteItem == nil, after.parentReference?.id == nil,
              after.parentReference?.driveId == receipt.drive else {
            throw CloudConnection.failure("cloud_undo_account")
        }
        return receipt.item
    }

    func createUserFolder(_ name: String, parent: String?, account: String) async throws -> OneDriveItem {
        try await createFolderReceipt(name, parent: parent, expectedAccount: account).item
    }

    private func createFolderReceipt(_ name: String, parent: String?, expectedAccount: String?) async throws
        -> (item: OneDriveItem, root: String, drive: String) {
        guard Self.validName(name), parent.map(OneDriveStorageResolver.validID) != false else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let expectedSession = sessionGeneration
        let root = try await metadata(nil)
        guard root.isFolder, root.root != nil, root.remoteItem == nil, root.deleted == nil,
              root.parentReference?.id == nil, OneDriveStorageResolver.validID(root.id),
              let drive = root.parentReference?.driveId, OneDriveStorageResolver.validID(drive) else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        guard expectedAccount == nil || expectedAccount == clientID + ":" + root.id else {
            throw CloudConnection.failure("cloud_undo_account")
        }
        let destination: OneDriveItem
        if let parent { destination = try await metadata(parent) } else { destination = root }
        guard destination.id == (parent ?? root.id), destination.isFolder,
              destination.remoteItem == nil, destination.deleted == nil,
              destination.parentReference?.driveId == drive else { throw CloudConnection.failure("cloud_changed") }
        guard sessionGeneration == expectedSession else { throw CancellationError() }
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "folder": [:], "@microsoft.graph.conflictBehavior": "fail"] as [String: Any])
        let bytes = try await request(itemPath(parent) + "/children", method: "POST", body: body, expectedStatus: 201)
        guard bytes.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
        let created: OneDriveItem
        do { created = try JSONDecoder().decode(OneDriveItem.self, from: bytes) }
        catch { throw CloudConnection.failure("cloud_invalid_listing") }
        // String equality accepts equivalent NFC/NFD spelling from macOS while
        // remaining case-sensitive; use the returned provider ID for descendants.
        guard created.isFolder, created.remoteItem == nil, created.deleted == nil, created.root == nil,
              OneDriveStorageResolver.validID(created.id), created.id != root.id, created.id != destination.id,
              created.name == name, created.parentReference?.id == destination.id,
              created.parentReference?.driveId == drive else { throw CloudConnection.failure("cloud_changed") }
        return (created, root.id, drive)
    }
    /// Called only after explicit confirmation: anyone possessing this link can read the item.
    func createReadOnlyShareLink(_ item: OneDriveItem, confirmedAccount: String) async throws -> URL {
        guard let drive = item.nativeShareDriveID, let version = item.eTag else {
            throw CloudConnection.failure("cloud_share_selection")
        }
        guard !confirmedAccount.isEmpty else { throw CloudConnection.failure("cloud_share_selection") }
        let expectedSession = sessionGeneration
        guard try await accountIdentity() == confirmedAccount, sessionGeneration == expectedSession else {
            throw CloudConnection.failure("cloud_config_changed")
        }
        let current = try await metadata(item.id)
        guard current.nativeShareDriveID == drive, current.id == item.id, current.name == item.name, current.eTag == version,
              current.parentReference?.id == item.parentReference?.id,
              current.isFolder == item.isFolder, current.isFolder != (current.file != nil) else {
            throw CloudConnection.failure("cloud_changed")
        }
        try Task.checkCancellation()
        guard sessionGeneration == expectedSession else { throw CancellationError() }
        let body = try OneDrivePublicShare.body()
        let data: Data
        var submitted = false
        do {
            let target = "/drives/" + component(drive) + "/items/" + component(item.id) + "/createLink"
            data = try await request(target, method: "POST", body: body, willSend: { submitted = true })
        } catch let failure as NSError where failure.domain == "OpenCommander.Cloud" && failure.code == 403 {
            throw CloudConnection.failure("cloud_share_permission_denied")
        } catch where submitted && !Task.isCancelled && !(error is CancellationError) {
            let failure = HistoryFailure(error)
            if [HistoryFailure.oneDriveDomain, "OpenCommander.Cloud"].contains(failure.domain),
               (400..<500).contains(failure.code), failure.code != 408 {
                throw error
            }
            // A lost reply, timeout or server failure can follow publication.
            throw OneDriveFailure.message(failure.message + "\n" + L10n.get("cloud_share_cancel_warning"))
        }
        guard let url = OneDrivePublicShare.url(data) else {
            throw OneDriveFailure.message(L10n.get("cloud_request_failed") + "\n" + L10n.get("cloud_share_cancel_warning"))
        }
        return url
    }
    func rename(_ item: OneDriveItem, to name: String) async throws {
        guard Self.validName(name) else { throw OneDriveFailure.message("Invalid OneDrive name.") }
        _ = try await request(itemPath(item.id), method: "PATCH", body: JSONSerialization.data(withJSONObject: ["name": name, "@microsoft.graph.conflictBehavior": "fail"]), matching: item.eTag)
    }
    func recycle(_ item: OneDriveItem) async throws {
        _ = try await request(itemPath(item.id), method: "DELETE", matching: item.eTag)
        noteRecycledItem(item.id)
    }

    private func pruneRecycledItems() {
        let now = monotonicNow(), session = sessionGeneration
        authentication.recycledItems = authentication.recycledItems.filter {
            $0.value.session == session && $0.value.until > now
        }
    }

    private func noteRecycledItem(_ id: String) {
        // A fresh Graph listing can briefly include an item already in the recycle bin.
        pruneRecycledItems()
        authentication.recycledItems[id] = (sessionGeneration, monotonicNow() + 30)
        NotificationCenter.default.post(name: Self.listingChanged, object: clientID, userInfo: ["recycledItemID": id])
    }
    func metadata(_ id: String? = nil) async throws -> OneDriveItem {
        let session = sessionGeneration
        let revision = authentication.readRevision
        let item = try JSONDecoder().decode(OneDriveItem.self, from: try await request(itemPath(id)))
        if id == nil, session == sessionGeneration, revision == authentication.readRevision {
            let rootID = item.canReceiveDrop && item.root != nil && item.parentReference?.id == nil &&
                OneDriveStorageResolver.validID(item.id) &&
                item.parentReference?.driveId.map(OneDriveStorageResolver.validID) == true ? item.id : nil
            if let previous = authentication.listingRoot, previous.session == session, previous.id != rootID {
                invalidateDisplayReads()
            }
            authentication.listingRoot = rootID.map { ($0, session) }
        }
        return item
    }
    /// Resolve one child below a pinned provider ID without listing every
    /// sibling. Only a typed itemNotFound plus a still-valid actual parent is
    /// absence; permission failures and foreign/shared facets are not absence.
    func child(named name: String, parent: String, drive: String) async throws -> OneDriveItem? {
        guard Self.validName(name), OneDriveStorageResolver.validID(parent), OneDriveStorageResolver.validID(drive) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        do {
            let bytes = try await request(itemPath(parent) + ":/" + component(name), allowMissingEntry: true)
            guard bytes.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            let item = try JSONDecoder().decode(OneDriveItem.self, from: bytes)
            guard OneDriveStorageResolver.validID(item.id), item.id != parent, item.name == name,
                  item.parentReference?.id == parent, item.parentReference?.driveId == drive,
                  item.remoteItem == nil, item.deleted == nil, item.root == nil else { throw CloudConnection.failure("cloud_changed") }
            return item
        } catch OneDriveStorageResolver.LookupMissing.notFound {
            let owner = try await metadata(parent)
            guard owner.id == parent, owner.isFolder, owner.parentReference?.driveId == drive,
                  owner.remoteItem == nil, owner.deleted == nil else { throw CloudConnection.failure("cloud_changed") }
            return nil
        }
    }
    /// Uses the actual Graph drive identity, matching a configured backend for
    /// the same drive. A refresh-token/client/profile ID is not storage identity.
    func capacity() async throws -> CloudCapacity {
        struct Drive: Decodable { let quota: CloudCapacity }
        let bytes = try await request("/me/drive?$select=quota")
        guard bytes.count <= 65536 else { throw CloudConnection.failure("cloud_limit") }
        return try JSONDecoder().decode(Drive.self, from: bytes).quota
    }

    func storageRoot() async throws -> CloudStorageRoot {
        struct Drive: Decodable { let id: String }
        let before = try await accountIdentity(), root = try await metadata(nil)
        guard root.isFolder, root.root != nil, root.deleted == nil, root.remoteItem == nil, root.parentReference?.id == nil,
              let driveID = root.parentReference?.driveId, OneDriveStorageResolver.validID(driveID),
              before == clientID + ":" + root.id else { throw CloudConnection.failure("cloud_invalid_listing") }
        func drive() async throws -> Drive {
            let bytes = try await request("/drives/" + component(driveID) + "?$select=id")
            guard bytes.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            do { return try JSONDecoder().decode(Drive.self, from: bytes) }
            catch { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        guard try await drive().id == driveID else { throw CloudConnection.failure("cloud_changed") }
        let after = try await metadata(nil)
        guard after.id == root.id, after.root != nil, after.isFolder, after.deleted == nil, after.remoteItem == nil, after.parentReference?.id == nil,
              after.parentReference?.driveId == driveID, try await drive().id == driveID,
              try await accountIdentity() == before else { throw CloudConnection.failure("cloud_undo_account") }
        try Task.checkCancellation()
        return try OneDriveStorageResolver.makeRoot(configurationIdentity: before, driveID: driveID, components: [], directoryProviderID: root.id)
    }
    /// Real item/directory identity is resolved through Graph, including all
    /// ancestors; native item IDs never become an invented display namespace.
    private func storageAuthority(path: String, referenceID: String? = nil, terminalEntry: Bool = false) async throws -> CloudStorageRoot {
        guard CloudConnection.validRelative(path), path.utf8.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
        let deadline = monotonicNow() + 60
        let check: () throws -> Void = { [monotonicNow] in
            try Task.checkCancellation()
            guard monotonicNow() < deadline else { throw CloudConnection.failure("cloud_timeout") }
        }
        let generation = sessionGeneration, root = try await metadata(nil)
        try check()
        guard OneDriveStorageResolver.validID(root.id), root.isFolder, root.root != nil, root.remoteItem == nil, root.deleted == nil,
              root.parentReference?.id == nil, let driveID = root.parentReference?.driveId,
              OneDriveStorageResolver.validID(driveID) else { throw CloudConnection.failure("cloud_invalid_listing") }
        let account = clientID + ":" + root.id
        let result = try await OneDriveStorageResolver.resolveAsync(configurationIdentity: account,
            section: ["type": "onedrive", "drive_id": driveID], root: path, terminalEntry: terminalEntry || !path.isEmpty, referenceID: referenceID,
            get: { resource, query in
                guard OneDriveStorageResolver.validGraphResource(resource), query.count == 1, query[0].name == "$select" else { throw CloudConnection.failure("cloud_invalid") }
                var url = URLComponents(string: self.graph + "/" + resource)!
                url.queryItems = query
                try check()
                return try await self.request(url.url!.absoluteString, allowMissingEntry: true, readDeadline: deadline)
            }, check: check)
        try check()
        let after = try JSONDecoder().decode(OneDriveItem.self, from: await request(itemPath(nil), readDeadline: deadline))
        try check()
        guard generation == sessionGeneration, after.id == root.id, after.parentReference?.driveId == driveID,
              after.isFolder, after.root != nil, after.remoteItem == nil, after.deleted == nil, after.parentReference?.id == nil
        else { throw CloudConnection.failure("cloud_undo_account") }
        return result
    }
    func storageEntry(_ path: String) async throws -> CloudStorageRoot { try await storageAuthority(path: path) }
    func deletionStorage(_ item: OneDriveItem) async throws -> CloudStorageRoot {
        guard item.eTag?.isEmpty == false, item.parentReference?.id != nil,
              item.root == nil, item.deleted == nil, item.remoteItem == nil else {
            throw CloudConnection.failure("cloud_changed")
        }
        let proof = try await storageAuthority(path: "", referenceID: item.id, terminalEntry: true)
        guard proof.entryProviderID == item.id, proof.entryParentProviderID == item.parentReference?.id,
              proof.components.last == item.name, proof.entryIsDirectory == item.isFolder else {
            throw CloudConnection.failure("cloud_changed")
        }
        return proof
    }
    func canonicalPath(_ id: String?) async throws -> String {
        let proof = try await storageAuthority(path: "", referenceID: id)
        if let id { guard proof.entryProviderID == id || proof.directoryProviderID == id else { throw CloudConnection.failure("cloud_changed") } }
        return "/" + proof.components.joined(separator: "/")
    }
    func validateDestination(_ parent: String?, excluding itemID: String) async throws {
        var next = parent
        var visited = Set<String>()
        while let id = next {
            guard id != itemID, visited.count < 100, visited.insert(id).inserted else { throw OneDriveFailure.message("A folder cannot be transferred into itself or its descendants.") }
            let data = try await request(itemPath(id) + "?$select=id,parentReference")
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            next = (object?["parentReference"] as? [String: Any])?["id"] as? String
        }
    }
    /// Resolve the real root ID: Graph does not accept "root" in parentReference.
    func move(_ item: OneDriveItem, parent: String?, name: String? = nil) async throws {
        if let name, !Self.validName(name) { throw OneDriveFailure.message("Invalid OneDrive name.") }
        let destination: String
        if let parent { destination = parent } else { destination = try await metadata().id }
        guard destination != item.id else { throw OneDriveFailure.message("A folder cannot be moved into itself.") }
        var body: [String: Any] = ["parentReference": ["id": destination], "@microsoft.graph.conflictBehavior": "fail"]
        if let name { body["name"] = name }
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await request(itemPath(item.id), method: "PATCH", body: data, matching: item.eTag)
    }

    /// Streaming fingerprints prevent a changed local source from being removed
    /// after uploading a snapshot. Links and special files are never followed.
    nonisolated static func localSnapshot(_ url: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        func visit(_ url: URL, path: String, depth: Int) throws {
            guard depth < 100, result.count < 100_000 else { throw OneDriveFailure.message("Folder transfer limit exceeded.") }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileResourceIdentifierKey, .contentModificationDateKey])
            guard values.isSymbolicLink != true else { throw RemoteConnection.failure("remote_unsupported_item") }
            guard Self.validName(url.lastPathComponent) else { throw OneDriveFailure.message("Unsupported OneDrive filename: " + url.lastPathComponent) }
            let identity = String(describing: values.fileResourceIdentifier) + String(describing: values.contentModificationDate)
            if values.isDirectory == true {
                result[path] = "directory:" + identity
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try visit(child, path: path + "/" + child.lastPathComponent, depth: depth + 1)
                }
            } else {
                guard values.isRegularFile == true else { throw RemoteConnection.failure("remote_unsupported_item") }
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                var hash = SHA256()
                while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
                result[path] = identity + hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }
        try visit(url, path: "", depth: 0)
        return result
    }
    func uploadTree(_ url: URL, parent: String?) async throws {
        _ = try await Task.detached { try Self.localSnapshot(url) }.value
        try await uploadTreeValidated(url, parent: parent, depth: 0)
    }
    private func uploadTreeValidated(_ url: URL, parent: String?, depth: Int) async throws {
        try Task.checkCancellation()
        guard depth < 100 else { throw OneDriveFailure.message("Folder transfer limit exceeded.") }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw RemoteConnection.failure("remote_unsupported_item") }
        if values.isDirectory == true {
            let folder = try await createOwnedFolder(url.lastPathComponent, parent: parent)
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try await uploadTreeValidated(child, parent: folder.id, depth: depth + 1)
            }
        } else { try await upload(url, parent: parent) }
    }
    func upload(_ url: URL, parent: String?) async throws {
        try await uploadGraphFile(url, parent: parent)
    }
    func uploadGraphFile(_ url: URL, parent: String?, acknowledged: ((OneDriveItem) throws -> Void)? = nil) async throws {
        guard Self.validName(url.lastPathComponent) else { throw OneDriveFailure.message("Invalid OneDrive name.") }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw RemoteConnection.failure("remote_unsupported_item")
        }
        guard let size = values.fileSize else { throw OneDriveFailure.message("Select a regular file.") }
        if size > 10 * 1024 * 1024 {
            _ = try await uploadChunks(url, size: size, parent: parent, acknowledged: acknowledged)
            return
        }
        let data = try Data(contentsOf: url)
        guard data.count <= 20 * 1024 * 1024 else { throw OneDriveFailure.message("The file exceeds 20 MB.") }
        transferProgress?("remote_upload_phase", 0, Int64(data.count))
        let reply = try await request(itemPath(parent) + ":/" + component(url.lastPathComponent) + ":/content?@microsoft.graph.conflictBehavior=fail",
            method: "PUT", body: data, contentType: "application/octet-stream")
        let uploaded = try JSONDecoder().decode(OneDriveItem.self, from: reply)
        guard uploaded.size == Int64(data.count) else { throw CloudConnection.failure("cloud_changed") }
        try acknowledged?(uploaded)
        transferProgress?("remote_upload_phase", Int64(data.count), Int64(data.count))
    }
    private func uploadChunks(_ file: URL, size: Int, parent: String?, allowNewSession: Bool = true,
                              acknowledged: ((OneDriveItem) throws -> Void)? = nil) async throws -> OneDriveItem? {
        let generation = sessionGeneration
        func requireUploadContext() throws {
            try Task.checkCancellation()
            guard generation == sessionGeneration else { throw CancellationError() }
        }
        let fingerprint = try await Task.detached { try Self.localSnapshot(file) }.value
        try requireUploadContext()
        func readServerOffset(_ url: URL) async throws -> Int? {
            try requireUploadContext()
            let (data, response) = try await session.data(for: URLRequest(url: url))
            try requireUploadContext()
            guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else { throw CancellationError() }
            try Self.checkUploadSessionResponse(http)
            if http.statusCode == 404 || http.statusCode == 410 { return nil }
            guard http.statusCode == 200 else { throw CloudConnection.failure("cloud_changed") }
            let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let next = Self.nextUploadOffset(state?["nextExpectedRanges"] as? [String], size: size),
                  next % 327_680 == 0 else { throw CloudConnection.failure("cloud_changed") }
            return next
        }
        var checkpoint: URL?
        var uploadURL: URL?
        var offset = 0
        if let account = uploadRecoveryAccount {
            let root = uploadCheckpointRoot
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            checkpoint = uploadCheckpoint(file, parent: parent, account: account)
            if let checkpoint, FileManager.default.fileExists(atPath: checkpoint.path) {
                let bytes = try Data(contentsOf: checkpoint)
                guard bytes.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_changed") }
                let saved = try JSONDecoder().decode(UploadCheckpoint.self, from: bytes)
                guard saved.fingerprint == fingerprint, saved.size == size, Self.secureUploadURL(saved.url) else {
                    throw CloudConnection.failure("cloud_changed")
                }
                // Ask the server, not a locally remembered offset: the previous
                // process may have exited after the server accepted a fragment.
                if let next = try await readServerOffset(saved.url) {
                    uploadURL = saved.url; offset = next
#if DEBUG && targetEnvironment(macCatalyst)
                    if CommanderRuntimeHooks.isMacUITestHost, let root = AppDelegate.macUITestRoot {
                        try Data(String(next).utf8).write(to: root.appendingPathComponent("ResumedUploadOffset.txt"), options: .atomic)
                    }
#endif
                } else {
                    guard allowNewSession else { return nil }
                    try FileManager.default.removeItem(at: checkpoint)
                }
            }
        }
        if uploadURL == nil {
            guard allowNewSession else { return nil }
            try await uploadFragmentCheck?()
            try requireUploadContext()
            let body = try JSONSerialization.data(withJSONObject: ["item": ["@microsoft.graph.conflictBehavior": "fail", "name": file.lastPathComponent]])
            let data = try await request(itemPath(parent) + ":/" + component(file.lastPathComponent) + ":/createUploadSession", method: "POST", body: body)
            try requireUploadContext()
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let address = object?["uploadUrl"] as? String, let url = URL(string: address), Self.secureUploadURL(url) else { throw OneDriveFailure.message("Invalid upload address.") }
            uploadURL = url
            if let checkpoint {
                try JSONEncoder().encode(UploadCheckpoint(url: url, size: size, fingerprint: fingerprint)).write(to: checkpoint, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: checkpoint.path)
            }
        }
        try requireUploadContext()
        guard let url = uploadURL else { throw CancellationError() }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        transferProgress?("remote_upload_phase", Int64(offset), Int64(size))
        var timedOutFragments = 0
        var completedItem: OneDriveItem?
        while offset < size {
            try requireUploadContext()
            try await uploadFragmentCheck?()
            try requireUploadContext()
            let expected = min(10 * 327_680, size - offset)
            guard let chunk = try handle.read(upToCount: expected), chunk.count == expected else { throw CloudConnection.failure("cloud_changed") }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"; request.httpBody = chunk
            request.setValue("bytes \(offset)-\(offset + chunk.count - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            request.setValue(String(chunk.count), forHTTPHeaderField: "Content-Length")
            // The upload URL is preauthenticated. Never send our Graph token.
            let reply: Data, response: URLResponse
            do {
                (reply, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .timedOut && timedOutFragments < 3 {
                timedOutFragments += 1
                // The missing response does not tell us whether Graph consumed
                // the fragment. Reconcile the existing session before sending
                // any more bytes. An expired or committed session cannot be
                // replaced here because the final fragment may have succeeded.
                guard let next = try await readServerOffset(url) else { throw error }
                guard next == offset || next == offset + chunk.count else {
                    throw CloudConnection.failure("cloud_changed")
                }
                offset = next
                try handle.seek(toOffset: UInt64(offset))
                transferProgress?("remote_upload_phase", Int64(offset), Int64(size))
                continue
            }
            try requireUploadContext()
            guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else { throw OneDriveFailure.message("Invalid upload response.") }
            try Self.checkUploadSessionResponse(http)
            offset += chunk.count
            if offset == size {
                guard http.statusCode == 200 || http.statusCode == 201 else { throw OneDriveFailure.message("Upload was not committed (HTTP \(http.statusCode)). Source retained.") }
                let item = try JSONDecoder().decode(OneDriveItem.self, from: reply)
                guard item.size == Int64(size) else { throw CloudConnection.failure("cloud_changed") }
                try acknowledged?(item)
                completedItem = item
            } else {
                guard http.statusCode == 202 else { throw CloudConnection.failure("cloud_changed") }
                let state = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
                guard Self.nextUploadOffset(state?["nextExpectedRanges"] as? [String], size: size) == offset else { throw CloudConnection.failure("cloud_changed") }
#if DEBUG && targetEnvironment(macCatalyst)
                if CommanderRuntimeHooks.isMacUITestHost, let root = AppDelegate.macUITestRoot {
                    let pause = root.appendingPathComponent("PauseCloudUploadAfterFragment")
                    if FileManager.default.fileExists(atPath: pause.path) {
                        try Data(String(offset).utf8).write(to: root.appendingPathComponent("CloudFragmentReady.txt"), options: .atomic)
                        while FileManager.default.fileExists(atPath: pause.path) { try await Task.sleep(nanoseconds: 250_000_000) }
                    }
                }
#endif
            }
            transferProgress?("remote_upload_phase", Int64(offset), Int64(size))
        }
        try requireUploadContext()
        guard let completedItem else { throw CloudConnection.failure("cloud_changed") }
        if let checkpoint { try FileManager.default.removeItem(at: checkpoint) }
        return completedItem
    }
    // Personal and business drives can describe the remaining suffix as either
    // "start-" or "start-lastByte". Accept only one complete sequential suffix;
    // fragmented, backwards or out-of-bounds responses need reconciliation.
    static func nextUploadOffset(_ ranges: [String]?, size: Int) -> Int? {
        guard size > 0, let ranges, ranges.count == 1 else { return nil }
        let parts = ranges[0].split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              let start = Int(parts[0]), start >= 0, start < size else { return nil }
        if !parts[1].isEmpty {
            guard parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let end = Int(parts[1]), end == size - 1, end >= start else { return nil }
        }
        return start
    }
    private struct UploadCheckpoint: Codable { let url: URL; let size: Int; let fingerprint: [String: String] }
    private var uploadCheckpointRoot: URL {
        if let uploadSessionDirectory { return uploadSessionDirectory }
        if let profile = CommanderProfile.alternate {
            return profile.directory.appendingPathComponent("CloudJournals/OneDriveUploadSessions", isDirectory: true)
        }
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost, let root = AppDelegate.macUITestRoot {
            return root.appendingPathComponent("CloudJournals/OneDriveUploadSessions", isDirectory: true)
        }
#endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenCommander/OneDriveUploadSessions", isDirectory: true)
    }
    private func uploadCheckpoint(_ file: URL, parent: String?, account: String) -> URL {
        let key = Data((clientID + "\n" + account + "\n" + (parent ?? "root") + "\n" + file.path).utf8)
        return uploadCheckpointRoot.appendingPathComponent(SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined() + ".json")
    }
    /// The typed owner uses its descriptor-bound private store for verified
    /// local cleanup. This exposes a local checkpoint location, not its URL.
    func uploadRecoveryCheckpoint(_ file: URL, parent: String?, account: String) -> URL {
        uploadCheckpoint(file, parent: parent, account: account)
    }
    func verifyUploadRecovery(_ data: Data, file: URL) async throws {
        guard data.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_changed") }
        let saved = try JSONDecoder().decode(UploadCheckpoint.self, from: data)
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == saved.size,
              Self.secureUploadURL(saved.url),
              try await Task.detached(operation: { try Self.localSnapshot(file) }).value == saved.fingerprint else { throw CloudConnection.failure("cloud_changed") }
    }
    func resumePendingUpload(_ file: URL, parent: String?) async throws -> Bool {
        try await resumePendingGraphUpload(file, parent: parent) != nil
    }
    func resumePendingGraphUpload(_ file: URL, parent: String?,
                                  acknowledged: ((OneDriveItem) throws -> Void)? = nil) async throws -> OneDriveItem? {
        guard let account = uploadRecoveryAccount,
              FileManager.default.fileExists(atPath: uploadCheckpoint(file, parent: parent, account: account).path),
              Self.validName(file.lastPathComponent) else { return nil }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 10 * 1024 * 1024 else { throw CloudConnection.failure("cloud_changed") }
        // The session is bound to this staged file, account and destination.
        // A vanished session cannot establish ownership of an existing item.
        return try await uploadChunks(file, size: size, parent: parent, allowNewSession: false, acknowledged: acknowledged)
    }
    private static func secureUploadURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
    }
    // Set only while a validated durable job is being resumed. Ordinary uploads
    // do not leave capability URLs behind; tests inject a private fixture root.
    var uploadRecoveryAccount: String?
    var uploadSessionDirectory: URL?
    // Scoped to one transfer worker. A large-file session is rechecked before
    // creation and every fragment; ordinary clients retain their default flow.
    var uploadFragmentCheck: (() async throws -> Void)?
    /// Persistent Undo metadata is distinct from disposable upload sessions.
    /// Tests may supply an owned root; production uses its private journal.
    var nativeUndoDirectory: URL?
    /// Materialize folders in an isolated temporary container, then validate
    /// their version manifest before a caller may perform a move.
    func remoteSnapshot(_ item: OneDriveItem) async throws -> [String: String] {
        var result: [String: String] = [:]
        func visit(_ item: OneDriveItem, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100, result.count < 100_000, result[item.id] == nil else { throw OneDriveFailure.message("Invalid or oversized folder tree.") }
            // A fresh children page already carries the child's revision and
            // type. Fetching every sibling again makes each complete tree
            // proof expensive, especially when checked around each mutation.
            // Refresh the root and any child whose page omitted its tag.
            // Callers still bracket content reads with complete revision maps;
            // this does not cache a proof across transfers or retries.
            let current = depth == 0 || item.eTag == nil ? try await metadata(item.id) : item
            guard let tag = current.eTag else { throw CloudConnection.failure("cloud_changed") }
            result[item.id] = tag
            if current.isFolder { for child in try await children(of: current.id) { try await visit(child, depth: depth + 1) } }
        }
        try await visit(item, depth: 0); return result
    }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String]) async throws {
        guard try await remoteSnapshot(item) == snapshot, let tag = snapshot[item.id] else { throw CloudConnection.failure("cloud_changed") }
        // A folder eTag does not atomically guard all its descendants. Preserve
        // the folder instead of risking removal of concurrently added content.
        guard !item.isFolder else { throw OneDriveFailure.message("The folder was copied successfully. Its online source was retained because OneDrive cannot atomically verify every child during removal. Move folders within OneDrive, or review and recycle the source explicitly.") }
        _ = try await request(itemPath(item.id), method: "DELETE", matching: tag)
        noteRecycledItem(item.id)
    }
    func downloadTree(_ item: OneDriveItem) async throws -> URL {
        try await downloadTree(item, checkpoint: nil, progress: nil)
    }
    func downloadTree(_ item: OneDriveItem, checkpoint: (any CloudFolderDownloadStaging)?,
                      progress: ((Int64, Int) -> Void)?) async throws -> URL {
        guard Self.validName(item.name) else { throw OneDriveFailure.message("Unsafe remote filename.") }
        if !item.isFolder { return try await download(item) }
        let container: URL?, root: URL
        if let checkpoint { container = nil; root = checkpoint.payload }
        else {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDrive-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            container = temporary
            root = temporary.appendingPathComponent(item.name, isDirectory: true)
        }
        var seen = Set<String>()
        var verifiedBytes: Int64 = 0, verifiedFiles = 0
        func report(_ bytes: Int64, verified: Bool) {
            let cumulative = verifiedBytes + min(bytes, Int64.max - verifiedBytes)
            if verified {
                verifiedBytes = cumulative
                verifiedFiles += 1
            }
            progress?(cumulative, verifiedFiles)
        }
        let streamProgress: ((Int64) -> Void)? = progress.map { _ in { report($0, verified: false) } }
        func visit(_ listed: OneDriveItem, at destination: URL, path: String, depth: Int) async throws {
            try Task.checkCancellation()
            guard Self.validName(listed.name), depth < 100, seen.count < 100_000,
                  seen.insert(listed.id).inserted else { throw OneDriveFailure.message("Unsafe or oversized remote tree.") }
            let item = checkpoint != nil && listed.eTag == nil ? try await metadata(listed.id) : listed
            guard item.id == listed.id, item.name == listed.name, item.isFolder == listed.isFolder else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let revision = try checkpoint?.verifyVersion(item, path: path, providerID: item.id)
            if item.isFolder {
                if let checkpoint { try checkpoint.visitDirectory(destination, path: path) }
                else { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false) }
                for child in try await children(of: item.id) {
                    let childPath = path.isEmpty ? child.name : path + "/" + child.name
                    try await visit(child, at: destination.appendingPathComponent(child.name), path: childPath, depth: depth + 1)
                }
            } else {
                if let checkpoint, let bytes = try await checkpoint.restoreFile(destination, path: path) {
                    report(bytes, verified: true)
                    return
                }
                let downloaded = try await download(item, limits: nil, matchingRevision: revision, reportsFileProgress: progress == nil,
                                                    streamProgress: streamProgress)
                defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                if let checkpoint { report(try await checkpoint.retainFile(downloaded, at: destination, path: path), verified: true) }
                else { try FileManager.default.moveItem(at: downloaded, to: destination) }
            }
        }
        do { try await visit(item, at: root, path: "", depth: 0); return root }
        catch { if let container { try? FileManager.default.removeItem(at: container) }; throw error }
    }
    func download(_ item: OneDriveItem) async throws -> URL {
        try await download(item, limits: nil)
    }
    func downloadListedVersion(_ item: OneDriveItem) async throws -> URL {
        try await download(item, limits: nil, requiresListedVersion: true)
    }
    func download(_ item: OneDriveItem, fileProgress: @escaping (Int64, Int64?) -> Void) async throws -> URL {
        try await download(item, limits: nil, reportsFileProgress: false, fileProgress: fileProgress)
    }
    func downloadPreview(_ item: OneDriveItem, limits: OnlinePreviewLimits) async throws -> URL {
        try limits.validate(item.size)
        return try await limits.run { try await self.download(item, limits: $0) }
    }
    private func receiveDownload(_ url: URL, progress: ((Int64) -> Void)?) async throws -> (URL, URLResponse) {
        if let suppliedDownload { return try await suppliedDownload(url) }
        guard let progress else { return try await session.download(from: url) }
        let transfer = OneDriveMeasuredDownload()
        let monitor = Task { @MainActor in
            var last: Int64 = 0
            while !Task.isCancelled {
                let received = transfer.bytes
                if received > last {
                    last = received
                    progress(received)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { monitor.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: url) { location, response, error in
                    if let error { continuation.resume(throwing: error); return }
                    guard let location, let response else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    // The completion handler's file expires when it returns.
                    // Retain it for the caller's size and revision checks.
                    let retained = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDrive-Body-" + UUID().uuidString)
                    do {
                        try FileManager.default.moveItem(at: location, to: retained)
                        continuation.resume(returning: (retained, response))
                    } catch { continuation.resume(throwing: error) }
                }
                transfer.start(task)
            }
        } onCancel: { transfer.cancel() }
    }
    private func download(_ item: OneDriveItem, limits: OnlinePreviewLimits?, requiresListedVersion: Bool = false,
                          matchingRevision: String? = nil, reportsFileProgress: Bool = true,
                          streamProgress: ((Int64) -> Void)? = nil, fileProgress: ((Int64, Int64?) -> Void)? = nil) async throws -> URL {
        guard !item.isFolder, Self.validName(item.name) else { throw OneDriveFailure.message("Select an individual file to download.") }
        // Graph metadata yields a short-lived preauthenticated URL. Never forward the bearer token to it.
        // downloadUrl is an instance annotation, not an ordinary selectable
        // property. Request the default metadata so Graph includes it.
        let data = try await request(itemPath(item.id))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        // Ordinary copies use current metadata. Archive actions pin the
        // version that was selected in the listing.
        let current = try JSONDecoder().decode(OneDriveItem.self, from: data)
        try limits?.validate(current.size)
        if (requiresListedVersion || limits?.requiresListedVersion == true), !current.matchesContentSelection(item) {
            throw CloudConnection.failure("cloud_changed")
        }
        if limits?.isThumbnail == true, current.thumbnailVersion != item.thumbnailVersion || current.size != item.size {
            throw CloudConnection.failure("cloud_changed")
        }
        guard current.id == item.id, !current.isFolder, current.name == item.name, (current.size ?? 0) >= 0,
              matchingRevision == nil || current.eTag == matchingRevision,
              let version = current.cTag ?? current.eTag else {
            throw CloudConnection.failure("cloud_changed")
        }
        guard let address = object?["@microsoft.graph.downloadUrl"] as? String,
              let url = URL(string: address), url.scheme == "https", url.user == nil, url.password == nil else {
            throw OneDriveFailure.message("OneDrive did not provide a secure download address.")
        }
        let report: ((Int64, Int64?) -> Void)? = fileProgress ?? (reportsFileProgress && limits?.isThumbnail != true ? transferProgress.map { callback in
            { bytes, total in callback("remote_download_phase", bytes, total ?? 0) }
        } : nil)
        report?(0, current.size)
        let (temporary, response): (URL, URLResponse)
        if let limits {
            do { (temporary, response) = try await downloadPreviewFile(url, limits, current.size) }
            catch let error as URLError where error.code == .timedOut {
                try Task.checkCancellation()
                throw OneDriveFailure.message(L10n.get("preview_timeout"))
            }
        } else {
            let observer: ((Int64) -> Void)? = streamProgress ?? report.map { callback in
                { bytes in callback(bytes, current.size) }
            }
            let inFlight: ((Int64) -> Void)? = observer.map { callback in
                { bytes in
                    // A complete HTTP body still needs its size and revision
                    // checked. Only the verified result can report all bytes.
                    let pending = current.size.map { min(bytes, max(0, $0 - 1)) } ?? bytes
                    if pending > 0 { callback(pending) }
                }
            }
            (temporary, response) = try await receiveDownload(url, progress: inFlight)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        try limits?.validate(Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
            throw OneDriveFailure.message("OneDrive download failed.")
        }
        if let size = object?["size"] as? NSNumber {
            guard try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == size.intValue else { throw CloudConnection.failure("cloud_changed") }
        }
        // cTag identifies content only; eTag also changes for metadata. Pin the
        // freshly fetched content version across the actual download. Moves
        // still independently use their full eTag snapshot before deletion.
        let after = try await metadata(item.id)
        let afterVersion = current.cTag != nil ? after.cTag : after.eTag
        guard after.id == current.id, !after.isFolder, after.name == current.name,
              matchingRevision == nil || after.eTag == matchingRevision,
              after.size == current.size, afterVersion == version else {
            throw CloudConnection.failure("cloud_changed")
        }
        try Task.checkCancellation()
        let verifiedBytes = Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDrive-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let destination = directory.appendingPathComponent(item.name)
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
            try Task.checkCancellation()
            report?(verifiedBytes, verifiedBytes)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
