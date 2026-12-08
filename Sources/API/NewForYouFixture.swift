#if DEBUG
import Foundation

/// Offline `new_for_you` / `new_for_you_read` for UI tests, inside the bookmark fixture
/// (`DCAMP_BOOKMARKS_TEST`). It follows the contract in johnbuckman/dcamp-ios#11: newest
/// unread first, then topic id; a "<latest_at>,<mid>" cursor; read positions that only
/// move forward; opening a topic (`message`) marks it read.
///
/// `DCAMP_NEW_TEST`: populated (default) | empty | error (the list, the bell and the DM
/// list all fail) | topics-error (only the topic list fails) |
/// read-error (marks fail) | late (a reply lands on topic 101 just before the first mark) |
/// many (236 topics, for a three-digit count).
///
/// It also serves the bell (`activity_feed` / `activity_read`) and the DM list's unread
/// counts (`dm_conversations`, read by `dm_thread` or `mark_read`), so New can merge in
/// mentions and DMs: an unread mention in topic 100 (folded into its row), one in the
/// Chat Room (its own row), a read mention and an unread reply (both left out), and
/// group DM 8 with 2 unread. `empty` has none of them.
actor NewForYouFixtureServer {
    /// Set by New's UI tests; only then does this fixture answer the bell and DM list.
    nonisolated static var isOn: Bool { ProcessInfo.processInfo.environment["DCAMP_NEW_TEST"] != nil }
    static let shared = NewForYouFixtureServer()

    private struct Topic {
        let mid: Int
        let subject: String
        var latestAt: Int
        var unread: Int
        let isNew: Bool
        var firstUnreadCid: Int?
        let author: Person
        let preview: String
    }

    private let mode: String
    private let latency: Duration
    private var topics: [Topic]
    /// Read position per topic (latest_at it was read through). Only moves forward.
    private var readThrough: [Int: Int] = [:]
    private var lateReplyPending: Bool
    /// The last `new_for_you_read` form (for tests that check what was sent).
    private(set) var lastRead: [String: String]?
    /// The bell: (notif id, kind, route, subject, preview, actor, created_at); read ids.
    private var feed: [ActivityItem] = []
    private var feedRead: Set<String> = []
    /// The reaction roundup (`boostsum`, no ids) has been cleared.
    private var boostsRead = false
    /// The last `activity_read` that cleared the roundup (for tests).
    private(set) var reactionsCleared = 0
    /// The last `activity_read` ids (for tests).
    private(set) var lastActivityRead: String?
    /// DM conversation → unread messages.
    private var dmUnread: [Int: Int] = [:]
    private let dmLastAt: Int

    init(mode: String = ProcessInfo.processInfo.environment["DCAMP_NEW_TEST"] ?? "populated",
         latency: Duration = .milliseconds(200)) {
        self.mode = mode
        self.latency = latency
        let now = Int(Date().timeIntervalSince1970)
        let other = Person(id: -6, name: "Other member", initials: "OM")
        let third = Person(id: -7, name: "Third member", initials: "TM")
        var t: [Topic] = [
            // Opened before: the fixture `message` for 101 has last_visit before reply 1036.
            Topic(mid: 101, subject: "Hot water volume calibration", latestAt: now - 600, unread: 6, isNew: false,
                  firstUnreadCid: 1036, author: other, preview: "Reply 1060: the newest unread reply in this topic."),
            // Opened before, first unread in the collapsed middle of a long topic.
            Topic(mid: 100, subject: "Grinder settings for light roasts", latestAt: now - 1800, unread: 21, isNew: false,
                  firstUnreadCid: 20, author: third, preview: "Reply 40: still dialing in."),
            // Never opened.
            Topic(mid: 300, subject: "Leaking steam wand", latestAt: now - 3600, unread: 3, isNew: true,
                  firstUnreadCid: nil, author: other, preview: "This discussion is new to you."),
        ]
        // Filler to make a second page. 327 and 328 share a second and land on rows 30
        // and 31, either side of the first page's end (the cursor's tie case).
        for i in 0..<(mode == "many" ? 233 : 33) {     // many: a three-digit count
            let mid = 301 + i
            let at = mid == 328 ? now - 7200 - 26 * 60 : now - 7200 - i * 60
            t.append(Topic(mid: mid, subject: "Fixture topic \(mid)", latestAt: at, unread: 1 + i % 4, isNew: i % 5 == 0,
                           firstUnreadCid: i % 5 == 0 ? nil : 5, author: i % 2 == 0 ? other : third,
                           preview: "Preview of topic \(mid)."))
        }
        topics = mode == "empty" ? [] : t
        lateReplyPending = mode == "late"
        dmLastAt = now - 1200
        if mode != "empty" {
            feed = [
                // The server's reaction roundup: synthesised, no ids (cleared with boosts=1).
                ActivityItem(kind: "boostsum", subject: "Grinder settings for light roasts", route: "#/message/100",
                             createdAt: now - 600, preview: "👍 and 2 more on your posts", read: 0, more: 2, ids: nil, actor: third),
                ActivityItem(kind: "mention", subject: "Chat Room", route: "#/chat?m=3", createdAt: now - 900,
                             preview: "@Fixture are you coming to the meetup?", read: 0, more: 0, ids: "9002", actor: other),
                ActivityItem(kind: "mention", subject: "Grinder settings for light roasts", route: "#/message/100?c=38",
                             createdAt: now - 1900, preview: "@Fixture can you try 18 clicks?", read: 0, more: 0,
                             ids: "9001", actor: third),
                ActivityItem(kind: "comment_followed", subject: "Leaking steam wand", route: "#/message/300",
                             createdAt: now - 3600, preview: "A reply.", read: 0, more: 0, ids: "9003", actor: other),
                ActivityItem(kind: "mention", subject: "Old topic", route: "#/message/77", createdAt: now - 90_000,
                             preview: "@Fixture old news", read: 1, more: 0, ids: "9004", actor: other),
            ]
            dmUnread = [8: 2]
        }
    }

    private var visible: [Topic] {
        topics.filter { $0.latestAt > (readThrough[$0.mid] ?? 0) }
            .sorted { ($0.latestAt, $0.mid) > ($1.latestAt, $1.mid) }
    }

    func data(_ action: String, _ params: [String: String]) async throws -> Data {
        try await Task.sleep(for: latency)     // like a real round trip
        switch action {
        case "new_for_you":
            if mode == "error" || mode == "topics-error" { throw failure() }
            return try list(params)
        case "activity_feed":
            if mode == "error" { throw failure() }
            let items = feed.map { item -> ActivityItem in
                var i = item
                if feedRead.contains(i.ids ?? "") || (i.kind == "boostsum" && boostsRead) { i.read = 1 }
                return i
            }
            return try encode(ActivityFeedResult(ok: true, items: items, unread: items.filter { !$0.isRead }.count))
        case "activity_read":
            if mode == "read-error" { throw failure() }
            let ids = params["ids"] ?? ""
            let boosts = params["boosts"] == "1"
            if boosts { boostsRead = true; reactionsCleared += 1 }
            if !boosts || !ids.isEmpty { lastActivityRead = ids }
            if ids.isEmpty && !boosts { feedRead.formUnion(feed.compactMap(\.ids)); boostsRead = true }   // the whole bell
            else { feedRead.formUnion(ids.split(separator: ",").map(String.init).filter { !$0.isEmpty }) }
            return Data(#"{"ok":true}"#.utf8)
        case "dm_conversations":
            if mode == "error" { throw failure() }
            return dmConversations()
        case "dm_thread":
            dmOpened(Int(params["id"] ?? "") ?? 0)
            return Data(#"{"ok":true,"id":8,"members":[],"messages":[],"has_more":0,"max_id":90}"#.utf8)
        case "mark_read":
            markReadScope(params["scope"] ?? "all")
            return Data(#"{"ok":true}"#.utf8)
        case "new_for_you_read":
            if mode == "read-error" { throw failure() }
            lastRead = params
            if lateReplyPending { landLateReply() }
            if params["all"] == "1" {
                guard let through = Int(params["through"] ?? "") else { throw failure() }
                for t in topics { advance(t.mid, to: min(t.latestAt, through)) }
            } else {
                for pair in (params["items"] ?? "").split(separator: ",") {
                    let parts = pair.split(separator: ":").compactMap { Int($0) }
                    guard parts.count == 2 else { throw failure() }
                    advance(parts[0], to: parts[1])
                }
            }
            return Data(#"{"ok":true}"#.utf8)
        default:
            throw failure()
        }
    }

    /// A conversation was read (`dm_thread`).
    func dmOpened(_ id: Int) { dmUnread[id] = nil }

    /// `mark_read`: all (every forum, chat, DMs, the bell) or dm.
    func markReadScope(_ scope: String) {
        if scope == "all" || scope == "dm" { dmUnread = [:] }
        if scope == "all" { feedRead.formUnion(feed.compactMap(\.ids)) }
    }

    /// The DM list in the server's shape: a translated 1:1 and a group of four (unread
    /// from `dmUnread`).
    func dmConversations() -> Data {
        let unread8 = dmUnread[8] ?? 0
        return Data(##"{"ok":true,"has_more":0,"conversations":[{"id":7,"last_at":1790006000,"last":"<p>Bonjour à tous</p>","last_tr":"Hello everyone","last_id":100,"unread":0,"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"}]},{"id":8,"last_at":\##(dmLastAt),"last":"<p>Group plans</p>","last_tr":"","last_id":90,"unread":\##(unread8),"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"},{"id":-7,"name":"Third person","initials":"TP","avatar_color":"#b45309"},{"id":-8,"name":"Fourth person","initials":"FP","avatar_color":"#0f9c7c"},{"id":-9,"name":"Fifth person","initials":"FI","avatar_color":"#7c3aed"}]}]}"##.utf8)
    }

    private func encode<T: Encodable>(_ v: T) throws -> Data {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return try e.encode(v)
    }

    /// The `message` action records a visit: the whole topic is read.
    func opened(_ mid: Int) {
        if let t = topics.first(where: { $0.mid == mid }) { advance(mid, to: t.latestAt) }
    }

    private func advance(_ mid: Int, to at: Int) {
        readThrough[mid] = max(readThrough[mid] ?? 0, at)
    }

    /// A reply on 101 posted after the list was loaded: anything marked "through" the
    /// list's snapshot or 101's shown latest_at must leave it unread.
    private func landLateReply() {
        lateReplyPending = false
        guard let i = topics.firstIndex(where: { $0.mid == 101 }) else { return }
        topics[i].latestAt = Int(Date().timeIntervalSince1970) + 30
        topics[i].unread = 1
        topics[i].firstUnreadCid = 1060
    }

    private func list(_ params: [String: String]) throws -> Data {
        let limit = min(max(Int(params["limit"] ?? "") ?? 50, 1), 200)
        var rows = visible
        if let before = params["before"] {
            let c = before.split(separator: ",").compactMap { Int($0) }
            guard c.count == 2 else { throw failure() }
            rows = rows.filter { ($0.latestAt, $0.mid) < (c[0], c[1]) }
        }
        let page = Array(rows.prefix(limit))
        let next = rows.count > limit ? page.last.map { "\($0.latestAt),\($0.mid)" } : nil
        let all = visible
        let items = page.map { t in
            NewForYouItem(mid: t.mid, subject: t.subject, slug: "topic-\(t.mid)", projectId: 1, forum: "General Forum",
                          unread: t.unread, isNewTopic: LooseBool(t.isNew), latestAt: t.latestAt,
                          firstUnreadCid: t.firstUnreadCid, latestAuthor: t.author, preview: t.preview)
        }
        let out = NewForYouPage(items: items, totalTopics: all.count, totalUnread: all.reduce(0) { $0 + $1.unread },
                                snapshot: Int(Date().timeIntervalSince1970), nextCursor: next)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var json = try JSONSerialization.jsonObject(with: encoder.encode(out)) as? [String: Any] ?? [:]
        json["ok"] = true
        if next == nil { json["next_cursor"] = NSNull() }
        return try JSONSerialization.data(withJSONObject: json)
    }

    private func failure() -> DcampAPI.APIError {
        DcampAPI.APIError(message: "New for you test service unavailable", code: "fixture")
    }
}
#endif
