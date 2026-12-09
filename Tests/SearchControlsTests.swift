import XCTest
@testable import dcamp

/// The web's search controls: Within, Blog/Docs types, Experts only, Ask Derek.
@MainActor
final class SearchControlsTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testEveryTypeIsSearchedByDefaultIncludingBlogAndDocs() {
        XCTAssertEqual(SearchView.typesParam(Set(SearchView.typeKeys)), "messages,comments,chat,pings,blog,docs")
        XCTAssertEqual(SearchView.typesParam(["docs", "messages"]), "messages,docs")
        XCTAssertEqual(SearchView.typesParam([]), "")
    }

    func testWithinLabels() {
        XCTAssertEqual(SearchView.yearsLabel(1), "Within 1 year")
        XCTAssertEqual(SearchView.yearsLabel(5), "Within 5 years")
        XCTAssertEqual(SearchView.yearsLabel(0), "All time")
    }

    func testExpertsOnlyKeepsExpertsAndMe() {
        func hit(_ author: Int?) -> SearchHit {
            var h = SearchHit(); h.author = author.map { Person(id: $0, name: "x") }; return h
        }
        XCTAssertTrue(SearchView.byExpert(hit(3), experts: [3, 4], me: 9))
        XCTAssertTrue(SearchView.byExpert(hit(9), experts: [3, 4], me: 9))    // your own posts stay
        XCTAssertFalse(SearchView.byExpert(hit(5), experts: [3, 4], me: 9))
        XCTAssertFalse(SearchView.byExpert(hit(nil), experts: [3, 4], me: 9))
    }

    /// dcamp.js visible(r): authors and forums filter; chat/DMs (no forum) always pass the
    /// forum filter; Experts only ignores the picked authors.
    func testFiltersMatchTheWeb() {
        func hit(_ author: Int, forum: Int?) -> SearchHit {
            var h = SearchHit(); h.author = Person(id: author, name: "x"); h.forumId = forum; return h
        }
        let ok = { (h: SearchHit, f: Set<Int>, p: Set<Int>, ex: Bool) in
            SearchView.passes(h, forums: f, people: p, expertsOnly: ex, experts: [3], me: 9)
        }
        XCTAssertTrue(ok(hit(5, forum: 1), [], [], false), "nothing picked: everything")
        XCTAssertFalse(ok(hit(5, forum: 1), [], [6], false))
        XCTAssertTrue(ok(hit(5, forum: 1), [], [5, 6], false), "several authors")
        XCTAssertFalse(ok(hit(5, forum: 1), [2], [], false))
        XCTAssertTrue(ok(hit(5, forum: 1), [1, 2], [], false), "several forums")
        XCTAssertTrue(ok(hit(5, forum: 0), [2], [], false), "chat/DM has no forum: always passes")
        XCTAssertTrue(ok(hit(5, forum: nil), [2], [], false))
        XCTAssertFalse(ok(hit(5, forum: 1), [], [5], true), "experts only: a non-expert is out even if picked")
        XCTAssertTrue(ok(hit(3, forum: 1), [], [5], true))
    }

    func testDerekWaitsAboutThreeMinutes() {
        XCTAssertGreaterThanOrEqual(Double(SearchView.derekPolls) * 0.7, 180)
    }

    func testDerekPollReadsHtmlOrAnswerAndAnyDoneFlag() throws {
        let web = try decode(#"{"ok":true,"done":true,"html":"<p>Descale monthly.</p>"}"#, as: DerekPoll.self)
        XCTAssertTrue(web.isDone)
        XCTAssertEqual(web.answer, "<p>Descale monthly.</p>")
        let old = try decode(#"{"ok":true,"done":1,"answer":"<p>A</p>"}"#, as: DerekPoll.self)
        XCTAssertTrue(old.isDone)
        XCTAssertEqual(old.answer, "<p>A</p>")
        XCTAssertTrue(try decode(#"{"done":"1"}"#, as: DerekPoll.self).isDone)
        XCTAssertFalse(try decode(#"{"ok":true,"done":0}"#, as: DerekPoll.self).isDone)
        XCTAssertFalse(try decode(#"{"ok":true}"#, as: DerekPoll.self).isDone)
    }
}
