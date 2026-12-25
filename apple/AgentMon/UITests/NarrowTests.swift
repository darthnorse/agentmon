import XCTest

@MainActor final class NarrowTests: XCTestCase {
    private let app = XCUIApplication()
    /// How long the other devices' sessions can be the ones that have waited longest.
    private static let othersWait = 90.0

    private func start() throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        app.goHome()
    }

    /// All devices show the same session on top, so only one tests what is there.
    private func startAlone() throws {
        try XCTSkipUnless(XCUIDevice.shared.hinge == nil)
        try start()
    }

    func testAnsweringFromHome() throws {
        try startAlone()
        Hub.report("blocked", for: "asks")
        addTeardownBlock { @MainActor in Hub.report("working", for: "asks") }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "asks, Needs you")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: Self.othersWait) { (card.value as? String)?.contains("Push it?") == true }, "\(card.value ?? "")")
        let key = String(Hub.session.last!)
        let before = Hub.received(by: "asks").count { $0 == key.utf8.first }
        XCTAssertTrue(waitUntil { app.buttons[key].isEnabled })
        app.buttons[key].tap()
        XCTAssertTrue(waitUntil { Hub.received(by: "asks").count { $0 == key.utf8.first } == before + 1 })
        XCTAssertTrue(card.exists)

        card.tap()
        XCTAssertTrue(app.terminal.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["asks, Needs you, devhost"].isSelected)
    }

    func testACommandIsAllowedFromHome() throws {
        try answerFromHome("command", in: Hub.conversation + "c", pressing: "Allow", sends: #""decision":"accept""#)
    }

    func testAQuestionIsAnsweredFromHome() throws {
        try answerFromHome("question", in: Hub.conversation, pressing: "Blue", sends: #""answers":{"#)
    }

    private func answerFromHome(_ recording: String, in talk: String, pressing button: String, sends answer: String) throws {
        try startAlone()
        app.ask(recording, in: talk)
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS ', Needs you, '")).firstMatch
        XCTAssertTrue(waitUntil(timeout: Self.othersWait) { first.exists && first.label.hasPrefix(talk + ",") })
        let asked = Hub.sent(to: talk).count

        app.press(button)
        XCTAssertTrue(waitUntil { Hub.sent(to: talk).dropFirst(asked).contains(answer) })
        XCTAssertTrue(waitUntil(timeout: 10) { !app.row(talk).label.contains("Needs you") })
        XCTAssertFalse(app.buttons["All sessions"].exists, "it was not opened")
    }

    func testTheNextSessionIsNotLiftedForAKeyboardThatHasGone() throws {
        try start()
        let box = app.messageBox(of: Hub.conversation), next = app.messageBox(of: Hub.conversation2)
        app.openConversation(Hub.conversation2)
        XCTAssertTrue(app.buttons["Mode, model and effort"].firstMatch.waitForExistence(timeout: 10), "all of the box is there")
        let nextPlace = next.frame.maxY
        app.goHome()
        app.openConversation(Hub.conversation)
        XCTAssertTrue(waitUntil { !app.showsKeyboard })
        let place = box.frame.maxY
        for round in 1...3 {
            box.tap()
            XCTAssertTrue(waitUntil { app.showsKeyboard && box.frame.maxY < place - 100 }, "round \(round)")
            app.goHome()
            XCTAssertTrue(waitUntil { !app.showsKeyboard })
            app.openConversation(Hub.conversation2)
            XCTAssertFalse(app.showsKeyboard)
            XCTAssertTrue(waitUntil { abs(next.frame.maxY - nextPlace) < 1 }, "round \(round): \(next.frame), not \(nextPlace)")
            app.goHome()
            app.openConversation(Hub.conversation)
        }
    }

    func testSixTabs() throws {
        try start()
        for session in [Hub.session] + Hub.others {
            app.openSession(session)
            app.buttons["All sessions"].tap()
        }
        app.openSession(Hub.session)
        let bar = app.descendants(matching: .any)["Open sessions"].firstMatch.frame
        XCTAssertTrue((0..<30).contains(app.terminal.frame.minY - bar.maxY), "\(app.terminal.frame) below \(bar)")
        // Each step brings the next tab into view.
        for (index, session) in Hub.others.enumerated() {
            let tab = app.buttons["\(session), Unknown, devhost"]
            tab.tap()
            XCTAssertTrue(waitUntil { tab.isSelected && bar.insetBy(dx: -1, dy: -1).contains(tab.frame) }, "\(tab.frame) in \(bar)")
            app.terminal.tap()
            XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
            app.typeText("\(index)")
            XCTAssertTrue(waitUntil { Hub.received(by: session).last == "\(index)".utf8.first }, session)
        }
        app.hideKeyboard()
        app.buttons["\(Hub.others[4]), Unknown, devhost"].swipeRight()
        XCTAssertTrue(waitUntil { app.buttons["\(Hub.others[3]), Unknown, devhost"].isSelected })
    }

    func testALongNameFitsItsTab() throws {
        try start()
        for session in Hub.others.prefix(3) {
            app.openSession(session)
            app.goHome()
        }
        app.openConversation(Hub.longName)
        let bar = app.descendants(matching: .any)["Open sessions"].firstMatch.frame
        let tab = app.header(of: Hub.longName)
        XCTAssertTrue(waitUntil { tab.frame.minX >= bar.minX - 1 && tab.frame.maxX <= bar.maxX + 1 }, "\(tab.frame) in \(bar)")
        XCTAssertTrue(tab.isSelected)
        app.buttons["Session"].firstMatch.tap()
        app.buttons["Close tab"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !app.isOpen(Hub.longName) })
    }

    func testTheUsageIsWithTheButtonsAtTheSide() throws {
        try start()
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge") }
        addTeardownBlock { @MainActor in hinge.angle = 0 }
        let talk = Hub.conversation
        app.openConversation(talk)
        app.messageBox(of: talk).tap()
        app.typeText("hello")
        app.buttons["Send to \(talk)"].tap()
        let usage = app.buttons.matching(NSPredicate(format: "label CONTAINS 'of this week used'")).firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 10))
        XCTAssertEqual(usage.frame.midX, app.buttons["Session"].frame.midX, accuracy: 4)
        hinge.angle = .pi
        XCTAssertTrue(app.buttons["Layout"].waitForExistence(timeout: 5))
        XCTAssertTrue(usage.waitForExistence(timeout: 5) && usage.isHittable)
    }

    func testFoldingKeepsTheDraftAndTheSession() throws {
        try start()
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge") }
        addTeardownBlock { @MainActor in hinge.angle = 0 }
        let talk = Hub.conversation
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        box.tap()
        box.typeText("half")
        for round in 1...5 {
            hinge.angle = .pi
            XCTAssertTrue(app.buttons["Layout"].waitForExistence(timeout: 5), "round \(round)")
            XCTAssertEqual(box.value as? String, "half")
            hinge.angle = 0
            XCTAssertTrue(app.buttons["All sessions"].waitForExistence(timeout: 5), "round \(round)")
            XCTAssertEqual(box.value as? String, "half")
        }
        app.buttons["Send to \(talk)"].tap()
        XCTAssertTrue(app.staticTexts["You: half"].firstMatch.waitForExistence(timeout: 10))
    }
}
