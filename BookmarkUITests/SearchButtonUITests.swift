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
        let field = app.searchFields["Search messages, comments, chat, your DMs…"]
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

    /// The people under a search are the matches' authors, a filter as on the web: picking
    /// one shows only their posts; Everyone brings the rest back.
    func testPostedByFiltersTheResults() {
        let app = launch(screen: "search")
        let field = app.searchFields["Search messages, comments, chat, your DMs…"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("espresso\n")   // Search puts the keyboard away
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 8))
        let third = app.buttons["search-person--7"], other = app.buttons["search-person--6"]
        let everyone = app.buttons["search-people-all"]
        // Clear of the phone's bottom search bar.
        for _ in 0..<5 where !third.isHittable || third.frame.maxY > field.frame.minY - 20 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        // Near the row's bottom edge, below the name: the whole row picks the person (only
        // the line of text used to).
        XCTAssertGreaterThan(third.frame.height, 40, "the button fills the row")
        third.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(app.staticTexts["Results (2)"].waitForExistence(timeout: 5), "only Third member's posts")
        XCTAssertTrue(third.isSelected, "the picked person shows as selected")
        XCTAssertFalse(everyone.isSelected)
        // Pick a second, then drop the first: the selection follows each click.
        other.tap()
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 5))
        XCTAssertTrue(other.isSelected)
        third.tap()
        XCTAssertTrue(app.staticTexts["Results (1)"].waitForExistence(timeout: 5), "only Other member's post")
        XCTAssertFalse(third.isSelected, "an unpicked person loses the checkmark")
        everyone.tap()
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 5))
        XCTAssertTrue(everyone.isSelected)
        XCTAssertFalse(other.isSelected)
    }

    /// Several forums can be picked; chat and DMs (no forum) always stay, as on the web.
    func testForumFilterKeepsChatAndPicksSeveral() {
        let app = launch(screen: "search")
        let field = app.searchFields["Search messages, comments, chat, your DMs…"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("espresso")
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 8))
        app.buttons["search-forum-1"].tap()
        XCTAssertTrue(app.staticTexts["Results (2)"].waitForExistence(timeout: 5), "General Forum + the chat line")
        app.buttons["search-forum-2"].tap()
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 5), "both forums + chat")
    }

    /// Filters that hide every result say so in the results' place ("Results (0)", as the web
    /// says "Results: 0"), and the filters above don't move.
    func testFiltersThatHideEverythingSayResultsZero() {
        let app = launch(screen: "search")
        let field = app.searchFields["Search messages, comments, chat, your DMs…"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("espresso\n")   // Search puts the keyboard away
        XCTAssertTrue(app.staticTexts["Results (3)"].waitForExistence(timeout: 8))
        app.buttons["search-forum-2"].tap()      // Problems: Third member's comment + the chat line
        XCTAssertTrue(app.staticTexts["Results (2)"].waitForExistence(timeout: 5))
        let other = app.buttons["search-person--6"]   // Other member posted only in General Forum
        for _ in 0..<5 where !other.isHittable || other.frame.maxY > field.frame.minY - 20 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        let y = other.frame.minY
        other.tap()
        XCTAssertTrue(app.staticTexts["Results (0)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["search-filtered-out"].exists)
        XCTAssertEqual(other.frame.minY, y, accuracy: 1, "the people list doesn't move")
        XCTAssertTrue(other.isSelected)
    }

}
