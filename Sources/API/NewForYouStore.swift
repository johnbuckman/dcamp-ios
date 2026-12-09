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
    /// How far `readBounded` looks for a DM that fell off the first page (the server caps a page at 100).
    static let dmLookFurther = 100

    /// Loaded topic rows in the server's order (newest unread first), held ones included.
    private(set) var rows: [NewForYouItem] = []
    /// Unread mentions of you, from the bell (only ones with notification ids).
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
    /// Why the topic list couldn't load, refresh or page (shown with Retry, never as
    /// "caught up").
    private(set) var topicsError: String?
    /// Why the mentions or DMs couldn't load. Kept apart from `topicsError`, so a page
    /// of topics loading fine doesn't clear it.
    private(set) var extrasError: String?
    /// What the page shows with Retry: either part's error.
    var loadError: String? { topicsError ?? extrasError }
    /// A mark that failed to reach the server; MainView shows it once and clears it.
    var actionError: String?
    /// Called when an answer says the sign-in is gone (MainView signs the member out).
    var onAuthLost: (@MainActor () -> Void)?
    /// Rows marked read on the page and not yet sent, oldest first.
    private(set) var held: [NewForYouEntry] = []
    /// Marks being sent right now (row ids): still hidden and counted out until the answer.
    private(set) var inFlight: Set<String> = []
    /// Bumped by each first-page load and Mark all read; an older answer is dropped.
    private var generation = 0
    /// Bumped when marks finish sending; a count or bell/DM answer fetched across one
    /// may predate it, so it's dropped.
    private var markStamp = 0
    /// Bumped by each mentions/DMs fetch and each count fetch: only the latest applies.
    private var extrasSeq = 0
    private var countSeq = 0
    /// An in-place refresh is re-reading the loaded rows. Load more is skipped meanwhile,
    /// and so is a second refresh (home's count and its list ask together as home
    /// reappears), unless it needs an answer fetched after a time this one started before
    /// (`freshAfter`): then this one runs again when it ends (`refreshAgain`). It also runs
    /// again, once, when marks finish sending during the read (its total may still count them).
    private var refreshing = false
    private var refreshAgain = false
    private var refreshStarted = Date.distantPast
    /// New lists on screen (the home panel, the sidebar). While one shows, the count
    /// re-reads it in place instead (the home panel's own refresh as it reappears shares
    /// it): one `new_for_you`, `activity_feed` and `dm_conversations` fetch, not two of each.
    @ObservationIgnored private var listsShowing = 0
    /// When the list was last asked for (a load or an in-place refresh started).
    @ObservationIgnored private(set) var lastAsked = Date.distantPast
    func listAppeared() { listsShowing += 1 }
    func listDisappeared() { listsShowing = max(0, listsShowing - 1) }
    /// Rows opened from the page (row id → the time the row showed). Opening one reads
    /// it, so it stays out of the list on the way back even if the server hasn't caught
    /// up yet, until something newer lands on it. A fresh first load forgets them.
    private(set) var opened: [String: Int] = [:]
    /// Rows the server confirmed read from here (row id → the time the row showed). An
    /// answer fetched before the mark landed can list them again; they stay hidden
    /// unless something newer lands on them.
    private var markedRead: [String: Int] = [:]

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

    /// Rows to show: all but held, in-flight, just-opened and confirmed-read (`markedRead`) ones.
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

    /// The pill's number, as on the web: topics with unread posts (`total_topics`), less
    /// the loaded ones marked or opened here. Mentions, DMs and reactions are rows in the
    /// list but not counted: the bell and the DM card count those.
    var count: Int {
        max((serverTotal ?? 0) - rows.filter { isHidden(.topic($0, mentions: [])) }.count, 0)
    }

    var canLoadMore: Bool { cursor != nil }
    /// Nothing left to show: loaded, no rows, no further page, no error.
    var isCaughtUp: Bool { loaded && loadError == nil && visibleEntries.isEmpty && !canLoadMore }

    private func isHidden(_ e: NewForYouEntry) -> Bool {
        held.contains { $0.id == e.id } || inFlight.contains(e.id)
            || (opened[e.id].map { e.time <= $0 } ?? false)
            || (markedRead[e.id].map { e.time <= $0 } ?? false)
    }

    /// The row was read on the server through the time it showed.
    private func recordRead(_ e: NewForYouEntry) {
        markedRead[e.id] = max(markedRead[e.id] ?? 0, e.time)
    }

    /// True (and the member is signed out) when `error` says the sign-in is gone.
    @discardableResult
    private func noteAuthLost(_ error: Error) -> Bool {
        guard (error as? DcampAPI.APIError)?.isAuthLost == true else { return false }
        onAuthLost?()
        return true
    }

    /// Show a failed mark in MainView's alert, unless the failure signed the member out.
    private func reportAction(_ error: Error) {
        if !noteAuthLost(error) { actionError = error.localizedDescription }
    }

    // MARK: - Loading

    /// Mentions, DMs and the reaction roundup, fetched together. A part that fails is
    /// left as it was and sets `extrasError`. An answer is dropped when a newer fetch
    /// started meanwhile or marks finished sending (it may list them again).
    private func loadExtras(retried: Bool = false) async {
        extrasSeq += 1
        let seq = extrasSeq, stamp = markStamp
        let api = api
        async let feed: Result<ActivityFeedResult, Error> = {
            do { return .success(try await api.activityFeed(limit: Self.feedLimit)) } catch { return .failure(error) }
        }()
        async let convos: Result<DcampAPI.DMConversationsPage, Error> = {
            do { return .success(try await api.dmConversations(offset: 0, limit: Self.dmLimit)) } catch { return .failure(error) }
        }()
        let (f, c) = await (feed, convos)
        if case .failure(let e) = f { noteAuthLost(e) }
        if case .failure(let e) = c { noteAuthLost(e) }
        // Leaving the page cancels the load: its failed fetches aren't errors.
        guard seq == extrasSeq, !Task.isCancelled else { return }
        // Marks finished sending meanwhile: this answer may list them again, so ask again.
        // Only once: marks sent one by one (inline panel, sidebar) would restart it each time.
        if stamp != markStamp && !retried { return await loadExtras(retried: true) }
        var failure: String?
        switch f {
        case .success(let f):
            // A mention without ids can't be marked read: leave it to the bell.
            mentions = f.items.filter { $0.kind == "mention" && !$0.isRead && !($0.ids ?? "").isEmpty }
            reactions = f.items.first { $0.kind == "boostsum" && !$0.isRead }
        case .failure(let e): failure = e.localizedDescription
        }
        switch c {
        case .success(let c): dms = c.conversations.filter { $0.unreadCount > 0 }
        case .failure(let e): failure = failure ?? e.localizedDescription
        }
        extrasError = failure
    }

    /// The pill's count: a one-row page (more only to check rows hidden here), or, while a
    /// New list is on screen, that list's in-place refresh. A failure keeps the last count.
    /// Rows hidden here (opened, say) that the server's page should list but doesn't
    /// are dropped, so the server's lower total isn't reduced for them a second time.
    func refreshCount() async {
        // A New list on screen is re-read in place (which sets the count too) as home
        // reappears; fetching the count beside it would ask for everything twice.
        // (Not while Load more runs: that refresh would be skipped, so count as usual.)
        if listsShowing > 0, loaded, !loadingMore { return await refreshInPlace() }
        if await countOnce() == .crossedAMark { _ = await countOnce() }
    }

    private enum CountResult { case done, crossedAMark }

    /// One count. `crossedAMark`: marks finished sending while it was asked for, so its
    /// answer may still count them; it's dropped and asked again once.
    private func countOnce() async -> CountResult {
        countSeq += 1
        let seq = countSeq, stamp = markStamp, gen = generation
        let hiddenRows = rows.filter { isHidden(.topic($0, mentions: [])) }
        // Enough rows to see past the loaded ones (with room for newer topics above them).
        let limit = hiddenRows.isEmpty ? 1 : min(200, rows.count + 20)
        let page: NewForYouPage
        do { page = try await api.newForYou(limit: limit) } catch { noteAuthLost(error); return .done }
        // A mark that finished meanwhile already took its rows off the total; this
        // answer may still count them.
        guard seq == countSeq else { return .done }
        guard stamp == markStamp else { return .crossedAMark }
        if let total = page.totalTopics { serverTotal = total }
        if !hiddenRows.isEmpty, limit > 1, gen == generation {
            let listed = Set(page.items.map(\.mid))
            // Only rows the page reaches are known gone: one older than its last row
            // may just be on a later page.
            let last = page.items.last.map { ($0.latestAt, $0.mid) }
            let reached = { (r: NewForYouItem) in page.nextCursor == nil || last.map { (r.latestAt, r.mid) >= $0 } ?? true }
            let gone = Set(hiddenRows.filter { !listed.contains($0.mid) && reached($0) }.map(\.mid))
            rows.removeAll { gone.contains($0.mid) }
        }
        return .done
    }

    /// First page (open, pull to refresh, Retry). Held marks go out first, so the
    /// server's answer already leaves them out.
    func load() async {
        lastAsked = Date()
        await flush()
        generation += 1
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        async let extras: Void = loadExtras()
        do {
            let page = try await api.newForYou(limit: Self.pageSize)
            await extras
            guard gen == generation else { return }     // a newer load or Mark all read won
            opened = [:]
            apply(page)
            topicsError = nil
            loaded = true
        } catch {
            await extras
            noteAuthLost(error)
            // Leaving the page (into a row tapped early) cancels this: not an error.
            if gen == generation, !Task.isCancelled { topicsError = error.localizedDescription }
        }
    }

    /// Replace the rows with a first page (or a re-read of as many rows as are loaded).
    private func apply(_ page: NewForYouPage) {
        rows = page.items
        cursor = page.nextCursor
        snapshot = page.snapshot
        serverTotal = page.totalTopics ?? page.items.count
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

    /// Re-read as many rows as are loaded (up to the server's 200) without losing the
    /// reader's place: back from a topic, the sidebar after navigating, the app coming to
    /// the front, and the count while a list shows.
    func refreshInPlace(freshAfter: Date? = nil) async {
        guard loaded, !loading, !loadingMore else { return }
        if refreshing {
            if let t = freshAfter, refreshStarted < t { refreshAgain = true }
            return
        }
        refreshing = true
        defer { refreshing = false }
        var mayRedo = true
        repeat {
            refreshAgain = false
            refreshStarted = Date(); lastAsked = refreshStarted
            // Marks crossing the read are asked about again once (marking rows one by one
            // would otherwise restart it every time); after that the page applies.
            if await refreshOnce(mayRedo: mayRedo) == .crossedAMark { mayRedo = false; refreshAgain = true }
        } while refreshAgain && !Task.isCancelled && loaded && !loading
    }

    private func refreshOnce(mayRedo: Bool) async -> CountResult {
        await flush()
        let stamp = markStamp
        // A Load more answering now would append after the old cursor: drop it.
        generation += 1
        let gen = generation
        async let extras: Void = loadExtras()
        do {
            let page = try await api.newForYou(limit: min(max(Self.pageSize, rows.count), 200))
            await extras
            guard gen == generation else { return .done }
            // Marks finished sending meanwhile: this total may still count them. Ask again.
            if stamp != markStamp, mayRedo { return .crossedAMark }
            apply(page)
            topicsError = nil
        } catch {
            await extras
            noteAuthLost(error)
            if gen == generation, !Task.isCancelled { topicsError = error.localizedDescription }   // keeps the rows, offers Retry
        }
        return .done
    }

    /// The next page of topics, after the last row loaded. A row already shown is never
    /// repeated.
    func loadMore() async {
        guard let cursor, !loadingMore, !loading, !refreshing else { return }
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
            topicsError = nil                           // a mentions/DMs error stays
        } catch {
            noteAuthLost(error)
            if gen == generation { topicsError = error.localizedDescription }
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

    /// Send held marks, all parts at once: topics in one request, each up to the
    /// `latest_at` its row showed; their mentions and mention rows in one bell request;
    /// DMs and the reaction roundup only if nothing newer arrived since their rows
    /// showed (see `readBounded`). Undo can't take them back after this; the rows stay
    /// hidden while they're sent. A part that fails shows its rows again (still unread
    /// on the server), sets `actionError` (unless the sign-in is gone), and the error
    /// is returned. The send runs in a task of its own: a cancelled caller (a pull-to-refresh
    /// cut short by opening a row) must not cancel marks already taken off `held`.
    @discardableResult
    func flush() async -> String? {
        guard !held.isEmpty else { return nil }
        return await Task { await self.sendHeld() }.value
    }

    private func sendHeld() async -> String? {
        guard !held.isEmpty else { return nil }
        let batch = held
        let ids = Set(batch.map(\.id))
        held.removeAll { ids.contains($0.id) }
        inFlight.formUnion(ids)
        undoManager.removeAllActions()
        defer {
            inFlight.subtract(ids)
            markStamp += 1
        }

        let topics = batch.compactMap { e -> NewForYouItem? in
            if case .topic(let t, _) = e { return t } else { return nil }
        }
        let mentionIDs = batch.flatMap(\.mentionIDs)
        let shownDMs = batch.compactMap { e -> DMConversation? in
            if case .dm(let d) = e { return d } else { return nil }
        }
        let shownReactions = batch.lazy.compactMap { e -> ActivityItem? in
            if case .reactions(let r) = e { return r } else { return nil }
        }.first
        let api = api
        async let topicsFailure = topics.isEmpty ? nil : Self.attempt { try await api.newForYouRead(topics) }
        async let mentionsFailure = mentionIDs.isEmpty ? nil : Self.attempt { try await api.activityReadIDs(mentionIDs) }
        async let bounded = Self.readBounded(api: api, dms: shownDMs, reactions: shownReactions)
        let (tf, mf, b) = await (topicsFailure, mentionsFailure, bounded)

        if !topics.isEmpty, tf == nil {
            let mids = Set(topics.map(\.mid))
            rows.removeAll { mids.contains($0.mid) }
            if let t = serverTotal { serverTotal = max(t - topics.count, 0) }
        }
        if !mentionIDs.isEmpty, mf == nil {
            mentions.removeAll { mentionIDs.contains($0.ids ?? "") }
        }
        apply(b)
        for e in batch {
            switch e {
            case .topic(_, let ms):
                if tf == nil { recordRead(e) }
                if mf == nil { ms.forEach { recordRead(.mention($0)) } }
            case .mention: if mf == nil { recordRead(e) }
            case .dm(let d): if b.readDMs.contains(d.id) { recordRead(e) }
            case .reactions: if b.reactionsRead { recordRead(e) }
            }
        }
        guard let failure = tf ?? mf ?? b.failure else { return nil }
        reportAction(failure)
        return failure.localizedDescription
    }

    /// The page's Mark all read: topics up to the first page's snapshot, every unread
    /// mention found, and every DM listed and the reaction roundup unless something
    /// newer arrived since they showed. Each part is sent on its own: a part that fails
    /// keeps its rows and sets `actionError`; the others are still cleared.
    func markAll() async {
        keptEntry = nil
        await flush()
        guard let snapshot else { return }
        let api = api
        let shownMentions = mentions, shownDMs = dms, shownReactions = reactions
        let ids = shownMentions.compactMap(\.ids)
        async let topicsFailure = Self.attempt { try await api.newForYouReadAll(through: snapshot) }
        async let mentionsFailure = ids.isEmpty ? nil : Self.attempt { try await api.activityReadIDs(ids) }
        async let bounded = Self.readBounded(api: api, dms: shownDMs, reactions: shownReactions)
        let (tf, mf, b) = await (topicsFailure, mentionsFailure, bounded)
        if tf == nil { clearTopics() }
        if mf == nil {
            shownMentions.forEach { recordRead(.mention($0)) }
            mentions.removeAll { m in shownMentions.contains { $0.id == m.id } }
        }
        apply(b)
        shownDMs.filter { b.readDMs.contains($0.id) }.forEach { recordRead(.dm($0)) }
        if b.reactionsRead, let r = shownReactions { recordRead(.reactions(r)) }
        markStamp += 1
        if let failure = tf ?? mf ?? b.failure { reportAction(failure) }
    }

    /// The avatar menu's Mark everything as read: a fresh snapshot, then every topic up
    /// to it. (That menu clears the bell and DMs itself, with `mark_read`, then
    /// re-reads the count.) Throws so the caller can say the topics part failed.
    func markEverything() async throws {
        keptEntry = nil
        // Held marks go first; what they couldn't send, the read-all and the menu's
        // `mark_read` cover, so a failure here isn't reported on its own.
        if await flush() != nil { actionError = nil }
        let page = try await api.newForYou(limit: 1)
        guard let through = page.snapshot else {
            throw DcampAPI.APIError(message: T("Couldn't mark New as read."), code: "snapshot")
        }
        try await api.newForYouReadAll(through: through)
        clearTopics()
        markStamp += 1
        // The menu's `mark_read` may leave the reaction roundup: clear it here too. If
        // that fails, the row stays: it's still unread, and the topics did go.
        if let r = reactions, (try? await api.activityReadReactions()) != nil {
            recordRead(.reactions(r))
            reactions = nil
        }
    }

    /// Topics were read through a snapshot: the list empties, and any load still
    /// answering is dropped.
    private func clearTopics() {
        keptEntry = nil                                  // read too: don't keep it in the sidebar
        rows.forEach { recordRead(.topic($0, mentions: [])) }
        generation += 1
        loading = false
        rows = []
        cursor = nil
        serverTotal = 0
        topicsError = nil
    }

    /// The avatar menu read the bell and DMs too: re-read New's mention, DM and reaction
    /// rows (the count alone doesn't), then the count.
    func afterMarkEverything() async {
        await loadExtras()
        await refreshCount()
    }

    /// The page went away (back to home, or into a topic): send held marks. The count is
    /// re-read by the home page as it appears (one fetch, not two on Back); a count that
    /// crosses these marks asks again.
    func leave() async {
        await flush()
    }

    // MARK: - Sending

    /// Run `send`, returning its error (nil on success).
    private nonisolated static func attempt(_ send: @Sendable () async throws -> Void) async -> Error? {
        do { try await send(); return nil } catch { return error }
    }

    /// What `readBounded` did: DMs read, rows that changed since they showed (they stay
    /// unread and show the newer message), and the first error.
    private struct Bounded {
        var readDMs: Set<Int> = []
        var newerDMs: [DMConversation] = []
        var reactionsRead = false
        var newerReactions: ActivityItem?
        var failure: Error?
    }

    /// Read DMs and the reaction roundup only as far as their rows showed. Their reads
    /// aren't bounded on the server (a DM reads through its newest message, `boosts=1`
    /// clears every reaction), so the DM list and the bell are read again first: a DM
    /// with a newer message, or a roundup with a newer reaction, is left unread and
    /// comes back with the newer content. One already read needs nothing sent. If the
    /// re-read fails, nothing of that part is sent.
    private nonisolated static func readBounded(api: DcampAPI, dms shown: [DMConversation],
                                                reactions shownReactions: ActivityItem?) async -> Bounded {
        var out = Bounded()
        if !shown.isEmpty {
            do {
                var now = try await api.dmConversations(offset: 0, limit: dmLimit).conversations
                // The list is newest first, so a shown DM that fell off it was passed by
                // newer ones. Look further before marking, so a read never goes past
                // what its row showed.
                if shown.contains(where: { d in !now.contains { $0.id == d.id } }) {
                    now = try await api.dmConversations(offset: 0, limit: dmLookFurther).conversations
                }
                for d in shown {
                    guard let current = now.first(where: { $0.id == d.id }) else {
                        // Still not found: it can't be checked, so it isn't marked; the
                        // row stays, unread, and the next load drops or refreshes it.
                        out.newerDMs.append(d)
                        continue
                    }
                    if current.unreadCount == 0 { out.readDMs.insert(d.id); continue }
                    if (current.lastAt ?? 0) > (d.lastAt ?? 0) || (current.lastId ?? 0) > (d.lastId ?? 0) {
                        out.newerDMs.append(current)
                        continue
                    }
                    do {
                        try await api.dmMarkRead(convoID: d.id)
                        out.readDMs.insert(d.id)
                    } catch { out.failure = out.failure ?? error }
                }
            } catch { out.failure = error }
        }
        if let shownReactions {
            do {
                let feed = try await api.activityFeed(limit: feedLimit)
                if let current = feed.items.first(where: { $0.kind == "boostsum" && !$0.isRead }) {
                    if (current.createdAt ?? 0) > (shownReactions.createdAt ?? 0) || current.moreCount > shownReactions.moreCount {
                        out.newerReactions = current
                    } else {
                        try await api.activityReadReactions()
                        out.reactionsRead = true
                    }
                } else {
                    out.reactionsRead = true                // already read
                }
            } catch { out.failure = out.failure ?? error }
        }
        return out
    }

    /// Take `readBounded`'s answer into the list.
    private func apply(_ b: Bounded) {
        dms.removeAll { b.readDMs.contains($0.id) }
        for d in b.newerDMs {
            if let i = dms.firstIndex(where: { $0.id == d.id }) { dms[i] = d } else { dms.append(d) }
        }
        if b.reactionsRead { reactions = nil }
        if let r = b.newerReactions { reactions = r }
    }
}
