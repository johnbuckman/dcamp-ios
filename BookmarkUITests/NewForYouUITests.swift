import XCTest

/// The home "New" pill, the list it opens under it (v1.35) and the full New page
/// (johnbuckman/dcamp-ios#11; reached by the `new` screen hook), against the offline
/// `new_for_you` fixture: 36 topics, newest unread first; topic 101 was opened before
/// (first unread reply 1036), 300 never was. The pill counts topics only, as on the web.
final class NewForYouUITests: XCTestCase {
    private func launch(screen: String = "home", mode: String = "populated") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = "populated"
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = screen
        app.launchEnvironment["DCAMP_NEW_TEST"] = mode
        app.launch()
        return app
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Wait until the pill's label is exactly `label` ("New, 36" or "New").
    private func pill(_ app: XCUIApplication, is label: String, file: StaticString = #filePath, line: UInt = #line) {
        let pill = app.buttons["new-for-you"]
        XCTAssertTrue(pill.waitForExistence(timeout: 10), file: file, line: line)
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: pill)
        XCTAssertEqual(XCTWaiter.wait(for: [e], timeout: 8), .completed, "pill says “\(pill.label)”", file: file, line: line)
    }

    /// A row on the New page or in the list the home pill opens: `101` (a topic),
    /// `mention-9002`, `dm-8`, `reactions`.
    private func entry(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier IN %@", ["new-row-\(id)", "inline-new-row-\(id)"])).firstMatch
    }
    private func row(_ app: XCUIApplication, _ mid: Int) -> XCUIElement { entry(app, "\(mid)") }
    /// The row's Mark read button (the home list and the sidebar).
    private func markButton(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.buttons["mark-new-row-\(id)"] }
    private func back(_ app: XCUIApplication) {
        let b = app.buttons["chevron.backward"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5))
        b.tap()
    }

    func testPillCountsTopicsAndOpensTheList() {
        let app = launch()
        pill(app, is: "New, 36")
        screenshot(app, "home pill")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        XCTAssertTrue(row(app, 100).exists)
        XCTAssertTrue(row(app, 101).frame.minY < row(app, 100).frame.minY, "newest unread first")
        XCTAssertTrue(row(app, 101).label.contains("6 unread"), row(app, 101).label)
        screenshot(app, "list under the pill")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 101).waitForNonExistence(timeout: 5), "the pill closes it again")
    }

    /// Opening New closes the summary, and opening the summary closes New (as on the web).
    func testNewAndTheSummaryCloseEachOther() {
        let app = launch()
        let go = app.buttons["summary-go"]
        XCTAssertTrue(go.waitForExistence(timeout: 10))
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Show summary"), object: go)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, go.label)
        go.tap()
        let hide = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Hide summary"), object: go)
        XCTAssertEqual(XCTWaiter.wait(for: [hide], timeout: 8), .completed, go.label)
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Show summary"), object: go)], timeout: 5), .completed, "New closed the summary")
        go.tap()
        XCTAssertTrue(row(app, 101).waitForNonExistence(timeout: 5), "the summary closed New")
    }

    func testCaughtUpAndError() {
        var app = launch(screen: "new", mode: "empty")
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["new-mark-all"].exists)
        app.terminate()

        app = launch(screen: "new", mode: "error")
        XCTAssertTrue(app.staticTexts["Couldn't load New"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["new-retry"].exists)
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists, "a failure is never shown as caught up")
        screenshot(app, "error")
        app.terminate()

        // Only the topic list fails: mentions and DMs still show, with a way to retry.
        app = launch(screen: "new", mode: "topics-error")
        XCTAssertTrue(app.buttons["new-row-dm-8"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["new-retry"].exists)
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
        screenshot(app, "partial error")
    }

    func testLoadMoreAddsTheSecondPage() {
        let app = launch(screen: "new")
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        XCTAssertFalse(row(app, 333).exists)
        let more = app.buttons["new-load-more"]
        for _ in 0..<8 where !more.isHittable { app.swipeUp() }
        more.tap()
        XCTAssertTrue(row(app, 327).waitForExistence(timeout: 8), "the same-second tie after the page break")
        for _ in 0..<4 where !row(app, 333).exists { app.swipeUp() }
        XCTAssertTrue(row(app, 333).exists)
        XCTAssertFalse(more.exists, "no more pages")
    }

    func testOpeningARowGoesToTheFirstUnreadAndClearsIt() {
        let app = launch()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        row(app, 101).tap()
        // The topic opens at reply 1036 (its first unread).
        let first = app.staticTexts["Reply 1036: saved comment destination."]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.isHittable, "the first unread reply is on screen")
        // At the top, to read down from (centring it put a long reply's start above the screen).
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThan(first.frame.minY, screen.minY + screen.height * 0.35, "the first unread reply starts near the top")
        screenshot(app, "opened at first unread")
        // Back comes home, the list still open, without that topic: take the next one.
        back(app)
        XCTAssertTrue(row(app, 100).waitForExistence(timeout: 8))
        XCTAssertTrue(row(app, 101).waitForNonExistence(timeout: 5), "opened, so read")
        screenshot(app, "back on the list")
        row(app, 100).tap()
        XCTAssertTrue(app.buttons["chevron.backward"].firstMatch.waitForExistence(timeout: 8))
        back(app)
        XCTAssertTrue(row(app, 300).waitForExistence(timeout: 8))
        XCTAssertFalse(row(app, 100).exists)
        XCTAssertFalse(row(app, 101).exists)
        pill(app, is: "New, 34")
    }

    /// On the full page a swipe holds the mark (undoable) until you leave.
    func testSwipeMarksReadAndUndoBringsItBack() {
        let app = launch(screen: "new")
        let r = row(app, 101)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        r.swipeLeft()
        let markRead = app.buttons["Mark read"]
        if markRead.waitForExistence(timeout: 2) { markRead.tap() }
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))

        // Undo goes down the same responder chain as shake and Edit ▸ Undo.
        app.buttons["debug-undo"].tap()
        XCTAssertTrue(r.waitForExistence(timeout: 5), "undo brings the row back")

        // Mark it again and leave: the mark is sent and the count drops.
        r.swipeLeft()
        if markRead.waitForExistence(timeout: 2) { markRead.tap() }
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))
        back(app)
        pill(app, is: "New, 35")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 100).waitForExistence(timeout: 8))
        XCTAssertFalse(row(app, 101).exists, "marked read on the server")
    }

    /// The list under the pill has a Mark read button on each row, sent at once.
    func testMarkReadButtonOnTheHomeList() {
        let app = launch()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        let r = row(app, 101)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        let mark = markButton(app, "101")
        XCTAssertTrue(mark.isHittable, "always in view, not only in a menu")
        mark.tap()
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chevron.backward"].exists, "marking didn't also open the topic")
        pill(app, is: "New, 35")
        // Close and reopen: read on the server, so still gone.
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 100).waitForNonExistence(timeout: 5))
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 100).waitForExistence(timeout: 8))
        XCTAssertFalse(row(app, 101).exists, "marked read on the server")
    }

    func testContextMenuMarksRead() {
        let app = launch(screen: "new")
        let r = row(app, 300)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        r.press(forDuration: 1.2)
        let markRead = app.buttons["Mark read"]
        XCTAssertTrue(markRead.waitForExistence(timeout: 5))
        markRead.tap()
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))
    }

    func testMarkAllReadOnTheHomeList() {
        let app = launch()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(app.buttons["new-mark-all"].waitForExistence(timeout: 8))
        app.buttons["new-mark-all"].tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 8))
        pill(app, is: "New")
    }

    func testMarkEverythingFromTheAvatarMenuClearsNew() {
        let app = launch(mode: "late")
        pill(app, is: "New, 36")
        app.buttons["open-account-menu"].tap()
        let item = app.buttons["Mark all read"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        let message = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "the bell and New")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), "the confirmation names New")
        screenshot(app, "mark everything confirmation")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Mark all read")).allElementsBoundByIndex.last!
        confirm.tap()
        // The reply that landed after the snapshot stays unread.
        pill(app, is: "New, 1")
    }

    func testGoingToTheBackgroundSendsHeldMarks() {
        let app = launch(screen: "new")
        let r = row(app, 101)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        r.swipeLeft()
        let markRead = app.buttons["Mark read"]
        if markRead.waitForExistence(timeout: 2) { markRead.tap() }
        XCTAssertTrue(app.buttons["debug-undo"].waitForExistence(timeout: 5), "held, so undoable")
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        XCTAssertTrue(app.staticTexts["new-title"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["debug-undo"].waitForNonExistence(timeout: 5), "sent, so no longer undoable")
        back(app)
        pill(app, is: "New, 35")
    }

    func testAFailedSendAfterClosingIsReportedOnHome() {
        let app = launch(screen: "new", mode: "read-error")
        let r = row(app, 101)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        r.swipeLeft()
        let markRead = app.buttons["Mark read"]
        if markRead.waitForExistence(timeout: 2) { markRead.tap() }
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))
        back(app)
        let alert = app.alerts["Couldn't mark as read"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), "said when it fails, not on the next open")
        alert.buttons["OK"].tap()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8), "still unread")
        XCTAssertFalse(app.alerts.firstMatch.exists, "no stale error on open")
    }

    /// Mentions and DMs are rows in New but not in the pill's count (the bell and the
    /// DM card count those), as on the web.
    func testMentionsAndDMsAreInNew() {
        let app = launch()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        let chat = entry(app, "mention-9002")
        let dm = entry(app, "dm-8")
        XCTAssertTrue(chat.waitForExistence(timeout: 8))
        XCTAssertTrue(dm.exists)
        XCTAssertTrue(row(app, 100).label.contains("mentioned you"), row(app, 100).label)
        screenshot(app, "mentions and DMs")
        // Open the DM, come back: it's gone.
        dm.tap()
        XCTAssertTrue(app.buttons["chevron.backward"].firstMatch.waitForExistence(timeout: 8))
        back(app)
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        XCTAssertTrue(dm.waitForNonExistence(timeout: 5), "read, so gone")
        // Mark the chat mention read with its button.
        markButton(app, "mention-9002").tap()
        XCTAssertTrue(chat.waitForNonExistence(timeout: 5))
        pill(app, is: "New, 36")
    }

    /// New reactions on your posts (the bell's roundup) are one row; it opens the
    /// Reactions page, which clears them, so on the way back the row is gone.
    func testReactionsOpenTheReactionsPage() {
        let app = launch()
        pill(app, is: "New, 36")
        app.buttons["new-for-you"].tap()
        let reactions = entry(app, "reactions")
        XCTAssertTrue(reactions.waitForExistence(timeout: 8))
        XCTAssertTrue(reactions.label.contains("Reactions on your posts"), reactions.label)
        reactions.tap()
        let post = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Bookmark fixture post")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 8), "the Reactions page")
        back(app)
        XCTAssertTrue(row(app, 101).waitForExistence(timeout: 8))
        XCTAssertTrue(reactions.waitForNonExistence(timeout: 5), "seen, so gone")
    }

    /// Shake to undo on the real page. The simulator can't be shaken from XCUITest, so
    /// this runs only when the shell sends the shake signal alongside it:
    /// `TEST_RUNNER_DCAMP_SHAKE_TEST=1 xcodebuild test …` while looping
    /// `xcrun simctl spawn <udid> notifyutil -p com.apple.UIKit.SimulatorShake`.
    func testShakeOffersUndoMarkRead() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DCAMP_SHAKE_TEST"] != nil, "needs the shell's shake signal")
        let app = launch(screen: "new")
        let r = row(app, 101)
        XCTAssertTrue(r.waitForExistence(timeout: 8))
        r.swipeLeft()
        let markRead = app.buttons["Mark read"]
        if markRead.waitForExistence(timeout: 2) { markRead.tap() }
        XCTAssertTrue(r.waitForNonExistence(timeout: 5))
        let prompt = app.alerts["Undo Mark Read"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 40), "the system shake prompt")
        screenshot(app, "shake prompt")
        // An alert ignores taps while it animates in: wait for Undo to settle, and make
        // sure the tap took (the prompt goes away).
        let undo = prompt.buttons["Undo"]
        var last = CGRect.null
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let f = undo.frame
            defer { last = f }
            return undo.isHittable && f == last
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, "prompt kept animating")
        undo.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), "the tap on Undo was lost")
        XCTAssertTrue(r.waitForExistence(timeout: 5), "Undo brings the row back")
    }
}
