import XCTest

@MainActor final class SignInTests: XCTestCase {
    func testSignsInStaysSignedInAndSignsOut() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchSignedOut()
        app.signIn(password: "wrong password")
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 10))
        app.signIn(password: Hub.password)
        XCTAssertTrue(app.sessionsTitle.waitForExistence(timeout: 10))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.sessionsTitle.waitForExistence(timeout: 10))

        app.signOut()
        XCTAssertTrue(app.textFields["address"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["address"].value as? String, Hub.address)
    }
}
