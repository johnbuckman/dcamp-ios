import XCTest

/// A topic that fails to load says so (with Try again) instead of staying blank; a failed reload
/// keeps what's shown and says so; an expired login signs out. Offline fixture modes in
/// BookmarkFixture.swift: thread-load-error fails the first `message` call, thread-reload-error
/// every call after the first, thread-auth-lost answers "Please log in…".
final class ThreadLoadErrorUITests: XCTestCase {
    private func launch(_ mode: String, screen: String = "thread") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = mode
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    func testFirstLoadErrorShowsTryAgainAndRecovers() {
        let app = launch("thread-load-error")
        XCTAssertTrue(app.staticTexts["Couldn’t load this thread"].waitForExistence(timeout: 10),
                      "a failed first load must not leave a blank page")
        // The topic also retries by itself every 3 s, and that can land before the tap: either
        // way it must recover. (The fixture fails only the first call, so whichever comes next works.)
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.exists, "the error offers Try again")
        if retry.exists && retry.isHittable { retry.tap() }
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 10), "the topic loads after the error")
        XCTAssertFalse(app.staticTexts["Couldn’t load this thread"].exists)
    }

    /// A link to a reply whose topic fails to load at first: once it recovers it opens at
    /// that reply, not at the top.
    func testRecoveredTopicStillOpensAtTheLinkedReply() {
        let app = launch("thread-load-error", screen: "anchored-navigation")   // topic 100, reply 12
        XCTAssertTrue(app.staticTexts["Couldn’t load this thread"].waitForExistence(timeout: 10))
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 12:")).firstMatch
        let atReply = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            reply.exists && reply.isHittable && app.staticTexts["thread-subject"].exists && !app.staticTexts["thread-subject"].isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [atReply], timeout: 15), .completed,
                       "scrolled down to reply 12 (the topic's title is off screen)")
    }

    func testFailedLoadAllKeepsTheTopicAndSaysSo() {
        let app = launch("thread-reload-error")
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 10))
        let loadAll = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Load all messages'")).firstMatch
        for _ in 0..<6 where !(loadAll.exists && loadAll.isHittable) { app.swipeUp() }
        XCTAssertTrue(loadAll.isHittable, "collapsed fixture topic shows Load all")
        loadAll.tap()
        let alert = app.alerts["Couldn’t refresh thread"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "a failed reload must say so")
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(loadAll.exists, "still collapsed, so Load all stays")
        XCTAssertTrue(app.staticTexts["thread-subject"].exists, "what was shown stays")
    }

    func testExpiredLoginSignsOut() {
        let app = launch("thread-auth-lost")
        XCTAssertTrue(app.staticTexts["Welcome to dcamp"].waitForExistence(timeout: 10),
                      "an expired login on the topic load goes to the sign-in screen")
    }
}
