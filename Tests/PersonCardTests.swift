import XCTest
@testable import dcamp

@MainActor
final class PersonCardTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testCardFlagsAndAdminFieldsAreLenient() throws {
        let c = try decode(#"{"person":{"id":3,"name":"A"},"muted":true,"moderated":"1","decent_id":4521,"admin_email":"a@example.com"}"#, as: PersonCard.self)
        XCTAssertTrue(c.muted); XCTAssertTrue(c.moderated)
        XCTAssertEqual(c.decentId, "4521")
        let plain = try decode(#"{"person":{"id":3,"name":"A"},"messages":null,"chat":[{"id":1}]}"#, as: PersonCard.self)
        XCTAssertFalse(plain.muted); XCTAssertNil(plain.decentId)
        XCTAssertTrue(plain.messages.isEmpty); XCTAssertEqual(plain.chat.count, 1)
    }

    func testActivityMergesNewestFirstWithRoutesLikeTheWeb() {
        let rows = PersonActivityRow.rows(
            [CardMessage(id: 7, subject: "Topic", subjectTr: "Sujet", createdAt: 100)],
            [CardMessage(id: 9, messageSubject: "Topic", messageId: 7, body: "<p>Nice</p>", createdAt: 300)],
            [CardMessage(id: 4, body: "<p>Hi</p>", createdAt: 200)])
        XCTAssertEqual(rows.map(\.route), ["#/message/7?c=9", "#/chat?m=4", "#/message/7"])
        XCTAssertEqual(rows.map(\.label), ["Topic", "Chat Room", "Sujet"])   // translated subject preferred
        XCTAssertEqual(rows[0].snippet, "Nice")
    }

    func testShotPreviewDecodes() throws {
        let p = try XCTUnwrap(ShotPreview.decode(BookmarkFixture.shotPreview))
        XCTAssertEqual(p.pressure.count, 40)
        XCTAssertEqual(p.pressure.last ?? 0, 9, accuracy: 0.01)
        XCTAssertEqual(p.flow.last ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(p.weight.last ?? 0, 36, accuracy: 0.1)
        XCTAssertNil(ShotPreview.decode("bm90IGVub3VnaA=="))   // too short
        XCTAssertNil(ShotPreview.decode(nil))
    }

    func testBeanTextAndPlace() {
        XCTAssertEqual(MemberShot(roaster: "Prodigal", bean: "Gesha").beanText, "Prodigal · Gesha")
        XCTAssertEqual(MemberShot(roaster: "Same", bean: "Same").beanText, "Same")
        XCTAssertEqual(PersonCardView.place(city: "Lyon", countryCode: nil), "Lyon")
        XCTAssertNil(PersonCardView.place(city: "", countryCode: ""))
        XCTAssertNotNil(PersonCardView.place(city: nil, countryCode: "FR"))
    }

    func testRouterOpensACommentAtTheComment() {
        let r = Router()
        r.open(route: "#/message/7?c=9")
        XCTAssertEqual(r.commentTarget, CommentRef(messageID: 7, commentID: 9))
        XCTAssertNil(r.threadID)
        r.open(route: "#/message/8")
        XCTAssertEqual(r.threadID, 8)
    }
}
