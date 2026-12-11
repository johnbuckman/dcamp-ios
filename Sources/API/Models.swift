import Foundation

// Codable models pinned to dcamp's api.adp JSON (see NATIVE_PLAN.md contract pass).
// The JSON decoder uses `.convertFromSnakeCase`, so `avatar_color` → `avatarColor`.
// Unknown JSON keys are ignored by Swift's synthesized Decodable, so we declare
// only the fields the app uses — the server can add more without breaking us.
//
// Booleans arrive as 0/1 ints; we decode them as Int? and expose Bool helpers.
// Timestamps are Unix epoch seconds (Int).

// MARK: - People

struct Person: Codable, Identifiable, Hashable {
    let id: Int
    var name: String = ""
    var avatarColor: String?
    var avatarImg: String?
    var initials: String?
    var about: String?
    var isMember: Int?
    var machine: String?
    var machineSku: String?
    var since: Int?
    var isDecent: Int?
    var isBot: Int?

    var member: Bool { (isMember ?? 0) != 0 }
    var bot: Bool { (isBot ?? 0) != 0 }
    var decent: Bool { (isDecent ?? 0) != 0 }
    var avatarURL: URL? { Self.absURL(avatarImg) }

    static func absURL(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        if p.hasPrefix("http") { return URL(string: p) }
        // Protocol-relative (//fast.decentespresso.com/… in Blog/Docs topics): prefixing
        // assetBase gave https://decentespresso.com//fast… → 404 (missing thumbnails,
        // "Image unavailable").
        if p.hasPrefix("//") { return URL(string: "https:" + p) }
        return URL(string: AppConfig.assetBase + p)
    }
}

// MARK: - Boards (a.k.a. projects)

struct Board: Codable, Identifiable, Hashable {
    let id: Int
    var name: String = ""
    var slug: String?
    var kind: String?
    var description: String?
    var color: String?
    var archived: Int?
    var joined: Int?
    var messageCount: Int?
    var createdAt: Int?
    var lastVisit: Int?
    var newSince: Int?
    /// 1 for Blog/Docs: topics come from website articles, members can't start one.
    var noNewTopics: Int?

    var isArchived: Bool { (archived ?? 0) != 0 }
    /// A regular forum (the web's "core" kind; older payloads send no kind).
    var isCore: Bool { kind == nil || kind == "core" || kind == "" }
    /// Blog/Docs: shown under "Other" on the home page, like the web.
    var isContent: Bool { kind == "blog" || kind == "docs" }
    var allowsNewTopics: Bool { (noNewTopics ?? 0) == 0 && !isContent }
    var isJoined: Bool { (joined ?? 0) != 0 }
}

struct Category: Codable, Identifiable, Hashable {
    let id: Int
    var projectId: Int?
    var name: String = ""
    var emoji: String?
    var sortOrder: Int?
}

// MARK: - Bootstrap

struct Bootstrap: Codable {
    var ok: Bool?
    var me: Person
    var myUserid: String?
    var isAdmin: Int?
    var canPost: Int?
    var bcLinked: Int?
    var showRegions: Int?
    var showRoasters: Int?
    var memberCount: Int?
    var pingUnread: Int?
    var chatUnread: Int?
    var lang: String?
    var dcampTheme: String?      // "light" | "dark" | "" (system) — synced with the web ui-pref
    var myEmail: String?
    var offtopicOn: Int?         // whether off-topic auto-split is enabled
    var reopened: FlexFlag?      // account was reopened this session → "Welcome back" notice
    var status: String?          // server status banner text, shown above every page
    var bcLinkExpired: FlexFlag? // linked Basecamp login no longer works → banner (a flag: never fail bootstrap)
    var bcLinkError: String?     // why: "expired" | "no_access"
    var projects: [Board] = []
    var categories: [Category]?

    var admin: Bool { (isAdmin ?? 0) != 0 }
    var canPostBool: Bool { (canPost ?? 0) != 0 }
    var bcLinkedBool: Bool { (bcLinked ?? 0) != 0 }
    var offtopicEnabled: Bool { (offtopicOn ?? 0) != 0 }
}

// MARK: - Threads / messages

struct MessageRow: Codable, Identifiable, Hashable {
    let id: Int
    var projectId: Int?
    var categoryName: String?
    var categoryEmoji: String?
    var slug: String?
    var subject: String = ""
    var subjectTr: String?
    var pinned: Int?
    var status: String?
    var createdAt: Int?
    var updatedAt: Int?
    var commentCount: Int?
    var lang: String?
    var author: Person?
    var preview: String?
    var bodyTr: String?
    // The server sends these as JSON OBJECTS (or null) — NOT strings. Typing them
    // as String? made Codable throw on any row with a thumbnail/recent comment,
    // which silently emptied the WHOLE board ("No threads yet"). See MessageThumb /
    // RecentComment below.
    var thumb: MessageThumb?
    var recentComment: RecentComment?

    var isPinned: Bool { (pinned ?? 0) != 0 }
    var displaySubject: String { PlainText.collapse(subjectTr?.isEmpty == false ? subjectTr! : subject) }
    /// Body preview, translated when available. The server sends this as rich HTML
    /// (`<p dir="auto">…`, `<div>…`, links); strip the tags so the one-line row shows
    /// clean text instead of literal markup.
    var displayPreview: String { PlainText.strip(bodyTr?.isEmpty == false ? bodyTr! : (preview ?? "")) }
    var thumbURL: URL? { Person.absURL(thumb?.src) }
    /// Recent-comment preview, translated when available.
    var recentCommentText: String? {
        guard let rc = recentComment else { return nil }
        return (rc.bodyTr?.isEmpty == false ? rc.bodyTr : rc.text)
    }
}

/// A board-row thumbnail. Server shape: {"type":"image|youtube|…","src":"…"} or null.
struct MessageThumb: Codable, Hashable {
    var type: String?
    var src: String?
}

/// The most-recent comment shown under a board row. Server shape:
/// {"id":…,"author":"…","text":"…","lang":"…","body_tr":"…"} or null.
struct RecentComment: Codable, Hashable {
    var id: Int?
    var author: String?
    var text: String?
    var lang: String?
    var bodyTr: String?
}

struct MessagesPage: Codable {
    var ok: Bool?
    var messages: [MessageRow] = []
    var total: Int?
    var offset: Int?
    var lastVisit: Int?
}

struct MessageDetail: Codable, Identifiable {
    let id: Int
    var projectId: Int?
    var categoryId: Int?
    var categoryName: String?      // shown as a pill under the title (Problems: the status)
    var categoryEmoji: String?
    var slug: String?
    var subject: String = ""
    var subjectTr: String?
    var status: String?
    var pinned: Int?
    var createdAt: Int?
    var updatedAt: Int?
    var commentCount: Int?
    var body: String?
    var bodyHtml: String?          // client=native structured content (M2/task #4)
    var bodyTr: String?            // server-translated into the viewer's language
    var lang: String?
    var author: Person?
    var authorCountry: String?     // author's ISO-2, for the forum Country filter (thread hiding)
    var boosts: Boosts?

    var html: String { (bodyHtml?.isEmpty == false ? bodyHtml! : (body ?? "")) }
    var displaySubject: String { PlainText.collapse(subjectTr?.isEmpty == false ? subjectTr! : subject) }
}

struct Comment: Codable, Identifiable {
    let id: Int
    var messageId: Int?
    var body: String?
    var bodyHtml: String?
    var bodyTr: String?
    var lang: String?
    var createdAt: Int?
    var streaming: Int?
    var author: Person?
    var authorCountry: String?    // author's ISO-2, for the forum Country filter (thread hiding)
    var boosts: Boosts?

    var html: String { (bodyHtml?.isEmpty == false ? bodyHtml! : (body ?? "")) }
}

struct MessageResponse: Codable {
    var ok: Bool?
    var projectName: String?
    var lastVisit: Int?          // epoch of the viewer's previous visit → since-last-visit marker
    var bookmarks: ThreadBookmarks?
    /// Whether the viewer muted this thread (no notifications, left out of summaries). Absent on older
    /// servers, and ignored when signed out (ThreadDetailView.load); either way the ⋯ menu has no
    /// Mute item. Read leniently (0/1, bool or string): a strict Int would fail the whole thread's
    /// decode if the server sent `true`.
    var muted: FlexFlag?
    var message: MessageDetail
    var comments: [Comment]?
    // Long threads (>20 comments) come back COLLAPSED: only the first `head` + last
    // `tail` comments, with `total` = the real count. Re-request with all=1 for every
    // comment (the web's "Load all messages" button). A deep link (c=<cid>) is never
    // collapsed. 0/1 ints, per the dcamp JSON convention.
    var collapsed: Int?
    var total: Int?
    var head: Int?
    var tail: Int?
    /// Whether the viewer follows this topic (notified of new comments). Absent when
    /// signed out; the web then hides its Follow button.
    var following: FlexFlag?
    var isCollapsed: Bool { (collapsed ?? 0) != 0 }
}

/// A 0/1 flag the server may send as a number, a bool or a string. Never fails the
/// decode of the payload around it.
struct FlexFlag: Codable, Hashable {
    var on: Bool
    init(_ on: Bool) { self.on = on }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { on = b }
        else if let i = try? c.decode(Int.self) { on = i != 0 }
        else if let s = try? c.decode(String.self) { on = s == "1" || s == "true" }
        else { on = false }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(on ? 1 : 0)
    }
}

/// `message_set_status` reply: the topic's new status category.
struct StatusResult: Codable {
    var ok: Bool?
    var categoryId: Int?
    var categoryName: String?
    var categoryEmoji: String?
}

// MARK: - Auth / envelope

struct TokenResponse: Codable {
    var ok: Bool?
    var token: String?
    var error: String?
}

struct Envelope: Codable {
    var ok: Bool?
    var error: String?
    var code: String?
}

// MARK: - Reactions (boosts)

/// `reactions_feed`: your posts and comments that got reactions in the past 30 days,
/// one group per post, newest first (dcamp.js viewReactions).
struct ReactionsFeed: Decodable {
    var groups: [ReactionGroup] = []
    private enum CodingKeys: String, CodingKey { case groups }
    init(groups: [ReactionGroup] = []) { self.groups = groups }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = (try? c.decodeIfPresent([ReactionGroup].self, forKey: .groups)) ?? []
    }
}

struct ReactionGroup: Decodable, Identifiable {
    var type: String?               // "message" or "comment"
    var subject: String?
    var snippet: String?
    var route: String?
    var count = 0
    var new = 0                     // reactions since the roundup was last cleared
    var lastAt: Int?
    var reactors: [Reactor] = []
    var id: String { (route ?? "") + "|" + (subject ?? "") }

    private enum CodingKeys: String, CodingKey { case type, subject, snippet, route, count, new, lastAt, reactors }
    init(type: String? = nil, subject: String? = nil, snippet: String? = nil, route: String? = nil,
         count: Int = 0, new: Int = 0, lastAt: Int? = nil, reactors: [Reactor] = []) {
        self.type = type; self.subject = subject; self.snippet = snippet; self.route = route
        self.count = count; self.new = new; self.lastAt = lastAt; self.reactors = reactors
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        subject = try? c.decodeIfPresent(String.self, forKey: .subject)
        snippet = try? c.decodeIfPresent(String.self, forKey: .snippet)
        route = try? c.decodeIfPresent(String.self, forKey: .route)
        count = Reactor.number(c, .count)
        new = Reactor.number(c, .new)
        lastAt = try? c.decodeIfPresent(Int.self, forKey: .lastAt)
        reactors = (try? c.decodeIfPresent([Reactor].self, forKey: .reactors)) ?? []
    }
}

struct Reactor: Decodable, Identifiable {
    var person: Person?
    var content = ""                // the reaction: emoji, "fa:name" or a short note
    var isNew = false
    var createdAt: Int?
    var id: String { "\(person?.id ?? 0)|\(content)|\(createdAt ?? 0)" }
    var display: String { Boost(content: content).display }
    /// A text note rather than an emoji or icon (dcamp.js isTextBoost).
    var isTextNote: Bool { !content.hasPrefix("fa:") && display.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) }

    private enum CodingKeys: String, CodingKey { case person, content, new, createdAt }
    init(person: Person? = nil, content: String = "", isNew: Bool = false, createdAt: Int? = nil) {
        self.person = person; self.content = content; self.isNew = isNew; self.createdAt = createdAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        person = try? c.decodeIfPresent(Person.self, forKey: .person)
        content = (try? c.decodeIfPresent(String.self, forKey: .content)) ?? ""
        isNew = Self.number(c, .new) != 0
        createdAt = try? c.decodeIfPresent(Int.self, forKey: .createdAt)
    }

    /// A count or flag the server may send as a number, a bool or a string (the web
    /// only tests truthiness), read without failing the payload around it.
    static func number<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int {
        if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return n }
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b ? 1 : 0 }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) ?? (s == "true" ? 1 : 0) }
        return 0
    }
}

struct Boost: Codable, Identifiable {
    var content: String = ""     // HTML-entity emoji, "fa:name", or a short text note
    var count: Int = 0
    var people: [Person]?
    var id: String { content }

    /// Emoji/text to display (entities decoded); "fa:" icons fall back to a star.
    var display: String {
        if content.hasPrefix("fa:") { return "★" }
        return Inline.decodeEntities(content)
    }
    var whoNames: String { (people ?? []).map(\.name).joined(separator: ", ") }
}

struct Boosts: Codable {
    var list: [Boost] = []
    var mine: String = ""
}

// MARK: - Summaries

struct SummaryResult: Codable {
    var ok: Bool?
    var summary: String?       // HTML
    var mine: String?          // "you were mentioned" HTML block (home summary)
    var cached: Bool?
    var hours: Int?
    var days: Int?
    var asOf: Int?             // when this shared day summary was generated
}

// MARK: - AI pipeline (subject check / pre-answer / off-topic / Ask-Derek)

struct SubjectCheck: Codable {
    var ok: Bool?
    var verdict: String?       // "good" | "poor" | …
    var suggestion: String?    // suggested clearer subject when not good
    var isGood: Bool { (verdict ?? "good") == "good" }
}

/// `pre_answer`: the web shows Derek's answer from `html` when it's there (dcamp.js
/// preAnswerThenPost); the app read only `answer`/`has_answer`, so it never offered one.
struct PreAnswer: Decodable {
    var answer: String?        // HTML answer from Derek, if any
    var has: Bool { answer?.isEmpty == false }

    private enum CodingKeys: String, CodingKey { case html, answer }
    init(answer: String? = nil) { self.answer = answer }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let html = try? c.decodeIfPresent(String.self, forKey: .html)
        answer = html?.isEmpty == false ? html : (try? c.decodeIfPresent(String.self, forKey: .answer)) ?? nil
    }
}

struct OfftopicSuggest: Decodable {
    var ok: Bool?
    var suggested = false      // `offtopic`: the web only tests truthiness, so accept true or 1
    var subject: String?       // suggested new-thread title
    var reason: String?

    init() {}
    private enum CodingKeys: String, CodingKey { case ok, offtopic, subject, reason }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try? c.decodeIfPresent(Bool.self, forKey: .ok)
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .offtopic) { suggested = b }
        else if let n = try? c.decodeIfPresent(Int.self, forKey: .offtopic) { suggested = n != 0 }
        else if let t = try? c.decodeIfPresent(String.self, forKey: .offtopic) { suggested = t == "1" || t == "true" }
        subject = try? c.decodeIfPresent(String.self, forKey: .subject)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
    }
}

struct OfftopicMoveResult: Decodable {
    var ok: Bool?
    /// The new thread; lenient (a number or a numeric string), since a decode failure
    /// here would read as a failed move after the server had already moved it.
    var newMessageId: Int?

    init(newMessageId: Int? = nil) { self.newMessageId = newMessageId }
    private enum CodingKeys: String, CodingKey { case ok, newMessageId }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try? c.decodeIfPresent(Bool.self, forKey: .ok)
        newMessageId = (try? c.decodeIfPresent(Int.self, forKey: .newMessageId))
            ?? (try? c.decodeIfPresent(String.self, forKey: .newMessageId)).flatMap { $0.flatMap(Int.init) }
    }
}

struct DerekStart: Codable {
    var ok: Bool?
    var token: String?
}

struct DerekPoll: Decodable {
    var isDone = false
    var answer: String?        // HTML answer once done

    /// The web reads `done` for truthiness and the answer from `html` (dcamp.js
    /// viewSearch); older replies used `answer`. Read either, and `done` as a number,
    /// bool or string, so a reply shape never reads as "still thinking" forever.
    private enum CodingKeys: String, CodingKey { case done, answer, html }
    init(isDone: Bool = false, answer: String? = nil) { self.isDone = isDone; self.answer = answer }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let n = try? c.decodeIfPresent(Int.self, forKey: .done) { isDone = n != 0 }
        else if let b = try? c.decodeIfPresent(Bool.self, forKey: .done) { isDone = b }
        else if let s = try? c.decodeIfPresent(String.self, forKey: .done) { isDone = s == "1" || s == "true" }
        let html = try? c.decodeIfPresent(String.self, forKey: .html)
        let ans = try? c.decodeIfPresent(String.self, forKey: .answer)
        answer = (html?.isEmpty == false) ? html : ans
    }
}

struct SummaryInfo: Codable {
    var ok: Bool?
    var hours: Int?
    var first: Bool?
}

// MARK: - Settings

struct SummaryPrefs: Codable {
    var ok: Bool?
    var sources: String?
    var period: String?
    var emailEnabled: Int?
}

struct LocationInfo: Codable {
    var ok: Bool?
    var located: Bool?
    var countryCode: String?
    var city: String?
    var showLocation: Int?
}

struct CreateResult: Codable {
    var ok: Bool?
    var id: Int?
    var slug: String?
    var projectId: Int?
    var error: String?
    var code: String?
}

struct UploadResult: Codable {
    var ok: Bool?
    var url: String?
    var isImage: Int?
    var filename: String?
    var error: String?
}

// MARK: - Notifications

struct Notif: Codable, Identifiable {
    let id: Int
    var kind: String?
    var route: String?
    var createdAt: Int?
    var preview: String?
    var actor: Person?

    /// Human label for the notification kind.
    var kindLabel: String {
        switch kind {
        case "mention": return "mentioned you"
        case "dm": return "sent you a message"
        case "comment_own": return "replied to your thread"
        case "comment_followed": return "commented on a thread you follow"
        case "moved": return "moved your post to its own thread"
        default: return "new activity"
        }
    }

    var icon: String {
        switch kind {
        case "mention": return "at"
        case "dm": return "envelope"
        case "comment_own", "comment_followed": return "bubble.left"
        case "moved": return "wrench.and.screwdriver"
        default: return "bell"
        }
    }
}

/// One row of the recent-activity feed (`activity_feed`) — the same unread/read
/// inbox the web's top-bar bell and "Recent activity" panel show, so read state is
/// shared across devices. Unread comment replies on one thread arrive ROLLED UP
/// (`more` = how many others; `ids` = every notif id the row stands for).
/// `newthread` / `boostsum` rows are synthesised server-side and carry no ids.
struct ActivityItem: Codable, Identifiable, Hashable {
    var kind: String?
    var subject: String?
    var route: String?
    var createdAt: Int?
    var preview: String?
    var read: Int?
    var more: Int?
    var ids: String?
    var actor: Person?

    var id: String { (ids?.isEmpty == false) ? ids! : "\(kind ?? "")|\(route ?? "")|\(createdAt ?? 0)" }
    var isRead: Bool { (read ?? 0) != 0 }
    var moreCount: Int { more ?? 0 }

    var icon: String {
        switch kind {
        case "mention": return "at"
        case "dm": return "envelope"
        case "chat": return "bubble.left.and.bubble.right"
        case "newthread": return "megaphone"
        case "boostsum": return "heart"
        case "moved": return "arrow.triangle.branch"
        default: return "arrowshape.turn.up.left"
        }
    }
    /// Badge colour per kind (matches the web's .act-badge-* palette).
    var badgeHex: String {
        switch kind {
        case "mention": return "#7c3aed"
        case "dm": return "#0ea5e9"
        case "chat": return "#16a34a"
        case "newthread": return "#ea8a0c"
        case "boostsum": return "#d9463e"
        case "moved": return "#8a8579"
        default: return "#1f6fd6"
        }
    }
}

struct ActivityFeedResult: Codable {
    var ok: Bool?
    var items: [ActivityItem] = []
    var unread: Int?
}

// The feed is read leniently: a row that isn't an object is skipped, a field the app can't
// read becomes nil, and numbers may arrive as strings or bools. (A strict decode used to fail
// the WHOLE feed on one odd row.) But `items` that isn't a list at all is an error, shown as
// one: read as an empty feed it would be a false "You're all caught up".
extension ActivityFeedResult {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try? c.decodeIfPresent(Bool.self, forKey: .ok)
        if c.contains(.items), try !c.decodeNil(forKey: .items) {
            items = try c.decode([Lenient<ActivityItem>].self, forKey: .items).compactMap(\.value)
        } else {
            items = []
        }
        unread = ActivityItem.looseInt(c, .unread)
    }
}

extension ActivityItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        subject = try? c.decodeIfPresent(String.self, forKey: .subject)
        route = try? c.decodeIfPresent(String.self, forKey: .route)
        createdAt = Self.looseInt(c, .createdAt)
        preview = try? c.decodeIfPresent(String.self, forKey: .preview)
        read = Self.looseInt(c, .read)
        more = Self.looseInt(c, .more)
        // a single id may come as a number
        ids = (try? c.decodeIfPresent(String.self, forKey: .ids)) ?? Self.looseInt(c, .ids).map(String.init)
        actor = try? c.decodeIfPresent(Person.self, forKey: .actor)
    }

    /// An int sent as a number, a numeric string or a bool; nil when absent or unreadable
    /// (a fraction is truncated; a number too big for Int is unreadable, not a crash).
    static func looseInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d.isFinite ? Int(exactly: d.rounded(.towardZero)) : nil }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s.trimmingCharacters(in: .whitespaces)) }
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b ? 1 : 0 }
        return nil
    }
}

struct ActivityUnreadResult: Codable {
    var ok: Bool?
    var unread: Int?
}

struct NotifPollResult: Codable {
    var ok: Bool?
    var items: [Notif] = []
}

struct NotifPrefs: Codable {
    var ok: Bool?
    var types: [String] = []
    var email: [String] = []
    var popup: [String] = []
}

/// Parses dcamp internal routes ("/message/123", "#/message/123?c=4",
/// "#/p/5") to a target.
enum DcampRoute {
    static func messageID(from route: String?) -> Int? {
        guard let route, let r = route.range(of: "message/") else { return nil }
        let digits = route[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    static func personID(from route: String?) -> Int? {
        guard let route, let r = route.range(of: "/p/") else { return nil }
        let digits = route[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    /// Split a clean message URL "/dcamp/<board>/<slug>[/<cid>]" (or
    /// "/support/dcamp/...") into (board slug, message slug). Used to resolve the
    /// server's summary anchors to a message id via the `resolve_msg` API.
    static func cleanMsgParts(from route: String?) -> (board: String, slug: String)? {
        guard let route else { return nil }
        // Drop a leading "/support" and the "/dcamp" prefix, keep the rest.
        var path = route
        if path.hasPrefix("/support") { path.removeFirst("/support".count) }
        guard path.hasPrefix("/dcamp/") else { return nil }
        let parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        // ["dcamp", <board>, <slug>, <cid?>]
        guard parts.count >= 3, parts[0] == "dcamp" else { return nil }
        return (parts[1], parts[2])
    }

    /// DM conversation id from "#/pings/123", "/dm/123", or the web's clean
    /// "/dcamp/dm/<viewer's id>/123", where the conversation is the SECOND number
    /// (dcamp.js route(): the convo is the trailing numeric segment).
    static func dmID(from route: String?) -> Int? {
        guard let route else { return nil }
        for prefix in ["dm/", "pings/", "ping/"] {
            if let r = route.range(of: prefix) {
                let rest = route[r.upperBound...]
                let digits = rest.prefix { $0.isNumber }
                guard let first = Int(digits) else { continue }
                let after = rest.dropFirst(digits.count)
                if after.hasPrefix("/"), let second = Int(after.dropFirst().prefix { $0.isNumber }) { return second }
                return first
            }
        }
        return nil
    }

    /// The message a DM route points at: "#/pings/12?m=345" (search results).
    static func dmMessageID(from route: String?) -> Int? {
        // Only a real `m` query item, like dcamp.js route() (not "from=", "bcm=", …).
        guard dmID(from: route) != nil, let route,
              let r = route.range(of: "[?&]m=[0-9]+", options: .regularExpression) else { return nil }
        return Int(route[r].drop { $0 != "=" }.dropFirst())
    }

    /// Where a DM route leads: the conversation, at one message if it names one.
    static func dmDest(from route: String?) -> Dest? {
        guard let id = dmID(from: route) else { return nil }
        if let m = dmMessageID(from: route) { return .dmAt(id, m) }
        return .dm(id)
    }

    /// A Chat Room route: "#/chat", "/chat?m=123" (summary citations, notifications,
    /// "Link to this") or the clean "/dcamp/chat".
    static func isChat(_ route: String?) -> Bool {
        guard let route else { return false }
        return route.range(of: "^[#/]*(support/)?(dcamp/)?#?/?chat(\\?|/|$)", options: .regularExpression) != nil
    }

    /// The chat line a Chat Room route points at ("?m=NN"), if any.
    static func chatLineID(from route: String?) -> Int? {
        guard isChat(route), let route, let r = route.range(of: "m=") else { return nil }
        return Int(route[r.upperBound...].prefix { $0.isNumber })
    }

    /// The topic a route opens: at its comment for "#/message/7?c=9" (a reply, a
    /// mention or a reaction in a comment), else at the top.
    static func topicDest(_ route: String?) -> Dest? {
        guard let id = messageID(from: route) else { return nil }
        if let cid = commentID(from: route), cid > 0 { return .comment(id, cid) }
        return .thread(id)
    }

    /// Comment anchor from "?c=NN" in a route.
    static func commentID(from route: String?) -> Int? {
        // the c= query parameter only ("?src=12" is not comment 12)
        guard let route, let r = route.range(of: "[?&]c=[0-9]+", options: .regularExpression) else { return nil }
        return Int(route[r].drop { !$0.isNumber })
    }
}

// MARK: - Chat

struct ChatLine: Codable, Identifiable {
    let id: Int
    var body: String?
    var lang: String?
    var bodyTr: String?
    var createdAt: Int?
    var streaming: Int?
    var author: Person?
    var boosts: Boosts?
    var html: String { body ?? "" }
}

struct ChatResponse: Codable {
    var ok: Bool?
    var room: String?
    var lastId: Int?
    var lines: [ChatLine] = []
}

// MARK: - Direct messages

struct DMConversation: Codable, Identifiable, Hashable {
    let id: Int
    var lastAt: Int?
    var last: String?
    var lastTr: String?            // the server's cached translation of `last` ("" when none)
    var lastId: Int?
    var unread: Int?
    var members: [Person] = []

    var title: String {
        members.isEmpty ? "Conversation" : members.map(\.name).joined(separator: ", ")
    }
    /// The last message as plain text, translated when the server has one (dcamp.js renderConv).
    var preview: String { PlainText.strip((lastTr?.isEmpty == false ? lastTr : last) ?? "") }
    var lead: Person? { members.first }
    var unreadCount: Int { unread ?? 0 }
}

struct DMMessage: Codable, Identifiable {
    let id: Int
    var body: String?
    var lang: String?
    var bodyTr: String?
    var createdAt: Int?
    var mine: Int?
    var streaming: Int?
    var sender: Person?
    /// When its sender (or an admin) last edited it; 0 / nil = never.
    var editedAt: Int?
    var isMine: Bool { (mine ?? 0) != 0 }
    var html: String { body ?? "" }
    var isEdited: Bool { (editedAt ?? 0) > 0 }
}

/// dm_changes: messages edited, and ids deleted, at or after a time (the thread's
/// `mark`). Lets an open conversation pick up edits/deletes in history it paged in.
struct DMChanges: Codable {
    struct Edit: Codable {
        let id: Int
        var body: String?
        var editedAt: Int?
        var lang: String?
        var bodyTr: String?
    }
    var ok: Bool?
    var mark: Int?
    var edited: [Edit] = []
    var deleted: [Int] = []
}

struct DMThread: Codable {
    var ok: Bool?
    var id: Int?
    var members: [Person] = []
    var messages: [DMMessage] = []
    var hasMore: Int?
    var maxId: Int?
    /// Time of the latest edit or delete in the conversation (0 = none yet).
    var mark: Int?
    /// A Basecamp-backed conversation (a ping): what you write is cross-posted.
    var bcSynced: LooseBool?
}

/// A server flag that may come as a Bool, a number or a string ("1"/"true").
struct LooseBool: Codable, Hashable {
    var on: Bool
    init(_ on: Bool) { self.on = on }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { on = b }
        else if let n = try? c.decode(Int.self) { on = n != 0 }
        else if let s = try? c.decode(String.self) { on = ["1", "true", "yes"].contains(s.lowercased()) }
        else { on = false }
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(on) }
}

/// A `ping_recipients` row. A Decent owner who isn't in dcamp yet comes with no
/// person id (the web tests `r.id` for truthiness and resolves them with `dm_resolve`);
/// a required id failed the whole list, so searching for such a name showed nothing.
struct Recipient: Decodable, Identifiable {
    var personId: Int?
    var name: String = ""
    var email: String?
    var avatarColor: String?
    var avatarImg: String?
    var initials: String?
    var id: String { personId.map { "p\($0)" } ?? "e\(email ?? name)" }
    /// A display-only Person so recipient rows can show the same Avatar as everywhere else.
    var person: Person { Person(id: personId ?? 0, name: name, avatarColor: avatarColor, avatarImg: avatarImg, initials: initials) }

    private enum CodingKeys: String, CodingKey { case id, name, email, avatarColor, avatarImg, initials }
    init(personId: Int?, name: String, email: String? = nil) { self.personId = personId; self.name = name; self.email = email }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = (try? c.decodeIfPresent(Int.self, forKey: .id)) ?? (try? c.decodeIfPresent(String.self, forKey: .id)).flatMap { Int($0 ?? "") }
        personId = (n ?? 0) > 0 ? n : nil
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        email = try? c.decodeIfPresent(String.self, forKey: .email)
        avatarColor = try? c.decodeIfPresent(String.self, forKey: .avatarColor)
        avatarImg = try? c.decodeIfPresent(String.self, forKey: .avatarImg)
        initials = try? c.decodeIfPresent(String.self, forKey: .initials)
    }
}

struct RecipientsResult: Decodable {
    var ok: Bool?
    var recipients: [Recipient] = []
}

// MARK: - Search

struct SearchHit: Codable {
    var type: String?
    var id: Int?
    var title: String?
    var snippet: String?
    var link: String?
    var createdAt: Int?
    var author: Person?
    var forum: String?
    var forumId: Int?
    var score: Double?
    var untranslated: Int?
    var uid: String { "\(type ?? "")-\(id ?? 0)" }
    var isUntranslated: Bool { (untranslated ?? 0) != 0 }
    /// Human label for the hit type.
    var typeLabel: String {
        switch type {
        case "message": return "Thread"
        case "comment": return "Comment"
        case "chat": return "Chat"
        case "ping", "pings", "dm": return "DM"   // the server sends "ping" (dcamp.js typeLabel)
        default: return "Result"
        }
    }
}

struct SearchForum: Codable, Identifiable, Hashable {
    let id: Int
    var name: String = ""
}

struct SearchResponse: Codable {
    var ok: Bool?
    var results: [SearchHit] = []
    var people: [Person] = []
    var forums: [SearchForum]? = []
    var experts: [Int]? = []
}

// MARK: - Person profile

/// One of a person's topics, comments or chat lines (`person_card`, `person_activity`).
/// `*_tr` is the server's cached translation into the viewer's language ("" when none).
struct CardMessage: Codable, Identifiable {
    let id: Int
    var subject: String?
    var subjectTr: String?
    var messageSubject: String?
    var messageSubjectTr: String?
    var messageId: Int?
    var body: String?
    var bodyTr: String?
    var createdAt: Int?
}

/// A person's card (dcamp.js showPersonCard). Everything but `person` is optional
/// and read leniently: the admin-only fields and flags must never lose the card.
struct PersonCard: Decodable {
    var person: Person
    var city: String?
    var countryCode: String?
    var muted = false
    var messages: [CardMessage] = []
    var comments: [CardMessage] = []
    var chat: [CardMessage] = []

    private enum CodingKeys: String, CodingKey {
        case person, city, countryCode, muted, messages, comments, chat
    }
    init(person: Person) { self.person = person }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        person = try c.decode(Person.self, forKey: .person)
        city = try? c.decodeIfPresent(String.self, forKey: .city)
        countryCode = try? c.decodeIfPresent(String.self, forKey: .countryCode)
        muted = (try? c.decodeIfPresent(FlexFlag.self, forKey: .muted))??.on ?? false
        messages = (try? c.decodeIfPresent([CardMessage].self, forKey: .messages)) ?? []
        comments = (try? c.decodeIfPresent([CardMessage].self, forKey: .comments)) ?? []
        chat = (try? c.decodeIfPresent([CardMessage].self, forKey: .chat)) ?? []
    }
}

/// `person_activity`: the same three lists, longer (the card's "See all activity").
struct PersonActivity: Decodable {
    var messages: [CardMessage] = []
    var comments: [CardMessage] = []
    var chat: [CardMessage] = []
    private enum CodingKeys: String, CodingKey { case messages, comments, chat }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = (try? c.decodeIfPresent([CardMessage].self, forKey: .messages)) ?? []
        comments = (try? c.decodeIfPresent([CardMessage].self, forKey: .comments)) ?? []
        chat = (try? c.decodeIfPresent([CardMessage].self, forKey: .chat)) ?? []
    }
}

/// `member_shots`: their most recent publicly shared espressos (dcamp.js fillMemberShots).
struct MemberShots: Decodable {
    var shots: [MemberShot] = []
    private enum CodingKeys: String, CodingKey { case shots }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shots = ((try? c.decodeIfPresent([Lenient<MemberShot>].self, forKey: .shots)) ?? []).compactMap(\.value)
    }
}
struct MemberShot: Decodable, Identifiable {
    var url: String?
    var profile: String?
    var roaster: String?
    var bean: String?
    var ts: Int?
    var preview: String?            // base64: 40 points × 4 channels of little-endian int16
    var id: String { (url ?? "") + "|\(ts ?? 0)" }
    /// "Roaster · Bean", or one name when they're the same (like the web).
    var beanText: String {
        let parts = [roaster, bean].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.count == 2 && parts[0] == parts[1] ? parts[0] : parts.joined(separator: " · ")
    }
}

/// `member_cocktails`: their most recently made cocktails on Decent Cocktails.
struct MemberCocktails: Decodable {
    var cocktails: [MemberCocktail] = []
    var moreUrl: String?
    private enum CodingKeys: String, CodingKey { case cocktails, moreUrl }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cocktails = ((try? c.decodeIfPresent([Lenient<MemberCocktail>].self, forKey: .cocktails)) ?? []).compactMap(\.value)
        moreUrl = try? c.decodeIfPresent(String.self, forKey: .moreUrl)
    }
}
struct MemberCocktail: Decodable, Identifiable {
    var url: String?
    var img: String?
    var name: String?
    var ts: Int?
    var id: String { (url ?? "") + "|\(ts ?? 0)" }
}

/// One list element that may not decode: it becomes nil instead of failing the list.
struct Lenient<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - New for you (`new_for_you`)

/// One `new_for_you` row: a topic with posts the viewer hasn't read, from the server's
/// shared read state (johnbuckman/dcamp-ios#11). `latest_at` is the newest unread post;
/// a row is marked read only up to it, so later replies stay unread.
struct NewForYouItem: Codable, Identifiable, Hashable {
    let mid: Int
    var subject: String?
    var slug: String?
    var projectId: Int?
    var forum: String?
    /// Unread posts: replies from others since the last visit, or 1 + replies for a
    /// topic never opened.
    var unread: Int?
    var isNewTopic: LooseBool?
    let latestAt: Int
    /// The first unread reply; nil for a topic never opened (start at the top).
    var firstUnreadCid: Int?
    var latestAuthor: Person?
    var preview: String?

    var id: Int { mid }
    var isNew: Bool { isNewTopic?.on ?? false }
    var unreadCount: Int { unread ?? 0 }
    /// Where tapping the row goes: the first unread reply, or the top of a new topic.
    var destination: Dest { firstUnreadCid.map { .comment(mid, $0) } ?? .thread(mid) }
}

/// One row of the New page: a topic (with any unread mentions of you in it), an unread
/// mention outside New's topics (the Chat Room, or a forum New doesn't cover), a DM
/// conversation with unread messages, or the bell's reaction roundup.
enum NewForYouEntry: Identifiable, Hashable {
    case topic(NewForYouItem, mentions: [ActivityItem])
    case mention(ActivityItem)
    case dm(DMConversation)
    /// The bell's reaction roundup (`boostsum`): new reactions on your posts. Opens the
    /// Reactions page; read with `activity_read boosts=1`.
    case reactions(ActivityItem)

    var id: String {
        switch self {
        case .topic(let t, _): "t\(t.mid)"
        case .mention(let m): "m\(m.id)"
        case .dm(let d): "d\(d.id)"
        case .reactions: "r"
        }
    }

    /// The newest unread post's time: the list's order.
    var time: Int {
        switch self {
        case .topic(let t, _): t.latestAt
        case .mention(let m): m.createdAt ?? 0
        case .dm(let d): d.lastAt ?? 0
        case .reactions(let r): r.createdAt ?? 0
        }
    }

    /// The bell notification ids this row clears.
    var mentionIDs: [String] {
        switch self {
        case .topic(_, let ms): ms.compactMap(\.ids).filter { !$0.isEmpty }
        case .mention(let m): [m.ids].compactMap { $0 }.filter { !$0.isEmpty }
        case .dm, .reactions: []
        }
    }
}

/// A `new_for_you` page. The totals cover the whole list, not just this page.
/// `snapshot` bounds a whole-list mark read; `next_cursor` ("<latest_at>,<mid>") is
/// null on the last page.
struct NewForYouPage: Codable {
    var items: [NewForYouItem] = []
    var totalTopics: Int?
    var totalUnread: Int?
    var snapshot: Int?
    var nextCursor: String?
}

extension NewForYouPage {
    /// A page with no `items` key is an empty page, not a decoding failure.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([NewForYouItem].self, forKey: .items) ?? []
        totalTopics = try c.decodeIfPresent(Int.self, forKey: .totalTopics)
        totalUnread = try c.decodeIfPresent(Int.self, forKey: .totalUnread)
        snapshot = try c.decodeIfPresent(Int.self, forKey: .snapshot)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}
