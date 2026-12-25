import XCTest

@MainActor final class WideTests: XCTestCase {
    private let app = XCUIApplication()

    func testEveryLayoutShowsAndTypesIntoTheSameTerminals() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        let name = Hub.others[0]
        for session in [Hub.others[1], Hub.others[2], name] { app.openSession(session) }
        type("a", into: name)

        app.buttons["Focus"].tap()
        type("b", into: name)
        // The first is the one in the sidebar.
        app.buttons.matching(identifier: "\(Hub.others[1]), Unknown, devhost").element(boundBy: 1).tap()
        type("c", into: Hub.others[1])

        app.buttons["Grid"].tap()
        app.buttons["Maximize \(name)"].tap()
        type("d", into: name)
        app.buttons["Back to the grid"].tap()
        let tiles = terminals.count
        app.buttons["Close \(name)"].tap()
        XCTAssertTrue(waitUntil { !app.buttons["Close \(name)"].exists })
        XCTAssertEqual(terminals.count, tiles - 1)
    }

    func testTheLastOfFourWindowsRisesAboveTheKeyboardAtOnce() throws {
        continueAfterFailure = false
        try turnToLandscape()
        app.launchSignedIn()
        for talk in talks { app.openConversation(talk) }
        let box = app.messageBox(of: talks[3])
        box.tap()
        XCTAssertTrue(waitUntil { box.isAboveKeyboard(of: app) }, "\(box.frame)")
    }

    func testAWindowThatIsPartlyBelowTheGridRisesAboveTheKeyboard() throws {
        continueAfterFailure = false
        try turnToLandscape()
        app.launchSignedIn()
        for session in Hub.others.prefix(4) { app.openSession(session) }
        for talk in talks { app.openConversation(talk) }
        let box = app.messageBox(of: talks[3])
        let send = app.buttons["Send to \(talks[3])"]
        let header = app.header(of: talks[3]).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        header.press(
            forDuration: 0, thenDragTo: header.withOffset(CGVector(dx: 0, dy: 75)), withVelocity: .slow,
            thenHoldForDuration: 0.2)
        XCTAssertTrue(waitUntil { box.isHittable && !send.isHittable }, "\(box.frame) \(send.frame)")
        box.tap()
        XCTAssertTrue(waitUntil { send.isAboveKeyboard(of: app) }, "\(send.frame)")
    }

    func testTheLastSessionOfTheSidebarCanBeReachedWithTheKeyboardUp() throws {
        continueAfterFailure = false
        try turnToLandscape()
        app.launchSignedIn()
        app.openConversation(talks[0])
        app.messageBox(of: talks[0]).tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(waitUntil { keyboard.isHittable })
        let last = app.row(talks[3])
        for _ in 1...3 where !last.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.45))
                .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)))
        }
        XCTAssertTrue(last.isAboveKeyboard(of: app), "\(last.frame)")
    }

    private var talks: [String] { ["", "b", "c", "d"].map { Hub.conversation + $0 } }

    private var terminals: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "terminal") }

    private func type(_ text: String, into session: String) {
        app.terminal(of: session).tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        app.typeText(text)
        XCTAssertTrue(waitUntil { Hub.received(by: session).last == text.utf8.last }, "\(text) in \(session)")
        app.hideKeyboard()
    }
}

@MainActor extension XCUIElement {
    fileprivate func isAboveKeyboard(of app: XCUIApplication) -> Bool {
        let keyboard = app.keyboards.firstMatch
        return keyboard.isHittable && frame.maxY <= keyboard.frame.minY && isHittable
    }
}

@MainActor extension XCTestCase {
    /// Where the keyboard covers half of an iPad.
    fileprivate func turnToLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    /// Unfolds a Duo until the test ends, and skips on an iPhone.
    func makeWide() throws {
        if let hinge = XCUIDevice.shared.hinge {
            hinge.angle = .pi
            addTeardownBlock { @MainActor in hinge.angle = 0 }
        } else {
            try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        }
    }
}
