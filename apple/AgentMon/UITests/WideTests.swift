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

        app.arrange(as: "Focus")
        type("b", into: name)
        // The first can be the one in the sidebar.
        app.buttons.matching(identifier: "\(Hub.others[1]), Unknown, devhost").allElementsBoundByIndex.last?.tap()
        type("c", into: Hub.others[1])

        app.arrange(as: "Grid")
        app.buttons["Maximize \(name)"].tap()
        XCTAssertTrue(waitUntil { !app.buttons["Close \(name)"].exists })
        type("d", into: name)
        app.arrange(as: "Grid")
        XCTAssertTrue(app.buttons["Close \(name)"].waitForExistence(timeout: 5))
        let tiles = terminals.count
        app.buttons["Close \(name)"].tap()
        XCTAssertTrue(waitUntil { !app.buttons["Close \(name)"].exists })
        XCTAssertEqual(terminals.count, tiles - 1)
    }

    func testWindowsThatWereOpenHaveTheirPlacesAfterARestart() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        let open = talks.prefix(2)
        for talk in open { app.openConversation(talk) }
        func places() -> [CGRect] { open.map { app.window(of: $0).exists ? app.window(of: $0).frame : .zero } }
        XCTAssertTrue(waitUntil { places().allSatisfy { $0.width > 300 } }, "\(places())")
        let before = places()

        let panes = try XCTUnwrap(app.launchArguments.firstIndex(of: "-openPanes"))
        app.launchArguments.removeSubrange(panes...panes + 1)
        app.launch()
        XCTAssertTrue(app.window(of: talks[0]).waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { places() == before }, "\(places()) \(before)")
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
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        app.showSidebar()
        let last = app.row(talks[3])
        app.scrollToRow(talks[3])
        XCTAssertTrue(last.isAboveKeyboard(of: app), "\(last.frame)")
    }

    func testTheSidebarLiesOverTheWindowsAndLeavesThemAlone() throws {
        continueAfterFailure = false
        try makeWide()
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.openSession()
        XCTAssertTrue(waitUntil { !app.isSidebarOpen }, "a row closes it")
        app.openConversation(talks[0])
        app.messageBox(of: talks[0]).tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        let size = app.terminal.frame.size

        app.showSidebar()
        XCTAssertTrue(app.showsKeyboard)
        XCTAssertEqual(app.terminal.frame.height, size.height, accuracy: 0.01)
        XCTAssertEqual(app.terminal.frame.width, size.width, accuracy: 0.01)
        app.scrollToRow(talks[3])
        XCTAssertTrue(
            app.row(talks[3]).isAboveKeyboard(of: app),
            "\(app.row(talks[3]).frame) \(app.keyboards.firstMatch.frame) \(app.otherElements["Sessions"].firstMatch.frame)")
        app.window(of: talks[0]).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)).tap()
        XCTAssertTrue(waitUntil { !app.isSidebarOpen }, "a tap beside it closes it")

        app.tapRow(talks[0])
        XCTAssertTrue(waitUntil { !app.isSidebarOpen }, "so does the row of the active session")
        XCTAssertEqual(app.terminal.frame.height, size.height, accuracy: 0.01)
        XCTAssertEqual(app.terminal.frame.width, size.width, accuracy: 0.01)
        XCTAssertTrue(app.isActive(talks[0]))
    }

    func testOnAnIPadsSideTheSidebarIsBesideTheWindows() throws {
        continueAfterFailure = false
        try turnToLandscape()
        app.launchSignedIn()
        app.showSidebar()
        app.openSession()
        func count(_ button: String) -> Int { app.buttons.matching(identifier: button).count }
        XCTAssertEqual(count("Hide Sidebar"), 1, "it stays after a row was tapped, and has one button")
        XCTAssertEqual(count("Show Sidebar"), 0)
        let narrow = app.terminal.frame.width
        app.buttons["Hide Sidebar"].tap()
        XCTAssertTrue(waitUntil { app.terminal.frame.width > narrow + 200 })
        XCTAssertEqual(count("Show Sidebar"), 1)
        app.buttons["Show Sidebar"].tap()
        XCTAssertTrue(waitUntil { app.terminal.frame.width == narrow })

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 10) { count("Show Sidebar") == 1 && !app.isSidebarOpen }, "over the windows it starts closed")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 10) { app.isSidebarOpen && app.terminal.frame.width == narrow }, "as it was left")
    }

    /// The other devices' sessions can ask too.
    func testTheBarLeadsToTheSessionThatNeedsAnAnswer() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        app.openSession()
        Hub.report("blocked", for: Hub.others[4])
        addTeardownBlock { @MainActor in Hub.report("working", for: Hub.others[4]) }
        let jump = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Go to '")).firstMatch
        XCTAssertTrue(jump.waitForExistence(timeout: 15))
        let name = jump.label.dropFirst(6).prefix { $0 != "," }
        jump.tap()
        XCTAssertTrue(waitUntil { app.isActive(String(name)) }, "\(name)")
        XCTAssertTrue(waitUntil { !jump.exists || !jump.label.contains(name) }, "it is open now")
    }

    func testAWindowThatIsAloneGoesToTheEdges() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        app.openSession()
        let bar = app.navigationBars.firstMatch.frame
        for button in app.navigationBars.buttons.allElementsBoundByIndex {
            XCTAssertFalse(button.frame.intersects(app.terminal.frame), "no row is behind \(button.label)")
        }
        XCTAssertFalse(app.buttons["Close \(Hub.session)"].exists)
        app.openMenu(of: Hub.session)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !app.isOpen(Hub.session) })

        let talk = talks[0]
        app.openConversation(talk)
        XCTAssertLessThan(app.window(of: talk).frame.minY, bar.minY + 1, "its messages go on behind the bar")
        let box = app.messageBox(of: talk)
        box.tap()
        XCTAssertTrue(waitUntil { box.isAboveKeyboard(of: app) })
        XCTAssertLessThan(app.window(of: talk).frame.minY, bar.minY + 1, "also with the keyboard")
        box.typeText("a line")
        app.buttons["Send to \(talk)"].tap()
        XCTAssertTrue(app.text("You wrote: a line").waitForExistence(timeout: 10))
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        box.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0))
            .withOffset(CGVector(dx: 0, dy: bar.maxY + 20 - box.frame.minY)).tap()
        XCTAssertTrue(waitUntil { !app.showsKeyboard }, "a tap on the messages closes it")
    }

    func testMessagesScrollInAWindowThatFillsTheSpace() throws {
        continueAfterFailure = false
        try makeWide()
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        let talk = talks[0], latest = app.buttons["Latest"]
        app.ask("long", in: talk)
        app.openConversation(talk)
        let reply = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Line 100 of a long reply")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        func dragAndReturn(_ window: String) {
            func place(_ y: Double) -> XCUICoordinate {
                app.window(of: talk).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
            }
            XCTAssertTrue(waitUntil { !latest.exists }, "at the end at first, \(window)")
            place(0.4).press(forDuration: 0, thenDragTo: place(0.7))
            XCTAssertTrue(latest.waitForExistence(timeout: 5), "a drag scrolls in a window that is \(window)")
            latest.tap()
            XCTAssertTrue(waitUntil { !latest.exists }, window)
        }
        dragAndReturn("alone")

        app.openSession()
        app.buttons["Maximize \(talk)"].tap()
        XCTAssertTrue(waitUntil { !app.buttons["Close \(talk)"].exists })
        dragAndReturn("maximized")
        app.buttons["Layout"].tap()
        XCTAssertTrue(app.buttons["Grid"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Grid"].isSelected || app.buttons["Focus"].isSelected)
        app.buttons["Grid"].tap()
        XCTAssertTrue(app.buttons["Close \(talk)"].waitForExistence(timeout: 5), "back in the grid")
        app.title(Hub.session).tap()
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !app.isOpen(Hub.session) && app.isActive(talk) }, "the title's menu closes one of several")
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
        return app.showsKeyboard && frame.maxY <= keyboard.frame.minY && isHittable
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
