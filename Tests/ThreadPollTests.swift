import XCTest
@testable import dcamp

/// The topic's 3-second refresh asks only for the plain topic (for a long one, the first
/// and last few replies) and folds that into what's on screen.
final class ThreadPollTests: XCTestCase {
    private func c(_ id: Int, _ body: String? = nil) -> Comment {
        Comment(id: id, messageId: 7, body: body ?? "<p>\(id)</p>", createdAt: 1_790_000_000 + id)
    }
    private func response(_ ids: [Int], collapsed: Bool, total: Int, edit: [Int: String] = [:]) -> MessageResponse {
        MessageResponse(ok: true, message: MessageDetail(id: 7, subject: "t"),
                        comments: ids.map { c($0, edit[$0]) }, collapsed: collapsed ? 1 : 0, total: total)
    }

    func testNeverAsksForTheWholeTopic() {
        XCTAssertEqual(ThreadPoll.params(7), ["id": "7"])
    }

    /// Every reply is shown (Load all, or opened at a reply); the poll's answer is the
    /// first and last five. Nothing is dropped and the new reply is added at the end.
    func testWholeTopicKeepsEveryReplyAndAddsTheNewOne() {
        let shown = (1...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(37...41), collapsed: true, total: 41, edit: [3: "<p>edited</p>"]))
        XCTAssertEqual(u.comments?.map(\.id), Array(1...41))
        XCTAssertEqual(u.comments?[2].body, "<p>edited</p>")
        XCTAssertNil(u.collapsedTotal, "still the whole topic: no Load all row")
    }

    func testWholeTopicUnchangedIsNoUpdate() {
        let shown = (1...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(36...40), collapsed: true, total: 40))
        XCTAssertNil(u.comments)
        XCTAssertNil(u.collapsedTotal)
    }

    func testCollapsedTopicTracksTheTotal() {
        let shown = Array(1...5).map { c($0) } + Array(36...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: 40,
                                 response: response(Array(1...5) + Array(37...41), collapsed: true, total: 41))
        XCTAssertEqual(u.comments?.map(\.id), Array(1...5) + Array(36...41))
        XCTAssertEqual(u.collapsedTotal, 41)
    }

    /// More replies arrived than the short answer's tail holds (the app slept, refreshes
    /// failed): the ones in between can't come from it, so the topic is read again.
    func testWholeTopicWithRepliesMissingAsksForAReload() {
        let shown = (1...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(46...50), collapsed: true, total: 50))
        XCTAssertTrue(u.needsReload, "41–45 are missing")
        XCTAssertNil(u.collapsedTotal)
    }

    func testWholeTopicWithADeletedReplyAsksForAReload() {
        let shown = (1...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(35...39), collapsed: true, total: 39))
        XCTAssertTrue(u.needsReload, "40 was deleted")
    }

    func testNewRepliesInTheTailNeedNoReload() {
        let shown = (1...40).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(38...42), collapsed: true, total: 42))
        XCTAssertFalse(u.needsReload)
        XCTAssertEqual(u.comments?.map(\.id), Array(1...42))
    }

    /// No replies shown, but the answer is collapsed: the first and last few aren't the topic: the first and last few aren't the topic.
    func testNothingShownAsksForAReload() {
        let u = ThreadPoll.merge(shown: [], collapsedTotal: nil,
                                 response: response(Array(1...5) + Array(36...40), collapsed: true, total: 40))
        XCTAssertTrue(u.needsReload)
    }

    func testCollapsedTopicThatGotShortIsTakenWhole() {
        let shown = Array(1...5).map { c($0) } + Array(18...22).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: 22,
                                 response: response(Array(1...18), collapsed: false, total: 18))
        XCTAssertEqual(u.comments?.map(\.id), Array(1...18))
        XCTAssertNil(u.collapsedTotal)
        XCTAssertFalse(u.needsReload)
    }

    func testDuplicateIdsDontCrash() {
        let shown = [c(1), c(2), c(2), c(3)]
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: 3,
                                 response: response([1, 2, 3, 4], collapsed: true, total: 5))
        XCTAssertEqual(u.comments?.last?.id, 4)
    }

    /// A bot reply that finishes streaming keeps its text but drops the flag.
    func testStreamingFlagChangeIsAnUpdate() {
        var streaming = c(5); streaming.streaming = 1
        let shown = Array(1...4).map { c($0) } + [streaming]
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...5), collapsed: false, total: 5))
        XCTAssertNotNil(u.comments, "a streaming change is an update")
        XCTAssertEqual(u.comments?.last?.streaming, nil)
    }

    func testShortTopicIsReplaced() {
        let shown = (1...8).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...7), collapsed: false, total: 7))
        XCTAssertEqual(u.comments?.map(\.id), Array(1...7), "a deleted reply goes")
    }
}
