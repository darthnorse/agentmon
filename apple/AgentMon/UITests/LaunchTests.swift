import XCTest

final class LaunchTests: XCTestCase {
    @MainActor func testLaunches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["AgentMon"].waitForExistence(timeout: 10))
    }
}
