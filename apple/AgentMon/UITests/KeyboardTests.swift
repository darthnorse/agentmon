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
            for field in [app.terminal, app.message] {
                field.tap()
                XCTAssertTrue(waitUntil { app.escapeKey.isHittable }, "\(field) \(orientation.rawValue)")
                app.hideKeyboard()
            }
        }
    }

    func testTheTerminalComesBackToWhereItWas() {
        start()
        XCTAssertTrue(waitUntil { app.terminal.isHittable })
        let start = app.terminal.frame
        for round in 1...20 {
            (round.isMultiple(of: 2) ? app.terminal : app.message).tap()
            XCTAssertTrue(waitUntil { app.escapeKey.isHittable }, "round \(round)")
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

    /// Escape should too, but the one XCTest sends arrives nowhere.
    func testTabReachesTheSessionFromTheMessageBox() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start()
        app.message.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        expect([0x09], "Tab") { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: []) }
        expect([0x1b, 0x5b, 0x5a], "Shift Tab") { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: .shift) }
    }

    /// The on-screen keyboard still comes up in the simulator, and shows that the
    /// field has focus.
    func testAHardwareKeyboardNeedsNoKeyRow() {
        start()
        app.start(hardwareKeyboard: true)
        app.openSession()
        for field in [app.terminal, app.message] {
            field.tap()
            XCTAssertTrue(waitUntil { app.keyboards.firstMatch.isHittable }, "\(field)")
            XCTAssertFalse(app.escapeKey.exists, "\(field)")
        }
        XCTAssertLessThanOrEqual(app.message.frame.maxY, app.keyboards.firstMatch.frame.minY)
    }

    func testTurningTheDeviceAfterTheKeyboardLeavesTheMessageBoxAtTheBottom() {
        start()
        let atBottom = app.message.frame
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 10) { app.frame.width > app.frame.height })
        app.message.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        app.hideKeyboard()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 10) { app.frame.height > app.frame.width })
        RunLoop.current.run(until: .now + 1)
        XCTAssertEqual(app.message.frame, atBottom)
    }

    func testALongMessageLeavesTheTerminalItsSize() {
        start()
        app.message.tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        let terminal = app.terminal.frame.size
        let line = app.message.frame.height
        app.message.typeText("one\ntwo\nthree\nfour")
        XCTAssertTrue(waitUntil { app.message.frame.height > line * 1.5 })
        RunLoop.current.run(until: .now + 2)
        XCTAssertEqual(app.terminal.frame.size, terminal)
        app.buttons["Send"].tap()
        XCTAssertTrue(waitUntil { Hub.received.last == 13 })
        XCTAssertEqual(app.terminal.frame.size, terminal)
    }

    func testAMessageArrivesWithReturn() {
        start()
        app.message.tap()
        app.message.typeText("hello")
        expect(Array("hello\r".utf8), "message") { app.buttons["Send"].tap() }
    }

    private func expect(_ bytes: [UInt8], _ name: String, when act: () -> Void) {
        let before = Hub.received.count
        act()
        _ = waitUntil { Hub.received.count >= before + bytes.count }
        RunLoop.current.run(until: .now + 0.2)
        XCTAssertEqual(Array(Hub.received.dropFirst(before)), bytes, name)
    }
}
