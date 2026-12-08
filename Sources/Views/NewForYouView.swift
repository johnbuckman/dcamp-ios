import SwiftUI

/// The New window (johnbuckman/dcamp-ios#11): one row per topic with unread posts,
/// newest unread first, each with its unread count. Shaped like the Recent activity
/// window. Tapping a row opens the topic at its first unread reply. Swipe or the
/// row's menu marks it read without opening it (held until the window closes, so
/// shake or ⌘Z can undo it).
struct NewForYouView: View {
    let store: NewForYouStore
    /// The topic to open; MainView pushes it once this sheet has gone.
    var onOpen: (Dest) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var reclaimFocus = 0

    private var rows: [NewForYouItem] { store.visibleRows }

    var body: some View {
        NavigationStack {
            Group {
                // Rows marked away while a page is still unloaded keep the list (and its
                // Load more): that isn't caught up.
                if rows.isEmpty && !store.canLoadMore {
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
                } else {
                    list
                }
            }
            .background(UndoResponder(undoManager: store.undoManager, reclaim: reclaimFocus).frame(width: 0, height: 0))
            .navigationTitle(T("New"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if (!rows.isEmpty || store.canLoadMore) && store.snapshot != nil {
                        Button(T("Mark all read")) { Task { await store.markAll() } }
                            .disabled(store.loading)
                            .accessibilityIdentifier("new-mark-all")
                    }
                }
                #if DEBUG
                // UI tests can't shake the simulator: send `undo:` down the same
                // responder chain the Edit menu and shake use.
                if BookmarkFixture.enabled && store.undoManager.canUndo {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Undo") { UIApplication.shared.sendAction(#selector(UndoResponderView.undo(_:)), to: nil, from: nil, for: nil) }
                            .accessibilityIdentifier("debug-undo")
                    }
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    // Plain green text, not the iOS 26 prominent black-pill glass button.
                    Button { dismiss() } label: {
                        Text(T("Done")).fontWeight(.semibold).foregroundStyle(Color.dcAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("new-done")
                }
            }
            .alert(T("Couldn't mark as read"), isPresented: Binding(get: { store.actionError != nil },
                                                                 set: { if !$0 { store.actionError = nil } })) {
                Button(T("OK"), role: .cancel) {}
            } message: {
                Text(store.actionError ?? "")
            }
            .task { await store.load() }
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
    }

    private var list: some View {
        List {
            if let error = store.loadError {
                Button { Task { await store.load() } } label: {
                    Label(error + " " + T("Try again"), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("new-retry")
            }
            ForEach(rows) { item in
                Button { open(item) } label: { NewForYouRow(item: item) }
                    .buttonStyle(.plain)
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
                .disabled(store.loadingMore || store.loading)
                .accessibilityIdentifier("new-load-more")
            }
        }
        .listStyle(.plain)
        .refreshable { await store.load() }
        .animation(.default, value: rows.map(\.mid))
    }

    private func mark(_ item: NewForYouItem) {
        store.mark(item)
        reclaimFocus += 1      // keep ⌘Z / shake pointed at this window's undo
    }

    private func open(_ item: NewForYouItem) {
        onOpen(item.destination)
        dismiss()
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

