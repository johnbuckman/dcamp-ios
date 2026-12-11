import Foundation

// Additional API actions for the full dcamp feature set (summaries, settings,
// reactions, edit/delete, message status, DM participants, people actions).
// These use the non-private `call`/`rawData` on the actor.
extension DcampAPI {

    // MARK: - Summaries

    func homeSummaryInfo() async -> SummaryInfo { (try? await call("home_summary_info")) ?? SummaryInfo() }

    // `peek:true` asks the server whether a shared day-summary is already cached
    // (a cheap indexed SELECT, no AI) — used to show the cached copy without paying
    // for a fresh generation. On a peek miss the server returns cached:false with no
    // summary; SummaryLoader then generates once.
    func homeSummary(days: Int, peek: Bool = false) async throws -> SummaryResult {
        try await call("home_summary", ["days": String(days), "peek": peek ? "1" : "0"])
    }
    func forumSummary(projectID: Int, days: Int, peek: Bool = false) async throws -> SummaryResult {
        try await call("forum_summary", ["project_id": String(projectID), "days": String(days), "peek": peek ? "1" : "0"])
    }
    func threadSummary(messageID: Int, days: Int, peek: Bool = false) async throws -> SummaryResult {
        try await call("thread_summary", ["id": String(messageID), "days": String(days), "peek": peek ? "1" : "0"])
    }
    func chatSummary(days: Int, room: String = "main", peek: Bool = false) async throws -> SummaryResult {
        try await call("chat_summary", ["days": String(days), "room": room, "peek": peek ? "1" : "0"])
    }
    /// Multi-source digest used by the Summaries-by-email page.
    func activitySummary(sources: String, period: String) async -> SummaryResult {
        (try? await call("activity_summary", ["sources": sources, "period": period])) ?? SummaryResult()
    }
    func summaryEmailSample(sources: String, period: String) async {
        _ = try? await rawData("summary_email_sample", ["sources": sources, "period": period])
    }

    // MARK: - Saved forum filters (Country / involvement)

    func filtersList() async -> [SavedFilter] {
        struct R: Codable { var filters: [SavedFilter]? }
        let r: R? = try? await call("filters_list")
        return r?.filters ?? []
    }
    func filterSave(name: String, spec: String) async {
        _ = try? await rawData("filter_save", ["name": name, "spec": spec])
    }
    func filterDelete(id: Int) async {
        _ = try? await rawData("filter_delete", ["id": String(id)])
    }

    // MARK: - AI pipeline (pre-post checks + Ask-Derek)

    func subjectCheck(subject: String, body: String) async -> SubjectCheck {
        (try? await call("subject_check", ["subject": subject, "body": body])) ?? SubjectCheck(verdict: "good")
    }
    func preAnswer(subject: String, body: String) async -> PreAnswer {
        (try? await call("pre_answer", ["subject": subject, "body": body])) ?? PreAnswer()
    }
    // Same params as the web (dcamp.js maybeOffTopic): `comment_id`, and the suggested subject on move.
    func offtopicSuggest(commentID: Int) async -> OfftopicSuggest {
        (try? await call("offtopic_suggest", ["comment_id": String(commentID)])) ?? OfftopicSuggest()
    }
    func offtopicMove(commentID: Int, subject: String) async throws -> OfftopicMoveResult {
        try await call("offtopic_move", ["comment_id": String(commentID), "subject": subject])
    }
    func derekSearchStart(_ query: String) async throws -> DerekStart {
        try await call("derek_search_start", ["q": query])
    }
    func derekSearchPoll(token: String) async throws -> DerekPoll {
        try await call("derek_search_poll", ["token": token])
    }

    // MARK: - Streaming helpers

    /// Re-fetch a single comment (used to grow a streaming @derek/@deepseek reply).
    func commentOne(id: Int) async -> Comment? {
        struct R: Codable { var comment: Comment? }
        let r: R? = try? await call("comment_one", ["id": String(id)])
        return r?.comment
    }

    // MARK: - Account

    func emailChange(_ email: String) async -> Envelope {
        let r: Envelope? = try? await call("email_change", ["email": email])
        return r ?? Envelope()
    }
    func bcUnlink() async { _ = try? await rawData("bc_unlink", [:]) }

    /// Chatroom activity for the home card: total messages + messages in the last 24h.
    func chatInfo(room: String = "main") async -> (total: Int, last24: Int) {
        struct R: Codable { var total: Int?; var last24: Int? }
        let r: R? = try? await call("chat_info", ["room": room])
        return (r?.total ?? 0, r?.last24 ?? 0)
    }

    /// Register + translate a batch of UI-chrome strings into `lang` (on-demand via the
    /// server, then cached). Returns {english: translation}. English/empty → no-op.
    func uiStrings(_ strings: [String], lang: String) async -> [String: String] {
        struct R: Codable { var map: [String: String]? }
        guard lang != "en", !lang.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: strings),
              let json = String(data: data, encoding: .utf8) else { return [:] }
        let r: R? = try? await call("ui_strings", ["lang": lang, "strings": json])
        return r?.map ?? [:]
    }

    /// Resolve a clean summary/message URL (`/dcamp/<board>/<slug>`) to a message id.
    /// `board` may be the board slug or numeric id; `slug` is the message slug.
    func resolveMsg(board: String, slug: String) async -> Int? {
        struct R: Codable { var id: Int? }
        let r: R? = try? await call("resolve_msg", ["project_id": board, "slug": slug])
        return r?.id
    }

    /// Fetch a pasted URL's page title (the browser can't read a cross-origin <title>).
    func urlTitle(_ url: String) async -> String {
        struct R: Codable { var title: String? }
        let r: R? = try? await call("url_title", ["url": url])
        return r?.title ?? ""
    }

    // MARK: - Settings / account

    func summaryPrefsGet() async -> SummaryPrefs { (try? await call("summary_prefs_get")) ?? SummaryPrefs() }
    func summaryPrefsSave(sources: String, period: String, emailEnabled: Bool) async {
        _ = try? await rawData("summary_prefs_save", ["sources": sources, "period": period, "email_enabled": emailEnabled ? "1" : "0"])
    }
    func locationGet() async -> LocationInfo { (try? await call("location_get")) ?? LocationInfo() }
    func locationSave(country: String, city: String) async {
        _ = try? await rawData("location_save", ["country": country, "city": city])
    }
    /// avatarImg must be the member's CURRENT avatar URL — the server treats
    /// avatar_img as an overwrite (the web sends ME.avatar_img), so passing "" here
    /// blanked the avatar on every profile save.
    func settingsSave(name: String, about: String, avatarImg: String, showLocation: Bool) async {
        _ = try? await rawData("settings_save", ["name": name, "avatar_img": avatarImg, "about": about, "show_location": showLocation ? "1" : "0"])
    }
    func accountClose() async { _ = try? await rawData("account_close", [:]) }
    func uiPrefsSave(name: String, value: String) async {
        _ = try? await rawData("ui_prefs_save", ["name": name, "value": value])
    }

    // MARK: - Muted people

    func personMutes() async -> [Person] {
        struct R: Codable { var people: [Person]?; var mutes: [Person]? }
        let r: R? = try? await call("person_mutes")
        return r?.people ?? r?.mutes ?? []
    }
    func personActivity(id: Int) async throws -> PersonActivity { try await call("person_activity", ["id": String(id)]) }
    func memberShots(id: Int) async throws -> MemberShots { try await call("member_shots", ["id": String(id)]) }
    func memberCocktails(id: Int) async throws -> MemberCocktails { try await call("member_cocktails", ["id": String(id)]) }
    func personMute(id: Int) async throws { _ = try await rawData("person_mute", ["id": String(id)]) }
    func personUnmute(id: Int) async throws { _ = try await rawData("person_unmute", ["id": String(id)]) }
    func reportPerson(id: Int, reason: String, url: String) async throws {
        _ = try await rawData("report_person", ["id": String(id), "reason": reason, "url": url])
    }

    // MARK: - Reactions

    func boostToggle(type: String, id: Int, content: String) async {
        // The server dispatch reads parent_type / parent_id (dcamp_app.tcl boost_toggle);
        // sending type/id silently failed the guard ("bad type") so NO reaction ever landed.
        _ = try? await rawData("boost_toggle", ["parent_type": type, "parent_id": String(id), "content": content])
    }

    // MARK: - Edit / delete / status

    func messageUpdate(id: Int, categoryID: Int, subject: String, bodyHTML: String) async throws {
        _ = try await rawData("message_update", ["id": String(id), "category_id": String(categoryID), "subject": subject, "body": bodyHTML])
    }
    /// Problems status: unsolved / solved / notaproblem (shown as Closed).
    func messageSetStatus(id: Int, status: String) async throws -> StatusResult {
        try await call("message_set_status", ["id": String(id), "status": status])
    }
    /// Follow / unfollow a topic (notifications for its new comments). Returns the new state.
    func threadFollow(id: Int, follow: Bool) async throws -> Bool {
        struct R: Codable { var following: FlexFlag? }
        let r: R = try await call("thread_follow", ["id": String(id), "follow": follow ? "1" : "0"])
        // Don't assume it did what was asked: report a reply we can't read as a failure.
        guard let f = r.following else { throw APIError(message: Self.unreadableReply, code: "decode") }
        return f.on
    }
    func messageStatus(id: Int, status: String) async throws {   // status=deleted to soft-delete
        _ = try await rawData("message_status", ["id": String(id), "status": status])
    }
    func messagePin(id: Int, pinned: Bool) async throws {
        _ = try await rawData("message_pin", ["id": String(id), "pinned": pinned ? "1" : "0"])
    }
    func commentUpdate(id: Int, bodyHTML: String) async throws {
        _ = try await rawData("comment_update", ["id": String(id), "body": bodyHTML])
    }
    func commentDelete(id: Int) async throws { _ = try await rawData("comment_delete", ["id": String(id)]) }
    func chatUpdate(id: Int, bodyHTML: String) async throws {
        _ = try await rawData("chat_update", ["id": String(id), "body": bodyHTML])
    }
    func chatDelete(id: Int) async throws { _ = try await rawData("chat_delete", ["id": String(id)]) }

    // MARK: - DM participants

    func dmArchive(convoID: Int) async throws { _ = try await rawData("dm_archive", ["convo": String(convoID)]) }
    /// Edit / delete one of your own DMs (admins: anyone's). The server refuses bot
    /// replies and a reply still being written.
    func dmEdit(id: Int, bodyHTML: String) async throws {
        _ = try await rawData("dm_edit", ["id": String(id), "body": bodyHTML])
    }
    func dmDelete(id: Int) async throws { _ = try await rawData("dm_delete", ["id": String(id)]) }
    func dmChanges(convoID: Int, since: Int) async throws -> DMChanges {
        try await call("dm_changes", ["id": String(convoID), "since": String(since)])
    }
    func dmRemove(convoID: Int, personID: Int) async throws {
        _ = try await rawData("dm_remove", ["convo": String(convoID), "person": String(personID)])
    }
    /// A Decent owner who isn't in dcamp yet (a recipient with no id): find or create
    /// their dcamp person, as the web does before adding them (dcamp.js `dm_resolve`).
    func dmResolve(email: String, name: String) async throws -> Int {
        struct R: Decodable { var id: Int? }
        let r: R = try await call("dm_resolve", ["email": email, "name": name])
        guard let id = r.id, id > 0 else { throw APIError(message: "Couldn’t add \(name.isEmpty ? email : name).", code: nil) }
        return id
    }
    /// A recipient's person id, resolving an owner not yet in dcamp.
    func personID(for r: Recipient) async throws -> Int {
        if let id = r.personId { return id }
        return try await dmResolve(email: r.email ?? "", name: r.name)
    }
    func dmInvite(convoID: Int, participantIDs: [Int], days: Int) async throws {
        _ = try await rawData("dm_invite", ["convo": String(convoID),
                                             "participants": participantIDs.map(String.init).joined(separator: ","),
                                             "days": String(days)])
    }
    func dmDirect(personID: Int) async throws -> Int {
        struct R: Codable { var id: Int?; var convo: Int?; var error: String? }
        let r: R = try await call("dm_direct", ["person": String(personID)])
        guard let id = r.id ?? r.convo else { throw APIError(message: r.error ?? "Couldn’t open conversation", code: nil) }
        return id
    }

    // MARK: - People

    // MARK: - Forum discovery

    func projectsDiscover(kind: String) async -> [Board] {
        struct R: Codable { var projects: [Board] = [] }
        let r: R? = try? await call("projects_discover", ["kind": kind])
        return r?.projects ?? []
    }
    func projectJoin(id: Int) async { _ = try? await rawData("project_join", ["id": String(id)]) }
    func projectLeave(id: Int) async { _ = try? await rawData("project_leave", ["id": String(id)]) }


    // MARK: - Mute a thread (the thread's ⋯ menu)

    /// The message for a reply that doesn't confirm what was asked (ThreadDetailView translates it).
    static let unreadableReply = "Couldn’t read the reply from the server."

    /// Mute / unmute a thread: no notifications, left out of your summaries. Returns the
    /// confirmed muted state (always `mute`) and the Follow state if the server reports it
    /// (muting unfollows). Throws the server's error, or a `decode` APIError when the reply
    /// doesn't confirm the requested state (see `muteReply`).
    func threadMute(messageID: Int, mute: Bool) async throws -> (muted: Bool, following: Bool?) {
        let data = try await rawData("thread_mute", ["id": String(messageID), "mute": mute ? "1" : "0"])
        return try Self.muteReply(data, requested: mute)
    }

    /// Read a `thread_mute` reply. Don't assume it did what was asked: `muted` must be there,
    /// be a plain flag (true/false, 0/1, "0"/"1", "true"/"false") and say the requested state.
    /// Anything else is a failure for an unmute too: a lenient read takes "yes" as off.
    static func muteReply(_ data: Data, requested mute: Bool) throws -> (muted: Bool, following: Bool?) {
        struct Flag: Decodable {
            let on: Bool
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let b = try? c.decode(Bool.self) { on = b; return }
                if let i = try? c.decode(Int.self), i == 0 || i == 1 { on = i == 1; return }
                switch try? c.decode(String.self) {
                case "1", "true": on = true
                case "0", "false": on = false
                default: throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a 0/1 flag")
                }
            }
        }
        struct R: Decodable {
            var muted: Flag?, following: FlexFlag?
            enum K: String, CodingKey { case muted, following }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                muted = try? c.decodeIfPresent(Flag.self, forKey: .muted)
                following = try? c.decodeIfPresent(FlexFlag.self, forKey: .following)
            }
        }
        guard let r = try? JSONDecoder().decode(R.self, from: data), let m = r.muted, m.on == mute else {
            throw APIError(message: unreadableReply, code: "decode")
        }
        return (m.on, r.following?.on)
    }

    // MARK: - Mark all read (home card unread-count menu)
    //
    // No dedicated server action: these reuse what already clears each pip.
    // A forum's pip counts threads newer than your last visit, which page 1 of its
    // thread list records; the Chat Room's is cleared by its first (non-poll) load.

    func markForumRead(projectID: Int) async {
        _ = try? await rawData("messages", ["project_id": String(projectID), "offset": "0", "limit": "1"])
    }

    func markChatRead() async {
        _ = try? await chatLines()
    }

    /// Server `mark_read` (scope all | forums | chat | dm): one call that clears those
    /// unread counts. False on a server that predates it (callers then fall back).
    func markRead(scope: String) async -> Bool {
        (try? await rawData("mark_read", ["scope": scope])) != nil
    }

    /// Everything: every forum, the Chat Room, every DM and the bell.
    func markEverythingRead(forumIDs: [Int]) async {
        if await markRead(scope: "all") { return }
        for id in forumIDs { await markForumRead(projectID: id) }
        await markChatRead()
        await markAllDMsRead()
    }

    /// Clears every DM conversation's unread count. Older servers lack `mark_read`, so
    /// then open each unread conversation (a 1-row read), which moves its read marker.
    func markAllDMsRead() async {
        if await markRead(scope: "dm") { return }
        var offset = 0
        for _ in 0..<10 {                       // at most 300 conversations
            guard let page = try? await dmConversations(offset: offset, limit: 30) else { return }
            for c in page.conversations where c.unreadCount > 0 {
                _ = try? await dmThread(convoID: c.id, limit: 1)
            }
            guard page.hasMore else { return }
            offset += page.conversations.count
        }
    }

    // MARK: - New for you

    /// Mark these bell notifications read (`activity_read`), throwing on failure. Never
    /// called with no ids: an empty `ids` marks the WHOLE bell read.
    func activityReadIDs(_ ids: [String]) async throws {
        let csv = ids.filter { !$0.isEmpty }.joined(separator: ",")
        guard !csv.isEmpty else { return }
        _ = try await rawData("activity_read", ["ids": csv])
    }

    /// Clear the bell's reaction roundup (`activity_read boosts=1`, as the web's bell and
    /// Reactions page do), throwing on failure. `boosts` keeps it to the roundup.
    func activityReadReactions() async throws {
        _ = try await rawData("activity_read", ["ids": "", "boosts": "1"])
    }

    /// Mark one DM conversation read without showing it: a one-message read moves its
    /// read marker, as `markAllDMsRead` does on servers without `mark_read`.
    func dmMarkRead(convoID: Int) async throws {
        _ = try await dmThread(convoID: convoID, limit: 1)
    }

    /// Topics with unread posts, newest unread first. Read-only on the server: it never
    /// records a visit or marks anything read.
    func newForYou(limit: Int = 50, before: String? = nil) async throws -> NewForYouPage {
        var p = ["limit": String(limit)]
        if let before { p["before"] = before }
        return try await call("new_for_you", p)
    }

    /// Mark these rows read, each only up to the `latest_at` it showed.
    func newForYouRead(_ items: [NewForYouItem]) async throws {
        guard !items.isEmpty else { return }
        _ = try await rawData("new_for_you_read", Self.newForYouReadParams(items))
    }

    /// Mark the whole list read up to a page's `snapshot`; later posts stay unread.
    func newForYouReadAll(through snapshot: Int) async throws {
        _ = try await rawData("new_for_you_read", Self.newForYouReadAllParams(through: snapshot))
    }

    static func newForYouReadParams(_ items: [NewForYouItem]) -> [String: String] {
        ["items": items.map { "\($0.mid):\($0.latestAt)" }.joined(separator: ",")]
    }

    static func newForYouReadAllParams(through snapshot: Int) -> [String: String] {
        ["all": "1", "through": String(snapshot)]
    }
}
