import XCTest

/// The person card, like the web's: badges, staff line, ids, place, merged recent
/// activity with See all, recent espressos and cocktails.
final class PersonCardUITests: XCTestCase {
    func testCardShowsEverythingTheWebDoes() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "person"
        app.launch()

        XCTAssertTrue(app.staticTexts["Espresso tinkerer."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["DECENT"].exists)
        XCTAssertTrue(app.staticTexts["Decent Espresso staff"].exists)
        XCTAssertTrue(app.staticTexts["person-ids"].label.contains("dcamp id -6"))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Portland, ")).firstMatch.exists)

        // Merged activity, newest first: the chat line (5 min ago) leads.
        let rows = app.buttons.matching(identifier: "person-activity-row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Morning all"), rows.element(boundBy: 0).label)

        // Five rows, then See all (7 items); the sixth isn't on the card.
        app.swipeUp()
        let seeAll = app.buttons["See all activity"]
        XCTAssertTrue(seeAll.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "One more")).firstMatch.exists)

        // Shots and cocktails fill in below.
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Blooming espresso"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Prodigal · Gesha"].exists)
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Espresso martini"].waitForExistence(timeout: 5))

        // See all activity opens the full list.
        for _ in 0..<4 where !(seeAll.exists && seeAll.isHittable) { app.swipeDown() }
        XCTAssertTrue(seeAll.isHittable)
        seeAll.tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Only on See all")).firstMatch.waitForExistence(timeout: 5))
    }

    func testOpeningACommentGoesToThatComment() {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "person"
        app.launch()
        let comment = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Try a coarser grind")).firstMatch
        XCTAssertTrue(comment.waitForExistence(timeout: 10))
        comment.tap()
        XCTAssertTrue(app.staticTexts["Bookmark test thread"].waitForExistence(timeout: 5))
    }
}
