import SwiftUI

/// Background time for one job. `end()` runs once, whether the job finishes or the
/// system's time runs out first (iOS ends the app if an expired task isn't ended).
@MainActor
private final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The New page (johnbuckman/dcamp-ios#11), pushed like a forum: one row per topic
/// with unread posts (marked when it mentions you), per other unread mention, per DM
/// conversation with unread messages, and one for new reactions on your posts, newest
/// first, each with its unread count.
/// Tapping a row opens it (a topic at its first unread reply); Back comes here again
/// with that row gone and the list re-read, so you can work down it. Swipe or the row's menu marks a
/// row read without opening it (held until you leave the page, so shake or ⌘Z can
/// undo it).
struct NewForYouView: View {
    let store: NewForYouStore
    @Binding var path: [Dest]
    /// Opens a mention's route (a topic, or the Chat Room).
    var openRoute: (String) -> Void
    /// Opens a row (MainView.openNewEntry, shared with the docked panel).
    var onOpen: (NewForYouEntry) -> Void

    @Environment(SummaryPin.self) private var pin
    @Environment(\.horizontalSizeClass) private var hSize

    @Environment(\.scenePhase) private var scenePhase
    @State private var reclaimFocus = 0
    /// The first appearance loads from the top; a return from a topic re-reads in place.
    @State private var visited = false

    private var rows: [NewForYouEntry] { store.visibleEntries }

    var body: some View {
        Group {
            // Rows marked away while a page is still unloaded keep the list (and its
            // Load more): that isn't caught up.
            if rows.isEmpty && !store.canLoadMore {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(18)
                    Spacer()
                    emptyState.frame(maxWidth: .infinity)
                    Spacer()
                }
                .dcColumn()
            } else {
                list
            }
        }
        .background(Color.dcBg)
        .background(UndoResponder(undoManager: store.undoManager, reclaim: reclaimFocus).frame(width: 0, height: 0))
        // No nav-bar title: the page's own header says "New", as a forum's does.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .toolbar {
            // UI tests can't shake the simulator: send `undo:` down the same responder
            // chain the Edit menu and shake use.
            if BookmarkFixture.enabled && store.undoManager.canUndo {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Undo") { UIApplication.shared.sendAction(#selector(UndoResponderView.undo(_:)), to: nil, from: nil, for: nil) }
                        .accessibilityIdentifier("debug-undo")
                }
            }
        }
        #endif
        // .task re-runs each time the page reappears (Back from a topic).
        .task {
            // A first load cut short (a row tapped before topics arrived) loads again in full.
            if visited && store.loaded { await store.refreshInPlace() } else { visited = true; await store.load() }
            reclaimFocus += 1
        }
        // Leaving (Back to home, or into a topic) sends the held marks.
        .onDisappear { Task { await store.leave() } }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, !store.held.isEmpty else { return }
            // Ask for time to finish the send; if it runs out, the rows not sent
            // just stay unread.
            let bg = BackgroundTask(name: "new-for-you-marks")
            Task {
                await store.flush()
                bg.end()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(T("New")).dcFont(size: 26, weight: .heavy).foregroundStyle(Color.dcInk)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("new-title")
            if store.count > 0 { UnreadPip(count: store.count, color: .red, fontSize: 13) }
            Spacer()
            sidebarButton
            if (!rows.isEmpty || store.canLoadMore) && store.snapshot != nil {
                Button { Task { await store.markAll() } } label: {
                    HStack(spacing: 6) { Image(systemName: "checkmark"); Text(T("Mark all read")) }
                        .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.dcPanel, in: Capsule())
                        .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.loading)
                .accessibilityIdentifier("new-mark-all")
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if let error = store.loadError, !store.loading {
            ContentUnavailableView {
                Label(T("Couldn't load New"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(T("Try again")) { Task { await store.load() } }
                    .accessibilityIdentifier("new-retry")
            }
        } else if store.isCaughtUp && !store.loading {
            ContentUnavailableView(T("You’re all caught up"), systemImage: "checkmark.circle",
                                   description: Text(T("Unread topics, mentions and messages will appear here.")))
        } else {
            ProgressView()
        }
    }

    // The list fills the window, so its scroll bar is at the window's edge (on a wide
    // Mac window it sat beside the column); side margins keep the rows in the column.
    private var list: some View {
        GeometryReader { g in
            rowsList
                .contentMargins(.horizontal, max(0, (g.size.width - DC.maxContentWidth) / 2), for: .scrollContent)
                .contentMargins(.horizontal, 0, for: .scrollIndicators)
        }
    }

    private var rowsList: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 18, leading: 18, bottom: 8, trailing: 18))
            if let error = store.loadError {
                Button { Task { await store.load() } } label: {
                    // Some of New loaded (say mentions and DMs) and some didn't.
                    Label(T("Couldn't load all of New.") + " " + error + " " + T("Try again"),
                          systemImage: "exclamationmark.triangle")
                        .dcFont(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("new-retry")
            }
            ForEach(rows) { item in
                Button { open(item) } label: { NewForYouRow(entry: item) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier(NewForYouRow.testID(item))
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button { mark(item) } label: { Label(T("Mark read"), systemImage: "checkmark") }
                            .tint(Color.dcAccent)
                    }
                    .contextMenu {
                        Button { mark(item) } label: { Label(T("Mark read"), systemImage: "checkmark") }
                    }
            }
            if store.canLoadMore {
                Button { Task { await store.loadMore() } } label: {
                    HStack { Spacer(); Label(T("Load more"), systemImage: "chevron.down"); Spacer() }
                }
                .listRowBackground(Color.clear)
                .disabled(store.loadingMore || store.loading)
                .accessibilityIdentifier("new-load-more")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await store.load() }
        .animation(.default, value: rows.map(\.id))
    }

    private func mark(_ item: NewForYouEntry) {
        store.mark(item)
        reclaimFocus += 1      // keep ⌘Z / shake pointed at this page's undo
    }

    private func open(_ item: NewForYouEntry) { onOpen(item) }

    /// iPad/Mac: dock New on the left, like a pinned summary or Bookmarks. The page closes
    /// (leaving sends its held marks), so the list isn't shown twice.
    @ViewBuilder private var sidebarButton: some View {
        if hSize == .regular {
            Button {
                pin.clear(); pin.newForYou = true; pin.title = T("New")
                if path.last == .newForYou { path.removeLast() }
            } label: {
                Label(T("Show in sidebar"), systemImage: "sidebar.left")
                    .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.dcPanel, in: Capsule())
                    .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("new-pin-sidebar")
        }
    }
}

/// One row: who (with a badge: a megaphone for a topic never opened, a reply arrow,
/// @ when it mentions you, an envelope for a DM, a heart for new reactions), the title, a preview, "when · who ·
/// where", and the red unread count.
struct NewForYouRow: View {
    let entry: NewForYouEntry

    /// UI-test id: `new-row-<mid>` for a topic, `new-row-mention-<ids>`, `new-row-dm-<id>`.
    static func testID(_ e: NewForYouEntry) -> String {
        switch e {
        case .topic(let t, _): "new-row-\(t.mid)"
        case .mention(let m): "new-row-mention-\(m.ids ?? "")"
        case .dm(let d): "new-row-dm-\(d.id)"
        case .reactions: "new-row-reactions"
        }
    }

    private static let mentionHex = "#7c3aed"   // the bell's @ colour (.act-badge-mention)
    private static let dmHex = "#0ea5e9"
    private static let reactionsHex = "#d9463e"   // the bell's heart (.act-badge-boost)

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Avatar(person: who, size: 40)
                Image(systemName: badge.icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 19, height: 19)
                    .background(Color(hex: badge.hex) ?? Color.accentColor, in: Circle())
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    .offset(x: 5, y: -5)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).dcFont(.subheadline, weight: .semibold).lineLimit(2)
                if let mention = mentionLine {
                    Text(mention).dcFont(.footnote, weight: .semibold)
                        .foregroundStyle(Color(hex: Self.mentionHex) ?? .purple).lineLimit(1)
                }
                if let p = preview, !p.isEmpty {
                    Text(p).dcFont(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(meta).dcFont(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            UnreadPip(count: unread, color: .red, fontSize: 12)
                .accessibilityLabel(T("{n} unread").replacingOccurrences(of: "{n}", with: "\(unread)"))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var who: Person? {
        switch entry {
        case .topic(let t, let ms): ms.first?.actor ?? t.latestAuthor
        case .mention(let m): m.actor
        case .dm(let d): d.lead
        case .reactions(let r): r.actor
        }
    }

    private var badge: (icon: String, hex: String) {
        switch entry {
        case .topic(let t, let ms):
            if !ms.isEmpty { return ("at", Self.mentionHex) }
            return t.isNew ? ("megaphone", "#ea8a0c") : ("arrowshape.turn.up.left", "#1f6fd6")
        case .mention: return ("at", Self.mentionHex)
        case .dm: return ("envelope", Self.dmHex)
        case .reactions: return ("heart", Self.reactionsHex)
        }
    }

    private var title: String {
        switch entry {
        case .topic(let t, _): PlainText.strip(t.subject ?? "")
        case .mention(let m):
            if DcampRoute.isChat(m.route) { T("Mentioned you in the Chat Room") }
            else { T("Mentioned you in") + " " + PlainText.strip(m.subject ?? "") }
        case .dm(let d): d.title
        case .reactions: T("Reactions on your posts")
        }
    }

    /// "@Name mentioned you" on a topic that mentions you.
    private var mentionLine: String? {
        guard case .topic(_, let ms) = entry, let m = ms.first else { return nil }
        let name = m.actor?.name ?? ""
        return name.isEmpty ? T("mentioned you") : "@" + name + " " + T("mentioned you")
    }

    private var preview: String? {
        switch entry {
        case .topic(let t, _): t.preview.map(PlainText.strip)
        case .mention(let m): m.preview.map(PlainText.strip)
        case .dm(let d): d.preview
        case .reactions(let r): (r.preview ?? r.subject).map(PlainText.strip)
        }
    }

    private var unread: Int {
        switch entry {
        case .topic(let t, _): t.unreadCount
        case .mention(let m): 1 + m.moreCount
        case .dm(let d): d.unreadCount
        case .reactions(let r): 1 + r.moreCount
        }
    }

    private var meta: String {
        let parts: [String?]
        switch entry {
        case .topic(let t, _): parts = [RelativeTime.string(t.latestAt), t.latestAuthor?.name, t.forum]
        case .mention(let m): parts = [m.createdAt.map(RelativeTime.string), m.actor?.name,
                                       DcampRoute.isChat(m.route) ? T("Chat Room") : nil]
        case .dm(let d): parts = [d.lastAt.map(RelativeTime.string), T("Direct message")]
        case .reactions(let r): parts = [r.createdAt.map(RelativeTime.string), r.actor?.name]
        }
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// New docked on the left (iPad/Mac), from "Show in sidebar" (the home list or the page), like a pinned
/// summary or Bookmarks. Rows open on the right; the opened row stays, highlighted, until
/// another is opened, then leaves, so you can work down the list while it stays put. A mark (the row's Mark read button, swipe or right-click) is sent at once:
/// there's no page to leave, so nothing is held for undo here.
struct NewForYouSidebarView: View {
    let store: NewForYouStore
    /// The main stack's screens: any navigation re-reads the list (as the web's docked
    /// New does), a moment later so the server has recorded the visit.
    let route: [Dest]
    var onOpen: (NewForYouEntry) -> Void

    @Environment(SummaryPin.self) private var pin
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshSoon: Task<Void, Never>?

    private var rows: [NewForYouEntry] { store.sidebarEntries }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(T("New")).dcFont(.headline).foregroundStyle(Color.dcInk)
                    // on the title, not the panel: a container's identifier replaces its rows'
                    .accessibilityIdentifier("new-sidebar")
                if store.count > 0 { UnreadPip(count: store.count, color: .red, fontSize: 12) }
                Spacer()
                if (!rows.isEmpty || store.canLoadMore) && store.snapshot != nil {
                    // "Read" = mark all read, short so it sits beside the X (as on the web)
                    Button { Task { await store.markAll() } } label: {
                        Label(T("Read"), systemImage: "checkmark")
                            .dcFont(size: 13, weight: .semibold).foregroundStyle(Color.dcInk)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.loading)
                        .help(T("Mark all read"))
                        .accessibilityLabel(T("Mark all read"))
                        .accessibilityIdentifier("new-sidebar-mark-all")
                }
                Button { pin.clear() } label: {
                    Image(systemName: "xmark").dcFont(size: 11, weight: .semibold).foregroundStyle(Color.dcInk)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.dcLineStrong, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(T("Hide sidebar"))
                .accessibilityLabel(T("Hide sidebar"))
                    .accessibilityIdentifier("new-sidebar-close")
            }
            .foregroundStyle(Color.dcMuted).padding(12)
            Divider()
            content
        }
        .background(Color.dcPanel)
        .task { if store.loaded { await store.refreshInPlace() } else { await store.load() } }
        .onChange(of: route) { _, _ in
            refreshSoon?.cancel()
            let changed = Date()
            refreshSoon = Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)   // after the view's visit lands
                // Back to home re-reads it as home appears: once is enough. A refresh still
                // running from before the navigation runs again after it.
                guard !Task.isCancelled, store.lastAsked < changed else { return }
                await store.refreshInPlace(freshAfter: changed)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refreshInPlace() } }
        }
        .onAppear { store.listAppeared() }
        .onDisappear { store.clearKept(); store.listDisappeared(); refreshSoon?.cancel(); refreshSoon = nil }
    }

    @ViewBuilder private var content: some View {
        if rows.isEmpty && !store.canLoadMore {
            Group {
                if let error = store.loadError, !store.loading {
                    ContentUnavailableView {
                        Label(T("Couldn't load New"), systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button(T("Try again")) { Task { await store.load() } }
                    }
                } else if store.isCaughtUp && !store.loading {
                    ContentUnavailableView(T("You’re all caught up"), systemImage: "checkmark.circle")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if let error = store.loadError {
                    Button { Task { await store.load() } } label: {
                        Label(T("Couldn't load all of New.") + " " + error + " " + T("Try again"),
                              systemImage: "exclamationmark.triangle")
                            .dcFont(.footnote).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                ForEach(rows) { item in
                    HStack(spacing: 6) {
                        Button { store.keep(item); onOpen(item) } label: { NewForYouRow(entry: item) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sidebar-" + NewForYouRow.testID(item))
                        NewForYouMarkButton(item: item) { markNow(item) }
                    }
                        // the opened row stays, highlighted, until another is opened
                        .listRowBackground(store.keptEntry?.id == item.id ? Color.dcAccent.opacity(0.14) : Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 22))   // room for the scroll bar beside the Mark read button
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { markNow(item) } label: { Label(T("Mark read"), systemImage: "checkmark") }
                                .tint(Color.dcAccent)
                        }
                        .contextMenu {
                            Button { markNow(item) } label: { Label(T("Mark read"), systemImage: "checkmark") }
                        }
                }
                if store.canLoadMore {
                    Button { Task { await store.loadMore() } } label: {
                        HStack { Spacer(); Label(T("Load more"), systemImage: "chevron.down"); Spacer() }
                    }
                    .listRowBackground(Color.clear)
                    .disabled(store.loadingMore || store.loading)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await store.load() }
            .animation(.default, value: rows.map(\.id))
        }
    }

    /// Hide the row and send its mark now (a failure brings it back and shows an alert).
    private func markNow(_ item: NewForYouEntry) {
        store.mark(item)
        Task { await store.flush() }
    }
}

/// A row's Mark read, always in view (as on the web): a long-press or right-click
/// menu is easy to miss, on the Mac above all.
struct NewForYouMarkButton: View {
    let item: NewForYouEntry
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "checkmark").dcFont(size: 12, weight: .semibold).foregroundStyle(Color.dcMuted)
                .accessibilityHidden(true)   // the symbol reads as "Selected"
                .frame(width: 30, height: 30)
                .overlay(Circle().stroke(Color.dcLineStrong, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(T("Mark read"))
        .accessibilityLabel(T("Mark read"))
        .accessibilityIdentifier("mark-" + NewForYouRow.testID(item))
    }
}

/// New expanded under its pill on the home page, like the summary under "Show summary".
/// Rows open the topic, DM or mention; coming back home, an opened row is gone. A mark
/// (the row's Mark read button, long-press or right-click) is sent at once. On iPad/Mac, "Show in sidebar" docks it.
struct NewForYouInlinePanel: View {
    let store: NewForYouStore
    var onOpen: (NewForYouEntry) -> Void
    /// Docked: the panel closes and New shows on the left.
    var onDock: () -> Void

    @Environment(\.horizontalSizeClass) private var hSize

    private var rows: [NewForYouEntry] { store.visibleEntries }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(T("New")).dcFont(size: 13, weight: .semibold).foregroundStyle(Color.dcMuted)
                    // on the title, not the panel: a container's identifier replaces its rows'
                    .accessibilityIdentifier("new-inline")
                Spacer()
                if hSize == .regular {
                    Button(action: onDock) { Label(T("Show in sidebar"), systemImage: "sidebar.left") }
                        .dcFont(size: 13)
                        .accessibilityIdentifier("new-pin-sidebar")
                }
                if (!rows.isEmpty || store.canLoadMore) && store.snapshot != nil {
                    Button { Task { await store.markAll() } } label: { Label(T("Mark all read"), systemImage: "checkmark") }
                        .dcFont(size: 13)
                        .disabled(store.loading)
                        .accessibilityIdentifier("new-mark-all")
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: DC.radius))
        .overlay(RoundedRectangle(cornerRadius: DC.radius).stroke(Color.dcLine, lineWidth: 1))
        // runs again each time home reappears (back from a topic): re-read in place
        .task { if store.loaded { await store.refreshInPlace() } else { await store.load() } }
        .onAppear { store.listAppeared() }
        .onDisappear { store.listDisappeared() }
    }

    @ViewBuilder private var content: some View {
        if rows.isEmpty && !store.canLoadMore {
            if let error = store.loadError, !store.loading {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(T("Couldn't load New") + ": " + error)
                    Button(T("Try again")) { Task { await store.load() } }
                }
                .dcFont(.footnote).foregroundStyle(Color.dcMuted)
            } else if store.isCaughtUp && !store.loading {
                Text(T("You’re all caught up")).dcFont(.footnote).foregroundStyle(Color.dcMuted)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let error = store.loadError {
                    Button { Task { await store.load() } } label: {
                        Label(T("Couldn't load all of New.") + " " + error + " " + T("Try again"),
                              systemImage: "exclamationmark.triangle")
                            .dcFont(.footnote).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).padding(.bottom, 8)
                }
                ForEach(rows) { item in
                    if item.id != rows.first?.id { Divider() }
                    HStack(spacing: 6) {
                        Button { onOpen(item) } label: {
                            NewForYouRow(entry: item).padding(.vertical, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inline-" + NewForYouRow.testID(item))
                        NewForYouMarkButton(item: item) { markNow(item) }
                    }
                    .contextMenu {
                        Button { markNow(item) } label: { Label(T("Mark read"), systemImage: "checkmark") }
                    }
                }
                if store.canLoadMore {
                    Divider()
                    Button { Task { await store.loadMore() } } label: {
                        HStack { Spacer(); Label(T("Load more"), systemImage: "chevron.down"); Spacer() }
                            .padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.dcAccent)
                    .disabled(store.loadingMore || store.loading)
                }
            }
            .animation(.default, value: rows.map(\.id))
        }
    }

    private func markNow(_ item: NewForYouEntry) {
        store.mark(item)
        Task { await store.flush() }
    }
}
