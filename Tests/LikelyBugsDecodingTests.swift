import XCTest
@testable import dcamp

/// Replies the app misread: owners not yet in dcamp in the people search, Derek's
/// pre-answer, and the bootstrap notices.
final class LikelyBugsDecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testRecipientsWithoutAnIdStillDecode() throws {
        let r = try decode(#"{"ok":true,"recipients":[{"id":12,"name":"Ann"},{"name":"Owner Not Yet","email":"o@example.com"},{"id":null,"name":"Null"},{"id":0,"name":"Zero"},{"id":"34","name":"Str"}]}"#,
                           as: RecipientsResult.self).recipients
        XCTAssertEqual(r.map(\.name), ["Ann", "Owner Not Yet", "Null", "Zero", "Str"])
        XCTAssertEqual(r.map(\.personId), [12, nil, nil, nil, 34])
        XCTAssertEqual(Set(r.map(\.id)).count, 5)          // distinct row ids for the list
    }

    func testPreAnswerReadsHtmlLikeTheWeb() throws {
        XCTAssertEqual(try decode(#"{"ok":true,"html":"<p>Descale.</p>"}"#, as: PreAnswer.self).answer, "<p>Descale.</p>")
        XCTAssertTrue(try decode(#"{"ok":true,"html":"<p>x</p>"}"#, as: PreAnswer.self).has)
        XCTAssertEqual(try decode(#"{"ok":true,"answer":"<p>Old</p>","has_answer":1}"#, as: PreAnswer.self).answer, "<p>Old</p>")
        XCTAssertFalse(try decode(#"{"ok":true,"html":""}"#, as: PreAnswer.self).has)
        XCTAssertFalse(try decode(#"{"ok":true}"#, as: PreAnswer.self).has)
    }

    func testBootstrapNoticesNeverBreakSignIn() throws {
        func boot(_ extra: String) throws -> Bootstrap {
            try decode(#"{"ok":true,"me":{"id":5,"name":"Me"},"projects":[]"# + extra + "}", as: Bootstrap.self)
        }
        XCTAssertEqual(try boot(#","bc_link_expired":1,"bc_link_error":"no_access","reopened":true,"status":"Down at 9"#
                                + "\"").bcLinkExpired?.on, true)
        let b = try boot(#","bc_link_expired":true,"reopened":"1","status":"Down at 9""#)
        XCTAssertEqual(b.bcLinkExpired?.on, true)
        XCTAssertEqual(b.reopened?.on, true)
        XCTAssertEqual(b.status, "Down at 9")
        XCTAssertNil(try boot("").bcLinkExpired)
    }
}
