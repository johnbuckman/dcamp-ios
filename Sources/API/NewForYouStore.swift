import Foundation

/// State behind the home "New" pill and the New page (`new_for_you`): the loaded
/// rows, the paging cursor, the list's snapshot, the topic count, topics opened from
/// the page, and row marks held for undo.
///
/// The server's read positions only move forward, so a row marked read is HELD here
/// (hidden, undoable) and sent in one batch when the page goes away (back to home, or
/// into a topic), before a refresh or Mark all read, or when the app goes to the
/// background. A held mark that never reaches the server just leaves that topic unread.
@MainActor
@Observable
final class NewForYouStore {
    static let pageSize = 30

    /// Loaded rows in the server's order (newest unread first), held ones included.
    private(set) var rows: [NewForYouItem] = []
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
    /// A mark that failed to reach the server; the view shows it once and clears it.
    var actionError: String?
    /// Rows marked read on the page and not yet sent, oldest first.
    private(set) var held: [NewForYouItem] = []
    /// Marks being sent right now: still hidden and counted out until the answer.
    private(set) var inFlight: Set<Int> = []
    /// Bumped by each first-page load and Mark all read; an older answer is dropped.
    private var generation = 0
    /// Topics opened from the page, with the `latest_at` their row showed. Opening one
    /// marks it read, so it stays out of the list on the way back even if the server
    /// hasn't caught up yet, until a newer reply lands on it.
    private(set) var opened: [Int: Int] = [:]

    /// Each mark is its own undo group ("Undo Mark Read"); the page's first-responder
    /// view hands this to shake-to-undo and the Mac's Edit ▸ Undo.
    let undoManager: UndoManager = {
        let u = UndoManager()
        u.groupsByEvent = false
        return u
    }()

    private let api: DcampAPI

    init(api: DcampAPI = .shared) { self.api = api }

    /// Rows to show: the loaded ones minus held and in-flight marks and topics just opened.
    var visibleRows: [NewForYouItem] {
        let hidden = Set(held.map(\.mid)).union(inFlight)
        return rows.filter { !hidden.contains($0.mid) && !isOpened($0) }
    }

    /// The pill's number: topics with unread posts, less the ones marked or opened here
    /// that the server still counts.
    var count: Int {
        max((serverTotal ?? 0) - held.count - inFlight.count - rows.filter(isOpened).count, 0)
    }

    private func isOpened(_ item: NewForYouItem) -> Bool {
        opened[item.mid].map { item.latestAt <= $0 } ?? false
    }
    var canLoadMore: Bool { cursor != nil }
    /// Nothing left to show: loaded, no rows, no further page, no error.
    var isCaughtUp: Bool { loaded && loadError == nil && visibleRows.isEmpty && !canLoadMore }

    // MARK: - Loading

    /// The pill's count, from a one-row page. A failure keeps the last count.
    func refreshCount() async {
        guard let page = try? await api.newForYou(limit: 1) else { return }
        serverTotal = page.totalTopics ?? 0
    }

    /// First page (open, pull to refresh, Retry). Held marks go out first, so the
    /// server's answer already leaves them out.
    func load() async {
        await flush()
        generation += 1
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        do {
            let page = try await api.newForYou(limit: Self.pageSize)
            guard gen == generation else { return }     // a newer load or Mark all read won
            opened = [:]
            rows = page.items
            cursor = page.nextCursor
            snapshot = page.snapshot
            serverTotal = page.totalTopics ?? page.items.count
            loadError = nil
            loaded = true
        } catch {
            if gen == generation { loadError = error.localizedDescription }
        }
    }

    /// A topic is being opened from the page (which marks it read on the server).
    func noteOpened(_ item: NewForYouItem) {
        opened[item.mid] = max(opened[item.mid] ?? 0, item.latestAt)
    }

    /// Back on the page from a topic: re-read as many rows as are loaded (up to the
    /// server's 200), so the list is current without losing the reader's place.
    func refreshInPlace() async {
        guard loaded, !loading, !loadingMore else { return }
        await flush()
        let gen = generation
        do {
            let page = try await api.newForYou(limit: min(max(Self.pageSize, rows.count), 200))
            guard gen == generation else { return }
            rows = page.items
            cursor = page.nextCursor
            snapshot = page.snapshot
            serverTotal = page.totalTopics ?? page.items.count
            loadError = nil
        } catch {
            if gen == generation { loadError = error.localizedDescription }   // keeps the rows, offers Retry
        }
    }

    /// The next page, after the last row loaded. A row already shown is never repeated.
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
    func mark(_ item: NewForYouItem) {
        guard !held.contains(where: { $0.mid == item.mid }), !inFlight.contains(item.mid) else { return }
        held.append(item)
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.unmark(item) }
        }
        undoManager.setActionName(T("Mark Read"))
        undoManager.endUndoGrouping()
    }

    /// Bring a held row back (undo). Nothing about it was sent.
    func unmark(_ item: NewForYouItem) {
        held.removeAll { $0.mid == item.mid }
    }

    /// Send held marks in one request, each up to the `latest_at` its row showed.
    /// Undo can't take them back after this; the rows stay hidden while it's sent. On
    /// failure the rows show again (still unread on the server), `actionError` says so,
    /// and the error is returned.
    @discardableResult
    func flush() async -> String? {
        guard !held.isEmpty else { return nil }
        let batch = held
        let mids = Set(batch.map(\.mid))
        held.removeAll { mids.contains($0.mid) }
        inFlight.formUnion(mids)
        undoManager.removeAllActions()
        defer { inFlight.subtract(mids) }
        do {
            try await api.newForYouRead(batch)
            rows.removeAll { mids.contains($0.mid) }
            if let t = serverTotal { serverTotal = max(t - batch.count, 0) }
            return nil
        } catch {
            actionError = error.localizedDescription
            return actionError
        }
    }

    /// The page's Mark all read: everything up to the first page's snapshot.
    func markAll() async {
        await flush()
        guard let snapshot else { return }
        generation += 1                                  // drop any load still answering
        loading = false
        do {
            try await api.newForYouReadAll(through: snapshot)
            rows = []
            cursor = nil
            serverTotal = 0
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// The avatar menu's Mark everything as read: a fresh snapshot, then everything up
    /// to it. Throws so the caller can say the New part failed.
    func markEverything() async throws {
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
        await refreshCount()
    }

    /// The page went away (back to home, or into a topic): send held marks, then re-read the count.
    func leave() async {
        await flush()
        await refreshCount()
    }
}
