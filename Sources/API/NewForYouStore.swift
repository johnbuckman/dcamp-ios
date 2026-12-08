import Foundation

/// State behind the home "New" pill and the New window (`new_for_you`): the loaded
/// rows, the paging cursor, the list's snapshot, the topic count, and row marks held
/// for undo.
///
/// The server's read positions only move forward, so a row marked read is HELD here
/// (hidden, undoable) and sent in one batch when the window closes, before a refresh
/// or Mark all read, or when the app goes to the background. A held mark that never
/// reaches the server just leaves that topic unread.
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
    /// Rows marked read in this window and not yet sent, oldest first.
    private(set) var held: [NewForYouItem] = []

    /// Each mark is its own undo group ("Undo Mark Read"); the window's first-responder
    /// view hands this to shake-to-undo and the Mac's Edit ▸ Undo.
    let undoManager: UndoManager = {
        let u = UndoManager()
        u.groupsByEvent = false
        return u
    }()

    private let api: DcampAPI

    init(api: DcampAPI = .shared) { self.api = api }

    /// Rows to show: the loaded ones minus held marks.
    var visibleRows: [NewForYouItem] {
        let hidden = Set(held.map(\.mid))
        return rows.filter { !hidden.contains($0.mid) }
    }

    /// The pill's number: topics with unread posts, less the ones marked here.
    var count: Int { max((serverTotal ?? 0) - held.count, 0) }
    var canLoadMore: Bool { cursor != nil }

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
        loading = true
        defer { loading = false }
        do {
            let page = try await api.newForYou(limit: Self.pageSize)
            rows = page.items
            cursor = page.nextCursor
            snapshot = page.snapshot
            serverTotal = page.totalTopics ?? page.items.count
            loadError = nil
            loaded = true
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// The next page, after the last row loaded. A row already shown is never repeated.
    func loadMore() async {
        guard let cursor, !loadingMore, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await api.newForYou(limit: Self.pageSize, before: cursor)
            let have = Set(rows.map(\.mid))
            rows += page.items.filter { !have.contains($0.mid) }
            self.cursor = page.nextCursor
            if let total = page.totalTopics { serverTotal = total }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: - Marking read

    /// Hide a row and hold its mark until the next flush. Undoable.
    func mark(_ item: NewForYouItem) {
        guard !held.contains(where: { $0.mid == item.mid }) else { return }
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
    /// Undo can't take them back after this. On failure they're dropped, so the rows
    /// show again (still unread on the server) and `actionError` says so.
    func flush() async {
        guard !held.isEmpty else { return }
        let batch = held
        let mids = Set(batch.map(\.mid))
        held.removeAll { mids.contains($0.mid) }
        undoManager.removeAllActions()
        do {
            try await api.newForYouRead(batch)
            rows.removeAll { mids.contains($0.mid) }
            if let t = serverTotal { serverTotal = max(t - batch.count, 0) }
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// The window's Mark all read: everything up to the first page's snapshot.
    func markAll() async {
        await flush()
        guard let snapshot else { return }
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
        await flush()
        let page = try await api.newForYou(limit: 1)
        guard let through = page.snapshot else {
            throw DcampAPI.APIError(message: T("Couldn't mark New as read."), code: "snapshot")
        }
        try await api.newForYouReadAll(through: through)
        rows = []
        cursor = nil
        serverTotal = 0
        await refreshCount()
    }

    /// The window closed: send held marks, then re-read the count.
    func windowClosed() async {
        await flush()
        await refreshCount()
    }
}
