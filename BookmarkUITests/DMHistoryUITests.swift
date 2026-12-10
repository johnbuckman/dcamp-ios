import XCTest

/// DM history paging and jump-to-message, on the offline fixture (a 100-message
/// conversation served 40 at a time, like the server's dm_thread).
final class DMHistoryUITests: XCTestCase {
    private func launch(screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    private func message(_ app: XCUIApplication, _ n: Int) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "DM \(n):")).firstMatch
    }

    func testScrollingUpPagesInOlderHistory() {
        let app = launch(screen: "dm")
        XCTAssertTrue(message(app, 100).waitForExistence(timeout: 10))
        XCTAssertFalse(message(app, 1).exists)          // only the newest 40 at first
        for _ in 0..<60 where !message(app, 1).exists {
            app.scrollViews.firstMatch.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(message(app, 1).waitForExistence(timeout: 5), "never reached the start; loaded down to: \((1...100).first { message(app, $0).exists } ?? 0), on screen: \(onScreen(app, 1...100))")
        XCTAssertTrue(message(app, 100).exists)          // new window kept, not replaced
    }

    private func onScreen(_ app: XCUIApplication, _ range: ClosedRange<Int>) -> String {
        range.filter { message(app, $0).exists && message(app, $0).isHittable }.map(String.init).joined(separator: ",")
    }

    func testPagingKeepsTheReaderInPlace() {
        let app = launch(screen: "dm")
        XCTAssertTrue(message(app, 100).waitForExistence(timeout: 10))
        // Short, slow drags, like someone reading: the movement stops soon after the
        // page is asked for, so where the reader ends up shows whether the view jumped.
        // (A long drag or a fling rightly carries on up through each page as it lands.)
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<40 where !message(app, 21).exists {
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(message(app, 21).waitForExistence(timeout: 5), "page never arrived; on screen: \(onScreen(app, 55...75))")
        // The page landed above, and the reader is still at message 61 (the old top), not
        // thrown to the top of the new page (which would cascade more pages) or to the bottom.
        XCTAssertTrue(message(app, 61).isHittable, "on screen after paging: \(onScreen(app, 1...100))")
        XCTAssertFalse(message(app, 100).isHittable)
        XCTAssertFalse(message(app, 21).isHittable)
        XCTAssertFalse(message(app, 1).exists)              // no cascade to the start
    }

    func testTappingADMSearchResultOpensItAtTheMessage() {
        // Regression: the server's DM hit type is "ping", which the app didn't know,
        // so tapping the result did nothing.
        let app = launch(screen: "search")
        let field = app.searchFields["Search messages, comments, chat, your DMs…"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("history")
        let hit = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "DM 5:")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        XCTAssertTrue(hit.label.hasPrefix("DM"), hit.label)   // labelled DM, not THREAD
        hit.tap()
        let target = message(app, 5)
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed)
    }

    func testSearchResultOpensAtItsMessage() {
        let app = launch(screen: "dm-search")
        let target = message(app, 5)                       // 95 messages back: two pages to load
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed)
        XCTAssertFalse(message(app, 100).isHittable)
    }
}
