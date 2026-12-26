import XCTest

@MainActor final class ConversationTests: XCTestCase {
    private let app = XCUIApplication()
    private let talk = Hub.conversation

    func testAMessageGetsItsReplyAndDraggingHidesTheKeyboard() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        box.typeText("steps")
        app.buttons["Send to \(talk)"].tap()

        let sent = app.staticTexts["You: steps"].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertTrue(app.text("I'll read the brief").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read ")).firstMatch.exists)
        XCTAssertNotEqual(box.value as? String, "steps")

        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        sent.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        XCTAssertTrue(waitUntil { !app.showsKeyboard })
    }

    func testTheKeyboardGoesOnceAMessageIsSent() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        for text in ["one", "teh"] {
            box.tap()
            XCTAssertTrue(waitUntil { app.showsKeyboard })
            box.typeText(text)
            app.buttons["Send to \(talk)"].tap()
            XCTAssertTrue(waitUntil { !app.showsKeyboard }, text)
            // The system can correct the last word when the keyboard goes.
            XCTAssertTrue(waitUntil { !["one", "teh", "the"].contains(box.value as? String) }, "\(box.value ?? "")")
        }
    }

    func testATapOnTheMessagesClosesTheKeyboard() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.ask("steps", in: talk)
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        XCTAssertTrue(app.text("The brief now says").waitForExistence(timeout: 10))
        // Earlier tests can have asked the same.
        func last(_ query: XCUIElementQuery) -> XCUIElement { query.element(boundBy: query.count - 1) }
        let activity = last(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read ")))
        let own = last(app.staticTexts.matching(identifier: "You: steps"))
        let text = last(app.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", "The brief now says")))
        for place in [own, text] {
            box.tap()
            XCTAssertTrue(waitUntil { app.showsKeyboard })
            place.tap()
            XCTAssertTrue(waitUntil { !app.showsKeyboard })
        }
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        activity.tap()
        XCTAssertTrue(app.drawer.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { !app.showsKeyboard })
        app.closeDrawer()

        app.send("command", to: talk)
        let deny = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Don't allow")).firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard && deny.isHittable && deny.isEnabled })
        deny.tap()
        XCTAssertFalse(waitUntil(timeout: 1) { !app.showsKeyboard }, "a button does only its own thing")
    }

    func testADoubleTapSelectsTheWordWithTheKeyboardOpen() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.ask("steps", in: talk)
        app.openConversation(talk)
        let box = app.messageBox(of: talk), text = app.text("The brief now says")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        // On "brief".
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 45, dy: 9)).doubleTap()
        let copy = app.descendants(matching: .any)["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        box.tap()
        box.press(forDuration: 1)
        app.descendants(matching: .any)["Paste"].firstMatch.tap()
        XCTAssertTrue(waitUntil { box.value as? String == "brief" }, "\(box.value ?? "")")
    }

    func testAHoldSelectsTheWordAndOffersToCopyIt() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.ask("steps", in: talk)
        app.openConversation(talk)
        let box = app.messageBox(of: talk), text = app.text("The brief now says")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        // On "brief".
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 45, dy: 9)).press(forDuration: 1)
        let copy = app.descendants(matching: .any)["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        box.tap()
        box.press(forDuration: 1)
        app.descendants(matching: .any)["Paste"].firstMatch.tap()
        XCTAssertTrue(waitUntil { box.value as? String == "brief" }, "\(box.value ?? "")")
    }

    func testAHoldInAnotherWindowSelectsTheWordToo() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        app.ask("steps", in: talk)
        for talk in [talk, Hub.conversation2] { app.openConversation(talk) }
        app.messageBox(of: Hub.conversation2).tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        let text = app.text("The brief now says")
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 45, dy: 9)).press(forDuration: 1)
        XCTAssertTrue(app.descendants(matching: .any)["Copy"].firstMatch.waitForExistence(timeout: 5))
    }

    func testATapInAnotherWindowMovesTheKeyboardAndASecondOneClosesIt() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // Above the keyboard of an unfolded Duo there is only the other window's box.
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        let other = Hub.conversation2
        for talk in [other, talk] { app.openConversation(talk) }
        app.messageBox(of: talk).tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        let place = app.window(of: other).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        place.tap()
        app.typeText("a")
        XCTAssertTrue(waitUntil { app.messageBox(of: other).value as? String == "a" })
        XCTAssertTrue(app.showsKeyboard)
        place.tap()
        XCTAssertTrue(waitUntil { !app.showsKeyboard })
    }

    func testATerminalSaysWhyItCantBeAConversation() {
        app.launchSignedIn()
        app.openSession(Hub.claude)
        app.openMenu(of: Hub.claude)
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open as conversation'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        XCTAssertFalse(item.isEnabled)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Send a message first'"))
            .firstMatch.exists)
    }

    func testAConversationGoesOnInTheTerminalAndBack() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.openConversation(talk)
        app.messageBox(of: talk).tap()
        app.messageBox(of: talk).typeText("written here")
        app.buttons["Send to \(talk)"].tap()
        XCTAssertTrue(app.staticTexts["You: written here"].firstMatch.waitForExistence(timeout: 10))
        // On the iPad the keyboard pushes the window's header out of sight.
        app.start()
        app.openConversation(talk)

        chooseWhenIdle("Open in terminal")
        XCTAssertTrue(app.terminal.waitForExistence(timeout: 30))
        app.terminal.tap()
        app.typeText("typed there\n")
        app.hideKeyboard()

        chooseWhenIdle("Open as conversation")
        XCTAssertTrue(app.alerts["Open \(talk) as a conversation?"].waitForExistence(timeout: 10))
        app.alerts.buttons["Open"].tap()
        XCTAssertTrue(app.messageBox(of: talk).waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["You: typed there"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.text("You wrote: typed there").exists)
        XCTAssertTrue(app.staticTexts["You: written here"].firstMatch.exists)
    }

    /// From the window's menu, where it is grey while the agent works.
    private func chooseWhenIdle(_ action: String) {
        let button = app.buttons[action].firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) {
            app.openMenu(of: talk)
            if button.waitForExistence(timeout: 2), button.isEnabled { return true }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
            return false
        }, action)
        button.tap()
    }

    /// The first two are Claude, the others Codex.
    func testFourWindowsEachSendTheirOwnText() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        let talks = ["", "b", "c", "d"].map { talk + $0 }
        let texts = ["first", "second", "third", "fourth"]
        let before = talks.map { Hub.sent(to: $0).count }
        for talk in talks { app.openConversation(talk) }

        for (talk, text) in zip(talks, texts) {
            select(talk)
            app.typeText(text)
        }
        for (talk, text) in zip(talks, texts).reversed() {
            select(talk)
            XCTAssertEqual(app.messageBox(of: talk).value as? String, text, talk)
            app.buttons["Send to \(talk)"].tap()
        }
        for (index, talk) in talks.enumerated() {
            func sent() -> Substring { Hub.sent(to: talk).dropFirst(before[index]) }
            XCTAssertTrue(waitUntil(timeout: 10) { sent().contains(texts[index]) }, talk)
            XCTAssertEqual(texts.filter { sent().contains($0) }, [texts[index]], talk)
        }
    }

    func testRequestsInTheGridAreAnsweredWhereOnePresses() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        let other = Hub.conversation2
        app.ask("questions", in: talk)
        app.ask("command", in: other)
        for talk in [talk, other] { app.openConversation(talk) }
        let asked = Hub.sent(to: talk).count, askedOther = Hub.sent(to: other).count

        app.window(of: other).press("Allow")
        XCTAssertTrue(waitUntil { Hub.sent(to: other).dropFirst(askedOther).contains(#""behavior":"allow""#) })
        XCTAssertEqual(Hub.sent(to: talk).count, asked)

        let answered = Hub.sent(to: other).count
        for option in ["Blue", "Home", "Menu", "Send"] { app.window(of: talk).press(option) }
        XCTAssertTrue(waitUntil { Hub.sent(to: talk).dropFirst(asked).contains(#""answers":{"#) })
        XCTAssertEqual(Hub.sent(to: other).count, answered)
    }

    /// XCTest never sends Return or Esc as a key. Cmd+. does the same as Esc.
    func testACommandIsChosenWithKeys() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        try connectHardwareKeyboard()
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        func choose(_ keys: XCUIKeyboardKey..., expecting text: String) {
            typeSlash()
            for key in keys { app.typeKey(key, modifierFlags: []) }
            XCTAssertTrue(waitUntil { box.value as? String == text }, "\(keys.count) keys: \(box.value ?? "")")
            box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
        }
        box.tap()
        choose(.downArrow, .tab, expecting: "/review ")
        choose(.downArrow, .upArrow, .tab, expecting: "/compact ")
        typeSlash()
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(waitUntil { !app.commands.exists })
        XCTAssertEqual(box.value as? String, "/")
    }

    func testACommandIsChosenWithATap() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        let before = Hub.sent(to: talk).count
        box.tap()
        typeSlash()
        app.commands.buttons.matching(NSPredicate(format: "label BEGINSWITH '/review'")).firstMatch.tap()
        XCTAssertTrue(waitUntil { box.value as? String == "/review " })
        XCTAssertFalse(app.commands.exists)
        XCTAssertEqual(Hub.sent(to: talk).count, before)
        app.typeText("12")
        app.buttons["Send to \(talk)"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { Hub.sent(to: talk).dropFirst(before).contains("/review 12") })
    }

    /// The stand-in offers `compact` and `review`.
    private func typeSlash() {
        app.messageBox(of: talk).typeText("/")
        XCTAssertTrue(app.commands.waitForExistence(timeout: 5))
    }

    func testABackgroundTaskIsReadAndStopped() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.ask("background", in: talk)
        app.openConversation(talk)
        func button(_ format: String, _ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label \(format) %@", text)).firstMatch
        }
        // The two others end after a second.
        let line = button("ENDSWITH", "1 running task")
        XCTAssertTrue(line.waitForExistence(timeout: 15))
        line.tap()

        let task = button("BEGINSWITH", "Serve the site, Shell")
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        task.tap()
        let output = app.text("tick 0")
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        let before = output.value as? String
        XCTAssertTrue(waitUntil(timeout: 10) { output.value as? String != before })
        app.press("Stop Serve the site")

        app.drawer.buttons["Background tasks"].tap()
        // Nothing runs now, and the list is still open.
        let finished = button("BEGINSWITH", "Finished ")
        XCTAssertTrue(finished.waitForExistence(timeout: 5))
        finished.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { task.exists && task.label.hasSuffix("Stopped") })
    }

    /// The keyboard can cover the box of one window and the top of another.
    private func select(_ talk: String) {
        let box = app.messageBox(of: talk)
        (box.isHittable ? box : app.header(of: talk)).tap()
        XCTAssertTrue(waitUntil { box.isHittable && app.showsKeyboard }, talk)
    }
}

@MainActor extension Hub {
    /// All that the stand-in of a conversation was sent, one message to a line.
    static func sent(to conversation: String) -> String {
        String(decoding: received(by: "sent/" + conversation), as: UTF8.self)
    }
}

@MainActor extension XCUIApplication {
    var commands: XCUIElement { scrollViews["Commands"] }

    /// Has the stand-in play a recording that waits for an answer. The app starts again
    /// then, without the keyboard, which can cover a card or a row of the sidebar.
    func ask(_ recording: String, in talk: String) {
        openConversation(talk)
        send(recording, to: talk)
        start()
    }

    func send(_ text: String, to talk: String) {
        let before = Hub.sent(to: talk).count
        messageBox(of: talk).tap()
        messageBox(of: talk).typeText(text)
        buttons["Send to \(talk)"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { Hub.sent(to: talk).dropFirst(before).contains(text) }, talk)
    }
}

@MainActor extension XCUIElement {
    /// Presses a button of a request's card once it works. Its label can go on with details.
    func press(_ label: String) {
        let button = buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", ")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), label)
        XCTAssertTrue(waitUntil { button.isEnabled }, label)
        button.tap()
    }
}
