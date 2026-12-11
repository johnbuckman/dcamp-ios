import XCTest

/// The ⋯ menu on each DM (web parity, dcamp to-do 10597090597): Link to this for every
/// message, Edit and Delete on your own. The fixture DM's odd ids are yours.
final class DMEditDeleteUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_CANPOST"] = "1"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "dm"
        app.launch()
        return app
    }

    /// Open a message's ⋯ menu; a tap while the list is still settling can be dropped.
    private func openMenu(_ app: XCUIApplication, _ id: Int, expecting item: String) -> XCUIElement {
        let menu = app.buttons["dm-menu-\(id)"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        let target = app.buttons[item]
        for _ in 0..<3 where !target.exists {
            menu.tap()
            _ = target.waitForExistence(timeout: 2)
        }
        return target
    }

    func testOnlyYourOwnMessagesCanBeEditedOrDeleted() {
        let app = launch()
        XCTAssertTrue(openMenu(app, 99, expecting: "Edit").exists)
        XCTAssertTrue(app.buttons["Delete"].exists)
        XCTAssertTrue(app.buttons["Link to this"].exists)
        app.swipeDown()   // close the menu
        Thread.sleep(forTimeInterval: 0.8)
        // Someone else's message: Link to this, but no Edit or Delete.
        XCTAssertTrue(openMenu(app, 100, expecting: "Link to this").exists)
        XCTAssertFalse(app.buttons["Edit"].exists)
        XCTAssertFalse(app.buttons["Delete"].exists)
    }

    func testDeleteAsksFirstThenRemovesTheMessage() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["DM 99: conversation history."].waitForExistence(timeout: 10))
        let delete = openMenu(app, 99, expecting: "Delete")
        Thread.sleep(forTimeInterval: 0.8)
        delete.tap()
        XCTAssertTrue(app.staticTexts["Delete this message? It will be removed for everyone in this conversation."]
            .waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["DM 99: conversation history."].exists)   // not before you confirm
        app.buttons.matching(NSPredicate(format: "label == %@", "Delete")).allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.staticTexts["DM 99: conversation history."].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["DM 97: conversation history."].exists)
    }

    func testSavingAnEditMarksTheMessageEdited() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["DM 97: conversation history."].waitForExistence(timeout: 10))
        let edit = openMenu(app, 97, expecting: "Edit")
        Thread.sleep(forTimeInterval: 0.8)
        edit.tap()
        XCTAssertTrue(app.staticTexts["Edit message"].waitForExistence(timeout: 5))
        let post = app.buttons["Post"]
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.5)   // the editor loads the message first
        post.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", "· edited")).firstMatch
            .waitForExistence(timeout: 10))
    }
}
