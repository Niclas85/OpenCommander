#if targetEnvironment(simulator)
import XCTest

final class SharedDownloadTests: XCTestCase {
    private let commander = XCUIApplication()
    private let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")

    func testShareFileFromFilesAndOpenAfterAppSwitch() {
        continueAfterFailure = false
        commander.launchArguments = ["--files-picker-fixture", "-language", "en", "-AppleLanguages", "(en)"]
        commander.launch()
        files.launch()

        let share = files.buttons["QLOverlayDefaultActionButtonAccessibilityIdentifier"].firstMatch
        let browse = files.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "Durchsuchen"])).firstMatch
        if !share.exists, browse.waitForExistence(timeout: 8), browse.isHittable, !browse.isSelected { browse.tap() }
        let fileList = files.collectionViews["File View"].cells
        let fixture = fileList.matching(NSPredicate(format: "label BEGINSWITH %@", "PickerFixture")).firstMatch
        let folder = fileList.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenCommander,")).firstMatch
        if !share.exists && !fixture.isHittable {
            if !folder.isHittable {
                let location = files.descendants(matching: .any)
                    .matching(NSPredicate(format: "identifier != %@", "BackButton"))
                    .matching(NSPredicate(format: "label IN %@", ["On My iPhone", "Auf meinem iPhone"])).firstMatch
                XCTAssertTrue(location.waitForExistence(timeout: 10), files.debugDescription)
                location.tap()
            }
            XCTAssertTrue(folder.waitForExistence(timeout: 10), files.debugDescription)
            folder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        if !share.exists {
            XCTAssertTrue(fixture.waitForExistence(timeout: 10), files.debugDescription)
            fixture.tap()
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10), files.debugDescription)
        share.tap()

        let titles = ["Download with OpenCommander", "Download mit OpenCommander"]
        let entry = files.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@ AND (identifier == %@ OR identifier == %@)",
            titles + ["OpenCommander"], "shareCell", "com.github.niklaus85.OpenCommander.Share")).firstMatch
        if !entry.isHittable {
            let more = files.cells.matching(NSPredicate(format: "identifier == %@ AND label IN %@",
                                                        "shareCell", ["More", "Mehr"])).firstMatch
            for _ in 0..<3 where !more.isHittable {
                // The system share sheet places app entries in a horizontal row.
                if let row = files.collectionViews.allElementsBoundByIndex.first(where: {
                    $0.isHittable && $0.frame.height < 180 && $0.frame.width > 200
                }) { row.swipeLeft() }
            }
            if !entry.isHittable, more.isHittable { more.tap() }
        }
        XCTAssertTrue(entry.waitForExistence(timeout: 12), files.debugDescription)
        XCTAssertTrue(entry.isHittable, files.debugDescription)
        entry.tap()

        let save = files.buttons["ShareDownloadSave"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), files.debugDescription)
        XCTAssertTrue(files.staticTexts.matching(NSPredicate(format: "label IN %@", titles)).firstMatch.exists)
        let extensionScreen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        extensionScreen.name = "iPhone-share-entry"
        extensionScreen.lifetime = .keepAlways
        add(extensionScreen)
        save.tap()
        let extensionPreview = files.otherElements["QLPreviewControllerView"].firstMatch
        XCTAssertTrue(extensionPreview.waitForExistence(timeout: 20), files.debugDescription)
        commander.activate()
        XCTAssertTrue(commander.otherElements["QLPreviewControllerView"].firstMatch.waitForExistence(timeout: 20),
                      commander.debugDescription)
        let testText = commander.textViews.matching(NSPredicate(format: "label == %@", "OpenCommander Files preview test"))
        XCTAssertTrue(testText.firstMatch.waitForExistence(timeout: 10), commander.debugDescription)
    }
}
#endif
