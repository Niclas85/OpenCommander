import AppKit
import FSKit
import ServiceManagement
import OSLog

/// Opt-in, while OpenCommander is running. Never force-unmount or repair.
final class NTFSAutoMount {
    static let shared = NTFSAutoMount()
    private let preference = "ntfs_automatic_external_write_v1"
    private let queue = DispatchQueue(label: "OpenCommander.NTFSAutoMount")
    private var attempted: [String: NTFSAccessPolicy.MediaAttachment] = [:]
    private var extensionDisabledUntilRetry = false // Accessed only on queue.
    private var observers: [NSObjectProtocol] = []
    private var lastStatus = ""
    private var manualRetryPending = false // Main queue only.
    private enum Approval { case backgroundService, extensions, fullDiskAccess, staleHelper }
    private var pendingApproval: Approval?
    private var openedApproval = false
    private var presentingSettings = false
    private var preparingSetup = false
    private struct WritableMountFailure: Error {
        let cause: Error
        let readOnlyConfirmed: Bool
    }
    private let logger = Logger(subsystem: NTFSAccessPolicy.service, category: "Automount")
    private var service: SMAppService { .daemon(plistName: NTFSAccessPolicy.service + ".plist") }
    private func text(_ de: String, _ en: String) -> String {
        let preference = UserDefaults.commander.string(forKey: "language") ?? ""
        let locale = preference.isEmpty ? Locale.current : Locale(identifier: preference)
        return locale.language.languageCode?.identifier == "de" ? de : en
    }
    private var extensionApprovalInstructions: String {
        let url = Bundle.main.bundleURL.appendingPathComponent(NTFSExtensionRegistration.moduleRelativePath)
        let name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenCommander NTFS"
        return text(
            "Öffne unter Erweiterungen › Nach Kategorie die Dateisystemerweiterungen und aktiviere «\(name)». Kehre danach zu OpenCommander zurück.",
            "Under Extensions › By Category, open File System Extensions and enable ‘\(name)’. Then return to OpenCommander.")
    }
    private var backgroundApprovalInstructions: String {
        text("Aktiviere «OpenCommander» unter App-Hintergrundaktivitäten. " + extensionApprovalInstructions,
             "Enable OpenCommander under App Background Activity. " + extensionApprovalInstructions)
    }
    private var fullDiskAccessInstructions: String {
        text("Aktiviere «OpenCommander» unter Datenschutz & Sicherheit › Festplattenvollzugriff. Falls macOS darum bittet, öffne OpenCommander erneut. Der Mac kann dabei eingeschaltet bleiben.",
             "Enable OpenCommander under Privacy & Security › Full Disk Access. If macOS asks, reopen OpenCommander. The Mac can stay running.")
    }

    func start() {
        guard CommanderProfile.alternate == nil else { return }
        guard observers.isEmpty else { return }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.scan() })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let returnedFromSettings = self.openedApproval
            self.openedApproval = false
            if returnedFromSettings, self.service.status != .enabled {
                self.showSettings()
                return
            }
            self.scan(retry: returnedFromSettings, showResult: returnedFromSettings)
        })
        scan()
    }
    func showSettings(startSetup: Bool = false) {
        guard !presentingSettings, !preparingSetup else { return }
        guard #available(macOS 15.4, *) else {
            let alert = NSAlert()
            alert.messageText = text("NTFS-Schreiben benötigt macOS 15.4", "NTFS writing requires macOS 15.4")
            alert.informativeText = text("Ab macOS 15.4 kannst du den Schreibzugriff hier einrichten. Deine NTFS-Laufwerke kannst du mit dem aktuellen macOS weiterhin lesen.",
                                         "You can set up write access here on macOS 15.4 or later. You can still read NTFS drives on your current macOS version.")
            alert.addButton(withTitle: text("Schließen", "Close"))
            alert.runModal()
            return
        }
        if CommanderProfile.alternate != nil {
            let alert = NSAlert()
            alert.messageText = text("Automatischer NTFS-Schreibzugriff", "Automatic NTFS write access")
            alert.informativeText = text(
                "Diese systemweite Einstellung ist nur im Hauptprofil verfügbar und wird in separaten Profilen (--state-dir) nicht verändert.",
                "This system-wide setting is only available in the main profile and cannot be modified from an alternate profile (--state-dir).")
            alert.addButton(withTitle: text("Schließen", "Close"))
            alert.runModal()
            return
        }
        let enabled = UserDefaults.standard.bool(forKey: preference)
        let serviceStatus = service.status
        let registered = serviceStatus == .enabled || serviceStatus == .requiresApproval
        if startSetup && (!enabled || !registered) {
            enable()
            return
        }
        if startSetup && pendingApproval != .staleHelper {
            if let approval = nextApproval {
                openApproval(approval)
            } else {
                scan(retry: true, showResult: true)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = text("Automatischer NTFS-Schreibzugriff", "Automatic NTFS write access")
        var actions: [() -> Void] = []
        func addAction(_ title: String, _ action: @escaping () -> Void) -> NSButton {
            actions.append(action)
            return alert.addButton(withTitle: title)
        }
        if !enabled || !registered {
            alert.informativeText = text("Richte Schreiben auf externen USB-NTFS-Laufwerken einmalig ein. OpenCommander richtet den Hilfsdienst ein und öffnet die Einstellungen für die Freigaben von macOS.",
                                         "Set up writing to external USB NTFS drives once. OpenCommander sets up its helper and opens the settings for macOS approvals.") + "\n\n" + backgroundApprovalInstructions
            _ = addAction(text("NTFS-Schreiben einrichten", "Set Up NTFS Writing")) { self.enable() }
        } else if serviceStatus == .requiresApproval || pendingApproval == .extensions || pendingApproval == .backgroundService {
            alert.informativeText = serviceStatus == .requiresApproval ? backgroundApprovalInstructions : extensionApprovalInstructions
            _ = addAction(text("Anmeldeobjekte & Erweiterungen öffnen", "Open Login Items & Extensions")) {
                self.openApproval(self.nextApproval ?? .extensions)
            }
        } else if pendingApproval == .staleHelper {
            alert.informativeText = text(
                "Ein Hilfsdienst aus einer anderen OpenCommander-Version läuft noch. Registriere ihn für diese Version neu. Falls macOS eine Bestätigung verlangt, folge den Systemeinstellungen.",
                "A helper from another OpenCommander version is still running. Register it again for this version. If macOS asks for approval, follow the steps in System Settings.")
            _ = addAction(text("NTFS-Hilfsdienst neu registrieren", "Register NTFS Helper Again")) { self.repairHelper() }
        } else if pendingApproval == .fullDiskAccess {
            alert.informativeText = fullDiskAccessInstructions
            _ = addAction(text("Festplattenvollzugriff öffnen", "Open Full Disk Access")) { self.openApproval(.fullDiskAccess) }
        } else {
            alert.informativeText = text("Unter «Orte» zeigt das Laufwerk «Lesen/Schreiben», sobald es schreibbar eingebunden ist. OpenCommander prüft neu angeschlossene USB-NTFS-Laufwerke automatisch, solange die App läuft.",
                                         "In Locations, the drive shows ‘Read/Write’ once it is writable. OpenCommander automatically checks newly attached USB NTFS drives while it runs.")
        }
        if !lastStatus.isEmpty { alert.informativeText += "\n\n" + lastStatus }
        if enabled && serviceStatus == .enabled && !manualRetryPending && pendingApproval != .staleHelper {
            let check = pendingApproval == nil ? text("Laufwerke prüfen", "Check Drives") : text("Schreibzugriff erneut versuchen", "Retry write access")
            _ = addAction(check) { self.scan(retry: true, showResult: true) }
        }
        if enabled {
            _ = addAction(text("Deaktivieren", "Disable")) {
                UserDefaults.standard.set(false, forKey: self.preference)
                self.openedApproval = false
                self.pendingApproval = nil
                self.lastStatus = ""
                if registered { self.service.unregister { error in if let error { self.report(error.localizedDescription) } } }
            }
        }
        addAction(text("Schließen", "Close")) {}.keyEquivalent = "\u{1b}"
        presentingSettings = true
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        presentingSettings = false
        if actions.indices.contains(index) { actions[index]() }
    }

    private var nextApproval: Approval? {
        if service.status == .requiresApproval { return .backgroundService }
        // The helper can be approved in the same visit as the extension.
        return pendingApproval == .backgroundService ? .extensions : pendingApproval
    }

    private func openApproval(_ approval: Approval) {
        pendingApproval = approval
        openedApproval = true
        switch approval {
        case .backgroundService, .extensions:
            SMAppService.openSystemSettingsLoginItems()
        case .fullDiskAccess:
            guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
                  NSWorkspace.shared.open(url) else {
                openedApproval = false
                lastStatus = text("Öffne Datenschutz & Sicherheit › Festplattenvollzugriff in den Systemeinstellungen.",
                                  "Open Privacy & Security › Full Disk Access in System Settings.")
                showSettings()
                return
            }
        case .staleHelper:
            openedApproval = false
            showSettings()
        }
    }

    private func enable() {
        do {
            guard let plan = try NTFSExtensionRegistration.plan(for: Bundle.main.bundleURL),
                  writeModule(from: plan) != nil else {
                throw NTFSAccessPolicy.failure(text("Installiere die signierte OpenCommander-Version mit NTFS-Schreibunterstützung unter Programme.",
                                                   "Install the signed OpenCommander version with NTFS write support in Applications."))
            }
            preparingSetup = true
            NTFSExtensionRegistration.prepare(plan) { result in
                self.preparingSetup = false
                do {
                    try result.get()
                    try self.registerHelper()
                } catch {
                    self.lastStatus = error.localizedDescription
                    self.showSettings()
                }
            }
        } catch {
            lastStatus = error.localizedDescription
            showSettings()
        }
    }

    private func repairHelper() {
        guard !preparingSetup, !manualRetryPending, pendingApproval == .staleHelper, service.status == .enabled else { return }
        preparingSetup = true
        service.unregister { error in
            DispatchQueue.main.async {
                self.preparingSetup = false
                do {
                    if let error { throw error }
                    try self.registerHelper(openExtensionSettings: false)
                } catch {
                    self.lastStatus = error.localizedDescription
                    self.showSettings()
                }
            }
        }
    }

    private func registerHelper(openExtensionSettings: Bool = true) throws {
        do {
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        } catch {
            // Service Management can throw when registration waits for approval.
            guard service.status == .requiresApproval else { throw error }
        }
        switch service.status {
        case .enabled, .requiresApproval:
            UserDefaults.standard.set(true, forKey: preference)
            lastStatus = ""
            if service.status == .enabled && !openExtensionSettings {
                pendingApproval = nil
                scan(retry: true, showResult: true)
                return
            }
            openApproval(service.status == .requiresApproval ? .backgroundService : .extensions)
        default:
            throw NTFSAccessPolicy.failure(text("macOS hat den NTFS-Hintergrunddienst noch nicht registriert. Versuche die Einrichtung erneut.",
                                               "macOS has not registered the NTFS background service. Try setup again."))
        }
    }
    private func writeModule() throws -> (identifier: String, alias: String)? {
        guard let plan = try NTFSExtensionRegistration.plan(for: Bundle.main.bundleURL) else { return nil }
        return writeModule(from: plan)
    }

    private func writeModule(from plan: NTFSExtensionRegistration.Plan) -> (identifier: String, alias: String)? {
        guard let module = Bundle(url: plan.module), let identifier = module.bundleIdentifier,
              module.object(forInfoDictionaryKey: "OpenCommanderNTFSWriteCondition") as? String == "OPENCOMMANDER_NTFS3G_EXPERIMENTAL",
              let attributes = module.object(forInfoDictionaryKey: "EXAppExtensionAttributes") as? [String: Any],
              let alias = attributes["FSShortName"] as? String, ["openntfs", "openntfs2"].contains(alias) else { return nil }
        return (identifier, alias)
    }

    private func report(_ message: String, approval: Approval? = nil) {
        logger.log("NTFS: \(message, privacy: .public)")
        DispatchQueue.main.async {
            self.lastStatus = message
            self.pendingApproval = approval
        }
    }

    private func extensionIsDisabled(identifier: String) -> Bool {
        guard #available(macOS 15.4, *) else { return false }
        let ready = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var disabled = false
        FSClient.shared.fetchInstalledExtensions { modules, error in
            let matching = modules?.filter { $0.bundleIdentifier == identifier } ?? []
            lock.lock()
            // FSKit can omit an active registered module. Only an explicit
            // disabled response is grounds to leave the source mount alone.
            disabled = NTFSAccessPolicy.extensionExplicitlyDisabled(
                matchingStates: matching.map(\.isEnabled), discoveryFailed: error != nil)
            lock.unlock()
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 3) == .success else { return false }
        lock.lock()
        defer { lock.unlock() }
        return disabled
    }
    private func waitForExtensionApproval(_ identifier: String) -> Bool {
        guard extensionIsDisabled(identifier: identifier) else { return false }
        extensionDisabledUntilRetry = true
        report(text("Die NTFS-Dateisystemerweiterung ist deaktiviert.", "The NTFS file system extension is disabled."),
               approval: .extensions)
        return true
    }

    private func scan(retry: Bool = false, showResult: Bool = false) {
        guard CommanderProfile.alternate == nil,
              UserDefaults.standard.bool(forKey: preference), service.status == .enabled else { return }
        if retry {
            guard !manualRetryPending else { return }
            manualRetryPending = true
        }
        queue.async {
            defer {
                if retry {
                    DispatchQueue.main.async {
                        self.manualRetryPending = false
                        if showResult, UserDefaults.standard.bool(forKey: self.preference) {
                            self.showSettings()
                        }
                    }
                }
            }
            do {
                guard UserDefaults.standard.bool(forKey: self.preference), self.service.status == .enabled else { return }
                if retry { self.extensionDisabledUntilRetry = false }
                guard !self.extensionDisabledUntilRetry else { return }
                guard let (identifier, alias) = try self.writeModule() else {
                    if retry {
                        self.report(self.text("Die NTFS-Dateisystemerweiterung ist nicht verfügbar.",
                                              "The NTFS file-system extension is unavailable."))
                    }
                    return
                }
                // Check without touching a disk, even if an attached volume
                // is already mounted read/write.
                if retry && self.reportStaleHelperIfNeeded() { return }
                if retry {
                    if self.waitForExtensionApproval(identifier) { return }
                    DispatchQueue.main.async {
                        self.pendingApproval = nil
                        self.lastStatus = ""
                    }
                }
                let data = try NTFSAccessPolicy.run("/usr/sbin/diskutil", ["list", "-plist", "external", "physical"])
                let listing = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                let disks = listing?["AllDisks"] as? [String] ?? []
                if retry { self.attempted.removeAll() }
                let partitions = disks.filter(NTFSAccessPolicy.validDevice)
                let seen = Set(partitions)
                var checkedExtension = retry
                var checkedHelper = retry
                var foundWritable = false
                var attemptedMount = false
                for disk in partitions {
                    guard let info = try? NTFSAccessPolicy.info(disk), let uuid = NTFSAccessPolicy.mountIdentity(info, device: disk) else { continue }
                    guard let path = NTFSAccessPolicy.automaticMountSource(info, device: disk, uuid: uuid) else {
                        if retry, info["WritableVolume"] as? Bool == true,
                           let volumeUUID = UUID(uuidString: uuid) {
                            let path = "/Volumes/OpenCommander-" + volumeUUID.uuidString
                            if NTFSAccessPolicy.writableMountConfirmed(info, device: disk, uuid: uuid, expectedPath: path,
                                                                       mounted: NTFSAccessPolicy.mountedFileSystem(at: path)) {
                                foundWritable = true
                            }
                        }
                        continue
                    }
                    let attachment = NTFSAccessPolicy.MediaAttachment(uuid: uuid, entryID: NTFSAccessPolicy.mediaEntryID(device: disk))
                    if let previous = self.attempted[disk], previous.matches(attachment) {
                        if previous.entryID == nil { self.attempted[disk] = attachment }
                        continue
                    }
                    if !checkedExtension {
                        if self.waitForExtensionApproval(identifier) { return }
                        checkedExtension = true
                    }
                    if !checkedHelper {
                        if self.reportStaleHelperIfNeeded() { return }
                        checkedHelper = true
                    }
                    guard UserDefaults.standard.bool(forKey: self.preference), self.service.status == .enabled else { break }
                    attemptedMount = true
                    self.attempted[disk] = attachment // No repeated unmount/fallback loop on one attachment.
                    do { try self.mount(disk: disk, attachment: attachment, alias: alias, moduleIdentifier: identifier, sourceMountPath: path) }
                    catch {
                        let mountFailure = error as? WritableMountFailure
                        let cause = mountFailure?.cause ?? error
                        let summary = mountFailure?.readOnlyConfirmed == true
                            ? self.text("NTFS bleibt schreibgeschützt verfügbar.", "NTFS is still available read-only.")
                            : self.text("Der automatische NTFS-Schreibzugriff wurde nicht bestätigt.",
                                        "Automatic NTFS write access could not be confirmed.")
                        let details: String
                        var approval: Approval?
                        if let error = cause as? NTFSAccessPolicy.CommandExit, error.writeRefused {
                            details = self.text(
                                "Der NTFS-Treiber hat den Schreibzugriff abgelehnt. Prüfe das Laufwerk unter Windows und wirf es dort sicher aus.",
                                "The NTFS driver refused write access. Check the drive in Windows and eject it safely.")
                        } else if let error = cause as? NTFSAccessPolicy.CommandExit, error.isUnavailable {
                            if error.extensionDisabled {
                                self.extensionDisabledUntilRetry = true
                                approval = .extensions
                                details = self.text(
                                    "Die NTFS-Dateisystemerweiterung ist deaktiviert.",
                                    "The NTFS file system extension is disabled.")
                            } else {
                                details = self.text(
                                    "Die NTFS-Erweiterung konnte dieses Laufwerk nicht zum Schreiben einbinden.",
                                    "The NTFS extension could not mount this drive for writing.")
                            }
                        } else if (cause as NSError) == NTFSAccessPolicy.staleHelper {
                            approval = .staleHelper
                            details = self.text("Der registrierte NTFS-Hilfsdienst läuft aus einer anderen App-Kopie.",
                                                "The registered NTFS helper is running from another copy of the app.")
                        } else if NTFSAccessPolicy.isDeviceAccessDenied(cause) {
                            approval = .fullDiskAccess
                            details = self.text("macOS hat den direkten Gerätezugriff verweigert.", "macOS denied direct device access.")
                        } else {
                            details = cause.localizedDescription
                        }
                        let recovery = mountFailure?.readOnlyConfirmed == false ? self.text(
                            "Ein schreibgeschützter Einhängeort konnte ebenfalls nicht bestätigt werden. Prüfe das Laufwerk im Festplattendienstprogramm.",
                            "A read-only mount could not be confirmed either. Check the volume in Disk Utility.") : ""
                        self.report([summary, details, recovery].filter { !$0.isEmpty }.joined(separator: " "),
                                    approval: approval)
                        if approval != nil { break }
                    }
                }
                self.attempted = self.attempted.filter { seen.contains($0.key) }
                if retry && !attemptedMount {
                    DispatchQueue.main.async {
                        if foundWritable {
                            self.pendingApproval = nil
                            self.lastStatus = self.text("Ein USB-NTFS-Laufwerk ist schreibbar eingebunden.",
                                                        "A USB NTFS drive is mounted with write access.")
                        } else if self.pendingApproval == nil {
                            self.lastStatus = self.text("Schließe ein externes USB-NTFS-Laufwerk an, um den Schreibzugriff zu prüfen.",
                                                        "Connect an external USB NTFS drive to verify write access.")
                        }
                    }
                }
            } catch { self.report(error.localizedDescription) }
        }
    }
    private func reportStaleHelperIfNeeded() -> Bool {
        guard let executable = Bundle.main.executableURL,
              let requirement = try? NTFSAccessPolicy.signingRequirement(identifier: NTFSAccessPolicy.service),
              NTFSAccessPolicy.registeredHelperIsStale(
                expected: executable.deletingLastPathComponent().appendingPathComponent("OpenCommanderNTFSAccess"),
                signingRequirement: requirement
              ) else { return false }
        report(text("Der registrierte NTFS-Hilfsdienst läuft aus einer anderen App-Kopie.",
                    "The registered NTFS helper is running from another copy of the app."),
               approval: .staleHelper)
        return true
    }

    private func mount(disk: String, attachment: NTFSAccessPolicy.MediaAttachment, alias: String,
                       moduleIdentifier: String, sourceMountPath: String) throws {
        // Use the user-context mount client: FSKit approval is per login user.
        let uuid = attachment.uuid
        guard let volumeUUID = UUID(uuidString: uuid) else { throw NTFSAccessPolicy.failure("Invalid volume identity") }
        let mountPoint = URL(fileURLWithPath: "/Volumes/OpenCommander-" + volumeUUID.uuidString)
        let signingRequirement = try NTFSAccessPolicy.signingRequirement(identifier: NTFSAccessPolicy.service)
        let current = try NTFSAccessPolicy.info(disk)
        let currentEntryID = NTFSAccessPolicy.mediaEntryID(device: disk)
        guard attachment.stillAttached(as: currentEntryID),
              NTFSAccessPolicy.automaticMountSource(current, device: disk, uuid: uuid) == sourceMountPath else {
            throw changedMountSource()
        }
        let verifiedAttachment = NTFSAccessPolicy.MediaAttachment(uuid: uuid, entryID: currentEntryID)
        do {
            _ = try NTFSAccessPolicy.run("/usr/sbin/diskutil", ["unmount", "/dev/" + disk])
            try mountWithLease(disk: disk, attachment: verifiedAttachment, alias: alias, moduleIdentifier: moduleIdentifier, mountPoint: mountPoint,
                               signingRequirement: signingRequirement)
        } catch {
            let restored = NTFSAccessPolicy.restoreReadOnlyMount(device: disk, attachment: verifiedAttachment, currentEntryID: {
                NTFSAccessPolicy.mediaEntryID(device: disk)
            }, readInfo: {
                try NTFSAccessPolicy.info(disk)
            }, mountReadOnly: {
                _ = try NTFSAccessPolicy.run("/usr/sbin/diskutil", ["mount", "readOnly", "/dev/" + disk])
            })
            throw WritableMountFailure(cause: error, readOnlyConfirmed: restored)
        }
        self.report(self.text("NTFS-Schreibzugriff aktiv.", "NTFS write access active."))
    }

    private func changedMountSource() -> NSError {
        NTFSAccessPolicy.failure(text("Das NTFS-Laufwerk oder sein Einhängeort hat sich geändert.",
                                     "The NTFS volume or its mount point has changed."))
    }

    private func mountWithLease(disk: String, attachment: NTFSAccessPolicy.MediaAttachment, alias: String,
                                moduleIdentifier: String, mountPoint: URL, signingRequirement: String) throws {
        let uuid = attachment.uuid
        guard attachment.stillAttached(as: NTFSAccessPolicy.mediaEntryID(device: disk)) else { throw changedMountSource() }
        let connection = NSXPCConnection(machServiceName: NTFSAccessPolicy.service, options: .privileged)
        connection.setCodeSigningRequirement(signingRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: NTFSAccessProtocol.self)
        connection.resume(); defer { connection.invalidate() }
        let ready = DispatchSemaphore(value: 0), lock = NSLock()
        var token: String?, failure: NSError?
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in lock.lock(); failure = error as NSError; lock.unlock(); ready.signal() } as? NTFSAccessProtocol
        guard let proxy else { throw NTFSAccessPolicy.failure("NTFS helper unavailable") }
        proxy.begin(device: disk, uuid: uuid) { value, error in lock.lock(); token = value; failure = error; lock.unlock(); ready.signal() }
        guard ready.wait(timeout: .now() + 35) == .success else { throw NTFSAccessPolicy.failure("NTFS helper timed out") }
        lock.lock(); let lease = token, beginError = failure; lock.unlock()
        guard let lease else {
            if let beginError, NTFSAccessPolicy.isDeviceAccessDenied(beginError),
               let executable = Bundle.main.executableURL,
               NTFSAccessPolicy.helperIsFromDifferentBundle(pid: connection.processIdentifier,
                   expected: executable.deletingLastPathComponent().appendingPathComponent("OpenCommanderNTFSAccess")) {
                throw NTFSAccessPolicy.staleHelper
            }
            throw beginError ?? NTFSAccessPolicy.failure("NTFS helper refused access")
        }
        var mountError: Error?
        do {
            guard attachment.stillAttached(as: NTFSAccessPolicy.mediaEntryID(device: disk)) else { throw changedMountSource() }
            _ = try NTFSAccessPolicy.run("/sbin/mount", ["-F", "-t", alias, "-o", "nosuid,nodev,noowners", "/dev/" + disk, mountPoint.path],
                                         timeout: 40, fsKitModule: moduleIdentifier)
        } catch { mountError = error }
        let restored = DispatchSemaphore(value: 0)
        var restoreError: NSError?
        proxy.end(token: lease) { error in lock.lock(); restoreError = error; lock.unlock(); restored.signal() }
        guard restored.wait(timeout: .now() + 10) == .success else { throw NTFSAccessPolicy.failure("NTFS permission restoration not confirmed") }
        lock.lock(); let finalError = restoreError; lock.unlock()
        if let finalError { throw finalError }
        do {
            let info = try NTFSAccessPolicy.info(disk)
            guard attachment.stillAttached(as: NTFSAccessPolicy.mediaEntryID(device: disk)) else { throw changedMountSource() }
            if NTFSAccessPolicy.writableMountConfirmed(info, device: disk, uuid: uuid, expectedPath: mountPoint.path,
                                                      mounted: NTFSAccessPolicy.mountedFileSystem(at: mountPoint.path)) {
                return
            }
        } catch {
            throw mountError ?? error
        }
        throw mountError ?? NTFSAccessPolicy.failure("Writable NTFS mount not confirmed")
    }
}
