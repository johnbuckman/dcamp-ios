import XCTest

/// The home page's summary bar and top bar, like the web's: since-your-last-visit
/// window, Show summary for a cached summary, Recent activity, Email summaries, Help.
final class HomeBarUITests: XCTestCase {
    private func launchHome() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "home"
        app.launch()
        return app
    }

    func testStartsSinceLastVisitAndShowsTheCachedSummary() {
        let app = launchHome()
        // The fixture's last visit was 30 hours ago: 2 days, and a summary exists for it.
        let window = app.buttons["summary-window"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let visit = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "since your last visit (2 days)"), object: window)
        XCTAssertEqual(XCTWaiter.wait(for: [visit], timeout: 5), .completed, window.label)
        let go = app.buttons["summary-go"]
        let show = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Show summary"), object: go)
        XCTAssertEqual(XCTWaiter.wait(for: [show], timeout: 5), .completed, go.label)
        go.tap()
        XCTAssertTrue(app.staticTexts["Fixture summary of the last two days."].waitForExistence(timeout: 5))
        let header = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Summary · since your last visit · as of")).firstMatch
        XCTAssertTrue(header.exists)
        XCTAssertEqual(go.label, "Hide summary")
    }

    func testRecentActivityEmailSummariesAndHelpAreOnHome() {
        let app = launchHome()
        XCTAssertTrue(app.buttons["recent-activity"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["email-summaries"].exists)
        XCTAssertTrue(app.buttons["open-help"].exists)
        app.buttons["open-help"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
    }
}
