import UIKit
import XCTest

@MainActor final class AttachTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchSignedIn()
        app.openSession()
    }

    private func path(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).last { $0.contains("/.agentmon/uploads/") }.map(String.init)
    }

    private func pickAPhoto() {
        app.buttons["Photos"].tap()
        let photo = app.scrollViews.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()
        let add = app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Done'}")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
    }

    func testAPhotoGoesWithTheMessage() throws {
        let talk = Hub.conversation
        app.goHome()
        app.openConversation(talk)
        app.messageBox(of: talk).tap()
        app.messageBox(of: talk).typeText("look")
        app.buttons["Add a file"].tap()
        pickAPhoto()
        let ready = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'On devhost, ready to send'")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 20))
        // The system's introduction to its keyboard, on a new simulator.
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        app.buttons["Send to \(talk)"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'You: look /'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        let file = try XCTUnwrap(FileManager.default.contents(atPath: XCTUnwrap(path(in: sent.label))))
        XCTAssertNotNil(UIImage(data: file))
        XCTAssertFalse(ready.exists)
    }

    func testAFileSentToATerminalIsTypedAsItsPath() throws {
        let before = Hub.received.count
        app.openMenu(of: Hub.session)
        app.buttons["Send a file"].firstMatch.tap()
        pickAPhoto()
        XCTAssertTrue(waitUntil(timeout: 20) { Hub.received.count > before && Hub.received.last == 32 })
        let typed = String(decoding: Hub.received[before...], as: UTF8.self)
        let file = try XCTUnwrap(FileManager.default.contents(atPath: XCTUnwrap(path(in: typed))))
        XCTAssertNotNil(UIImage(data: file))
    }

    func testAFileGoesToTheTabWhoseMenuWasOpened() throws {
        try XCTSkipIf(app.isWide)
        app.goHome()
        app.openSession(Hub.others[0])
        let before = Hub.received.count, other = Hub.received(by: Hub.others[0]).count
        app.openMenu(of: Hub.session)
        app.buttons["Send a file"].firstMatch.tap()
        pickAPhoto()
        XCTAssertTrue(waitUntil(timeout: 20) { Hub.received.count > before && Hub.received.last == 32 })
        XCTAssertEqual(Hub.received(by: Hub.others[0]).count, other)
    }

    func testAnImagePastedIntoTheTerminalIsTypedAsItsPath() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).pngData {
            UIColor.orange.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        app.terminal.tap()
        XCTAssertTrue(app.escapeKey.waitForExistence(timeout: 5))
        UIPasteboard.general.setData(image, forPasteboardType: "public.png")
        let before = Hub.received.count
        app.buttons["Paste"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { Hub.received.last == 32 })
        let typed = String(decoding: Hub.received[before...], as: UTF8.self)
        XCTAssertEqual(FileManager.default.contents(atPath: try XCTUnwrap(path(in: typed))), image)
    }

    func testACodeBlockIsCopied() {
        XCTAssertFalse(app.buttons["Copy code block"].exists)
        app.terminate()
        app.launchSignedIn()
        app.openSession(Hub.claude)
        let copy = app.buttons["Copy code block"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 2))
        app.terminal.tap()
        XCTAssertTrue(app.escapeKey.waitForExistence(timeout: 5))
        app.buttons["Paste"].firstMatch.tap()
        XCTAssertTrue(waitUntil { Hub.received(by: Hub.claude) == Array("echo copied".utf8) })
    }

    /// Both ways the system lets an app read the clipboard without asking.
    func testPastingText() throws {
        // An iPhone simulator takes no letters from a hardware keyboard.
        let takesKeys = app.frame.width > 700
        if takesKeys { connectHardwareKeyboard() }
        app.terminal.tap()
        XCTAssertTrue(app.escapeKey.waitForExistence(timeout: 5))
        if takesKeys {
            UIPasteboard.general.string = "command"
            app.typeKey("v", modifierFlags: .command)
            XCTAssertTrue(waitUntil { Hub.received.suffix(7) == Array("command".utf8)[...] })
        }
        // Last, because the system's note about it takes the next key.
        UIPasteboard.general.string = "button"
        app.buttons["Paste"].firstMatch.tap()
        XCTAssertTrue(waitUntil { Hub.received.suffix(6) == Array("button".utf8)[...] })
    }
}
