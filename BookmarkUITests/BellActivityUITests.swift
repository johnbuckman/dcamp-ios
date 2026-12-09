import XCTest

/// The bell like the web's (dcamp.js fillBell): unread rows only, "You're all caught up" when
/// there are none, and "See all activity" to the full feed. A feed that fails to load says so
/// instead of a false "all caught up". Offline fixture modes: activity (one unread mention +
/// read history), activity-caught-up (read history only), activity-error (every load fails),
/// activity-flaky (the first load fails), activity-then-fail (caught up, then every load
/// fails), activity-read-error (activity_read fails), activity-auth-lost (login expired).
final class BellActivityUITests: XCTestCase {
    private func launch(_ mode: String, screen: String = "bell") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = mode
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    private func row(_ app: XCUIApplication, _ subject: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }

    func testCaughtUpBellStillOffersAllActivity() {
        let app = launch("activity-caught-up")
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 10))
        XCTAssertFalse(row(app, "Read fixture reply").exists, "the bell lists unread rows only")
        let seeAll = app.buttons["see-all-activity"]
        XCTAssertTrue(seeAll.waitForExistence(timeout: 5), "caught up, the bell still offers See all activity")
        seeAll.tap()
        XCTAssertTrue(row(app, "Read fixture reply").waitForExistence(timeout: 5), "See all activity shows the read history")
        XCTAssertTrue(row(app, "Read fixture message").exists, "a malformed row doesn't hide the others")
        XCTAssertTrue(app.navigationBars["Recent activity"].exists)
        XCTAssertFalse(app.buttons["see-all-activity"].exists)
    }

    func testBellShowsUnreadThenEverythingWithEarlier() {
        let app = launch("activity")
        XCTAssertTrue(row(app, "Unread fixture mention").waitForExistence(timeout: 10))
        XCTAssertFalse(row(app, "Read fixture reply").exists, "read rows wait for See all activity")
        app.buttons["see-all-activity"].tap()
        XCTAssertTrue(row(app, "Read fixture reply").waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Unread fixture mention").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Earlier")).firstMatch.exists)
    }

    func testRecentActivityOpensTheFullFeed() {
        let app = launch("activity-caught-up", screen: "home")
        let button = app.buttons["recent-activity"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        XCTAssertTrue(row(app, "Read fixture reply").waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
    }

    func testFailedFeedIsNotShownAsCaughtUp() {
        let app = launch("activity-error")
        XCTAssertTrue(app.staticTexts["Couldn't load recent activity"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
        XCTAssertTrue(app.buttons["Try again"].exists)
    }

    /// Done, then the bell again: the bell is back to unread rows (MainView resets showAll
    /// when the sheet closes), not stuck on the full feed Recent activity opened.
    func testBellReopensOnUnreadAfterRecentActivity() {
        let app = launch("activity-caught-up", screen: "home")
        let recent = app.buttons["recent-activity"]
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        recent.tap()
        XCTAssertTrue(row(app, "Read fixture reply").waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        let bell = app.buttons["open-notifications"]
        XCTAssertTrue(bell.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { bell.isHittable }, "the sheet closed")
        bell.tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Notifications"].exists)
        XCTAssertTrue(app.buttons["see-all-activity"].exists)
        XCTAssertFalse(row(app, "Read fixture reply").exists)
    }

    func testTryAgainRecovers() {
        let app = launch("activity-flaky")
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        XCTAssertTrue(row(app, "Unread fixture mention").waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Couldn't load recent activity"].exists, "the error goes once it loads")
    }

    /// An earlier load left an all-read feed cached; the next load fails. That must say it
    /// failed, not "You're all caught up" (the badge may well say otherwise).
    func testFailedReloadAfterALoadIsNotCaughtUp() {
        let app = launch("activity-then-fail")
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 10), "first load: really caught up")
        app.buttons["Done"].tap()
        let bell = app.buttons["open-notifications"]
        XCTAssertTrue(waitUntil { bell.exists && bell.isHittable }, "the sheet closed")
        bell.tap()
        XCTAssertTrue(app.staticTexts["Couldn't load recent activity"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
    }

    func testFailedMarkAllReadSaysSoAndKeepsTheRows() {
        let app = launch("activity-read-error")
        XCTAssertTrue(row(app, "Unread fixture mention").waitForExistence(timeout: 10))
        app.buttons["Mark all read"].tap()
        let alert = app.alerts["Couldn't mark all read"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()
        XCTAssertTrue(row(app, "Unread fixture mention").exists, "still unread, as on the server")
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
    }

    func testExpiredLoginSignsOut() {
        let app = launch("activity-auth-lost")
        XCTAssertTrue(app.staticTexts["Welcome to dcamp"].waitForExistence(timeout: 10),
                      "an expired login on the bell goes to the sign-in screen")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }
}
