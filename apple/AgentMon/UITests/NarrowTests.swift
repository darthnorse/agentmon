import XCTest

@MainActor final class NarrowTests: XCTestCase {
    private let app = XCUIApplication()

    private func start() throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        if app.buttons["All sessions"].exists { app.buttons["All sessions"].tap() }
    }

    /// Every device shows the same blocked session, so each presses a key of its own.
    func testAnsweringFromHome() throws {
        try start()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "asks, Needs you")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { (card.value as? String)?.contains("Push it?") == true }, "\(card.value ?? "")")
        let key = String(Hub.session.last!)
        let before = Hub.received(by: "asks").count { $0 == key.utf8.first }
        app.buttons[key].tap()
        XCTAssertTrue(waitUntil { Hub.received(by: "asks").count { $0 == key.utf8.first } == before + 1 })
        XCTAssertTrue(card.exists)

        card.tap()
        XCTAssertTrue(app.terminal.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["asks, Needs you, devhost"].isSelected)
    }

    func testSixTabs() throws {
        try start()
        for session in [Hub.session] + Hub.others {
            app.openSession(session)
            app.buttons["All sessions"].tap()
        }
        app.openSession(Hub.session)
        // Each step brings the next tab into view.
        for (index, session) in Hub.others.enumerated() {
            app.buttons["\(session), Unknown, devhost"].tap()
            app.message.tap()
            app.message.typeText("\(index)")
            app.buttons["Send"].tap()
            XCTAssertTrue(waitUntil { Hub.received(by: session).suffix(2) == Array("\(index)\r".utf8) }, session)
        }
        app.hideKeyboard()
        app.buttons["\(Hub.others[4]), Unknown, devhost"].swipeRight()
        XCTAssertTrue(waitUntil { app.buttons["\(Hub.others[3]), Unknown, devhost"].isSelected })
    }

    func testFoldingKeepsTheDraftAndTheSession() throws {
        try start()
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge") }
        addTeardownBlock { @MainActor in hinge.angle = 0 }
        app.openSession(Hub.others[1])
        app.message.tap()
        app.message.typeText("half")
        for round in 1...5 {
            hinge.angle = .pi
            XCTAssertTrue(app.buttons["Focus"].waitForExistence(timeout: 5), "round \(round)")
            XCTAssertEqual(app.message.value as? String, "half")
            hinge.angle = 0
            XCTAssertTrue(app.buttons["All sessions"].waitForExistence(timeout: 5), "round \(round)")
            XCTAssertEqual(app.message.value as? String, "half")
        }
        app.buttons["Send"].tap()
        XCTAssertTrue(waitUntil { Hub.received(by: Hub.others[1]).suffix(5) == Array("half\r".utf8) })
    }
}
