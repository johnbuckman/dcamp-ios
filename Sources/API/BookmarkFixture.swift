#if DEBUG
import Foundation

/// Offline UI-test transport, opt-in only. No real server requests or bookmarks
/// are touched. This file and the dispatch hooks are excluded from Release.
enum BookmarkFixture {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DCAMP_BOOKMARKS_TEST"] != nil }
    static var mode: String { ProcessInfo.processInfo.environment["DCAMP_BOOKMARKS_TEST"] ?? "" }
    static let author = Person(id: -5, name: "Test member", initials: "TM")

    static func item(messageID: Int = 100, commentID: Int = 0) -> BookmarkItem {
        BookmarkItem(messageId: messageID, commentId: commentID, createdAt: 1_793_563_200,
                     projectId: 1, projectName: "General Forum", subject: "Bookmark test thread",
                     route: "#/message/\(messageID)" + (commentID > 0 ? "?c=\(commentID)" : ""),
                     snippet: commentID > 0 ? "Saved comment twelve" : "A saved post for testing bookmarks.",
                     author: author)
    }
}

actor BookmarkFixtureServer {
    static let shared = BookmarkFixtureServer()
    private var items: [BookmarkItem]
    private var chatPolls = 0

    init() {
        items = BookmarkFixture.mode == "empty" ? [] : [BookmarkFixture.item(), BookmarkFixture.item(commentID: 12)] +
            (201...220).map { BookmarkFixture.item(messageID: $0) }
    }

    func data(_ action: String, _ params: [String: String]) async throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        switch action {
        case "ui_map":
            return Data(#"{"ok":true,"map":{}}"#.utf8)
        case "ui_strings":
            let requested = try JSONDecoder().decode([String].self, from: Data((params["strings"] ?? "[]").utf8))
            let translations = ["Couldn't load your bookmarks": "Impossible de charger vos signets",
                                "Try again": "Réessayer"]
            let map = Dictionary(uniqueKeysWithValues: requested.compactMap { key in
                translations[key].map { (key, $0) }
            })
            return try JSONSerialization.data(withJSONObject: ["ok": true, "map": map])
        case "bookmarks_list":
            if BookmarkFixture.mode == "load-error" { throw failure() }
            struct Page: Encodable { let ok = true; let items: [BookmarkItem]; let total: Int }
            return try encoder.encode(Page(items: Array(items.prefix(Int(params["limit"] ?? "") ?? items.count)), total: items.count))
        case "bookmark_set":
            if BookmarkFixture.mode == "write-error" { throw failure() }
            guard let mid = Int(params["id"] ?? ""), let cid = Int(params["c"] ?? ""),
                  let on = params["on"], ["0", "1"].contains(on) else { throw failure() }
            items.removeAll { $0.messageId == mid && $0.commentId == cid }
            if on == "1" { items.insert(BookmarkFixture.item(messageID: mid, commentID: cid), at: 0) }
            return Data(#"{"ok":true}"#.utf8)
        case "message":
            let mid = Int(params["id"] ?? "") ?? 100
            let count = mid == 101 ? 60 : 40
            let offset = mid == 101 ? 1000 : 0
            let comments = (1...count).map {
                Comment(id: offset + $0, messageId: mid, body: "<p>Reply \(offset + $0): saved comment destination.</p>",
                        createdAt: 1_790_000_000 + $0, author: BookmarkFixture.author)
            }
            let collapsed = mid != 101 && params["c"] == nil && params["all"] != "1"
            let state = ThreadBookmarks(m: items.contains { $0.messageId == mid && $0.commentId == 0 } ? 1 : 0,
                                        c: items.filter { $0.messageId == mid && $0.commentId > 0 }.map(\.commentId))
            return try encoder.encode(MessageResponse(ok: true, lastVisit: mid == 101 ? 1_790_000_035 : nil, bookmarks: state,
                message: MessageDetail(id: mid, projectId: 1, subject: "Bookmark test thread", createdAt: 1_789_000_000,
                                       commentCount: count, body: "<p>A post for testing the bookmark menu.</p>", author: BookmarkFixture.author),
                comments: collapsed ? Array(comments.prefix(5)) + Array(comments.suffix(5)) : comments,
                collapsed: collapsed ? 1 : 0, total: count, head: 5, tail: 5))
        case "search":
            // One DM hit, in the server's real shape: type "ping", linked to its message.
            return Data(##"{"ok":true,"results":[{"type":"ping","id":5,"title":"Other member","snippet":"DM 5: conversation history.","link":"#/pings/7?m=5","created_at":1790000300,"score":1}],"people":[],"forums":[],"experts":[]}"##.utf8)
        case "dm_thread":
            // A 100-message conversation, paged like the server: the newest `limit`,
            // or with bca/bid the `limit` before that message (DM history paging).
            let all = (1...100).map { i in
                DMMessage(id: i, body: "<p>DM \(i): conversation history.</p>", createdAt: 1_790_000_000 + i * 60,
                          mine: i % 2, sender: i % 2 == 1 ? BookmarkFixture.author : Person(id: -6, name: "Other member", initials: "OM"))
            }
            let limit = Int(params["limit"] ?? "") ?? 40
            var older = all
            if let ca = Int(params["bca"] ?? ""), let bid = Int(params["bid"] ?? "") {
                older = all.filter { ($0.createdAt ?? 0) < ca || (($0.createdAt ?? 0) == ca && $0.id < bid) }
                try await Task.sleep(for: .milliseconds(600))   // like a real round trip
            }
            let page = Array(older.suffix(limit))
            return try encoder.encode(DMThread(ok: true, id: 7, members: [BookmarkFixture.author, Person(id: -6, name: "Other member")],
                                               messages: page, hasMore: older.count > page.count ? 1 : 0, maxId: 100,
                                               bcSynced: LooseBool(true)))
        case "dm_conversations":
            // A 1:1 whose last message has a translation, and a group of four.
            return Data(##"{"ok":true,"has_more":0,"conversations":[{"id":7,"last_at":1790006000,"last":"<p>Bonjour à tous</p>","last_tr":"Hello everyone","last_id":100,"unread":0,"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"}]},{"id":8,"last_at":1790005000,"last":"<p>Group plans</p>","last_tr":"","last_id":90,"unread":2,"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"},{"id":-7,"name":"Third person","initials":"TP","avatar_color":"#b45309"},{"id":-8,"name":"Fourth person","initials":"FP","avatar_color":"#0f9c7c"},{"id":-9,"name":"Fifth person","initials":"FI","avatar_color":"#7c3aed"}]}]}"##.utf8)
        case "chat":
            // Two lines by one author (grouped), another author, then a bot reply that
            // is still being written for the first few polls.
            chatPolls += 1
            let now = Int(Date().timeIntervalSince1970)
            let derek = Person(id: -10, name: "Derek", initials: "D", isBot: 1)
            let done = chatPolls > 14     // about 10 s of fast polling
            let lines = [
                ChatLine(id: 1, body: "<p>First line</p>", createdAt: now - 120, author: BookmarkFixture.author),
                ChatLine(id: 2, body: "<p>Second line, same author</p>", createdAt: now - 110, author: BookmarkFixture.author),
                ChatLine(id: 3, body: "<p>A reply</p>", createdAt: now - 60, author: Person(id: -6, name: "Other member", initials: "OM")),
                ChatLine(id: 4, body: done ? "<p>Derek finished the answer.</p>" : "<p>Derek is typing</p>",
                         createdAt: now - 30, streaming: done ? 0 : 1, author: derek),
            ]
            return try encoder.encode(ChatResponse(lastId: 4, lines: lines))
        default:
            throw failure()
        }
    }

    private func failure() -> DcampAPI.APIError {
        DcampAPI.APIError(message: "Bookmark test service unavailable", code: "fixture")
    }
}
#endif
