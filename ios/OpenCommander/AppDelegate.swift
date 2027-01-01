import UIKit
import Darwin
import ZIPFoundation

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
#if targetEnvironment(macCatalyst)
    private var profileLease: CommanderProfileLease?
#endif
    func applicationWillTerminate(_ application: UIApplication) {
#if targetEnvironment(macCatalyst)
        (window?.rootViewController as? ViewController)?.closeOnlineArchiveSnapshots()
        MCPAccess.box.stop()
        DesktopBridge.shared?.shutdownCloudOperations()
#endif
    }
#if DEBUG && targetEnvironment(macCatalyst)
    static private(set) var macUITestRoot: URL?
    private enum MacUITestLaunchError: Error { case invalidFixtureRoot }
#endif

    func application(_ app: UIApplication, open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        guard url.isFileURL, let controller = window?.rootViewController as? ViewController else { return false }
        controller.loadViewIfNeeded()
        return controller.openIncomingFolder(url)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
#if targetEnvironment(macCatalyst)
        // Acquire before fixture preparation, preferences, queue recovery or
        // history import. LaunchServices normally reuses the running app, but a
        // forced second executable must not become another profile writer.
        do {
            let profile = try CommanderProfile.current.get()
#if DEBUG
            if profile == nil, CommanderRuntimeHooks.isMacUITestHost,
               CommanderRuntimeHooks.resolveMacUITestRoot(requirePanes: true) == nil {
                throw MacUITestLaunchError.invalidFixtureRoot
            }
#endif
            let directory = profile?.directory ?? desktopProfileDirectory()
            profileLease = try CommanderProfileLease(directory: directory)
        }
        catch {
            let occupied = (error as? CommanderProfileLease.Failure) == .inUse
            if occupied,
               let folders = try? CommanderTools.launchFolders(Array(ProcessInfo.processInfo.arguments.dropFirst()),
                                                                 resolveDirectory: CommanderTools.folderArgumentURL),
               let folder = folders.left, CommanderProfileLease.forwardFolder(folder, to: CommanderProfile.alternate?.directory ?? desktopProfileDirectory()) {
                exit(EXIT_SUCCESS)
            }
            let controller = UIViewController()
            controller.view.backgroundColor = .systemBackground
            window = UIWindow(frame: UIScreen.main.bounds)
            window?.rootViewController = controller; window?.makeKeyAndVisible()
            let profileMessage = L10n.get(occupied ? "profile_in_use" : "profile_unavailable")
#if DEBUG
            let message = error is MacUITestLaunchError
                ? "The UI test profile must be a /private/tmp/OpenCommander-MacUITest-<UUID> directory with Left and Right panes."
                : profileMessage
#else
            let message = profileMessage
#endif
            DispatchQueue.main.async {
                let alert = UIAlertController(title: L10n.get("app_name"),
                    message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L10n.get("ok"), style: .cancel) { _ in exit(0) })
                controller.present(alert, animated: true)
            }
            return true
        }
#endif
#if !targetEnvironment(macCatalyst)
        MediaExportFiles.cleanInterruptedExports()
#endif
#if DEBUG
#if targetEnvironment(macCatalyst)
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-fixtures") || CommanderRuntimeHooks.isMacUITestHost {
            prepareMacParityFixtures()
        }
#endif
        if ProcessInfo.processInfo.arguments.contains("--reset-file-access-onboarding") {
            UserDefaults.commander.removeObject(forKey: "ios_file_access_onboarding_v2_shown")
            UserDefaults.commander.removeObject(forKey: "ios_main_folder_onboarding_v3_completed")
        }
        if ProcessInfo.processInfo.arguments.contains("--app-review-fixtures") {
            prepareAppReviewFixtures()
        }
        if ProcessInfo.processInfo.arguments.contains("--image-viewer-fixtures") {
            prepareImageViewerFixtures()
        }
        if ProcessInfo.processInfo.arguments.contains("--stale-folder-bookmark-fixture") {
            prepareStaleFolderBookmarkFixture()
        }
        if ProcessInfo.processInfo.arguments.contains("--reset-media-import-fixtures") {
            resetMediaImportFixtures()
        }
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--files-picker-fixture"),
           let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let fixture = documents.appendingPathComponent("PickerFixture.txt")
            try? Data("OpenCommander Files preview test".utf8).write(to: fixture, options: .atomic)
        }
#endif
#endif
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = ViewController()
        window?.makeKeyAndVisible()
#if targetEnvironment(macCatalyst)
        profileLease?.receiveFolders { [weak self] path in
            MainActor.assumeIsolated {
                guard let controller = self?.window?.rootViewController as? ViewController else { return false }
                controller.loadViewIfNeeded()
                return controller.openIncomingFolder(URL.nativeFileURL(path, isDirectory: true))
            }
        }
        // Initialize native services at launch, including the once-per-update
        // refresh of the installed FSKit extension registration.
        _ = DesktopBridge.shared
        if CommanderProfile.alternate == nil || Bundle.main.bundleIdentifier != "com.github.niklaus85.OpenCommander" {
            DesktopBridge.shared?.registerFinderFolderService { [weak self] url in
                MainActor.assumeIsolated {
                    guard let controller = self?.window?.rootViewController as? ViewController else { return false }
                    controller.loadViewIfNeeded()
                    return controller.openIncomingFolder(url)
                }
            }
        }
        if let windowScene = window?.windowScene {
            windowScene.title = "OpenCommander"
        }
#endif
        return true
    }

#if targetEnvironment(macCatalyst)
    private func desktopProfileDirectory() -> URL {
        if let root = CommanderRuntimeHooks.resolveMacUITestRoot(requirePanes: true) {
            return root
        }
        return CommanderDesktopDataDirectory.root(home: HostFileSystem.homeDirectory,
            bundleIdentifier: Bundle.main.bundleIdentifier, fixture: nil)
    }
#endif

#if DEBUG
    private func prepareAppReviewFixtures() {
#if targetEnvironment(macCatalyst)
        // iOS fixtures use its container's Documents. On the desktop that is
        // the user's actual Documents directory, so use the isolated Mac suite.
        return
#else
        let fileManager = FileManager.default
        UserDefaults.commander.set("en", forKey: "language")
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let source = documents.appendingPathComponent("Source", isDirectory: true)
        let notes = source.appendingPathComponent("Notes", isDirectory: true)
        let target = documents.appendingPathComponent("Target", isDirectory: true)
        let dragMe = documents.appendingPathComponent("DragMe", isDirectory: true)
        let dropHere = documents.appendingPathComponent("DropHere", isDirectory: true)
        try? fileManager.createDirectory(at: notes, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: dragMe, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: dropHere, withIntermediateDirectories: true)
        try? Data("OpenCommander physical iPhone review test\n".utf8)
            .write(to: source.appendingPathComponent("Welcome.txt"), options: .atomic)
        try? Data("Copy, move, ZIP and undo verified.\n".utf8)
            .write(to: notes.appendingPathComponent("Checklist.txt"), options: .atomic)
        try? Data("Drop files here.\n".utf8)
            .write(to: target.appendingPathComponent("Existing.txt"), options: .atomic)
        try? Data("Drop target.\n".utf8)
            .write(to: dropHere.appendingPathComponent("Destination.txt"), options: .atomic)
        try? Data("Drag-and-drop copy verified on physical iPhone.\n".utf8)
            .write(to: dragMe.appendingPathComponent("Proof.txt"), options: .atomic)
        try? fileManager.removeItem(at: dropHere.appendingPathComponent("DragMe"))
        try? fileManager.removeItem(at: documents.appendingPathComponent("Source.zip"))
#endif
    }

#if targetEnvironment(macCatalyst)
    private func prepareMacParityFixtures() {
        let testID = "com.github.niklaus85.OpenCommander.MacUITests"
        guard Bundle.main.bundleIdentifier == testID else { return }
        guard let root = CommanderRuntimeHooks.resolveMacUITestRoot(requirePanes: true) else { return }
        if CommanderRuntimeHooks.isFolderOnboardingFixture {
            Self.macUITestRoot = root
            UserDefaults.commander.set(true, forKey: "mac_full_disk_access_onboarding_shown")
            return
        }
        if let profile = CommanderProfile.alternate {
            let fixtures = [
                "--mac-parity-cloud-sharing": "Own cloud sharing outcome fixture",
                "--mac-parity-move-cleanup": "Own cross-volume move cleanup fixture",
                "--mac-parity-copy-admission": "Own copy admission fixture",
                "--mac-parity-drop-admission": "Own drop admission fixture",
                "--mac-parity-cloud-download-admission": "Own cloud download admission fixture",
                "--mac-parity-native-throttle": "Own native Graph listing deadline fixture",
                "--mac-parity-online-preview": "Own native cloud preview gallery fixture",
            ]
            guard profile.directory.path == root.appendingPathComponent("State", isDirectory: true).path,
                  let marker = try? String(contentsOf: root.appendingPathComponent("Owned.scope"), encoding: .utf8),
                  fixtures.contains(where: { ProcessInfo.processInfo.arguments.contains($0.key) && $0.value == marker })
            else { return }
            Self.macUITestRoot = root
            return
        }
        Self.macUITestRoot = root
#if DEBUG
        // Regression for directly opened (including empty) drop destinations:
        // unlike child rows they initially have no cached listing metadata.
        do {
            for name in ["Left", "Right"] {
                let entry = FileEntry(url: root.appendingPathComponent(name), parent: nil)
                precondition(!entry.offersDirectoryDrop)
                let children = try entry.readChildren(directoriesOnly: false)
                precondition(entry.offersDirectoryDrop && entry.canWriteDirectory())
                for file in children where !file.isPhysicalDirectory() {
                    precondition(!file.offersDirectoryDrop)
                }
            }
            let absent = FileEntry(url: root.appendingPathComponent("Missing-Drag-Regression-" + UUID().uuidString), parent: nil)
            do { _ = try absent.readChildren(directoriesOnly: false); preconditionFailure("Missing directory accepted") }
            catch { precondition(!absent.offersDirectoryDrop) }
            CommanderDragDiagnostics.event("PASS directly opened drop roots, regular files and missing directory")
        } catch { preconditionFailure("Drop-root regression: \(error)") }
#endif
        let defaults = UserDefaults.commander
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-reset") { defaults.removePersistentDomain(forName: testID) }
#if DEBUG
        // An explicit own-fixture profile contains only the existing public
        // connection reference, never a token. It enables visible acceptance
        // against that already-authorized account without repeating OAuth or
        // changing the installed app's preferences. Recovery journals below
        // CommanderCloudJournalLocation stay in this test root.
        if let data = try? Data(contentsOf: root.appendingPathComponent("GoogleQueueFixture.json")), data.count <= 64 * 1024 {
            do {
                let profile = try JSONDecoder().decode(CloudConnection.self, from: data)
                try profile.validate()
                guard profile.kind == "drive" else { throw CloudConnection.failure("cloud_invalid") }
                var profiles = [profile]
                let peerURL = root.appendingPathComponent("GoogleQueuePeerFixture.json")
                if FileManager.default.fileExists(atPath: peerURL.path) {
                    let bytes = try Data(contentsOf: peerURL)
                    guard bytes.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                    let peers = try JSONDecoder().decode([CloudConnection].self, from: bytes)
                    guard peers.count <= 4 else { throw CloudConnection.failure("cloud_invalid") }
                    for peer in peers {
                        try peer.validate()
                        // Public aliases of the same already-authorized account,
                        // restricted to explicitly named own test directories.
                        guard peer.kind == "drive", peer.remote == profile.remote, peer.configPath == profile.configPath,
                              peer.root.hasPrefix("OpenCommander-"), !profiles.contains(where: { $0.id == peer.id })
                        else { throw CloudConnection.failure("cloud_invalid") }
                        profiles.append(peer)
                    }
                }
                try CloudConnection.save(profiles)
            } catch { preconditionFailure("Owned Google queue fixture profile is invalid") }
        }
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-reset"),
           ProcessInfo.processInfo.arguments.contains("--mac-parity-online-binding") {
            do {
                let profile = CloudConnection.bindingAcceptanceFixture(root)
                try Data("[fixture]\ntype = drive\ntoken = {\"access_token\":\"SYNTHETIC_UI_ONLY\"}\n".utf8)
                    .write(to: URL(fileURLWithPath: profile.configPath), options: .atomic)
                chmod(profile.configPath, 0o600)
                try Data("synthetic binding fixture\n".utf8).write(to: root.appendingPathComponent("BindingFixture.txt"), options: .atomic)
                try Data("synthetic changed binding\n".utf8).write(to: root.appendingPathComponent("BindingChanged.txt"), options: .atomic)
                try CloudConnection.save([profile])
            } catch { preconditionFailure("Owned binding fixture could not be prepared") }
        }
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-dropbox-delete") {
            do {
                let bytes = try Data(contentsOf: root.appendingPathComponent("DropboxDeleteFixture.json"))
                guard bytes.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_limit") }
                let profile = try JSONDecoder().decode(CloudConnection.self, from: bytes)
                let prefix = "OpenCommander-LiveQA-Delete-20261028-"
                let fixture = (profile.root as NSString).lastPathComponent
                guard profile.kind == "dropbox", fixture.hasPrefix(prefix),
                      UUID(uuidString: String(fixture.dropFirst(prefix.count))) != nil
                else { throw CloudConnection.failure("cloud_invalid") }
                var profiles = CloudConnection.load()
                guard !profiles.contains(where: { $0.id == profile.id }) else { throw CloudConnection.failure("cloud_invalid") }
                profiles.append(profile)
                try CloudConnection.save(profiles)
            } catch { preconditionFailure("Owned Dropbox deletion fixture is invalid") }
        }
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-cross-provider-move") {
            do {
                struct Fixture: Decodable {
                    let source: CloudConnection
                    let target: CloudConnection
                    let fixture: String
                }
                let bytes = try Data(contentsOf: root.appendingPathComponent("CrossProviderMoveFixture.json"))
                guard bytes.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_limit") }
                let value = try JSONDecoder().decode(Fixture.self, from: bytes)
                let prefix = "OpenCommander-LiveQA-20261027-"
                guard value.fixture.hasPrefix(prefix),
                      UUID(uuidString: String(value.fixture.dropFirst(prefix.count))) != nil,
                      Set([value.source.kind, value.target.kind]) == ["drive", "dropbox"],
                      value.source.root == value.fixture, value.target.root == value.fixture
                else { throw CloudConnection.failure("cloud_invalid") }
                try CloudConnection.save([value.source, value.target])
            } catch { preconditionFailure("Owned cross-provider move fixture is invalid") }
        }
#endif
        let historyFixture = root.appendingPathComponent("AcceptanceHistory.json")
        if defaults.string(forKey: "acceptance_history_root") != root.path,
           let bytes = try? Data(contentsOf: historyFixture), bytes.count <= 2 * 1024 * 1024,
           let history = try? JSONDecoder().decode([OperationType].self, from: bytes), history.count <= 1000,
           history.allSatisfy({ operation in
               switch operation {
               case .cloud(let record):
                   return record.undo == nil && record.source.hasPrefix(root.path + "/") && record.destination.hasPrefix(root.path + "/")
               case .copy(let records):
                   // One actual oldest-page Undo, restricted to named synthetic
                   // files with a live proof, never an arbitrary seeded action.
                   guard records.count == 1, let record = records.first,
                         record.source == root.appendingPathComponent("Left/HistoryUndoSource.txt"),
                         record.destination == root.appendingPathComponent("Right/HistoryOldestUndo.txt"),
                         record.replacedBackup == nil, record.quarantinedSource == nil else { return false }
                   do { try record.verifyUnchangedDestination(); return true } catch { return false }
               default: return false
               }
           }) {
            defaults.removeObject(forKey: "operation_history_v2")
            defaults.set(bytes, forKey: "operation_history_v1")
            defaults.set(root.path, forKey: "acceptance_history_root")
        }
        let preserveState = FileManager.default.fileExists(atPath: root.appendingPathComponent("PreserveAppState.txt").path)
        // Import only bounded, local fixture favourites into the isolated test
        // app's own defaults. A runner's defaults suite is not the Catalyst
        // application's preference domain. Never accept account/bookmark data.
        if defaults.string(forKey: "acceptance_locations_root") != root.path,
           let bytes = try? Data(contentsOf: root.appendingPathComponent("AcceptanceLocations.json")),
           bytes.count <= 16 * 1024,
           let locations = try? JSONDecoder().decode([DesktopLocationPreference].self, from: bytes),
           !locations.isEmpty, locations.count <= 16,
           Set(locations.map(\.path)).count == locations.count,
           locations.allSatisfy({ location in
               guard let resolved = realpath(location.path, nil) else { return false }
               defer { free(resolved) }
               let physicalPath = String(cString: resolved)
               var directory: ObjCBool = false
               return location.custom && location.bookmark == nil &&
                   physicalPath.hasPrefix(root.path + "/") &&
                   FileManager.default.fileExists(atPath: physicalPath, isDirectory: &directory) && directory.boolValue
           }) {
            DesktopLocationPreferences.save(locations)
            defaults.set(root.path, forKey: "acceptance_locations_root")
            try? Data("imported\n".utf8).write(to: root.appendingPathComponent("AcceptanceLocationsImported.txt"), options: .atomic)
        }
        let initializeState = !preserveState || defaults.string(forKey: "acceptance_state_root") != root.path
        if initializeState { defaults.set("en", forKey: "language") }
        for key in ["onboarding_shown", "mac_full_disk_access_onboarding_shown"] { defaults.set(true, forKey: key) }
        // Exercise the real first-run choice only in this isolated QA profile.
        // Preserve the recorded answer on relaunch, just as production does.
        if ProcessInfo.processInfo.arguments.contains("--mac-parity-folder-onboarding") {
            if initializeState { defaults.removeObject(forKey: "mac_folder_default_prompt_v1") }
        } else {
            defaults.set(true, forKey: "mac_folder_default_prompt_v1")
        }
        if initializeState {
            for (pane, directory) in [("1", "Left"), ("2", "Right")] {
                defaults.removeObject(forKey: "folder_bookmark_pane_" + pane)
                defaults.removeObject(forKey: "folder_last_visited_pane_" + pane)
                defaults.set(root.appendingPathComponent(directory).path, forKey: "folder_path_pane_" + pane)
            }
        }
        defaults.set(root.path, forKey: "acceptance_state_root")
    }
#endif

    private func prepareStaleFolderBookmarkFixture() {
        let defaults = UserDefaults.commander
        defaults.set(true, forKey: "ios_file_access_onboarding_v2_shown")
        defaults.set(true, forKey: "onboarding_shown")
        defaults.set(Data("not-a-bookmark".utf8), forKey: "folder_bookmark_pane_1")
        defaults.set(Data("not-a-bookmark".utf8), forKey: "folder_bookmark_pane_2")
        defaults.set("/private/unavailable", forKey: "folder_path_pane_1")
        defaults.set("/private/unavailable", forKey: "folder_path_pane_2")
    }

    private func resetMediaImportFixtures() {
#if targetEnvironment(simulator)
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: documents.appendingPathComponent("Media", isDirectory: true))
#endif
    }

    private func prepareImageViewerFixtures() {
#if targetEnvironment(macCatalyst)
        return
#else
        let fileManager = FileManager.default
        UserDefaults.commander.set("en", forKey: "language")
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent("ImageViewerQA", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        func png(color: UIColor, text: String) -> Data? {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600))
            return renderer.pngData { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 72),
                    .foregroundColor: UIColor.white,
                ]
                let size = (text as NSString).size(withAttributes: attributes)
                (text as NSString).draw(
                    at: CGPoint(x: (900 - size.width) / 2, y: (600 - size.height) / 2),
                    withAttributes: attributes
                )
            }
        }

        let first = folder.appendingPathComponent("01-first.png")
        let second = folder.appendingPathComponent("02-second.png")
        try? png(color: UIColor.systemBlue, text: "FIRST")?.write(to: first, options: .atomic)
        try? png(color: UIColor.systemGreen, text: "SECOND")?.write(to: second, options: .atomic)
        try? Data("not an image".utf8).write(
            to: folder.appendingPathComponent("03-corrupt.png"), options: .atomic)

        let zip = folder.appendingPathComponent("gallery.zip")
        try? fileManager.removeItem(at: zip)
        if let archive = Archive(url: zip, accessMode: .create) {
            try? archive.addEntry(with: first.lastPathComponent, fileURL: first)
            try? archive.addEntry(with: second.lastPathComponent, fileURL: second)
        }
#endif
    }
#endif

}
