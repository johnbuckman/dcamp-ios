import XCTest

/// The home page's summary bar and top bar, like the web's: since-your-last-visit
/// window, Show summary for a cached summary, the New pill, Email summaries, Help.
final class HomeBarUITests: XCTestCase {
    private func launchHome(summaryFails: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "home"
        if summaryFails { app.launchEnvironment["DCAMP_SUMMARY_FAIL"] = "1" }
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

    /// New replaced the Recent activity pill (v1.35); the full feed is the bell's See all activity.
    func testEmailSummariesAndHelpAreOnHome() {
        let app = launchHome()
        XCTAssertTrue(app.buttons["email-summaries"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["recent-activity"].exists)
        XCTAssertTrue(app.buttons["open-help"].exists)
        app.buttons["open-help"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
    }

    /// A summary that can't be made says so, with Try again, instead of an empty panel.
    func testAFailedSummarySaysSoAndTryAgainWorks() {
        let app = launchHome(summaryFails: true)
        let window = app.buttons["summary-window"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        window.tap()
        let seven = app.buttons["past 7 days"]
        XCTAssertTrue(seven.waitForExistence(timeout: 5))
        seven.tap()                                     // no cached summary for 7 days
        let go = app.buttons["summary-go"]
        let summarize = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Summarize"), object: go)
        XCTAssertEqual(XCTWaiter.wait(for: [summarize], timeout: 5), .completed, go.label)
        go.tap()
        XCTAssertTrue(app.descendants(matching: .any)["summary-error"].waitForExistence(timeout: 16), "the failure is shown, not an empty panel")
        let retry = app.buttons["summary-retry"]
        XCTAssertTrue(retry.exists)
        retry.tap()
        XCTAssertTrue(app.staticTexts["No activity in this window."].waitForExistence(timeout: 8), "Try again made it")
        XCTAssertFalse(retry.exists)
    }

    /// An error belongs to its window: a build that fails after another window (with a
    /// cached summary) was picked leaves that summary showing.
    func testAFailedSummaryGoesWhenAnotherWindowIsPicked() {
        let app = launchHome(summaryFails: true)
        let window = app.buttons["summary-window"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        window.tap()
        XCTAssertTrue(app.buttons["past 7 days"].waitForExistence(timeout: 5))
        app.buttons["past 7 days"].tap()
        let go = app.buttons["summary-go"]
        let summarize = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Summarize"), object: go)
        XCTAssertEqual(XCTWaiter.wait(for: [summarize], timeout: 5), .completed, go.label)
        go.tap()                                         // the 7-day build fails after 10 s
        window.tap()
        XCTAssertTrue(app.buttons["past 2 days"].waitForExistence(timeout: 5))
        app.buttons["past 2 days"].tap()                 // cached: shown at once
        let summary = app.staticTexts["Fixture summary of the last two days."]
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Summarizing…"].exists, "not behind the 7-day build's spinner")
        let error = app.descendants(matching: .any)["summary-error"]
        XCTAssertFalse(error.waitForExistence(timeout: 10), "the 7-day failure isn't shown over the 2-day summary")
        XCTAssertTrue(summary.exists)
    }

}
