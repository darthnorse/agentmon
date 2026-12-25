import XCTest

@MainActor final class KeyboardTests: XCTestCase {
    private let app = XCUIApplication()

    /// Not in `setUp`: a failure in an async one hangs the run.
    private func start() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        app.launchSignedIn()
        app.openSession()
    }

    func testTheKeyRowComesWithTheKeyboard() {
        start()
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(waitUntil(timeout: 10) { (app.frame.width > app.frame.height) == orientation.isLandscape })
            app.terminal.tap()
            XCTAssertTrue(waitUntil { app.escapeKey.isHittable }, "\(orientation.rawValue)")
            app.hideKeyboard()
        }
    }

    func testTheTerminalComesBackToWhereItWas() {
        start()
        XCTAssertTrue(waitUntil { app.terminal.isHittable })
        let start = app.terminal.frame
        for round in 1...20 {
            app.terminal.tap()
            XCTAssertTrue(waitUntil { app.escapeKey.isHittable }, "round \(round)")
            XCTAssertEqual(app.terminal.frame, start, "round \(round): its few lines are at the top")
            app.hideKeyboard()
            XCTAssertTrue(waitUntil { app.terminal.frame == start }, "round \(round): \(app.terminal.frame), not \(start)")
        }
    }

    func testKeysArriveAsTheRightBytes() {
        start()
        app.terminal.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        let keys: [(String, [UInt8])] = [
            ("Escape", [0x1b]), ("Tab", [0x09]), ("Shift Tab", [0x1b, 0x5b, 0x5a]),
            ("Left", [0x1b, 0x5b, 0x44]), ("Up", [0x1b, 0x5b, 0x41]),
            ("Down", [0x1b, 0x5b, 0x42]), ("Right", [0x1b, 0x5b, 0x43]), ("New line", [0x0a]),
        ]
        for (name, bytes) in keys {
            expect(bytes, name) { app.buttons[name].firstMatch.tap() }
        }
        expect([0x03], "Control C") {
            app.buttons["Control"].firstMatch.tap()
            app.typeText("c")
        }
        expect(Array("ls\r".utf8), "typing") { app.typeText("ls\n") }
    }

    /// On an iPhone XCTest sends only the modifier. It never sends Return as a key.
    func testHardwareShortcutsArriveOnce() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start()
        app.terminal.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        expect([0x1b], "Command period") { app.typeKey(".", modifierFlags: .command) }
        expect([0x03], "Control C") { app.typeKey("c", modifierFlags: .control) }
        expect([0x1b, 0x5b, 0x41], "Up") { app.typeKey(XCUIKeyboardKey.upArrow, modifierFlags: []) }
    }

    /// The on-screen keyboard still comes up in the simulator, and shows that the
    /// field has focus.
    func testAHardwareKeyboardNeedsNoKeyRow() {
        start()
        app.start(hardwareKeyboard: true)
        app.openSession()
        app.terminal.tap()
        XCTAssertTrue(waitUntil { app.keyboards.firstMatch.isHittable })
        XCTAssertFalse(app.escapeKey.exists)
    }

    func testTurningTheDeviceAfterTheKeyboardLeavesTheTerminalInPlace() {
        start()
        let start = app.terminal.frame
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 10) { app.frame.width > app.frame.height })
        app.terminal.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        app.hideKeyboard()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 10) { app.frame.height > app.frame.width })
        RunLoop.current.run(until: .now + 1)
        XCTAssertEqual(app.terminal.frame, start)
    }

    func testALongMessageLeavesTheTerminalItsSize() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start()
        app.openConversation(Hub.conversation)
        let box = app.messageBox(of: Hub.conversation)
        // The keyboard covers a part of it on its way up.
        let line = box.frame.height
        box.tap()
        XCTAssertTrue(waitUntil { app.keyboards.firstMatch.isHittable })
        let terminal = app.terminal.frame.size
        box.typeText("one\ntwo\nthree\nfour")
        XCTAssertTrue(waitUntil { box.frame.height > line * 1.5 })
        XCTAssertLessThanOrEqual(box.frame.maxY, app.keyboards.firstMatch.frame.minY)
        RunLoop.current.run(until: .now + 2)
        XCTAssertEqual(app.terminal.frame.size, terminal)
        app.buttons["Send to \(Hub.conversation)"].tap()
        XCTAssertTrue(waitUntil { abs(box.frame.height - line) < 1 }, "\(box.frame.height), not \(line)")
        XCTAssertEqual(app.terminal.frame.size, terminal)
    }

    private func expect(_ bytes: [UInt8], _ name: String, when act: () -> Void) {
        let before = Hub.received.count
        act()
        _ = waitUntil { Hub.received.count >= before + bytes.count }
        RunLoop.current.run(until: .now + 0.2)
        XCTAssertEqual(Array(Hub.received.dropFirst(before)), bytes, name)
    }
}
