import SwiftUI

/// The New page (johnbuckman/dcamp-ios#11), pushed like a forum: one row per topic
/// with unread posts, newest unread first, each with its unread count. Tapping a row
/// opens the topic at its first unread reply; Back comes here again with that topic
/// gone and the list re-read, so you can work down it. Swipe or the row's menu marks a
/// row read without opening it (held until you leave the page, so shake or ⌘Z can
/// undo it).
struct NewForYouView: View {
    let store: NewForYouStore
    @Binding var path: [Dest]

    @Environment(\.scenePhase) private var scenePhase
    @State private var reclaimFocus = 0
    /// The first appearance loads from the top; a return from a topic re-reads in place.
    @State private var visited = false

    private var rows: [NewForYouItem] { store.visibleRows }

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
            if visited { await store.refreshInPlace() } else { visited = true; await store.load() }
            reclaimFocus += 1
        }
        // Leaving (Back to home, or into a topic) sends the held marks.
        .onDisappear { Task { await store.leave() } }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, !store.held.isEmpty else { return }
            // Ask for time to finish the send; if it doesn't finish the topics just
            // stay unread.
            let bg = UIApplication.shared.beginBackgroundTask(withName: "new-for-you-marks")
            Task {
                await store.flush()
                UIApplication.shared.endBackgroundTask(bg)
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
                                   description: Text(T("Topics with posts you haven't read will appear here.")))
        } else {
            ProgressView()
        }
    }

    private var list: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 18, leading: 18, bottom: 8, trailing: 18))
            if let error = store.loadError {
                Button { Task { await store.load() } } label: {
                    Label(error + " " + T("Try again"), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("new-retry")
            }
            ForEach(rows) { item in
                Button { open(item) } label: { NewForYouRow(item: item) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("new-row-\(item.mid)")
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
        .dcColumn()
        .refreshable { await store.load() }
        .animation(.default, value: rows.map(\.mid))
    }

    private func mark(_ item: NewForYouItem) {
        store.mark(item)
        reclaimFocus += 1      // keep ⌘Z / shake pointed at this page's undo
    }

    private func open(_ item: NewForYouItem) {
        store.noteOpened(item)
        path.append(item.destination)
    }
}

/// One row: the latest author (with a megaphone for a topic never opened, a reply
/// arrow otherwise), subject, preview, "when · who · forum", and the red unread count.
struct NewForYouRow: View {
    let item: NewForYouItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Avatar(person: item.latestAuthor, size: 40)
                Image(systemName: item.isNew ? "megaphone" : "arrowshape.turn.up.left")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 19, height: 19)
                    .background(Color(hex: item.isNew ? "#ea8a0c" : "#1f6fd6") ?? Color.accentColor, in: Circle())
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    .offset(x: 5, y: -5)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(PlainText.strip(item.subject ?? "")).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let p = item.preview, !p.isEmpty {
                    Text(PlainText.strip(p)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(meta).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            UnreadPip(count: item.unreadCount, color: .red, fontSize: 12)
                .accessibilityLabel(T("{n} unread").replacingOccurrences(of: "{n}", with: "\(item.unreadCount)"))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        [RelativeTime.string(item.latestAt), item.latestAuthor?.name, item.forum]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

