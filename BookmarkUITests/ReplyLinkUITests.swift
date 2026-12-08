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
        // Not pulled back: once you scroll, the page is yours.
        XCTAssertFalse(r.exists && r.isHittable && abs(r.frame.minY - start) < 2,
                       "the page was pulled back to the reply after the member scrolled")
    }
}

extension ReplyLinkUITests {
    /// Photos far above the reply aren't fetched until the member scrolls toward them.
    func testPhotosAboveLoadOnlyWhenScrolledTo() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "reply"
        app.launchEnvironment["DCAMP_SLOW_IMAGES"] = "1"
        app.launch()
        let r = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reply 1036:")).firstMatch
        XCTAssertTrue(r.waitForExistence(timeout: 10))
        sleep(5)
        let waiting = app.descendants(matching: .any).matching(identifier: "trix-image-waiting")
        XCTAssertGreaterThan(waiting.count, 0, "photos far above the reply are left alone")
        for _ in 0..<10 where waiting.count > 0 { app.swipeDown(); sleep(1) }
        let allIn = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in waiting.count == 0 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [allIn], timeout: 15), .completed, "scrolling up loads them")
    }
}
