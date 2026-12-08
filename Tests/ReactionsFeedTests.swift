import XCTest
@testable import dcamp

/// The reactions_feed payload, read leniently: one bad group or field must not
/// lose the page.
@MainActor
final class ReactionsFeedTests: XCTestCase {
    private func decode(_ json: String) throws -> ReactionsFeed {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(ReactionsFeed.self, from: Data(json.utf8))
    }

    func testDecodesGroupsAndReactors() throws {
        let f = try decode(##"{"ok":true,"groups":[{"type":"comment","subject":"Grinder","route":"#/message/7?c=9","count":"3","new":true,"last_at":1790000000,"reactors":[{"person":{"id":2,"name":"Ann"},"content":"&#x1F44D;","new":1},{"person":{"id":3,"name":"Bo"},"content":"fa:star","new":false}]}]}"##)
        let g = try XCTUnwrap(f.groups.first)
        XCTAssertEqual(g.count, 3)
        XCTAssertEqual(g.new, 1)
        XCTAssertEqual(g.reactors.map(\.isNew), [true, false])
        XCTAssertEqual(g.reactors[0].display, "👍")
        XCTAssertFalse(g.reactors[0].isTextNote)       // an emoji entity
        XCTAssertFalse(g.reactors[1].isTextNote)       // an icon
        XCTAssertTrue(Reactor(content: "Great tip").isTextNote)
        XCTAssertEqual(ReactionsView.title(g), "Your comment on “Grinder”")
        XCTAssertTrue(ReactionsView.meta(g).hasPrefix("3 reactions · 1 new · "))
    }

    func testMissingOrBadGroupsIsAnEmptyPage() throws {
        XCTAssertTrue(try decode(#"{"ok":true}"#).groups.isEmpty)
        XCTAssertTrue(try decode(#"{"ok":true,"groups":null}"#).groups.isEmpty)
        let one = try decode(#"{"ok":true,"groups":[{"subject":"","count":1}]}"#).groups[0]
        XCTAssertEqual(ReactionsView.title(one), "Untitled")
        XCTAssertEqual(ReactionsView.meta(one), "1 reaction")
    }
}

/// Routes from the bell, push taps and the reactions page open a comment at that comment.
final class TopicRouteTests: XCTestCase {
    func testCommentRoutesOpenAtTheComment() {
        XCTAssertEqual(DcampRoute.topicDest("#/message/7?c=9"), .comment(7, 9))
        XCTAssertEqual(DcampRoute.topicDest("/dcamp/message/7"), .thread(7))
        XCTAssertNil(DcampRoute.topicDest("#/pings/3"))
    }

    func testHexAndDecimalEntitiesDecode() {
        XCTAssertEqual(Inline.decodeEntities("&#x1F44D; &#128077; &#X2615;"), "👍 👍 ☕")
    }
}
