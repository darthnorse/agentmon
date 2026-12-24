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

    private var terminals: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "terminal") }

    private func type(_ text: String, into session: String) {
        app.terminal(of: session).tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        app.typeText(text)
        XCTAssertTrue(waitUntil { Hub.received(by: session).last == text.utf8.last }, "\(text) in \(session)")
        app.hideKeyboard()
    }
}

@MainActor extension XCTestCase {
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
