import XCTest

/// Chat and DMs like the web: grouped chat lines, a bot reply typing itself out,
/// quote & reply, the DM list's avatars and translated previews, the Basecamp note.
final class ChatDMParityUITests: XCTestCase {
    private func launch(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_CANPOST"] = "1"
        app.launchEnvironment["DCAMP_BOOKMARKS_BCLINKED"] = "1"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launch()
        return app
    }

    func testChatGroupsLinesAndStreamsTheBotReply() {
        let app = launch("chat")
        XCTAssertTrue(app.staticTexts["Second line, same author"].waitForExistence(timeout: 10))
        // The author's name shows once for their two lines.
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Test member")).count, 1)
        // The bot reply types itself out, with a caret, then finishes.
        XCTAssertTrue(app.staticTexts["Derek is typing"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["streaming-caret"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Derek finished the answer."].waitForExistence(timeout: 15))
        XCTAssertFalse(app.descendants(matching: .any)["streaming-caret"].exists)
    }

    func testQuoteAndReplyPutsTheLineInTheComposer() {
        let app = launch("chat")
        let line = app.staticTexts["A reply"]
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        line.press(forDuration: 1.2)
        let quote = app.buttons["Quote & reply"]
        XCTAssertTrue(quote.waitForExistence(timeout: 5))
        // A tap while the context menu is still animating open is dropped by UIKit:
        // let it settle, then make sure the menu closed.
        // On iPad the first tap after it settles can still be swallowed: try again
        // while the menu is up.
        for _ in 0..<3 where quote.exists {
            Thread.sleep(forTimeInterval: 0.8)
            if quote.exists { quote.tap() }
            _ = quote.waitForNonExistence(timeout: 2)
        }
        XCTAssertFalse(quote.exists)
        let quoted = app.webViews.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Other member")).firstMatch
        XCTAssertTrue(quoted.waitForExistence(timeout: 5))
    }

    func testDMListShowsTranslatedPreviewAndGroupAvatars() {
        let app = launch("dms")
        XCTAssertTrue(app.staticTexts["Hello everyone"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Bonjour à tous"].exists)
        // The group of four shows three avatars.
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Other member, Third person, Fourth person")).firstMatch.exists)
    }

    func testBasecampBackedDMSaysItIsCrossPosted() {
        let app = launch("dm")
        XCTAssertTrue(app.staticTexts["What you write will be cross-posted to Basecamp."].waitForExistence(timeout: 10))
    }
}
