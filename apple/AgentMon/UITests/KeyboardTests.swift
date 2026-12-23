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
                hideKeyboard()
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
            hideKeyboard()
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
        expect(Array("ls".utf8), "typing") { app.typeText("ls") }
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
        XCTAssertEqual(Array(Hub.received.dropFirst(before)), bytes, name)
    }

    private func hideKeyboard() {
        app.buttons["Hide keyboard"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !app.escapeKey.exists || !app.escapeKey.isHittable })
    }
}
