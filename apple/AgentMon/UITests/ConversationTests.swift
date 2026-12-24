import XCTest

@MainActor final class ConversationTests: XCTestCase {
    private let app = XCUIApplication()
    private let talk = Hub.conversation

    func testAMessageGetsItsReplyAndDraggingHidesTheKeyboard() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.openConversation(talk)
        let box = app.messageBox(of: talk)
        box.tap()
        XCTAssertTrue(waitUntil { app.keyboards.firstMatch.isHittable })
        box.typeText("steps")
        app.buttons["Send to \(talk)"].tap()

        let sent = app.staticTexts["You: steps"].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertTrue(app.text("I'll read the brief").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Read ")).firstMatch.exists)
        XCTAssertNotEqual(box.value as? String, "steps")

        sent.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        XCTAssertTrue(waitUntil { !app.keyboards.firstMatch.exists || !app.keyboards.firstMatch.isHittable })
    }
}
