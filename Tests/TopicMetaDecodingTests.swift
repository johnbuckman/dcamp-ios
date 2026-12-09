import XCTest
@testable import dcamp

/// The topic payload's Follow state and category, and the status reply. `following`
/// is read leniently: a bad value must never fail the whole topic decode.
@MainActor
final class TopicMetaDecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    private func topic(following: String) -> String {
        #"{"ok":true,"message":{"id":7,"project_id":4,"category_id":31,"category_name":"Solved","category_emoji":"circle-check","subject":"Grinder"},"comments":[]"#
            + (following.isEmpty ? "" : #","following":\#(following)"#) + "}"
    }

    func testFollowingAcceptsIntBoolStringOrAbsent() throws {
        XCTAssertEqual(try decode(topic(following: "1"), as: MessageResponse.self).following?.on, true)
        XCTAssertEqual(try decode(topic(following: "0"), as: MessageResponse.self).following?.on, false)
        XCTAssertEqual(try decode(topic(following: "true"), as: MessageResponse.self).following?.on, true)
        XCTAssertEqual(try decode(topic(following: #""1""#), as: MessageResponse.self).following?.on, true)
        XCTAssertNil(try decode(topic(following: "null"), as: MessageResponse.self).following)
        XCTAssertNil(try decode(topic(following: ""), as: MessageResponse.self).following)
        XCTAssertEqual(try decode(topic(following: "[]"), as: MessageResponse.self).following?.on, false)
    }

    private func topic(muted: String) -> String {
        #"{"ok":true,"message":{"id":7,"project_id":4,"subject":"Grinder"},"comments":[]"#
            + (muted.isEmpty ? "" : #","muted":\#(muted)"#) + "}"
    }

    /// `muted` (Mute thread) is read leniently too: the app used to decode it as a strict Int,
    /// so a `true` from the server would have failed the whole topic.
    func testMutedAcceptsIntBoolStringOrAbsent() throws {
        XCTAssertEqual(try decode(topic(muted: "1"), as: MessageResponse.self).muted?.on, true)
        XCTAssertEqual(try decode(topic(muted: "0"), as: MessageResponse.self).muted?.on, false)
        XCTAssertEqual(try decode(topic(muted: "true"), as: MessageResponse.self).muted?.on, true)
        XCTAssertEqual(try decode(topic(muted: #""1""#), as: MessageResponse.self).muted?.on, true)
        XCTAssertNil(try decode(topic(muted: ""), as: MessageResponse.self).muted, "older server: no Mute item")
        XCTAssertNil(try decode(topic(muted: "null"), as: MessageResponse.self).muted)
    }

    func testTopicCarriesItsCategory() throws {
        let m = try decode(topic(following: ""), as: MessageResponse.self).message
        XCTAssertEqual(m.categoryName, "Solved")
        XCTAssertEqual(m.categoryEmoji, "circle-check")
        XCTAssertEqual(m.categoryId, 31)
    }

    func testStatusTokensMatchTheWeb() {
        // dcamp.js statusTokenFor: Solved → solved, Closed → notaproblem, anything else → unsolved.
        XCTAssertEqual(ThreadDetailView.statusToken("Solved"), "solved")
        XCTAssertEqual(ThreadDetailView.statusToken("Closed"), "notaproblem")
        XCTAssertEqual(ThreadDetailView.statusToken("Unsolved"), "unsolved")
        XCTAssertEqual(ThreadDetailView.statusToken(nil), "unsolved")
    }

    func testDMListRefreshPutsTheNewestPageFirst() {
        func c(_ id: Int) -> DMConversation { DMConversation(id: id) }
        // 7 got a new message (back on the first page); 3 and 9 are further down.
        let merged = DMListView.mergeFirstPage([c(7), c(1), c(2)], into: [c(1), c(2), c(3), c(7), c(9)])
        XCTAssertEqual(merged.map(\.id), [7, 1, 2, 3, 9])
    }

    func testStatusReply() throws {
        let r = try decode(#"{"ok":true,"category_id":30,"category_name":"Unsolved","category_emoji":"circle-dot"}"#, as: StatusResult.self)
        XCTAssertEqual(r.categoryId, 30)
        XCTAssertEqual(r.categoryName, "Unsolved")
    }
}
