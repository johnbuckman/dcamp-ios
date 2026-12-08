#if DEBUG
import Foundation

/// Offline `new_for_you` / `new_for_you_read` for UI tests, inside the bookmark fixture
/// (`DCAMP_BOOKMARKS_TEST`). It follows the contract in johnbuckman/dcamp-ios#11: newest
/// unread first, then topic id; a "<latest_at>,<mid>" cursor; read positions that only
/// move forward; opening a topic (`message`) marks it read.
///
/// `DCAMP_NEW_TEST`: populated (default) | empty | error (the list fails) |
/// read-error (marks fail) | late (a reply lands on topic 101 just before the first mark) |
/// many (236 topics, for a three-digit count).
actor NewForYouFixtureServer {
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
    }

    private var visible: [Topic] {
        topics.filter { $0.latestAt > (readThrough[$0.mid] ?? 0) }
            .sorted { ($0.latestAt, $0.mid) > ($1.latestAt, $1.mid) }
    }

    func data(_ action: String, _ params: [String: String]) async throws -> Data {
        try await Task.sleep(for: latency)     // like a real round trip
        switch action {
        case "new_for_you":
            if mode == "error" { throw failure() }
            return try list(params)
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
