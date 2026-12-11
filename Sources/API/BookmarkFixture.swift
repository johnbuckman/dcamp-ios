#if DEBUG
import Foundation
import UIKit

/// Offline UI-test transport, opt-in only. No real server requests or bookmarks
/// are touched. This file and the dispatch hooks are excluded from Release.
enum BookmarkFixture {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DCAMP_BOOKMARKS_TEST"] != nil }
    static var mode: String { ProcessInfo.processInfo.environment["DCAMP_BOOKMARKS_TEST"] ?? "" }
    static var slowImages: Bool { ProcessInfo.processInfo.environment["DCAMP_SLOW_IMAGES"] != nil }
    /// `DCAMP_SLOW_IMAGES=all`: a photo in every reply of topic 101, each 0.3 s late (scroll load).
    static var photoEveryReply: Bool { ProcessInfo.processInfo.environment["DCAMP_SLOW_IMAGES"] == "all" }
    /// `DCAMP_FLAG_REFETCH`: a repeat full read of a topic (`c=` or `all=1` after the first)
    /// marks its replies " REFETCHED", so a UI test can see a refresh that re-reads it all.
    static var flagRefetch: Bool { ProcessInfo.processInfo.environment["DCAMP_FLAG_REFETCH"] != nil }
    /// `DCAMP_SUMMARY_FAIL=1`: the first home summary build (not a peek) fails.
    static var summaryFails: Bool { ProcessInfo.processInfo.environment["DCAMP_SUMMARY_FAIL"] != nil }
    static let author = Person(id: -5, name: "Test member", initials: "TM")
    /// A shot preview blob: pressure rising to 9 bar, flow to 2 ml/s, weight to 36 g.
    static var shotPreview: String {
        var d = Data()
        for (ch, top) in [(100.0, 9.0), (100.0, 2.0), (10.0, 36.0), (10.0, 93.0)] {
            for i in 0..<40 {
                let v = Int16(ch * top * Double(i) / 39)
                withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
            }
        }
        return d.base64EncodedString()
    }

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
    /// Full reads (`c=` / `all=1`) per topic, for `BookmarkFixture.flagRefetch`.
    private var fullReads: [Int: Int] = [:]
    /// DM people-picker tests: 21 is a 1:1 with another member, 22 a Derek DM.
    private var dmMembers: [Int: [Person]] = [
        21: [BookmarkFixture.author, Person(id: -6, name: "Other member", initials: "OM")],
        22: [BookmarkFixture.author, Person(id: -10, name: "Derek", initials: "D", isBot: 1)],
    ]
    /// The last dm_invite's `days` (the picker's "see N days" field).
    private(set) var lastInviteDays: String?
    private var chatPolls = 0
    /// `BookmarkFixture.summaryFails`: the first summary build has failed.
    private var summaryFailed = false
    /// Mute-thread tests: per-thread state, modelled on the server's single follow/mute row:
    /// Follow unmutes, Unfollow mutes, Mute unfollows, Unmute leaves Follow alone. Threads start
    /// followed and unmuted. Modes: `write-error` fails thread_mute; `mute-bad-reply` answers
    /// without `muted` and changes nothing; `mute-unclear-reply` applies the change but answers
    /// `muted:"yes"`; `mute-no-following` applies it and leaves `following` out of the reply.
    private var following: [Int: Bool] = [:]
    private var muted: [Int: Bool] = [:]
    /// `message` calls so far (thread-load-error and thread-gone-then-ok fail the first,
    /// thread-reload-error and thread-poll-auth-lost all but the first).
    private var messageCalls = 0
    /// activity_feed calls so far (the activity-flaky / activity-then-fail modes).
    private var feedCalls = 0
    /// DM edit/delete (dm_edit, dm_delete, dm_changes): bodies and times of edited
    /// messages, deleted ids with their times, and the conversation's mark.
    private var dmEdits: [Int: (body: String, at: Int)] = [:]
    private var dmDeleted: [Int: Int] = [:]
    private var dmMark = 0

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
        case "new_for_you", "new_for_you_read":
            return try await NewForYouFixtureServer.shared.data(action, params)
        // (One `where` for all four: on a multi-pattern case it would bind only the last.)
        case let a where ["mark_read", "activity_feed", "activity_read", "dm_conversations"].contains(a)
                         && NewForYouFixtureServer.isOn:
            // New merges mentions and DMs, so the bell and the DM list's unread counts
            // keep state in the New fixture. Only for New's tests (DCAMP_NEW_TEST): other
            // tests rely on the plain fixture leaving activity_feed unanswered.
            return try await NewForYouFixtureServer.shared.data(action, params)
        case "activity_read":
            if BookmarkFixture.mode == "activity-read-error" { throw failure() }
            return Data(#"{"ok":true}"#.utf8)
        case "dm_conversations":
            // A 1:1 whose last message has a translation, and a group of four.
            return Data(##"{"ok":true,"has_more":0,"conversations":[{"id":7,"last_at":1790006000,"last":"<p>Bonjour à tous</p>","last_tr":"Hello everyone","last_id":100,"unread":0,"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"}]},{"id":8,"last_at":1790005000,"last":"<p>Group plans</p>","last_tr":"","last_id":90,"unread":2,"members":[{"id":-6,"name":"Other member","initials":"OM","avatar_color":"#2563eb"},{"id":-7,"name":"Third person","initials":"TP","avatar_color":"#b45309"},{"id":-8,"name":"Fourth person","initials":"FP","avatar_color":"#0f9c7c"},{"id":-9,"name":"Fifth person","initials":"FI","avatar_color":"#7c3aed"}]}]}"##.utf8)
        case "message":
            messageCalls += 1
            if BookmarkFixture.mode == "thread-load-error", messageCalls == 1 { throw failure() }
            if BookmarkFixture.mode == "thread-gone-then-ok", messageCalls == 1 {
                throw DcampAPI.APIError(message: "Topic not found", code: "api")   // not worth retrying by itself
            }
            if BookmarkFixture.mode == "thread-reload-error", messageCalls > 1 { throw failure() }
            if BookmarkFixture.mode == "thread-auth-lost" || (BookmarkFixture.mode == "thread-poll-auth-lost" && messageCalls > 1) {
                throw DcampAPI.APIError(message: "Please log in to continue.", code: nil)
            }
            let mid = Int(params["id"] ?? "") ?? 100
            await NewForYouFixtureServer.shared.opened(mid)
            // Topic 102 is a long one (DCAMP_BOOKMARKS_SCREEN=big): 400 replies of a few
            // formatted paragraphs, a photo in every 8th, for checking scroll cost.
            let count = mid == 101 ? 60 : mid == 102 ? 400 : 40
            if params["c"] != nil || params["all"] == "1" { fullReads[mid, default: 0] += 1 }
            // " REFETCHED#<n>": the n-th full read of this topic (n > 1).
            let refetched = BookmarkFixture.flagRefetch && fullReads[mid, default: 0] > 1 ? " REFETCHED#\(fullReads[mid, default: 0])" : ""
            let offset = mid == 101 ? 1000 : mid == 102 ? 2000 : 0
            // DCAMP_SLOW_IMAGES: photos in the replies just above 101's first unread (1036)
            // that arrive late and grow from the placeholder, as they do on a real network.
            let photos = mid == 102 ? Set(stride(from: 2008, through: 2400, by: 8))
                : !BookmarkFixture.slowImages || mid != 101 ? []
                : BookmarkFixture.photoEveryReply ? Set(1001...1060) : Set(1026...1035)
            if !photos.isEmpty { FixtureImageProtocol.install() }
            let comments = (1...count).map {
                let id = offset + $0
                // Even ids are sized the way Trix stores an upload; odd ids carry no size,
                // like many Basecamp imports.
                let src = "https://\(FixtureImageProtocol.host)/photo-\(id).png"
                let photo = !photos.contains(id) ? ""
                    : id % 2 == 0 ? "<figure class=\"attachment attachment--preview\" data-trix-attachment=\"{&quot;contentType&quot;:&quot;image/png&quot;,&quot;height&quot;:900,&quot;width&quot;:1200}\"><img src=\"\(src)\" width=\"1200\" height=\"900\"></figure>"
                    : "<div><img src=\"\(src)\"></div>"
                // Reply 36 of topic 100 links back to reply 12 of the same topic, like a quote's
                // "wrote:" link (12 is in the collapsed middle unless the whole topic is shown).
                let text = mid == 100 && $0 == 36 ? "<p>Reply 36: as <a href=\"#/message/100?c=12\">reply twelve</a> said.</p>"
                    : mid != 102 ? "<p>Reply \(id): saved comment destination.\(refetched)</p>"
                    : "<div>Reply \(id): I tried the <strong>new profile</strong> with a finer grind and it ran much slower than before.<br><br>"
                    + "Settings were <em>18 g in, 36 g out</em>, about 32 seconds. See <a href=\"https://decentespresso.com/docs\">the docs</a> for the rest.<br><br>"
                    + "Anyone else seeing this on the latest firmware? It started after the update last week.</div>"
                    + "<ul><li>Grinder: flat burrs</li><li>Basket: 18 g</li></ul>"
                return Comment(id: id, messageId: mid, body: text + photo,
                               createdAt: 1_790_000_000 + $0, author: BookmarkFixture.author)
            }
            let collapsed = mid != 101 && mid != 102 && params["c"] == nil && params["all"] != "1"
            let state = ThreadBookmarks(m: items.contains { $0.messageId == mid && $0.commentId == 0 } ? 1 : 0,
                                        c: items.filter { $0.messageId == mid && $0.commentId > 0 }.map(\.commentId))
            var resp = MessageResponse(ok: true, lastVisit: mid == 101 ? 1_790_000_035 : nil, bookmarks: state,
                message: MessageDetail(id: mid, projectId: 1, subject: "Bookmark test thread", createdAt: 1_789_000_000,
                                       commentCount: count, body: "<p>A post for testing the bookmark menu.</p>", author: BookmarkFixture.author),
                comments: collapsed ? Array(comments.prefix(5)) + Array(comments.suffix(5)) : comments,
                // thread-total-mismatch: the short answer counts one reply more than the topic
                // has, so a whole-topic view always looks like it's missing one.
                collapsed: collapsed ? 1 : 0,
                total: collapsed && BookmarkFixture.mode == "thread-total-mismatch" ? count + 1 : count, head: 5, tail: 5)
            // Reactions on the post: two hearts, eleven thumbs (past the 8-copy cap) and a
            // text note two people left, so the reaction row's look can be checked offline.
            resp.message.boosts = Boosts(list: [Boost(content: "&#10084;&#65039;", count: 2), Boost(content: "&#128077;", count: 11),
                                                 Boost(content: "Great tip", count: 2)], mine: "&#128077;")
            resp.following = FlexFlag(following[mid] ?? true)
            resp.muted = FlexFlag(muted[mid] ?? false)
            return try encoder.encode(resp)
        case "thread_mute":
            if BookmarkFixture.mode == "write-error" { throw failure() }
            if BookmarkFixture.mode == "mute-bad-reply" { return Data(#"{"ok":true}"#.utf8) }   // no `muted`
            guard let mid = Int(params["id"] ?? ""), let m = params["mute"], ["0", "1"].contains(m) else { throw failure() }
            muted[mid] = m == "1"
            if m == "1" { following[mid] = false }
            if BookmarkFixture.mode == "mute-unclear-reply" { return Data(#"{"ok":true,"muted":"yes","following":0}"#.utf8) }
            if BookmarkFixture.mode == "mute-no-following" { return Data(#"{"ok":true,"muted":\#(m)}"#.utf8) }
            return try JSONSerialization.data(withJSONObject: ["ok": true, "muted": m == "1" ? 1 : 0,
                                                               "following": (following[mid] ?? true) ? 1 : 0])
        case "thread_follow":
            guard let mid = Int(params["id"] ?? ""), let fl = params["follow"], ["0", "1"].contains(fl) else { throw failure() }
            following[mid] = fl == "1"
            muted[mid] = fl == "0"
            return try JSONSerialization.data(withJSONObject: ["ok": true, "following": fl == "1" ? 1 : 0])
        case "home_summary_info":
            return Data(#"{"ok":true,"hours":30,"first":false}"#.utf8)   // last visit 30 h ago → 2 days
        case "home_summary" where BookmarkFixture.summaryFails && params["peek"] == "0" && !summaryFailed:
            summaryFailed = true                     // the first summary build fails, Try again works
            try await Task.sleep(for: .seconds(10))   // slowly, like an AI build: time to pick another window
            throw failure()
        case "home_summary":
            // A shared day summary already exists for the 2-day window only.
            guard params["days"] == "2" else { return Data(#"{"ok":true,"cached":false}"#.utf8) }
            let asOf = Int(Date().timeIntervalSince1970) - 3 * 3600
            return Data(#"{"ok":true,"cached":true,"days":2,"as_of":\#(asOf),"summary":"<p>Fixture summary of the last two days.</p>"}"#.utf8)
        case "dm_thread" where Int(params["id"] ?? "") ?? 0 >= 21:
            await NewForYouFixtureServer.shared.dmOpened(Int(params["id"] ?? "") ?? 0)
            let convo = Int(params["id"] ?? "") ?? 21
            let msg = DMMessage(id: 1, body: "<p>Hello there</p>", createdAt: 1_790_000_000, mine: 0,
                                sender: dmMembers[convo]?.last)
            return try encoder.encode(DMThread(ok: true, id: convo, members: dmMembers[convo] ?? [], messages: [msg], hasMore: 0, maxId: 1))
        case "ping_recipients":
            // Ann is in dcamp; Ben is a Decent owner who isn't yet (no id: dm_resolve).
            return Data(##"{"ok":true,"recipients":[{"id":9011,"name":"Ann Owner","email":"ann@example.com"},{"name":"Ben Owner","email":"ben@example.com"}]}"##.utf8)
        case "dm_resolve":
            return Data(##"{"ok":true,"id":9012}"##.utf8)
        case "dm_invite":
            let convo = Int(params["convo"] ?? "") ?? 0
            let names = [9011: "Ann Owner", 9012: "Ben Owner"]
            for id in (params["participants"] ?? "").split(separator: ",").compactMap({ Int($0) }) {
                dmMembers[convo, default: []].append(Person(id: id, name: names[id] ?? "Someone"))
            }
            lastInviteDays = params["days"]
            return Data(##"{"ok":true}"##.utf8)
        case "dm_remove":
            let convo = Int(params["convo"] ?? "") ?? 0, person = Int(params["person"] ?? "") ?? 0
            dmMembers[convo]?.removeAll { $0.id == person }
            return Data(##"{"ok":true}"##.utf8)
        case "person_card":
            // Another member with posts, comments and chat (7 in all: "See all" shows).
            let now = Int(Date().timeIntervalSince1970)
            return Data(##"{"ok":true,"person":{"id":-6,"name":"Other member","is_member":1,"machine":"DE1XL","is_decent":1,"about":"Espresso tinkerer."},"city":"Portland","country_code":"US","muted":0,"messages":[{"id":100,"subject":"Bookmark test thread","created_at":\##(now - 600)},{"id":101,"subject":"Older topic","created_at":\##(now - 90000)}],"comments":[{"id":12,"message_id":100,"message_subject":"Bookmark test thread","body":"<p>Try a coarser grind.</p>","created_at":\##(now - 1200)},{"id":13,"message_id":101,"message_subject":"Older topic","body":"<p>Agreed.</p>","created_at":\##(now - 95000)},{"id":14,"message_id":101,"message_subject":"Older topic","body":"<p>One more.</p>","created_at":\##(now - 96000)}],"chat":[{"id":55,"body":"<p>Morning all</p>","created_at":\##(now - 300)},{"id":56,"body":"<p>Coffee time</p>","created_at":\##(now - 200000)}]}"##.utf8)
        case "person_activity":
            let now = Int(Date().timeIntervalSince1970)
            return Data(##"{"ok":true,"messages":[{"id":100,"subject":"Bookmark test thread","created_at":\##(now - 600)}],"comments":[],"chat":[{"id":57,"body":"<p>Only on See all</p>","created_at":\##(now - 400000)}]}"##.utf8)
        case "member_shots":
            return Data(##"{"ok":true,"shots":[{"url":"https://example.com/shot/1","profile":"Blooming espresso","roaster":"Prodigal","bean":"Gesha","ts":\##(Int(Date().timeIntervalSince1970) - 7200),"preview":"\##(BookmarkFixture.shotPreview)"}]}"##.utf8)
        case "member_cocktails":
            return Data(##"{"ok":true,"cocktails":[{"url":"https://example.com/c/1","name":"Espresso martini","ts":\##(Int(Date().timeIntervalSince1970) - 86400)}],"more_url":"https://example.com/made"}"##.utf8)
        case "reactions_feed":
            // Two of your posts got reactions: one with a new one since the roundup.
            let now = Int(Date().timeIntervalSince1970)
            return Data(##"{"ok":true,"groups":[{"type":"message","subject":"Bookmark fixture post","snippet":"A post for testing the bookmark menu.","route":"#/message/100","count":2,"new":1,"last_at":\##(now - 3600),"reactors":[{"person":{"id":-6,"name":"Other member"},"content":"&#x1F44D;","new":1,"created_at":\##(now - 3600)},{"person":{"id":-7,"name":"Third member"},"content":"Great tip","new":0,"created_at":\##(now - 86400)}]},{"type":"comment","subject":"Grinder settings","route":"#/message/100?c=12","count":1,"new":0,"last_at":\##(now - 172800),"reactors":[{"person":{"id":-6,"name":"Other member"},"content":"fa:star","new":0}]}]}"##.utf8)
        case "activity_feed" where BookmarkFixture.mode.hasPrefix("activity"):
            // activity: one unread mention + read history; activity-caught-up: read history only.
            // activity-error: every load fails; activity-flaky: the first load fails, then as
            // activity; activity-then-fail: the first load is caught up, every later one fails;
            // activity-read-error: as activity, but activity_read fails; activity-auth-lost:
            // the load answers "Please log in…" (the login expired).
            // Some numbers come as strings, an id comes as a number, and one row isn't an
            // object, as a lenient decode must allow.
            // New's count asks for the feed too (limit 200, from home): these modes test the
            // bell, so New gets an empty feed and doesn't use up the bell's calls.
            if params["limit"] == String(NewForYouStore.feedLimit) { return Data(#"{"ok":true,"unread":0,"items":[]}"#.utf8) }
            feedCalls += 1
            let mode = BookmarkFixture.mode
            if mode == "activity-auth-lost" { throw DcampAPI.APIError(message: "Please log in to continue.", code: nil) }
            if mode == "activity-error" || (mode == "activity-flaky" && feedCalls == 1)
                || (mode == "activity-then-fail" && feedCalls > 1) { throw failure() }
            let now = Int(Date().timeIntervalSince1970)
            let unread = mode != "activity-caught-up" && mode != "activity-then-fail"
                ? ##"{"kind":"mention","subject":"Unread fixture mention","route":"#/message/100","created_at":\##(now - 600),"read":0,"ids":"901","actor":{"id":-6,"name":"Other member"}},"## : ""
            return Data(##"{"ok":true,"unread":"\##(unread.isEmpty ? 0 : 1)","items":[\##(unread){"kind":"comment_own","subject":"Read fixture reply","route":"#/message/100?c=12","created_at":"\##(now - 86400)","read":"1","more":"2","ids":902,"actor":{"id":-6,"name":"Other member"}},{"kind":"dm","subject":"Read fixture message","route":"#/pings/7","created_at":\##(now - 172800),"read":1,"ids":"903"},"not a row"]}"##.utf8)
        case "search" where params["q"] == "espresso":
            // Several authors in two forums plus a chat line (no forum): the author and
            // forum filters, as on the web.
            return Data(##"{"ok":true,"results":[{"type":"message","id":100,"title":"Espresso basics","snippet":"espresso one","link":"#/message/100","created_at":1790000300,"score":3,"forum":"General Forum","forum_id":1,"author":{"id":-6,"name":"Other member"}},{"type":"comment","id":12,"title":"Espresso basics","snippet":"espresso two","link":"#/message/100?c=12","created_at":1790000200,"score":2,"forum":"Problems","forum_id":2,"author":{"id":-7,"name":"Third member"}},{"type":"chat","id":9,"title":"Chat Room","snippet":"espresso three","link":"#/chat?line=9","created_at":1790000100,"score":1,"forum_id":0,"author":{"id":-7,"name":"Third member"}}],"people":[{"id":-6,"name":"Other member"},{"id":-7,"name":"Third member"}],"forums":[{"id":1,"name":"General Forum"},{"id":2,"name":"Problems"}],"experts":[]}"##.utf8)
        case "search":
            // One DM hit, in the server's real shape: type "ping", linked to its message.
            return Data(##"{"ok":true,"results":[{"type":"ping","id":5,"title":"Other member","snippet":"DM 5: conversation history.","link":"#/pings/7?m=5","created_at":1790000300,"score":1}],"people":[],"forums":[],"experts":[]}"##.utf8)
        case "dm_edit", "dm_delete":
            // Your own messages are the odd ids (see dm_thread); the server refuses others.
            guard let id = Int(params["id"] ?? ""), id % 2 == 1, dmDeleted[id] == nil else {
                return Data(#"{"ok":false,"error":"not allowed"}"#.utf8)
            }
            dmMark = max(dmMark + 1, Int(Date().timeIntervalSince1970))
            if action == "dm_edit" { dmEdits[id] = (params["body"] ?? "", dmMark) } else { dmDeleted[id] = dmMark }
            return Data(#"{"ok":true,"id":\#(id),"edited_at":\#(dmMark)}"#.utf8)
        case "dm_changes":
            let since = Int(params["since"] ?? "") ?? 0
            let ed = dmEdits.filter { $0.value.at >= since && dmDeleted[$0.key] == nil }
                .map { DMChanges.Edit(id: $0.key, body: $0.value.body, editedAt: $0.value.at) }
            return try encoder.encode(DMChanges(ok: true, mark: dmMark, edited: ed,
                                                deleted: dmDeleted.filter { $0.value >= since }.map(\.key)))
        case "dm_thread":
            await NewForYouFixtureServer.shared.dmOpened(Int(params["id"] ?? "") ?? 0)
            // A 100-message conversation, paged like the server: the newest `limit`,
            // or with bca/bid the `limit` before that message (DM history paging).
            // Your own (odd) messages can be edited and deleted (dm_edit, dm_delete).
            let all = (1...100).filter { dmDeleted[$0] == nil }.map { i in
                DMMessage(id: i, body: dmEdits[i]?.body ?? "<p>DM \(i): conversation history.</p>", createdAt: 1_790_000_000 + i * 60,
                          mine: i % 2, sender: i % 2 == 1 ? BookmarkFixture.author : Person(id: -6, name: "Other member", initials: "OM"),
                          editedAt: dmEdits[i]?.at)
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
                                               mark: dmMark, bcSynced: LooseBool(true)))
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
/// Serves the fixture's photos, a 1200×900 PNG per URL. photo-1026…1035 come
/// 1 s + 0.4 s × (id − 1026) after they're requested, like a real feed of uploads; topic
/// 102's photos and `DCAMP_SLOW_IMAGES=all` come after 0.3 s.
final class FixtureImageProtocol: URLProtocol {
    static let host = "fixture-images.invalid"
    nonisolated(unsafe) private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        URLProtocol.registerClass(FixtureImageProtocol.self)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        FileHandle.standardError.write(Data("FIXTURE-IMAGE requested \(url.lastPathComponent)\n".utf8))
        let n = Int(url.lastPathComponent.filter(\.isNumber)) ?? 1026
        let delay = BookmarkFixture.photoEveryReply || n >= 2000 ? 0.3 : 1.0 + Double(max(n - 1026, 0)) * 0.4
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let png = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData { ctx in
                UIColor(hue: CGFloat(n % 10) / 10, saturation: 0.35, brightness: 0.85, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: png)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
#endif
