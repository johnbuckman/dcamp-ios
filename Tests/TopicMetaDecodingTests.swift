import XCTest
@testable import dcamp

/// The topic payload's Follow state and category, and the status reply. `following`
/// is read leniently: a bad value must never fail the whole topic decode.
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

    func testTopicCarriesItsCategory() throws {
        let m = try decode(topic(following: ""), as: MessageResponse.self).message
        XCTAssertEqual(m.categoryName, "Solved")
        XCTAssertEqual(m.categoryEmoji, "circle-check")
        XCTAssertEqual(m.categoryId, 31)
    }

    func testStatusReply() throws {
        let r = try decode(#"{"ok":true,"category_id":30,"category_name":"Unsolved","category_emoji":"circle-dot"}"#, as: StatusResult.self)
        XCTAssertEqual(r.categoryId, 30)
        XCTAssertEqual(r.categoryName, "Unsolved")
    }
}
