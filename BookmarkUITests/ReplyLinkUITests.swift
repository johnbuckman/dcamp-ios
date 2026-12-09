import XCTest

/// Opening a link to a reply (New, the bell, a bookmark) in a topic whose photos above
/// that reply arrive late (`DCAMP_SLOW_IMAGES`: ten photos in replies 1026–1035 of topic
/// 101, the first after 1 s, then every 0.4 s). The page used to land on the reply and
/// then drift off it as each photo grew from its placeholder.
final class ReplyLinkUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "reply"
        app.launchEnvironment["DCAMP_SLOW_IMAGES"] = "1"
        app.launch()
        return app
    }

    private func reply(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 1036:")).firstMatch
    }

    func testTheLinkedReplyStaysPutWhilePhotosAboveItLoad() {
        let app = launch()
        let r = reply(app)
        XCTAssertTrue(r.waitForExistence(timeout: 10))
        XCTAssertTrue(r.isHittable, "opens at the reply")
        let start = r.frame.minY
        sleep(7)                                   // every photo has loaded and grown
        XCTAssertTrue(r.isHittable, "still on screen")
        XCTAssertEqual(r.frame.minY, start, accuracy: 2, "held in place")
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "after the photos loaded"
        a.lifetime = .keepAlways
        add(a)
    }

    func testScrollingLetsGoOfThePlace() {
        let app = launch()
        let r = reply(app)
        XCTAssertTrue(r.waitForExistence(timeout: 10))
        let start = r.frame.minY
        app.swipeDown()                            // the member scrolls up, toward the top
        sleep(7)
        // Not pulled back: once you scroll, the page is yours. The reply moved down the
        // screen, or off it.
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(!r.exists || r.frame.minY > start + 50,
                      "the page was pulled back to the reply after the member scrolled")
    }
}

extension ReplyLinkUITests {
    /// The reply list is lazy: replies far above the linked one (and their photos) aren't
    /// built until the member scrolls up to them.
    func testRepliesFarAboveAreBuiltOnlyWhenScrolledTo() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "reply"
        app.launchEnvironment["DCAMP_SLOW_IMAGES"] = "1"
        app.launch()
        let r = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 1036:")).firstMatch
        XCTAssertTrue(r.waitForExistence(timeout: 10))
        let far = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 1001:")).firstMatch
        XCTAssertFalse(far.exists, "35 replies up isn't built yet")
        for _ in 0..<15 where !far.exists { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(far.waitForExistence(timeout: 5), "scrolling up builds it")
    }
}

extension ReplyLinkUITests {
    /// Opened at a reply, every reply is shown. The 3-second refresh asks only for the
    /// plain topic (its first and last few replies) and must not drop the rest.
    func testRefreshKeepsEveryReplyOfATopicOpenedAtAReply() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "anchored-navigation"   // topic 100 at reply 12
        app.launch()
        let reply = { (n: Int) in app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply \(n):")).firstMatch }
        XCTAssertTrue(reply(12).waitForExistence(timeout: 10))
        XCTAssertTrue(reply(13).exists)
        sleep(7)                                   // two refreshes
        XCTAssertTrue(reply(12).exists, "the linked reply is still there")
        XCTAssertTrue(reply(13).exists, "and the ones around it")
        let loadAll = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Load all messages")).firstMatch
        XCTAssertFalse(loadAll.exists, "still the whole topic")
    }
}

extension ReplyLinkUITests {
    /// While nothing is missing, the refresh doesn't ask for the whole topic again (`c=` /
    /// `all=1`): with `DCAMP_FLAG_REFETCH` the fixture marks the replies of a repeat full read.
    /// (`testAMissingReplyRereadsTheTopicOncePerTotal` is the positive control.)
    func testRefreshNeverReReadsTheWholeTopic() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "anchored-navigation"   // topic 100 at reply 12 (c=12)
        app.launchEnvironment["DCAMP_FLAG_REFETCH"] = "1"
        app.launch()
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 12:")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        sleep(7)                                   // two refreshes
        let refetched = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "REFETCHED")).firstMatch
        XCTAssertFalse(refetched.exists, "a refresh read the whole topic again")
    }

    /// When the short answer's total says a reply is missing, the refresh re-reads the whole
    /// topic, but only once for that total: a count the server never matches must not bring a
    /// full read (up to ~1 MB) every 3 seconds.
    func testAMissingReplyRereadsTheTopicOncePerTotal() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "thread-total-mismatch"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "anchored-navigation"   // the whole topic (c=12)
        app.launchEnvironment["DCAMP_FLAG_REFETCH"] = "1"
        app.launch()
        let second = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "REFETCHED#2")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 12), "the refresh re-read the topic")
        sleep(10)                                  // three more refreshes, same total
        // Still the second read: any later one would have replaced the marker (#3, #4…).
        XCTAssertTrue(second.exists, "re-read again for the same total")
    }
}
