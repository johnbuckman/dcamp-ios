import XCTest

/// The Search button (web parity: the top bar's magnifier). Runs on the offline
/// bookmarks fixture, which signs in a test member without touching a real server.
final class SearchButtonUITests: XCTestCase {
    private func launch(screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    private func assertSearchOpen(_ app: XCUIApplication) {
        // (Not the "Search" title: iOS hides it while the search field is active.)
        let field = app.searchFields["Search dcamp"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The field is focused on arrival, like the web's search page.
        let focused = expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
        wait(for: [focused], timeout: 5)
        // No second Search button on the Search screen itself.
        XCTAssertFalse(app.buttons["open-search"].exists)
    }

    func testSearchFromHomeTopBar() {
        let app = launch(screen: "home")
        let search = app.buttons["open-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        assertSearchOpen(app)
    }

    func testSearchFromAPushedScreen() {
        let app = launch(screen: "bookmarks")
        XCTAssertTrue(app.staticTexts["Posts and comments you've saved, newest first. Only you can see them."]
            .waitForExistence(timeout: 10))
        let search = app.buttons["open-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        assertSearchOpen(app)
    }

    /// Like the web, search starts within the past year and can widen to all time.
    func testWithinStartsAtOneYearAndCanWiden() {
        let app = launch(screen: "home")
        let search = app.buttons["open-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let within = app.buttons["search-within"]
        XCTAssertTrue(within.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Within 1 year"].exists)
        within.tap()
        let all = app.buttons["All time"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        XCTAssertTrue(app.staticTexts["All time"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Within 1 year"].exists)
        // Blog and Docs are searchable types too.
        XCTAssertTrue(app.buttons["Blog"].exists)
        XCTAssertTrue(app.buttons["Docs"].exists)
    }
}
