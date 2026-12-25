import XCTest

/// What is typed goes to the active window without another tap.
@MainActor final class FocusTests: XCTestCase {
    private let app = XCUIApplication()
    private let shell = Hub.session
    private let talk = Hub.conversation
    private let talk2 = Hub.conversation2

    private func start(_ sessions: String...) throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        app.start(hardwareKeyboard: true)
        connectHardwareKeyboard()
        for session in sessions {
            if session == shell { app.openSession(session) } else { app.openConversation(session) }
        }
    }

    /// A place in the middle of a window, above its message box.
    private func middle(of session: String) -> XCUICoordinate {
        app.otherElements[session].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
    }

    private var typed: [String: String] = [:]

    /// Types without a tap, and checks that only this window got it.
    private func type(_ text: String, reaches session: String, _ when: String, line: UInt = #line) {
        let before = Hub.received(by: shell).count
        app.typeText(text)
        typed[session, default: ""] += text
        if session == shell {
            XCTAssertTrue(
                waitUntil { Array(Hub.received(by: shell).dropFirst(before)) == Array(text.utf8) }, when, line: line)
        }
        for talk in [talk, talk2] where app.messageBox(of: talk).exists {
            let expected = typed[talk] ?? ""
            XCTAssertTrue(
                waitUntil { app.messageBox(of: talk).value as? String ?? "" == expected },
                "\(when): \(app.messageBox(of: talk).value ?? "") in \(talk)", line: line)
        }
        if session != shell { XCTAssertEqual(Hub.received(by: shell).count, before, when, line: line) }
    }

    func testOneTapThenTyping() throws {
        try start(shell, talk, talk2)
        type("a", reaches: talk2, "opened")
        for (index, session) in [talk, shell, talk2, talk, talk2, shell].enumerated() {
            middle(of: session).tap()
            type("\(index)", reaches: session, "tapped \(session)")
        }
        app.header(of: talk).tap()
        type("b", reaches: talk, "header")
        app.tapRow(shell)
        type("c", reaches: shell, "sidebar")
        app.buttons["Close \(shell)"].tap()
        XCTAssertTrue(waitUntil { !app.buttons["Close \(shell)"].exists })
        type("d", reaches: talk, "closed")
    }

    func testTypingGoesOnWithoutATap() throws {
        try start(shell, talk)
        for session in [talk, shell] {
            app.header(of: session).tap()
            type("a", reaches: session, "selected")

            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
            app.activate()
            XCTAssertTrue(waitUntil { app.moreButton.isHittable })
            type("b", reaches: session, "background")

            app.moreButton.tap()
            app.buttons["Settings"].tap()
            XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
            app.buttons["Done"].tap()
            XCTAssertTrue(waitUntil { !app.buttons["Done"].exists })
            type("c", reaches: session, "settings")

            app.buttons["New session"].firstMatch.tap()
            app.textFields["name"].tap()
            app.textFields["name"].typeText("x")
            app.buttons["Cancel"].firstMatch.tap()
            XCTAssertTrue(waitUntil { !app.textFields["name"].exists })
            type("d", reaches: session, "form")

            app.moreButton.tap()
            XCTAssertTrue(app.buttons["Sign out"].waitForExistence(timeout: 5))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
            XCTAssertTrue(waitUntil { !app.buttons["Sign out"].exists })
            type("e", reaches: session, "menu")

            app.openMenu(of: session)
            app.buttons["Kill"].firstMatch.tap()
            XCTAssertTrue(app.alerts.buttons["Cancel"].waitForExistence(timeout: 5))
            app.alerts.buttons["Cancel"].tap()
            XCTAssertTrue(waitUntil { app.alerts.count == 0 })
            type("f", reaches: session, "alert")

            app.buttons["Maximize \(session)"].tap()
            type("g", reaches: session, "maximized")
            for arrangement in ["Grid", "Focus", "Grid"] {
                app.arrange(as: arrangement)
                type("h", reaches: session, arrangement)
            }
        }
    }

    func testATapOnTextTypesIntoItsBox() throws {
        try start(talk, shell)
        app.header(of: talk).tap()
        app.typeText("a single tap")
        app.buttons["Send to \(talk)"].tap()
        let text = app.text("You wrote: a single tap")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        let word = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 10))
        for press in [{ word.tap() }, { word.tap() }, { word.click() }] {
            app.header(of: shell).tap()
            type("a", reaches: shell, "selected")
            press()
            for letter in ["b", "c", "d"] { type(letter, reaches: talk, "tapped") }
        }
    }

    func testATapOnSelectedTextTypesIntoItsBox() throws {
        try start(talk)
        app.typeText("a tap on a selection")
        app.buttons["Send to \(talk)"].tap()
        let text = app.text("You wrote: a tap on a selection")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        let word = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 10))
        word.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any)["Copy"].firstMatch.waitForExistence(timeout: 5))
        app.messageBox(of: talk).tap()
        type("a", reaches: talk, "tapped the box")
        word.tap()
        for letter in ["b", "c", "d"] { type(letter, reaches: talk, "tapped the text") }
        word.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any)["Copy"].firstMatch.waitForExistence(timeout: 5))
        word.tap()
        for letter in ["e", "f", "g"] { type(letter, reaches: talk, "tapped the selection") }
    }

    func testATapOnALinkAsksBeforeItOpens() throws {
        try start(talk)
        app.typeText("[a long name for the link](https://example.com/page)")
        app.buttons["Send to \(talk)"].tap()
        let text = app.text("You wrote: a long name")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 130, dy: 10)).tap()
        let question = app.alerts["Open this link?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertTrue(question.staticTexts["https://example.com/page"].exists)
        question.buttons["Cancel"].tap()
        XCTAssertTrue(waitUntil { !question.exists })
        type("a", reaches: talk, "cancelled")
    }

    func testADoubleTapSelectsTextAndTheWindowButNotItsBox() throws {
        try start(talk, shell)
        app.header(of: talk).tap()
        app.typeText("a double tap")
        app.buttons["Send to \(talk)"].tap()
        let text = app.text("You wrote: a double tap")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        app.header(of: shell).tap()
        type("a", reaches: shell, "selected")

        // On "wrote".
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 10)).doubleTap()
        XCTAssertTrue(waitUntil { app.isActive(talk) })
        let before = Hub.received(by: shell).count
        let copy = app.descendants(matching: .any)["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        app.typeKey("x", modifierFlags: [])
        connectHardwareKeyboard()
        let box = app.messageBox(of: talk)
        box.tap()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(waitUntil { box.value as? String == "wrote" }, "\(box.value ?? "")")
        XCTAssertEqual(Hub.received(by: shell).count, before)
    }

    func testAnOpenOnScreenKeyboardMovesAlong() throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        app.goHome()
        app.openConversation(talk)
        app.goHome()
        app.openSession(shell)
        let keyboard = app.keyboards.firstMatch
        XCTAssertFalse(keyboard.exists && keyboard.isHittable, "opening a session opens no keyboard")
        let top = app.terminal.frame.minY

        app.header(of: talk).tap()
        app.messageBox(of: talk).tap()
        XCTAssertTrue(waitUntil { keyboard.isHittable })
        type("a", reaches: talk, "tapped")
        app.header(of: shell).tap()
        type("b", reaches: shell, "from a box to a terminal")
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertTrue(waitUntil { app.terminal.frame.minY == top }, "its few lines stay in sight: \(app.terminal.frame.minY), not \(top)")
        app.header(of: talk).tap()
        type("c", reaches: talk, "from a terminal to a box")
        XCTAssertTrue(keyboard.isHittable)

        app.header(of: shell).tap()
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })
        app.hideKeyboard()
        app.header(of: talk).tap()
        XCTAssertTrue(app.messageBox(of: talk).waitForExistence(timeout: 5))
        XCTAssertFalse(waitUntil(timeout: 1) { keyboard.exists && keyboard.isHittable }, "a closed one stays closed")
    }

    func testAnOpenOnScreenKeyboardMovesToANewWindow() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        app.openConversation(talk)
        app.messageBox(of: talk).tap()
        XCTAssertTrue(waitUntil { app.keyboards.firstMatch.isHittable })
        type("a", reaches: talk, "tapped")
        app.tapRow(shell)
        type("b", reaches: shell, "a new terminal")
        app.tapRow(talk2)
        type("c", reaches: talk2, "a new box")
        XCTAssertTrue(app.keyboards.firstMatch.isHittable)
    }

    func testAWindowSelectedUnderASheetIsTypedIntoOnceItHasClosed() throws {
        try start(talk, shell)
        for (number, session) in [(1, talk), (2, shell)] {
            app.moreButton.tap()
            app.buttons["Settings"].tap()
            XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
            app.typeKey("\(number)", modifierFlags: .command)
            connectHardwareKeyboard()
            app.buttons["Done"].tap()
            XCTAssertTrue(waitUntil { !app.buttons["Done"].exists })
            XCTAssertTrue(app.isActive(session), "\(session) was selected")
            type("a", reaches: session, "\(session)")
        }
    }

    func testANewSessionIsTypedInto() throws {
        try start(talk)
        type("a", reaches: talk, "opened")
        let name = shell.replacingOccurrences(of: "device", with: "0typed")
        app.buttons["New session"].firstMatch.tap()
        app.textFields["name"].tap()
        app.textFields["name"].typeText(name)
        app.buttons["Create"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { !app.textFields["name"].exists && app.isOpen(name) })
        // It runs a plain shell, which writes nothing down by itself.
        app.typeText("printf new > '\(Hub.file(of: name))'\n")
        XCTAssertTrue(waitUntil { Hub.received(by: name) == Array("new".utf8) }, app.messageBox(of: talk).value as? String ?? "")
        XCTAssertEqual(app.messageBox(of: talk).value as? String, "a")
    }
}
