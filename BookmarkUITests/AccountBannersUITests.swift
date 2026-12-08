import XCTest

/// The notices the web shows above every page: the server status, an expired
/// Basecamp login (with Not now), and "Welcome back" after an account is reopened.
final class AccountBannersUITests: XCTestCase {
    func testBannersShowAndBasecampCanBeDismissed() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "home"
        app.launchEnvironment["DCAMP_BOOKMARKS_BANNERS"] = "1"
        app.launch()

        XCTAssertTrue(app.staticTexts["Fixture status: maintenance tonight."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Welcome back — your account has been reopened."].exists)
        XCTAssertTrue(app.staticTexts["Your Basecamp login has expired"].exists)
        XCTAssertTrue(app.buttons["Open settings on the web"].exists)
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.staticTexts["Your Basecamp login has expired"].waitForNonExistence(timeout: 5))
        // The status banner stays; the welcome notice goes by itself.
        XCTAssertTrue(app.staticTexts["Fixture status: maintenance tonight."].exists)
        XCTAssertTrue(app.staticTexts["Welcome back — your account has been reopened."].waitForNonExistence(timeout: 10))
    }
}
