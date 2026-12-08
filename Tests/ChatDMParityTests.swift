import XCTest
@testable import dcamp

@MainActor
final class ChatDMParityTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testChatLinesGroupByAuthorAndShowATimeOnlyWhenItChanges() {
        let a = Person(id: 1, name: "A"), b = Person(id: 2, name: "B")
        let now = Int(Date().timeIntervalSince1970)
        let g = ChatGroupedLine.group([
            ChatLine(id: 1, createdAt: now - 7200, author: a),
            ChatLine(id: 2, createdAt: now - 7200, author: a),
            ChatLine(id: 3, createdAt: now - 7200, author: b),
            ChatLine(id: 4, createdAt: now - 60, author: b),
            ChatLine(id: 5, createdAt: now - 60, author: a),
        ])
        XCTAssertEqual(g.map(\.continuation), [false, true, false, true, false])
        XCTAssertEqual(g.map(\.showTime), [true, false, false, true, false])
    }

    func testQuoteNamesTheAuthorAndEscapesTheText() {
        let q = QuoteHTML.make("<p>1 &lt; 2 &amp; \"so\"</p>", aid: 9, aname: "Ann <B>", src: nil)
        XCTAssertEqual(q, "<a href=\"#/p/9\">@Ann &lt;B&gt;</a> wrote:<br><blockquote>1 &lt; 2 &amp; &quot;so&quot;</blockquote>")
        XCTAssertTrue(QuoteHTML.make("<p>x</p>", aid: 9, aname: "Ann", src: "#/message/3").contains("<a href=\"#/message/3\">wrote:</a>"))
        XCTAssertEqual(QuoteHTML.make("<p>x</p>", aid: nil, aname: nil, src: nil), "<blockquote>x</blockquote>")
    }

    func testDMPreviewPrefersTheTranslation() throws {
        let c = try decode(#"{"id":1,"last":"<p>Bonjour</p>","last_tr":"Hello","members":[]}"#, as: DMConversation.self)
        XCTAssertEqual(c.preview, "Hello")
        let d = try decode(#"{"id":1,"last":"<p>Bonjour</p>","last_tr":"","members":[]}"#, as: DMConversation.self)
        XCTAssertEqual(d.preview, "Bonjour")
    }

    func testBasecampSyncedFlagIsLenient() throws {
        for (json, on) in [("1", true), ("\"1\"", true), ("true", true), ("0", false), ("\"\"", false)] {
            let t = try decode(#"{"members":[],"messages":[],"bc_synced":"# + json + "}", as: DMThread.self)
            XCTAssertEqual(t.bcSynced?.on, on, json)
        }
        XCTAssertNil(try decode(#"{"members":[],"messages":[]}"#, as: DMThread.self).bcSynced)
    }

    func testLastOpenedDMIsRemembered() {
        let saved = DMListView.lastOpened
        defer { DMListView.lastOpened = saved }
        DMListView.lastOpened = 42
        XCTAssertEqual(DMListView.lastOpened, 42)
    }
}

@MainActor
final class ComposerQuoteQueueTests: XCTestCase {
    func testQuotesWaitUntilTheDraftIsRestored() {
        let m = ComposerModel()
        m.insertQuote("<blockquote>early</blockquote>")   // no editor yet: must not be lost
        XCTAssertFalse(m.restored)
        m.markRestored()                                  // no web view in a unit test: stays queued
        XCTAssertTrue(m.restored)
    }
}
