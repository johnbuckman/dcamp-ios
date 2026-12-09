import XCTest

/// "Mute thread" / "Unmute thread" in the topic's ⋯ menu (web parity, dcamp.js muteMenuItem),
/// against the offline fixture. Mute and Follow share one server row: muting unfollows,
/// unfollowing mutes, following unmutes, and each control repaints when the other changes it.
/// (The 2s confirmation bar has usually gone before XCUITest's first look after a menu tap,
/// so these check the state it reports instead.)
final class MuteThreadUITests: XCTestCase {
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return condition()
    }

    private func launch(_ mode: String = "populated") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DCAMP_BOOKMARKS_TEST"] = mode
        app.launchEnvironment["DCAMP_BOOKMARKS_SCREEN"] = "thread"
        app.launch()
        return app
    }

    /// Open the ⋯ menu and wait for `label` to stop moving: UIKit drops a tap made while
    /// the menu is still opening.
    @discardableResult
    private func openMenu(showing label: String, in app: XCUIApplication) -> XCUIElement {
        let menu = app.buttons["message-actions"]
        XCTAssertTrue(waitUntil(timeout: 10) { menu.isHittable }, "⋯ menu button never became tappable")
        menu.tap()
        let item = app.buttons[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "“\(label)” isn't in the ⋯ menu")
        var last = CGRect.null
        XCTAssertTrue(waitUntil(timeout: 5) { let f = item.frame; defer { last = f }; return item.isHittable && f == last },
                      "menu kept animating")
        return item
    }

    /// Choose `label` from the ⋯ menu and check the choice registered: the menu closes.
    private func choose(_ label: String, in app: XCUIApplication) {
        let item = openMenu(showing: label, in: app)
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "menu stayed open: the tap on “\(label)” was lost")
    }

    private func isFollowing(_ app: XCUIApplication) -> Bool { app.buttons["thread-follow"].label.contains("Following") }

    /// Close an open ⋯ menu without choosing anything.
    private func closeMenu(_ item: XCUIElement, in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "the menu didn't close")
    }

    private func dismissAlert(_ title: String, in app: XCUIApplication, _ why: String) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), why)
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    func testMuteUnfollowsAndUnmuteFlipsTheMenuBack() {
        let app = launch()
        XCTAssertTrue(app.buttons["thread-follow"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { isFollowing(app) }, "fixture topic starts followed")

        choose("Mute thread", in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { !isFollowing(app) }, "muting must unfollow at once")

        choose("Unmute thread", in: app)
        openMenu(showing: "Mute thread", in: app)   // the reply landed
        XCTAssertFalse(isFollowing(app), "unmuting doesn't follow")
    }

    func testUnfollowMutesAndFollowUnmutes() {
        let app = launch()
        let follow = app.buttons["thread-follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { follow.isHittable && isFollowing(app) })
        follow.tap()   // unfollow: the server mutes too
        XCTAssertTrue(waitUntil(timeout: 5) { !isFollowing(app) })
        closeMenu(openMenu(showing: "Unmute thread", in: app), in: app)   // the menu shows it muted
        XCTAssertTrue(waitUntil(timeout: 5) { follow.isHittable && follow.isEnabled }, "Follow never became tappable")
        follow.tap()   // follow again: that alone unmutes
        XCTAssertTrue(waitUntil(timeout: 5) { isFollowing(app) })
        openMenu(showing: "Mute thread", in: app)
    }

    func testFailedMuteShowsAnErrorAndKeepsTheState() {
        let app = launch("write-error")
        XCTAssertTrue(app.buttons["thread-follow"].waitForExistence(timeout: 10))
        choose("Mute thread", in: app)
        let alert = app.alerts["Couldn’t mute thread"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "a failed mute must say so")
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(isFollowing(app), "a failed mute changes nothing")
        openMenu(showing: "Mute thread", in: app)
    }

    /// A reply that doesn't confirm the thread is now muted is an error, not a false confirmation.
    func testReplyWithoutMutedIsAnError() {
        let app = launch("mute-bad-reply")
        XCTAssertTrue(app.buttons["thread-follow"].waitForExistence(timeout: 10))
        choose("Mute thread", in: app)
        let alert = app.alerts["Couldn’t mute thread"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "an unreadable reply must say so")
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(isFollowing(app), "nothing changed")
        openMenu(showing: "Mute thread", in: app)
    }

    /// The server applied it but the reply can't be read ("muted":"yes"): an error for an unmute
    /// too (a lenient read would take "yes" as off and say "Unmuted."), and the screen then
    /// shows what the server has.
    func testUnclearReplyIsAnErrorAndTheScreenShowsTheServerState() {
        let app = launch("mute-unclear-reply")
        XCTAssertTrue(app.buttons["thread-follow"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { isFollowing(app) })
        choose("Mute thread", in: app)
        dismissAlert("Couldn’t mute thread", in: app, "an unclear reply must say so")
        XCTAssertTrue(waitUntil(timeout: 5) { !isFollowing(app) }, "reloaded: the server muted, so unfollowed")
        choose("Unmute thread", in: app)   // the reload shows it muted
        dismissAlert("Couldn’t unmute thread", in: app, "an unclear reply to an unmute must say so too")
        openMenu(showing: "Mute thread", in: app)   // reloaded: the server unmuted
    }

    /// A mute reply that leaves `following` out still unfollows on screen (muting always does).
    func testMuteReplyWithoutFollowingStillUnfollows() {
        let app = launch("mute-no-following")
        XCTAssertTrue(app.buttons["thread-follow"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { isFollowing(app) })
        choose("Mute thread", in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { !isFollowing(app) }, "muting unfollows")
    }
}
