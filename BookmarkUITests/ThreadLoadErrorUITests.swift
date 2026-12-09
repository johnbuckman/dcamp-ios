import XCTest

/// A topic that fails to load says so (with Try again) instead of staying blank; a failed reload
/// keeps what's shown and says so; an expired login signs out. Offline fixture modes in
/// BookmarkFixture.swift: thread-load-error fails the first `message` call, thread-reload-error
/// every call after the first, thread-auth-lost answers "Please log in…" (thread-poll-auth-lost
/// after the first call), thread-gone-then-ok
/// answers the first call "Topic not found" (an `api` error, not retried by itself).
final class ThreadLoadErrorUITests: XCTestCase {
    private func launch(_ mode: String, screen: String = "thread", retrySecs: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = mode
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        if let retrySecs { app.launchEnvironment["DCAMP_THREAD_RETRY_SECS"] = String(retrySecs) }
        app.launch()
        return app
    }

    func testFirstLoadErrorShowsTryAgainAndRecovers() {
        // The quiet retry is slowed to a minute, so it's the tap that brings the topic back.
        let app = launch("thread-load-error", retrySecs: 60)
        XCTAssertTrue(app.staticTexts["Couldn’t load this thread"].waitForExistence(timeout: 10),
                      "a failed first load must not leave a blank page")
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 2), "the error offers Try again")
        retry.tap()
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 8), "Try again loads the topic")
        XCTAssertFalse(app.staticTexts["Couldn’t load this thread"].exists)
    }

    /// The topic retries a passing failure by itself, with no tap.
    func testFirstLoadErrorRetriesByItself() {
        // 3 s, not 1: long enough for the test to see the error before the retry clears it.
        let app = launch("thread-load-error", retrySecs: 3)
        XCTAssertTrue(app.staticTexts["Couldn’t load this thread"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 8), "recovered without Try again")
    }

    /// A topic the server says isn't there isn't asked for again every few seconds: the
    /// error stays until Try again.
    func testMissingTopicWaitsForTryAgain() {
        let app = launch("thread-gone-then-ok", retrySecs: 1)
        XCTAssertTrue(app.staticTexts["Couldn’t load this thread"].waitForExistence(timeout: 10))
        sleep(4)   // four times the (shortened) retry pace
        XCTAssertFalse(app.staticTexts["thread-subject"].exists, "not retried by itself")
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 8), "Try again still works")
    }

    /// A link in a reply to another reply of the same topic (a quote's "wrote:" link) keeps the
    /// topic on screen and goes to that reply, loading the collapsed middle first. It used to
    /// clear the topic and never load it again.
    func testLinkToAReplyInThisTopicGoesThere() {
        let app = launch("populated")              // topic 100, collapsed: replies 1–5 and 36–40
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 10))
        let link = app.links["reply twelve"]
        for _ in 0..<8 where !(link.exists && link.isHittable) { app.swipeUp() }
        XCTAssertTrue(link.isHittable, "reply 36 links to reply 12")
        link.tap()
        let twelve = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 12:")).firstMatch
        let there = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in twelve.exists && twelve.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [there], timeout: 10), .completed, "scrolled to reply 12")
        // Its start at the top, to read down from (not centred).
        let screen = app.windows.firstMatch.frame
        let atTop = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in twelve.frame.minY < screen.minY + screen.height * 0.35 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [atTop], timeout: 5), .completed, "reply 12 starts near the top (y \(twelve.frame.minY))")
        XCTAssertTrue(app.staticTexts["thread-subject"].exists, "the topic is still there")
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

    /// The login expires while the topic is open: the next poll signs out instead of
    /// failing quietly every 3 s.
    func testExpiredLoginWhileOpenSignsOut() {
        let app = launch("thread-poll-auth-lost")
        XCTAssertTrue(app.staticTexts["thread-subject"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Welcome to dcamp"].waitForExistence(timeout: 10),
                      "the poll's expired login goes to the sign-in screen")
    }
}
