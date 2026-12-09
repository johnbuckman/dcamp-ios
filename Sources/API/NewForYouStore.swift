import Foundation

/// State behind the home "New" pill and the New page: topics with unread posts
/// (`new_for_you`), unread mentions of you (the bell's `activity_feed`) and DM
/// conversations with unread messages (`dm_conversations`), merged newest first. It
/// keeps the paging cursor, the topic list's snapshot, the count, rows opened from the
/// page, and row marks held for undo.
///
/// The server's topic read positions only move forward, so a row marked read is HELD
/// here (hidden, undoable) and sent in one batch when the page goes away (back to home,
/// or into a topic), before a refresh or Mark all read, or when the app goes to the
/// background. A held mark that never reaches the server just leaves that row unread.
@MainActor
@Observable
final class NewForYouStore {
    static let pageSize = 30
    /// The bell window searched for unread mentions (the server's cap).
    static let feedLimit = 200
    /// DM conversations searched for unread messages, most recent first.
    static let dmLimit = 50

    /// Loaded topic rows in the server's order (newest unread first), held ones included.
    private(set) var rows: [NewForYouItem] = []
    /// Unread mentions of you, from the bell.
    private(set) var mentions: [ActivityItem] = []
    /// DM conversations with unread messages.
    private(set) var dms: [DMConversation] = []
    /// The bell's unread reaction roundup, if any.
    private(set) var reactions: ActivityItem?
    private(set) var cursor: String?
    /// The first page's snapshot: Mark all read goes only this far. Later pages hold
    /// older rows, so it covers them too, and a reply posted after it stays unread.
    private(set) var snapshot: Int?
    /// `total_topics` from the server's latest answer.
    private(set) var serverTotal: Int?
    private(set) var loading = false
    private(set) var loadingMore = false
    private(set) var loaded = false
    /// Why the list couldn't load or refresh (shown with Retry, never as "caught up").
    private(set) var loadError: String?
    /// A mark that failed to reach the server; MainView shows it once and clears it.
    var actionError: String?
    /// Rows marked read on the page and not yet sent, oldest first.
    private(set) var held: [NewForYouEntry] = []
    /// Marks being sent right now (row ids): still hidden and counted out until the answer.
    private(set) var inFlight: Set<String> = []
    /// Bumped by each first-page load and Mark all read; an older answer is dropped.
    private var generation = 0
    /// Rows opened from the page (row id → the time the row showed). Opening one reads
    /// it, so it stays out of the list on the way back even if the server hasn't caught
    /// up yet, until something newer lands on it.
    private(set) var opened: [String: Int] = [:]
    /// Topics New listed at the last count, so the pill can tell which mentions are in
    /// a listed topic (and so not counted twice) before the page has loaded them.
    private var countedTopicMids: Set<Int> = []

    /// Each mark is its own undo group ("Undo Mark Read"); the page's first-responder
    /// view hands this to shake-to-undo and the Mac's Edit ▸ Undo.
    let undoManager: UndoManager = {
        let u = UndoManager()
        u.groupsByEvent = false
        return u
    }()

    private let api: DcampAPI

    init(api: DcampAPI = .shared) { self.api = api }

    // MARK: - What shows

    /// Every row in order, before hiding: topics in the server's order, with each
    /// mention in a loaded topic folded into it, and other mentions and DMs merged in
    /// by time. While a topic page is still unloaded, mentions and DMs older than the
    /// last loaded topic wait for Load more, so the order stays true. (A mention's
    /// topic, if New lists it, is never older than the mention, so it is loaded too.)
    var entries: [NewForYouEntry] {
        let loadedMids = Set(rows.map(\.mid))
        var folded: [Int: [ActivityItem]] = [:]
        var loose: [ActivityItem] = []
        for m in mentions {
            if let mid = DcampRoute.messageID(from: m.route), loadedMids.contains(mid) {
                folded[mid, default: []].append(m)
            } else {
                loose.append(m)
            }
        }
        let floor = canLoadMore ? (rows.last?.latestAt ?? .max) : .min
        let extras = (loose.map(NewForYouEntry.mention) + dms.map(NewForYouEntry.dm)
                      + [reactions].compactMap { $0 }.map(NewForYouEntry.reactions))
            .filter { $0.time >= floor }
            .sorted { $0.time > $1.time }
        var out: [NewForYouEntry] = []
        var i = 0
        for t in rows {
            while i < extras.count, extras[i].time > t.latestAt { out.append(extras[i]); i += 1 }
            out.append(.topic(t, mentions: folded[t.mid] ?? []))
        }
        out += extras[i...]
        return out
    }

    /// Rows to show: all but held, in-flight and just-opened ones.
    var visibleEntries: [NewForYouEntry] { entries.filter { !isHidden($0) } }

    /// The docked panel's opened row. It stays where it was, highlighted, until another
    /// row is opened from the panel (so what's on the right keeps its context), even
    /// after a refresh no longer lists it.
    private(set) var keptEntry: NewForYouEntry?
    private var keptIndex = 0

    /// Rows for the docked panel: the visible ones, with the opened row kept in place.
    var sidebarEntries: [NewForYouEntry] {
        var v = visibleEntries
        if let k = keptEntry, !v.contains(where: { $0.id == k.id }) { v.insert(k, at: min(keptIndex, v.count)) }
        return v
    }

    /// Keep `e` in the docked panel (call before opening it there); the row kept before goes.
    func keep(_ e: NewForYouEntry) {
        // its place among the rows that stay (the row kept before is about to go)
        keptIndex = visibleEntries.firstIndex { $0.id == e.id } ?? 0
        keptEntry = e
    }

    func clearKept() { keptEntry = nil }

    /// The topic rows that show.
    var visibleRows: [NewForYouItem] {
        rows.filter { !isHidden(.topic($0, mentions: [])) }
    }

    /// The pill's number: topics with unread posts, plus mentions outside them, plus
    /// DM conversations with unread messages, plus one for new reactions, less the ones
    /// marked or opened here.
    var count: Int {
        let listed = countedTopicMids.union(rows.map(\.mid))
        let topics = max((serverTotal ?? 0) - rows.filter { isHidden(.topic($0, mentions: [])) }.count, 0)
        let looseMentions = mentions.filter { m in
            !(DcampRoute.messageID(from: m.route).map(listed.contains) ?? false) && !isHidden(.mention(m))
        }.count
        let reacted = reactions.map { isHidden(.reactions($0)) ? 0 : 1 } ?? 0
        return topics + looseMentions + dms.filter { !isHidden(.dm($0)) }.count + reacted
    }

    var canLoadMore: Bool { cursor != nil }
    /// Nothing left to show: loaded, no rows, no further page, no error.
    var isCaughtUp: Bool { loaded && loadError == nil && visibleEntries.isEmpty && !canLoadMore }

    private func isHidden(_ e: NewForYouEntry) -> Bool {
        held.contains { $0.id == e.id } || inFlight.contains(e.id) || (opened[e.id].map { e.time <= $0 } ?? false)
    }

    // MARK: - Loading

    /// Mentions and DMs, fetched together. A part that fails is left as it was, and
    /// its error is returned.
    private func loadExtras() async -> String? {
        let api = api
        async let feed: Result<ActivityFeedResult, Error> = {
            do { return .success(try await api.activityFeed(limit: Self.feedLimit)) } catch { return .failure(error) }
        }()
        async let convos: Result<DcampAPI.DMConversationsPage, Error> = {
            do { return .success(try await api.dmConversations(offset: 0, limit: Self.dmLimit)) } catch { return .failure(error) }
        }()
        var failure: String?
        switch await feed {
        case .success(let f):
            mentions = f.items.filter { $0.kind == "mention" && !$0.isRead }
            reactions = f.items.first { $0.kind == "boostsum" && !$0.isRead }
        case .failure(let e): failure = e.localizedDescription
        }
        switch await convos {
        case .success(let c): dms = c.conversations.filter { $0.unreadCount > 0 }
        case .failure(let e): failure = failure ?? e.localizedDescription
        }
        return failure
    }

    /// The pill's count. Topics come from a one-row page, or from up to 200 rows when
    /// there are mentions to match against them. A failure keeps the last count.
    /// Rows hidden here (opened, say) that the server no longer lists are dropped, so
    /// the server's lower total isn't reduced for them a second time.
    func refreshCount() async {
        _ = await loadExtras()
        let hiddenRows = rows.filter { isHidden(.topic($0, mentions: [])) }
        // Enough rows to see past the loaded ones (with room for newer topics above them).
        let limit = min(200, max(mentions.isEmpty ? 1 : 200, hiddenRows.isEmpty ? 1 : rows.count + 20))
        guard let page = try? await api.newForYou(limit: limit) else { return }
        serverTotal = page.totalTopics ?? 0
        if !mentions.isEmpty { countedTopicMids = Set(page.items.map(\.mid)) }
        if !hiddenRows.isEmpty, limit > 1 {
            let listed = Set(page.items.map(\.mid))
            let gone = Set(hiddenRows.map(\.mid)).subtracting(listed)
            rows.removeAll { gone.contains($0.mid) }
        }
    }

    /// First page (open, pull to refresh, Retry). Held marks go out first, so the
    /// server's answer already leaves them out.
    func load() async {
        await flush()
        generation += 1
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        async let extrasFailure = loadExtras()
        do {
            let page = try await api.newForYou(limit: Self.pageSize)
            let extras = await extrasFailure
            guard gen == generation else { return }     // a newer load or Mark all read won
            opened = [:]
            rows = page.items
            cursor = page.nextCursor
            snapshot = page.snapshot
            serverTotal = page.totalTopics ?? page.items.count
            loadError = extras
            loaded = true
        } catch {
            _ = await extrasFailure
            // Leaving the page (into a row tapped early) cancels this: not an error.
            if gen == generation, !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    /// A row is being opened from the page. Opening a topic or DM reads it on the
    /// server; a mention is cleared in the bell here, as the web's bell does on a click.
    func noteOpened(_ e: NewForYouEntry) {
        opened[e.id] = max(opened[e.id] ?? 0, e.time)
        let ids = e.mentionIDs
        guard !ids.isEmpty else { return }
        mentions.removeAll { ids.contains($0.ids ?? "") }
        let api = api
        Task { try? await api.activityReadIDs(ids) }   // like the web bell: best effort
    }

    /// Back on the page from a topic: re-read as many rows as are loaded (up to the
    /// server's 200), so the list is current without losing the reader's place.
    func refreshInPlace() async {
        guard loaded, !loading, !loadingMore else { return }
        await flush()
        let gen = generation
        async let extrasFailure = loadExtras()
        do {
            let page = try await api.newForYou(limit: min(max(Self.pageSize, rows.count), 200))
            let extras = await extrasFailure
            guard gen == generation else { return }
            rows = page.items
            cursor = page.nextCursor
            snapshot = page.snapshot
            serverTotal = page.totalTopics ?? page.items.count
            loadError = extras
        } catch {
            _ = await extrasFailure
            if gen == generation, !Task.isCancelled { loadError = error.localizedDescription }   // keeps the rows, offers Retry
        }
    }

    /// The next page of topics, after the last row loaded. A row already shown is never
    /// repeated.
    func loadMore() async {
        guard let cursor, !loadingMore, !loading else { return }
        let gen = generation
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await api.newForYou(limit: Self.pageSize, before: cursor)
            guard gen == generation else { return }     // the list was reloaded or cleared meanwhile
            let have = Set(rows.map(\.mid))
            rows += page.items.filter { !have.contains($0.mid) }
            self.cursor = page.nextCursor
            if let total = page.totalTopics { serverTotal = total }
            loadError = nil
        } catch {
            if gen == generation { loadError = error.localizedDescription }
        }
    }

    // MARK: - Marking read

    /// Hide a row and hold its mark until the next flush. Undoable.
    func mark(_ e: NewForYouEntry) {
        if keptEntry?.id == e.id { keptEntry = nil }
        guard !held.contains(where: { $0.id == e.id }), !inFlight.contains(e.id) else { return }
        held.append(e)
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.unmark(e) }
        }
        undoManager.setActionName(T("Mark Read"))
        undoManager.endUndoGrouping()
    }

    /// Mark a topic row, with any mentions folded into it.
    func mark(_ item: NewForYouItem) {
        mark(entries.first { $0.id == "t\(item.mid)" } ?? .topic(item, mentions: []))
    }

    /// Bring a held row back (undo). Nothing about it was sent.
    func unmark(_ e: NewForYouEntry) {
        held.removeAll { $0.id == e.id }
    }

    /// Send held marks: topics in one request, each up to the `latest_at` its row
    /// showed; their mentions and mention rows in one bell request; each DM by a
    /// one-message read. Undo can't take them back after this; the rows stay hidden
    /// while they're sent. A part that fails shows its rows again (still unread on the
    /// server), sets `actionError`, and the error is returned.
    @discardableResult
    func flush() async -> String? {
        guard !held.isEmpty else { return nil }
        let batch = held
        let ids = Set(batch.map(\.id))
        held.removeAll { ids.contains($0.id) }
        inFlight.formUnion(ids)
        undoManager.removeAllActions()
        defer { inFlight.subtract(ids) }
        var failure: String?

        let topics = batch.compactMap { e -> NewForYouItem? in
            if case .topic(let t, _) = e { return t } else { return nil }
        }
        if !topics.isEmpty {
            do {
                try await api.newForYouRead(topics)
                let mids = Set(topics.map(\.mid))
                rows.removeAll { mids.contains($0.mid) }
                if let t = serverTotal { serverTotal = max(t - topics.count, 0) }
            } catch { failure = error.localizedDescription }
        }
        let mentionIDs = batch.flatMap(\.mentionIDs)
        if !mentionIDs.isEmpty {
            do {
                try await api.activityReadIDs(mentionIDs)
                mentions.removeAll { mentionIDs.contains($0.ids ?? "") }
            } catch { failure = failure ?? error.localizedDescription }
        }
        for case .dm(let d) in batch {
            do {
                try await api.dmMarkRead(convoID: d.id)
                dms.removeAll { $0.id == d.id }
            } catch { failure = failure ?? error.localizedDescription }
        }
        if batch.contains(where: { if case .reactions = $0 { true } else { false } }) {
            do {
                try await api.activityReadReactions()
                reactions = nil
            } catch { failure = failure ?? error.localizedDescription }
        }
        if let failure { actionError = failure }
        return failure
    }

    /// The page's Mark all read: topics up to the first page's snapshot, every unread
    /// mention found, every DM listed, and the reaction roundup.
    func markAll() async {
        keptEntry = nil
        await flush()
        guard let snapshot else { return }
        generation += 1                                  // drop any load still answering
        loading = false
        do {
            try await api.newForYouReadAll(through: snapshot)
            rows = []
            cursor = nil
            serverTotal = 0
            let ids = mentions.compactMap(\.ids)
            if !ids.isEmpty {
                try await api.activityReadIDs(ids)
                mentions = []
            }
            for d in dms {
                try await api.dmMarkRead(convoID: d.id)
                dms.removeAll { $0.id == d.id }
            }
            if reactions != nil {
                try await api.activityReadReactions()
                reactions = nil
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// The avatar menu's Mark everything as read: a fresh snapshot, then every topic up
    /// to it. (That menu clears the bell and DMs itself, with `mark_read`, then
    /// re-reads the count.) Throws so the caller can say the New part failed.
    func markEverything() async throws {
        keptEntry = nil
        if let failed = await flush() {
            actionError = nil                            // the caller reports it
            throw DcampAPI.APIError(message: failed, code: "flush")
        }
        let page = try await api.newForYou(limit: 1)
        guard let through = page.snapshot else {
            throw DcampAPI.APIError(message: T("Couldn't mark New as read."), code: "snapshot")
        }
        try await api.newForYouReadAll(through: through)
        generation += 1
        rows = []
        cursor = nil
        serverTotal = 0
        // Whether mark_read clears the reaction roundup isn't certain: clear it here too.
        if reactions != nil {
            try await api.activityReadReactions()
            reactions = nil
        }
    }

    /// The page went away (back to home, or into a topic): send held marks, then re-read the count.
    func leave() async {
        await flush()
        await refreshCount()
    }
}
