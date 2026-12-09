import XCTest

/// A saved draft in a topic's composer re-reports its height when the page is resized
/// (here: rotating the phone). That must not scroll the reader down to the composer; only
/// growth while typing does.
final class ComposerResizeUITests: XCTestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testRotatingWithADraftDoesNotJumpToTheComposer() {
        let words = Array(repeating: "A saved draft long enough to wrap onto several lines of the composer.", count: 6)
            .joined(separator: " ")
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "thread"
        app.launchEnvironment["DCAMP_BOOKMARKS_CANPOST"] = "1"   // else there's no composer to resize
        app.launchArguments = ["-dcamp.draft.thread:100", "<div>\(words)</div>"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        let subject = app.staticTexts["thread-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 10))
        sleep(2)                                    // the editor loads and restores the draft
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5), "the topic has a composer to resize")
        XCTAssertFalse(app.webViews.firstMatch.isHittable, "the composer starts below the screen")
        XCTAssertTrue(subject.isHittable, "opens at the top")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCUIDevice.shared.orientation = .portrait   // the draft rewraps taller again
        sleep(2)
        XCTAssertTrue(subject.isHittable, "still at the top: a resize didn't pull the page to the composer")
    }
}
