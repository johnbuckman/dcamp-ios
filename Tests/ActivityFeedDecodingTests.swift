import XCTest
@testable import dcamp

/// The activity feed decodes leniently: one odd row or a number sent as a string must not
/// blank the whole feed (the bell then showed a false "You're all caught up").
final class ActivityFeedDecodingTests: XCTestCase {
    private func decode(_ json: String) throws -> ActivityFeedResult {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(ActivityFeedResult.self, from: Data(json.utf8))
    }

    func testStringNumbersAndNumericIdsDecode() throws {
        let r = try decode(#"{"ok":true,"unread":"2","items":[{"kind":"dm","subject":"S","created_at":"1790000000","read":"1","more":"3","ids":42}]}"#)
        XCTAssertEqual(r.unread, 2)
        XCTAssertEqual(r.items.count, 1)
        let it = try XCTUnwrap(r.items.first)
        XCTAssertEqual(it.createdAt, 1_790_000_000)
        XCTAssertTrue(it.isRead)
        XCTAssertEqual(it.moreCount, 3)
        XCTAssertEqual(it.ids, "42")
    }

    func testABadRowIsSkippedNotFatal() throws {
        let r = try decode(#"{"ok":true,"items":["oops",{"kind":"mention","subject":"Kept","read":0,"actor":{"id":"x"}}]}"#)
        XCTAssertEqual(r.items.map(\.subject), ["Kept"])
        XCTAssertFalse(r.items[0].isRead)
    }

    func testBoolReadAndMissingFields() throws {
        let r = try decode(#"{"items":[{"kind":"newthread","read":true}]}"#)
        XCTAssertEqual(r.items.first?.read, 1)
        XCTAssertNil(r.items.first?.ids)
    }
}
