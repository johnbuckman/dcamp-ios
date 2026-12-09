import SwiftUI
import UniformTypeIdentifiers

// MARK: - Home layout (order / hidden / removed cards)

/// The member's arrangement of the home cards, kept on this device (UserDefaults).
/// Cards are keyed "b<board id>", "chat", "dms", "find". Long-press a card to enter
/// edit mode (cards wiggle, like the iPhone home screen): drag to reorder within its
/// section, ✕ to hide (listed under "Hidden" at the bottom) or remove for good.
@MainActor
@Observable
final class HomeLayoutStore {
    private(set) var order: [String]
    private(set) var hidden: Set<String>
    private(set) var removed: Set<String>

    private static let kOrder = "dcamp.home.order", kHidden = "dcamp.home.hidden", kRemoved = "dcamp.home.removed"
    private let defaults = UserDefaults.standard

    init() {
        order = defaults.stringArray(forKey: Self.kOrder) ?? []
        hidden = Set(defaults.stringArray(forKey: Self.kHidden) ?? [])
        removed = Set(defaults.stringArray(forKey: Self.kRemoved) ?? [])
    }

    var isCustomized: Bool { !order.isEmpty || !hidden.isEmpty || !removed.isEmpty }

    /// `keys` (default order) in the member's order: arranged keys first, in their
    /// saved order, then any new ones (a forum joined later) in default order.
    func arranged(_ keys: [String]) -> [String] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return keys.enumerated().sorted { a, b in
            switch (rank[a.element], rank[b.element]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    func visible(_ keys: [String]) -> [String] { arranged(keys).filter { !hidden.contains($0) && !removed.contains($0) } }
    func hiddenOnes(_ keys: [String]) -> [String] { arranged(keys).filter { hidden.contains($0) && !removed.contains($0) } }

    /// Move `key` to `target`'s place within one section (`sectionKeys` = that
    /// section's default order).
    func move(_ key: String, onto target: String, in sectionKeys: [String]) {
        var list = arranged(sectionKeys)
        guard key != target, let from = list.firstIndex(of: key), let to = list.firstIndex(of: target) else { return }
        list.remove(at: from)
        list.insert(key, at: to)
        order = order.filter { !sectionKeys.contains($0) } + list
        save()
    }

    func hide(_ key: String) { hidden.insert(key); save() }
    func unhide(_ key: String) { hidden.remove(key); save() }
    func remove(_ key: String) { removed.insert(key); hidden.remove(key); save() }
    func reset() { order = []; hidden = []; removed = []; save() }

    private func save() {
        defaults.set(order, forKey: Self.kOrder)
        defaults.set(Array(hidden), forKey: Self.kHidden)
        defaults.set(Array(removed), forKey: Self.kRemoved)
    }
}

// MARK: - Forums home (card grid)

struct ForumsHomeView: View {
    @Binding var path: [Dest]
    /// Unread activity (the bell's count) and how to open the activity feed, for the
    /// "Recent activity" button beside the summary bar (dcamp.js mountRecentActivity).
    var activityUnread = 0
    var openActivity: () -> Void = {}
    /// New's count (topics with unread posts, plus mentions outside them, unread DMs and
    /// new reactions), how to open the New page, and how to re-read the count (on
    /// appear, so also on return from a topic).
    var newCount = 0
    var openNew: () -> Void = {}
    var refreshNew: () async -> Void = {}
    @State private var showEmailSummaries = false
    @Environment(SessionStore.self) private var session
    @Environment(UIStrings.self) private var uiStrings
    @State private var dmUnread = 0
    @State private var chatStat: String? = nil
    @State private var layout = HomeLayoutStore()
    @State private var editing = false
    @State private var dragging: String?
    @State private var showHidden = false
    @State private var confirmReset = false
    @Environment(\.horizontalSizeClass) private var hSize

    // Matches the web forums grid: repeat(auto-fill, minmax(240px, 1fr)).
    private let cols = [GridItem(.adaptive(minimum: 240), spacing: 14)]
    private let api = DcampAPI.shared

    /// Core forums (the web's grid), default order = the server's.
    private var mainKeys: [String] { session.boards.filter { !$0.isContent }.map { "b\($0.id)" } }
    /// "Other": Chat Room, DMs, then Blog/Docs (web order: after DMs), then Find forums.
    private var otherKeys: [String] {
        ["chat", "dms"] + session.boards.filter(\.isContent).map { "b\($0.id)" }
            + ((session.showRegions || session.showRoasters) ? ["find"] : [])
    }

    var body: some View {
        // Re-render the translated board names/descriptions once the server ui_map
        // finishes loading (it arrives after this view first paints at launch).
        let _ = uiStrings.revision
        let hiddenKeys = layout.hiddenOnes(mainKeys + otherKeys)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(T("Forums")).dcFont(size: 32, weight: .heavy).foregroundStyle(Color.dcInk)
                    }
                    Spacer()
                    if editing {
                        Button(T("Done")) { withAnimation { editing = false; dragging = nil } }
                            .buttonStyle(DCPrimaryButtonStyle())
                    }
                }

                // On a phone the New pill sits beside the window picker, where it always
                // fits; after Recent activity the line was full, so a count made it wrap.
                SummarizeBar(kind: .home, besideWindow: hSize == .compact ? AnyView(newPill) : nil) {
                    Button(action: openActivity) {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text(T("Recent activity"))
                            if activityUnread > 0 { UnreadPip(count: activityUnread, fontSize: 11) }
                        }
                        .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.dcPanel, in: Capsule())
                        .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recent-activity")
                    if hSize != .compact { newPill }
                    Button { showEmailSummaries = true } label: {
                        Text(T("Email summaries") + " →").dcFont(size: 14).foregroundStyle(Color.dcMuted)
                            .padding(.vertical, 7)   // the row aligns tops: match the pills' height
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("email-summaries")
                }

                grid(layout.visible(mainKeys), section: mainKeys)

                let others = layout.visible(otherKeys)
                if !others.isEmpty {
                    DCSectionLabel(text: T("Other")).padding(.top, 6)
                    grid(others, section: otherKeys)
                }

                if !hiddenKeys.isEmpty {
                    Button { withAnimation { showHidden.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text("\(T("Hidden")) (\(hiddenKeys.count))")
                            Image(systemName: showHidden ? "chevron.up" : "chevron.down").dcFont(size: 11, weight: .semibold)
                        }
                        .dcFont(size: 13, weight: .medium).foregroundStyle(Color.dcMuted)
                    }
                    .buttonStyle(.plain).padding(.top, 6)
                    if showHidden { grid(hiddenKeys, section: nil) }
                }

                if editing && layout.isCustomized {
                    Button(T("Reset home layout")) { confirmReset = true }
                        .dcFont(size: 13).foregroundStyle(Color.dcMuted)
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }
            }
            .padding(18)
            .dcColumn()
            // a drag dropped between cards still ends the drag (else that card stays faded)
            .onDrop(of: [.text], isTargeted: nil) { _ in dragging = nil; return true }
        }
        .background(Color.dcBg)
        .scrollContentBackground(.hidden)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact, trigger: editing) { _, now in now }
        .confirmationDialog(T("Reset home layout"), isPresented: $confirmReset, titleVisibility: .visible) {
            Button(T("Reset home layout"), role: .destructive) { withAnimation { layout.reset(); editing = false } }
            Button(T("Cancel"), role: .cancel) {}
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.environment["DCAMP_SHOT_SCREEN"] == "textsize" || ThreadReadingFixture.mode != nil { return }
            #endif
            dmUnread = await api.dmUnread(); await loadChatStat()
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.environment["DCAMP_SHOT_SCREEN"] == "textsize" || ThreadReadingFixture.mode != nil { return }
            #endif
            Task { await refreshNew() }
        }
        .refreshable { dmUnread = await api.dmUnread(); await loadChatStat(); await session.refresh(); await refreshNew() }
        .onReceive(NotificationCenter.default.publisher(for: .dcampMarkedAllRead)) { _ in
            Task { dmUnread = await api.dmUnread() }
        }
        .rootSheet(isPresented: $showEmailSummaries) {
            NavigationStack {
                EmailSummariesView().environment(session)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(T("Done")) { showEmailSummaries = false } } }
            }
        }
        .onDisappear { editing = false }
    }

    /// Same pill as Recent activity, its red count first (#11).
    private var newPill: some View {
        Button(action: openNew) {
            HStack(spacing: 6) {
                if newCount > 0 { UnreadPip(count: newCount, color: .red, fontSize: 11) }
                Text(T("New"))
            }
            .fixedSize()
            .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.dcPanel, in: Capsule())
            .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(newCount > 0 ? "\(T("New")), \(newCount)" : T("New"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("new-for-you")
    }

    /// One section's cards. `section` = the section's default key order (drag
    /// reorders within it); nil for the Hidden list (no reordering there).
    private func grid(_ keys: [String], section: [String]?) -> some View {
        LazyVGrid(columns: cols, spacing: 14) {
            ForEach(keys, id: \.self) { key in
                HomeCardShell(
                    editing: editing,
                    isHidden: layout.hidden.contains(key),
                    onOpen: { open(key) },
                    onBeginEditing: { withAnimation { editing = true } },
                    onHide: { withAnimation { layout.hide(key) } },
                    onUnhide: { withAnimation { layout.unhide(key) } },
                    onRemove: { withAnimation { layout.remove(key) } }
                ) { card(key) }
                .opacity(dragging == key ? 0.4 : 1)
                .modifier(ReorderModifier(enabled: editing && section != nil, key: key, section: section ?? [],
                                          layout: layout, dragging: $dragging))
            }
        }
    }

    @ViewBuilder private func card(_ key: String) -> some View {
        switch key {
        case "chat":
            OtherCard(icon: "bubble.left.and.bubble.right.fill", tint: Color.dcAccent,
                      title: T("Chat Room"), subtitle: T("Live community chat for Decent espresso owners."),
                      badge: session.chatUnread, stat: chatStat,
                      onMarkRead: editing ? nil : { Task { await api.markChatRead(); await session.refresh() } },
                      onOpen: { open(key) })
        case "dms":
            OtherCard(icon: "envelope.fill", tint: Color(red: 0.55, green: 0.36, blue: 0.86),
                      title: T("Direct Messages"), subtitle: T("Private conversations."), badge: dmUnread,
                      onMarkRead: editing ? nil : { Task { await api.markAllDMsRead(); dmUnread = await api.dmUnread() } },
                      onOpen: { open(key) })
        case "find":
            OtherCard(icon: "map.fill", tint: Color(red: 0.20, green: 0.60, blue: 0.86),
                      title: T("Find forums"), subtitle: T("Discover regional & roaster forums."))
        default:
            if let id = Int(key.dropFirst()), let board = session.boards.first(where: { $0.id == id }) {
                ForumCard(board: board,
                          onMarkRead: editing ? nil : { Task { await api.markForumRead(projectID: id); await session.refresh() } },
                          onOpen: { open(key) })
            }
        }
    }

    private func open(_ key: String) {
        guard !editing else { return }
        switch key {
        case "chat": path.append(.chat)
        case "dms": path.append(.dms)
        case "find": path.append(.find)
        default: if let id = Int(key.dropFirst()) { path.append(.board(id)) }
        }
    }

    private func loadChatStat() async {
        let info = await api.chatInfo()
        chatStat = info.last24 > 0
            ? T("Messages: {t} · {r} in the last 24h")
                .replacingOccurrences(of: "{t}", with: "\(info.total)")
                .replacingOccurrences(of: "{r}", with: "\(info.last24)")
            : T("Messages: {t}").replacingOccurrences(of: "{t}", with: "\(info.total)")
    }
}

/// Tap / long-press / edit-mode chrome around one home card. Not a Button, so the
/// unread pip inside can be its own control (long-press → "Mark all read").
private struct HomeCardShell<Content: View>: View {
    let editing: Bool
    let isHidden: Bool
    let onOpen: () -> Void
    let onBeginEditing: () -> Void
    let onHide: () -> Void
    let onUnhide: () -> Void
    let onRemove: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var wiggle = false
    @State private var askRemove = false

    var body: some View {
        content()
            .contentShape(Rectangle())
            .onTapGesture { if !editing { onOpen() } }
            .onLongPressGesture(minimumDuration: 0.45) { if !editing { onBeginEditing() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: T("Edit home")) { onBeginEditing() }
            .rotationEffect(.degrees(editing ? (wiggle ? 1.1 : -1.1) : 0))
            .overlay(alignment: .topLeading) {
                if editing {
                    Button { if isHidden { onUnhide() } else { askRemove = true } } label: {
                        Image(systemName: isHidden ? "eye.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 24))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.dcMuted)
                            .background(Circle().fill(.white).padding(3))
                    }
                    .buttonStyle(.plain)
                    .offset(x: -8, y: -8)
                    .accessibilityLabel(isHidden ? T("Show") : T("Remove"))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .confirmationDialog(T("Remove this card from your home page?"), isPresented: $askRemove, titleVisibility: .visible) {
                Button(T("Hide")) { onHide() }
                Button(T("Remove permanently"), role: .destructive) { onRemove() }
                Button(T("Cancel"), role: .cancel) {}
            }
            .onChange(of: editing, initial: true) { _, now in
                if now {
                    // a slightly different pace per card, so they don't wiggle in lockstep
                    withAnimation(.easeInOut(duration: Double.random(in: 0.12...0.16)).repeatForever(autoreverses: true)) { wiggle = true }
                } else {
                    withAnimation(.easeOut(duration: 0.15)) { wiggle = false }
                }
            }
    }
}

/// Edit-mode drag to reorder: the dragged card swaps places live as it passes over
/// the others (like rearranging iPhone apps).
private struct ReorderModifier: ViewModifier {
    let enabled: Bool
    let key: String
    let section: [String]
    let layout: HomeLayoutStore
    @Binding var dragging: String?

    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag {
                    dragging = key
                    return NSItemProvider(object: key as NSString)
                }
                .onDrop(of: [.text], delegate: ReorderDropDelegate(target: key, section: section, layout: layout, dragging: $dragging))
        } else {
            content
        }
    }
}

private struct ReorderDropDelegate: DropDelegate {
    let target: String
    let section: [String]
    let layout: HomeLayoutStore
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target, section.contains(d) else { return }
        withAnimation(.spring(duration: 0.25)) { layout.move(d, onto: target, in: section) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

/// An unread-count pip. With `onMarkRead`, a long press opens a menu with
/// "Mark all read" (a tap still opens the card).
struct UnreadPip: View {
    let count: Int
    var color: Color = .dcAccent
    var fontSize: CGFloat = 12
    var onMarkRead: (() -> Void)? = nil
    var onOpen: (() -> Void)? = nil

    private var pip: some View {
        // Never truncate a count: on the Mac (drawn at 77%) a sub-point rounding of the
        // width it measured turned "236" into "2…".
        Text("\(count)").dcFont(size: fontSize, weight: .bold).foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color, in: Capsule())
    }

    var body: some View {
        if let onMarkRead {
            Menu {
                Button { onMarkRead() } label: { Label(T("Mark all read"), systemImage: "checkmark.circle") }
            } label: {
                pip.padding(6).contentShape(Rectangle())   // a bigger target than the pip itself
            } primaryAction: {
                onOpen?()
            }
            .menuStyle(.button).buttonStyle(.plain)
            .padding(-6)
        } else {
            pip
        }
    }
}
