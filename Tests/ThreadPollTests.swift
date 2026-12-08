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
        XCTAssertEqual(u.comments?.last?.id, 41)
        XCTAssertEqual(u.collapsedTotal, 41)
    }

    func testShortTopicIsReplaced() {
        let shown = (1...8).map { c($0) }
        let u = ThreadPoll.merge(shown: shown, collapsedTotal: nil,
                                 response: response(Array(1...7), collapsed: false, total: 7))
        XCTAssertEqual(u.comments?.map(\.id), Array(1...7), "a deleted reply goes")
    }
}
