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
        for _ in 0..<25 where !message(app, 1).exists {
            app.scrollViews.firstMatch.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(message(app, 1).waitForExistence(timeout: 5), "never reached the start of the conversation")
        XCTAssertTrue(message(app, 100).exists)          // new window kept, not replaced
    }

    func testPagingKeepsTheReaderInPlace() {
        let app = launch(screen: "dm")
        XCTAssertTrue(message(app, 100).waitForExistence(timeout: 10))
        let firstLoaded = message(app, 61)                // top of the first window
        for _ in 0..<10 where !firstLoaded.isHittable { app.scrollViews.firstMatch.swipeDown(velocity: .fast) }
        XCTAssertTrue(message(app, 21).waitForExistence(timeout: 5))   // the next page arrived
        // After the page lands above, the reader is still near where they were, not
        // thrown to the top of the new page or back to the bottom.
        XCTAssertFalse(message(app, 100).isHittable)
        XCTAssertFalse(message(app, 21).isHittable)
    }

    func testTappingADMSearchResultOpensItAtTheMessage() {
        // Regression: the server's DM hit type is "ping", which the app didn't know,
        // so tapping the result did nothing.
        let app = launch(screen: "search")
        let field = app.searchFields["Search dcamp"]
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
