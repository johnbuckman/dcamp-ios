import XCTest

/// Inviting and removing people in a DM, like the web: one picker for new
/// conversations and invites (several people, email shown, "see N days"), no
/// Invite in a Derek DM, and Remove asks first.
final class DMPeopleUITests: XCTestCase {
    private func launch(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_CANPOST"] = "1"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    /// Tap a menu item once the menu has settled: UIKit drops a tap while it is
    /// still animating open. Retry while it's still up.
    private func tapMenuItem(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        for _ in 0..<3 where item.exists {
            Thread.sleep(forTimeInterval: 0.8)
            if item.exists && item.isHittable { item.tap() }
            _ = item.waitForNonExistence(timeout: 2)
        }
    }

    private func openPeopleMenu(_ app: XCUIApplication) {
        let menu = app.buttons["dm-people-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
    }

    func testInviteSeveralPeopleAtOnce() {
        let app = launch("dm-people")
        XCTAssertTrue(app.staticTexts["Hello there"].waitForExistence(timeout: 10))
        openPeopleMenu(app)
        tapMenuItem(app.buttons["Invite"])

        XCTAssertTrue(app.navigationBars["Add people to this conversation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Allow the new people to see 1 days of this conversation"].exists)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("own")
        XCTAssertTrue(app.staticTexts["ann@example.com"].waitForExistence(timeout: 5))   // email under the name
        app.staticTexts["Ann Owner"].tap()
        app.staticTexts["Ben Owner"].tap()
        let add = app.buttons["picker-start"]
        XCTAssertEqual(add.label, "Add to conversation (2)")
        add.tap()

        // Both joined: the title lists them.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Ben Owner")).firstMatch.waitForExistence(timeout: 10))
    }

    func testRemoveAsksFirst() {
        let app = launch("dm-people")
        XCTAssertTrue(app.staticTexts["Hello there"].waitForExistence(timeout: 10))
        openPeopleMenu(app)
        // The submenu's header stays up once it opens, so this one is tapped once.
        let remove = app.buttons["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        remove.tap()
        tapMenuItem(app.buttons["Other member"])
        XCTAssertTrue(app.staticTexts["Remove Other member?"].waitForExistence(timeout: 5))
        // iPhone: an action sheet with Cancel; iPad: a popover, dismissed outside it.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() }
        else { app.otherElements["PopoverDismissRegion"].firstMatch.tap() }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Other member")).firstMatch.exists)
    }

    func testNoInviteInADerekDM() {
        let app = launch("dm-derek")
        XCTAssertTrue(app.staticTexts["Hello there"].waitForExistence(timeout: 10))
        openPeopleMenu(app)
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Invite"].exists)
    }
}
