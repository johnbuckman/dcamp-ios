import XCTest
@testable import dcamp

/// The off-topic replies, decoded with the app's API decoder. The web (dcamp.js
/// maybeOffTopic) tests `offtopic` for truthiness and reads `subject` and `new_message_id`.
final class OfftopicDecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testSuggestAcceptsBoolOrIntAndReadsSubject() throws {
        let b = try decode(#"{"ok":true,"offtopic":true,"subject":"Grinder burr swap","reason":"x"}"#, as: OfftopicSuggest.self)
        XCTAssertTrue(b.suggested)
        XCTAssertEqual(b.subject, "Grinder burr swap")
        XCTAssertTrue(try decode(#"{"ok":true,"offtopic":1}"#, as: OfftopicSuggest.self).suggested)
        XCTAssertFalse(try decode(#"{"ok":true,"offtopic":0}"#, as: OfftopicSuggest.self).suggested)
        XCTAssertFalse(try decode(#"{"ok":true,"offtopic":false}"#, as: OfftopicSuggest.self).suggested)
        XCTAssertFalse(try decode(#"{"ok":true}"#, as: OfftopicSuggest.self).suggested)
    }

    func testMoveReadsNewMessageID() throws {
        XCTAssertEqual(try decode(#"{"ok":true,"new_message_id":12650}"#, as: OfftopicMoveResult.self).newMessageId, 12650)
        XCTAssertEqual(try decode(#"{"ok":true,"new_message_id":"12650"}"#, as: OfftopicMoveResult.self).newMessageId, 12650)
        XCTAssertNil(try decode(#"{"ok":true}"#, as: OfftopicMoveResult.self).newMessageId)
    }

    func testSuggestAcceptsAStringFlagLikeTheWeb() throws {
        XCTAssertTrue(try decode(#"{"offtopic":"1"}"#, as: OfftopicSuggest.self).suggested)
        XCTAssertFalse(try decode(#"{"offtopic":"0"}"#, as: OfftopicSuggest.self).suggested)
    }
}
