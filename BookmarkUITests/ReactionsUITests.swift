import XCTest

/// "Reactions on your posts", like the web's /dcamp/reactions page.
final class ReactionsUITests: XCTestCase {
    func testListsReactedPostsAndOpensOne() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "reactions"
        app.launch()

        XCTAssertTrue(app.staticTexts["Reactions on your posts"].waitForExistence(timeout: 10))
        let cards = app.buttons.matching(identifier: "reaction-group")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(cards.count, 2)
        // Who reacted and how, the counts, and a comment's own title.
        XCTAssertTrue(app.staticTexts["Other member"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["“Great tip”"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "2 reactions · 1 new")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Your comment on “Grinder settings”"].exists)

        cards.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Bookmark test thread"].waitForExistence(timeout: 5))
    }
}
