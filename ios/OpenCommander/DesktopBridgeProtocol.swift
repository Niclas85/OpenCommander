import Foundation

#if targetEnvironment(macCatalyst) || os(macOS)
import CoreGraphics

extension Notification.Name {
    static let commanderUSBDevicesChanged = Notification.Name("OpenCommander.USBDevicesChanged")
}

enum CommanderMainWindowGeometry {
    static let preferredMinimum = CGSize(width: 900, height: 600)

    static func minimumSize(within visible: CGRect) -> CGSize {
        CGSize(width: min(preferredMinimum.width, visible.width),
               height: min(preferredMinimum.height, visible.height))
    }

    static func fittedFrame(_ requested: CGRect, within visible: CGRect) -> CGRect {
        let minimum = minimumSize(within: visible)
        let width = max(minimum.width, min(requested.width, visible.width))
        let height = max(minimum.height, min(requested.height, visible.height))
        let x = max(visible.minX, min(requested.minX, visible.maxX - width))
        let y = max(visible.minY, min(requested.minY, visible.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

@objc(OpenCommanderDesktopBridgeProtocol)
protocol DesktopBridgeProtocol: Sendable {
    func renderDrawingSVG(_ data: Data, limit: Int) -> CGImage?
    func dragModifierKeys() -> Int
    func registerFileDropTarget(_ identifier: String, handler: @escaping (CGPoint, [URL], Int, Bool) -> Bool)
    func registerMainWindowCloseHandler(_ handler: @escaping (@escaping (Bool) -> Void) -> Void)
    func registerMainWindowForwardDeleteHandler(_ handler: @escaping (_ removeCompleted: Bool) -> Bool)
    func registerMainWindowPaneTransferHandler(_ handler: @escaping (_ move: Bool) -> Bool)
    func setMainWindowDarkMode(_ darkMode: Bool)
    init()
    func showNTFSWriteSettings()
    func setFolderApplication(_ application: URL, completion: @escaping (NSError?) -> Void)
    func registerFinderFolderService(_ handler: @escaping (URL) -> Bool)
    func openFile(_ url: URL, application: URL?, completion: @escaping (Bool, NSError?) -> Void)
    func verifyFileProviderItem(_ url: URL, inDomainRoot root: URL, completion: @escaping (NSError?) -> Void)
    func alternateWebApplications(for url: URL) -> [URL]
    func promptForRename(initialName: String, title: String, cancelTitle: String,
                         completion: @escaping (String?) -> Void) -> Bool
    func mountSMBShare(_ url: URL, user: String?, password: String?, completion: @escaping (Int32, URL?) -> Void)
    func mountWebDAVShare(_ url: URL, user: String?, password: String?, completion: @escaping (URL?, NSError?) -> Void)
    func previewFile(_ url: URL, closed: @escaping () -> Void) -> Bool
    func chooseApplication(for url: URL, title: String, completion: @escaping (Bool, NSError?) -> Void)
    func unmountedVolumes(completion: @escaping ([[String: String]], NSError?) -> Void)
    func mountVolume(_ device: [String: String], completion: @escaping (URL?, NSError?) -> Void)
    func isEjectableVolume(_ url: URL) -> Bool
    func ejectVolume(_ url: URL, refusal: @escaping ([URL]) -> String?, completion: @escaping (NSError?) -> Void)
    func observeUSBDevices()
    func connectedIPhones() -> [String]
    func openIPhoneMediaImporter(completion: @escaping (Bool) -> Void)
    func installedCloudApplications() -> [[String: String]]
    func chooseArchiveDestination(name: String, directory: URL, title: String, completion: @escaping (URL?) -> Void)
    func chooseLocation(title: String, completion: @escaping (URL?) -> Void)
    func makeLocalAccessBookmark(_ url: URL) throws -> Data
    func resolveLocalAccessBookmark(_ data: Data, scoped: Bool) throws -> URL
    func remoteOperation(_ requestID: String, connection: Data, password: String?, operation: String,
                         path: String, destination: String?, localURL: URL?, completion: @escaping (Data?, NSError?) -> Void)
    func cancelRemoteOperation(_ requestID: String)
    func remoteHostKeys(_ connection: Data, completion: @escaping (String?, NSError?) -> Void)
    func cloudOperation(_ requestID: String, connection: Data, operation: String, path: String,
                        destination: String?, localURL: URL?, completion: @escaping (Data?, NSError?) -> Void)
    func cancelCloudOperation(_ requestID: String)
    func shutdownCloudOperations()
    func cloudIdentity(_ connection: Data, cancellation: Progress, completion: @escaping (String?, NSError?) -> Void)
    func previewCloudBinding(_ connection: Data, completion: @escaping (Data?, NSError?) -> Void)
    func confirmCloudBinding(_ connection: Data, preview: Data, completion: @escaping (NSError?) -> Void)
    func cloudSetup(_ requestID: String, connection: Data, state: String?, answer: String?, password: Bool, oauthClient: Data?,
                    browser: @escaping (URL) -> Void, completion: @escaping (Data?, NSError?) -> Void)
    func chooseCloudConfiguration(title: String, completion: @escaping (URL?) -> Void)
    func stableVolumeIdentity(_ url: URL) -> String?
    func loopbackNFSExportIdentity(_ url: URL) -> String?
    func loopbackNFSServerPort(_ url: URL) -> NSNumber?
    func registerOnlineDragSource(_ identifier: String, items: @escaping (CGPoint) -> (() -> [[String: String]])?,
                                  write: @escaping (String, URL, @escaping (NSError?) -> Void) -> Void)
    func removeOnlineDragSource(_ identifier: String)
}
#endif

#if targetEnvironment(macCatalyst)
enum DesktopBridge {
    static let shared: DesktopBridgeProtocol? = {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let bundle = Bundle(url: plugins.appendingPathComponent("OpenCommanderMacBridge.bundle")) else {
            CommanderDragDiagnostics.event("native bridge bundle missing"); return nil
        }
        do { try bundle.loadAndReturnError() }
        catch { CommanderDragDiagnostics.event("native bridge load failed \(error)"); return nil }
        guard let type = bundle.principalClass as? DesktopBridgeProtocol.Type else {
            CommanderDragDiagnostics.event("native bridge class unavailable \(String(describing: bundle.principalClass))"); return nil
        }
        return type.init()
    }()
}
#endif
