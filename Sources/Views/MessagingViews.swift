import SwiftUI
import UIKit

// Shared helpers ------------------------------------------------------------

/// Wrap plain composer text as the minimal Trix-compatible HTML dcamp stores.
func plainToHTML(_ text: String) -> String {
    let esc = text
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
    let paras = esc.components(separatedBy: "\n").filter { !$0.isEmpty }
    return paras.map { "<p>\($0)</p>" }.joined()
}

/// One-line send composer used by chat and DMs (green Send, warm styling).
struct SendBar: View {
    var placeholder: String = "Message…"
    @Binding var text: String
    var sending: Bool
    var onSend: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...5)
                .dcFont(size: 15)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.dcLineStrong, lineWidth: 1))
            Button(action: onSend) {
                Text(T("Send"))
            }
            .buttonStyle(DCPrimaryButtonStyle())
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending ? 0.5 : 1)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.dcBg)
    }
}

/// A flat author-headed message row (chat + DM + comments), matching the web:
/// name + DECENT + machine badge on top, rendered body below.
struct LineRow: View {
    let author: Person?
    let html: String
    let createdAt: Int?
    var translated: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Avatar(person: author, size: 36, tappable: true)   // web shows a per-line avatar; native was missing it
            VStack(alignment: .leading, spacing: 5) {
                AuthorLine(person: author, date: createdAt)
                TranslatableText(original: html, translated: translated, paragraphSpacing: 4).dcFont(size: 15)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }
}

// Chat ----------------------------------------------------------------------

@MainActor
@Observable
final class ChatStore {
    var lines: [ChatLine] = []
    private var lastID = 0
    private let api = DcampAPI.shared
    private let realtime: RealtimeService = PollingRealtime()

    /// `focus` = a deep-linked chat line (summary citation / notification): load
    /// from that line forward, so it is on screen even when it's older than the
    /// latest 80 lines.
    func start(focus: Int? = nil) async {
        if let focus, focus > 0, let r = try? await api.chatLines(from: focus), !r.lines.isEmpty {
            lines = r.lines; lastID = max(r.lastId ?? 0, lines.map(\.id).max() ?? 0)
        } else {
            await reload()
        }
        realtime.start(interval: 3) { [weak self] in await self?.poll() ?? false }
    }
    func stop() { realtime.stop() }
    func reload() async {
        if let r = try? await api.chatLines() {
            lines = r.lines; lastID = r.lastId ?? lines.last?.id ?? 0
        }
    }
    /// true when new or still-streaming lines came in (keeps the poller fast)
    private func poll() async -> Bool {
        // A streaming @derek/@deepseek line keeps growing under the SAME id. The old
        // dedup-by-id append never updated it, so the partial line was frozen. Re-fetch
        // from just before the lowest streaming id and MERGE by id (update + append).
        let streamingMin = lines.filter { ($0.streaming ?? 0) != 0 }.map(\.id).min()
        let since = streamingMin.map { $0 - 1 } ?? lastID
        guard let r = try? await api.chatLines(since: since) else { return false }
        // Update in place + append, keeping the server's time order. Never re-sort by
        // id: imported history has ids running BACKWARDS in time, so after a deep-link
        // load (`from`, months of history) an id sort shuffled the whole room.
        if !r.lines.isEmpty {
            let index = Dictionary(lines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            var updated = lines
            for line in r.lines {
                if let i = index[line.id] { updated[i] = line } else { updated.append(line) }
            }
            lines = updated
        }
        lastID = max(lastID, r.lastId ?? lines.last?.id ?? lastID)
        return !r.lines.isEmpty
    }
    var sendError: String?
    func send(html: String) async -> Bool {
        guard !PlainText.strip(html).isEmpty else { return false }
        UserActivity.touch()
        do { try await api.chatPost(bodyHTML: html); await reload(); return true }
        catch { sendError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; return false }
    }
}

struct ChatView: View {
    /// A chat line to open at (from `#/chat?m=<id>` links), else the latest lines.
    var focusLine: Int? = nil
    @Environment(SessionStore.self) private var session
    @State private var highlighted: Int?
    @State private var store = ChatStore()
    @State private var editingLine: ChatLine?
    @State private var didInitialScroll = false
    // Owned as @State so it survives the 3s poll re-renders — a fresh ComposerModel
    // each render would have a nil webView, so Send would read empty and no-op.
    @State private var composerModel = ComposerModel()
    private let api = DcampAPI.shared

    private func copyChatLink(_ id: Int) {
        UIPasteboard.general.string = "https://decentespresso.com/support/dcamp/#/chat?m=\(id)"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        SummarizeBar(kind: .chat).padding(.bottom, 4)
                        VStack(spacing: 0) {
                            ForEach(store.lines) { line in
                                // Chat lines have NO reactions on the web (boosts are messages/comments only).
                                HStack(alignment: .top) {
                                    LineRow(author: line.author, html: line.html, createdAt: line.createdAt, translated: line.bodyTr)
                                    if session.isAdmin {
                                        Menu {
                                            Button { editingLine = line } label: { Label(T("Edit"), systemImage: "pencil") }
                                            Button(role: .destructive) { Task { await api.chatDelete(id: line.id); await store.reload() } } label: { Label(T("Delete"), systemImage: "trash") }
                                        } label: { Image(systemName: "ellipsis").foregroundStyle(Color.dcMuted).padding(4) }
                                    }
                                }
                                .padding(.bottom, 4)
                                .background(highlighted == line.id ? Color.yellow.opacity(0.25) : Color.clear)
                                .id(line.id)
                                .contextMenu {
                                    Button { copyChatLink(line.id) } label: { Label(T("Link to this"), systemImage: "link") }
                                }
                                Divider().background(Color.dcLine)
                            }
                        }
                        .dcCard(padding: 8)
                    }
                    .padding(18)
                    .dcColumn()
                }
                // Open directly at the most recent line (no scroll from the top);
                // only animate to the bottom for NEW lines after the first fill.
                .defaultScrollAnchor(focusLine == nil ? .bottom : .top)
                .onChange(of: store.lines.count) {
                    guard let last = store.lines.last else { return }
                    if !didInitialScroll, let f = focusLine, store.lines.contains(where: { $0.id == f }) {
                        didInitialScroll = true
                        highlighted = f
                        Task {
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            proxy.scrollTo(f, anchor: .top)
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                            withAnimation(.easeOut(duration: 0.6)) { highlighted = nil }
                        }
                    } else if didInitialScroll {
                        // Opened at a linked line: don't yank the reader away to new lines.
                        if focusLine == nil { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    } else {
                        didInitialScroll = true
                    }
                }
            }
            if session.canPost {
                InlineComposer(placeholder: T("Message the room… (rich text, @mention)"), model: composerModel, draftKey: "chat:main") { html in
                    await store.send(html: html)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "lock").foregroundStyle(Color.dcMuted)
                    Text(T("You have read-only access — chat is for current Decent machine owners."))
                        .font(.footnote).foregroundStyle(Color.dcMuted)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.dcBg)
            }
        }
        .background(Color.dcBg)
        .navigationTitle(T("Chat Room"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(T("Couldn’t send"), isPresented: Binding(get: { store.sendError != nil }, set: { if !$0 { store.sendError = nil } })) {
            Button(T("OK")) { store.sendError = nil }
        } message: { Text(store.sendError ?? "") }
        .rootSheet(item: $editingLine) { line in
            ComposeView(mode: .editChat(line: line)) { _ in Task { await store.reload() } }
        }
        .task { await store.start(focus: focusLine) }
        .onDisappear { store.stop() }
    }
}

// Direct messages -----------------------------------------------------------

struct DMListView: View {
    @Binding var path: [Dest]
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(SessionStore.self) private var session
    @State private var convos: [DMConversation] = []
    @State private var loading = false
    @State private var composing = false
    @State private var pendingConvo: Int?
    @State private var selected: Int?      // iPad two-pane selection
    @State private var query = ""          // name filter (participant name)
    @State private var offset = 0
    @State private var hasMore = true
    @State private var searchTask: Task<Void, Never>?
    private let api = DcampAPI.shared
    private let pageSize = 30

    private var twoPane: Bool { hSize == .regular }

    /// Client-side name filter — instant, and works even before the server's `q`
    /// param is deployed. Matches participants OTHER than me (else my own name
    /// matches every conversation). The server `q` still runs too, so a deployed
    /// server can search the full history beyond what's been scrolled in.
    private var displayConvos: [DMConversation] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return convos }
        let myID = session.me?.id
        return convos.filter { c in
            c.members.contains { $0.id != myID && $0.name.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        Group {
            if twoPane {
                HStack(spacing: 0) {
                    listColumn.frame(width: 340)
                    Divider()
                    if let c = selected {
                        DMThreadView(convoID: c).id(c)
                    } else {
                        ContentUnavailableView(T("Select a conversation"), systemImage: "envelope")
                            .frame(maxWidth: .infinity)
                    }
                }
            } else {
                listColumn
            }
        }
        .background(Color.dcBg)
        .navigationTitle(T("Messages"))
        .navigationBarTitleDisplayMode(.inline)
        .rootSheet(isPresented: $composing, onDismiss: {
            if let c = pendingConvo { pendingConvo = nil; open(c) }
        }) {
            NewDMView { convoID in pendingConvo = convoID }
        }
        .task { if convos.isEmpty { await reload() } }
    }

    private var listColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(T("Direct Messages")).dcFont(size: 22, weight: .heavy).foregroundStyle(Color.dcInk)
                    Spacer()
                    Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.plain).foregroundStyle(Color.dcAccent)
                }
                filterField
                if displayConvos.isEmpty && !loading {
                    ContentUnavailableView(
                        query.isEmpty ? T("No messages yet") : T("No matches"),
                        systemImage: query.isEmpty ? "envelope" : "magnifyingglass",
                        description: Text(query.isEmpty ? T("Start a private conversation.")
                                                        : T("No conversations with a participant matching your filter.")))
                        .padding(.top, 30)
                } else {
                    // LazyVStack (not VStack) so each row's onAppear fires when it
                    // actually scrolls into view — a plain VStack renders every row up
                    // front, so the last-row trigger fired during the initial load
                    // (guarded) and never again, stalling the list at page 1.
                    LazyVStack(spacing: 0) {
                        ForEach(displayConvos) { c in
                            Button { open(c.id) } label: {
                                DMConversationRow(convo: c)
                                    .background(twoPane && selected == c.id ? Color.dcAccent.opacity(0.08) : .clear)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    Task { await api.dmArchive(convoID: c.id); await reload() }
                                } label: { Label(T("Archive"), systemImage: "archivebox") }
                            }
                            // Fill the list in as the last row scrolls into view.
                            .onAppear { if c.id == displayConvos.last?.id { Task { await loadMore() } } }
                            Divider().background(Color.dcLine)
                        }
                        if loading && !convos.isEmpty {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                        }
                    }
                    .dcCard(padding: 4)
                }
            }
            .padding(18)
        }
        .scrollContentBackground(.hidden)
        .background(Color.dcBg)
        .refreshable { await reload() }
    }

    /// Filter box: type a name to show only conversations that person is in.
    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.dcMuted).dcFont(size: 14)
            TextField(T("Filter by name"), text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .dcFont(size: 15)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.dcMuted) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dcLineStrong, lineWidth: 1))
        .onChange(of: query) { _, _ in
            // Debounce so we re-query the server ~300ms after typing stops.
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled { return }
                await reload()
            }
        }
    }

    private func open(_ id: Int) {
        if twoPane { selected = id } else { path.append(.dm(id)) }
    }

    /// First page (initial load, pull-to-refresh, or filter change).
    private func reload() async {
        loading = true; defer { loading = false }
        let r = try? await api.dmConversations(offset: 0, limit: pageSize, q: query.trimmingCharacters(in: .whitespaces))
        convos = r?.conversations ?? []
        offset = convos.count
        hasMore = r?.hasMore ?? false
    }

    /// Append the next page as the last row scrolls in.
    private func loadMore() async {
        guard !loading, hasMore else { return }
        loading = true; defer { loading = false }
        guard let r = try? await api.dmConversations(offset: offset, limit: pageSize, q: query.trimmingCharacters(in: .whitespaces)) else { return }
        // Newest-first: a conversation that got a message since the last page repeats here.
        let have = Set(convos.map(\.id))
        convos.append(contentsOf: r.conversations.filter { !have.contains($0.id) })
        offset += r.conversations.count
        hasMore = r.hasMore
    }
}

struct DMConversationRow: View {
    let convo: DMConversation
    var body: some View {
        HStack(spacing: 12) {
            Avatar(person: convo.lead, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(convo.title).dcFont(size: 16, weight: .bold).foregroundStyle(Color.dcInk).lineLimit(1)
                Text(PlainText.strip(convo.last ?? "")).dcFont(size: 14).foregroundStyle(Color.dcInkSoft).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(RelativeTime.string(convo.lastAt)).dcFont(size: 12).foregroundStyle(Color.dcMuted)
                if convo.unreadCount > 0 {
                    Text("\(convo.unreadCount)").dcFont(size: 12, weight: .bold).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.dcAccent, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

@MainActor
@Observable
final class DMThreadStore {
    var thread = DMThread()
    /// More history before the oldest message loaded (the first load's `has_more`,
    /// then each older page's). Polls only refresh the newest window.
    private(set) var hasOlder = false
    private(set) var loadingOlder = false
    private var convoID = 0
    private let api = DcampAPI.shared
    private let realtime: RealtimeService = PollingRealtime()

    func start(convoID: Int) async {
        self.convoID = convoID
        if let t = try? await api.dmThread(convoID: convoID) {
            thread = t
            hasOlder = (t.hasMore ?? 0) != 0
        }
        realtime.start(interval: 6) { [weak self] in await self?.pollTick() ?? false }
    }
    func stop() { realtime.stop() }
    func reload() async { if let t = try? await api.dmThread(convoID: convoID) { apply(t) } }
    /// A timed refresh: tells the server how idle we are; true when a new message came in.
    private func pollTick() async -> Bool {
        let before = thread.maxId ?? thread.messages.last?.id
        guard let t = try? await api.dmThread(convoID: convoID, idle: UserActivity.idleSeconds) else { return false }
        apply(t)
        return (t.maxId ?? t.messages.last?.id) != before
    }

    /// Take a fresh newest window without dropping the history paged in above it.
    private func apply(_ window: DMThread) {
        let merged = Self.merge(loaded: thread.messages, window: window.messages)
        if merged.dropped { hasOlder = (window.hasMore ?? 0) != 0 }
        thread = window
        thread.messages = merged.messages
    }

    /// The loaded messages before the new window, then the window (server order; ids
    /// can run backwards in time, so never sort, gotcha 13). With no overlap (more
    /// than a window's worth arrived at once) there would be a gap: keep the window only.
    static func merge(loaded: [DMMessage], window: [DMMessage]) -> (messages: [DMMessage], dropped: Bool) {
        let ids = Set(window.map(\.id))
        guard let firstShared = loaded.firstIndex(where: { ids.contains($0.id) }) else {
            return (window, !loaded.isEmpty)
        }
        return (Array(loaded[..<firstShared]) + window, false)
    }

    /// Page in the next older batch above the oldest message. Returns whether any came.
    @discardableResult
    func loadOlder() async -> Bool {
        guard hasOlder, !loadingOlder, let oldest = thread.messages.first, let ca = oldest.createdAt else { return false }
        loadingOlder = true
        defer { loadingOlder = false }
        guard let page = try? await api.dmThread(convoID: convoID, before: (ca, oldest.id)) else { return false }
        hasOlder = (page.hasMore ?? 0) != 0
        let have = Set(thread.messages.map(\.id))
        let older = page.messages.filter { !have.contains($0.id) }
        thread.messages.insert(contentsOf: older, at: 0)
        return !older.isEmpty
    }
    var sendError: String?
    func send(html: String) async -> Bool {
        guard !PlainText.strip(html).isEmpty else { return false }
        UserActivity.touch()
        do { try await api.dmSend(convoID: convoID, bodyHTML: html); await reload(); return true }
        catch { sendError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; return false }
    }
}

struct DMThreadView: View {
    let convoID: Int
    /// Open at this message (a search result), paging history in until it's loaded.
    var focusMessage: Int? = nil
    @State private var store = DMThreadStore()
    @State private var topID: Int?           // the topmost visible message (scroll position)
    @State private var flashID: Int?         // the search result, highlighted briefly
    @State private var showInvite = false
    @State private var didInitialScroll = false
    // Owned as @State so it survives the 6s poll re-renders (see ChatView) — else a
    // fresh ComposerModel per render has a nil webView and Send reads empty → no-op.
    @State private var composerModel = ComposerModel()
    private let api = DcampAPI.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Plain VStack (not lazy): LazyVStack + defaultScrollAnchor(.bottom)
                    // loops forever placing subviews (100% CPU update storm) once the
                    // thread overflows the viewport — ChatView's VStack+anchor works.
                    VStack(spacing: 10) {
                        if store.loadingOlder {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        ForEach(store.thread.messages) { m in
                            DMBubble(message: m, showSender: store.thread.members.count > 2)
                                .background(flashID == m.id ? Color.dcAccent.opacity(0.15) : .clear,
                                            in: RoundedRectangle(cornerRadius: 14))
                                .animation(.easeOut(duration: 0.6), value: flashID)
                                .id(m.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(16)
                    .dcColumn()
                }
                .scrollPosition(id: $topID, anchor: .top)
                // Open directly at the most recent message (no visible scroll from
                // the top); only animate to the bottom for NEW messages after that.
                .defaultScrollAnchor(.bottom)
                // Follow new messages at the END only: paging history in at the top
                // changes the count too, and must not yank the view to the bottom.
                .onChange(of: store.thread.messages.last?.id) {
                    guard let last = store.thread.messages.last else { return }
                    if didInitialScroll {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    } else {
                        didInitialScroll = true      // first fill: already at the bottom via the anchor
                    }
                }
                // Scrolled to the top: page in older messages, keeping the same message
                // at the top so the view doesn't jump (like the web's loadOlder).
                .onChange(of: topID) { _, id in
                    guard let id, focusMessage == nil || flashID != nil,
                          store.thread.messages.prefix(2).contains(where: { $0.id == id }) else { return }
                    Task {
                        if await store.loadOlder() { topID = id }
                    }
                }
                .task(id: store.thread.messages.isEmpty) {
                    // A search result: page back until its message is loaded, then show it.
                    guard let target = focusMessage, !store.thread.messages.isEmpty, flashID == nil else { return }
                    while !store.thread.messages.contains(where: { $0.id == target }), store.hasOlder {
                        guard await store.loadOlder() else { break }
                    }
                    guard store.thread.messages.contains(where: { $0.id == target }) else { flashID = -1; return }
                    try? await Task.sleep(for: .milliseconds(100))
                    proxy.scrollTo(target, anchor: .center)
                    flashID = target
                    try? await Task.sleep(for: .seconds(2))
                    flashID = -1        // done: the highlight fades; -1 also lets top-paging run
                }
            }
            InlineComposer(placeholder: T("Write a direct message… (rich text, @mention)"), model: composerModel, draftKey: "dm:\(convoID)") { html in
                await store.send(html: html)
            }
        }
        .background(Color.dcBg)
        .navigationTitle(store.thread.members.map(\.name).joined(separator: ", "))
        .navigationBarTitleDisplayMode(.inline)
        .alert(T("Couldn’t send"), isPresented: Binding(get: { store.sendError != nil }, set: { if !$0 { store.sendError = nil } })) {
            Button(T("OK")) { store.sendError = nil }
        } message: { Text(store.sendError ?? "") }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showInvite = true } label: { Label(T("Add people"), systemImage: "person.badge.plus") }
                    if store.thread.members.count > 1 {
                        Menu(T("Remove")) {
                            ForEach(store.thread.members) { p in
                                Button(p.name) { Task { await api.dmRemove(convoID: convoID, personID: p.id); await store.reload() } }
                            }
                        }
                    }
                } label: { Image(systemName: "person.2") }
            }
        }
        .rootSheet(isPresented: $showInvite) {
            PeopleSearchSheet(title: T("Invite")) { r in
                await api.dmInvite(convoID: convoID, participantIDs: [r.id], days: 30)
                await store.reload()
                return nil
            }
        }
        .task(id: convoID) { await store.start(convoID: convoID) }
        .onDisappear { store.stop() }
    }
}

/// iMessage-style DM bubble (own = blue/right, others = grey/left), matching the
/// dcamp web DM thread.
struct DMBubble: View {
    let message: DMMessage
    var showSender: Bool = false          // group conversations (>2 people)

    // Bigger avatars where there's room (iPad / Mac Catalyst = .pad idiom); keep the
    // compact size on iPhone, where screen width is limited.
    private var avatarSize: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 28 : 56 }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.isMine {
                Spacer(minLength: 44)
                bubble
                Avatar(person: message.sender, size: avatarSize, tappable: true)
            } else {
                Avatar(person: message.sender, size: avatarSize, tappable: true)
                bubble
                Spacer(minLength: 44)
            }
        }
    }

    private var senderTint: Color { Color(hex: message.sender?.avatarColor) ?? Color.dcAccent }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showSender, !message.isMine, let name = message.sender?.name, !name.isEmpty {
                Text(name).dcFont(size: 11, weight: .bold).foregroundStyle(senderTint)
            }
            TranslatableText(original: message.html, translated: message.bodyTr, paragraphSpacing: 6)
                .dcFont(size: 15)
                .foregroundStyle(message.isMine ? Color.white : Color.dcInk)
                .environment(\.dcLinkOverride, message.isMine ? Color.white : nil)   // blue links vanish on the blue bubble
            Text(RelativeTime.string(message.createdAt))
                .dcFont(size: 11)
                .foregroundStyle(message.isMine ? Color.white.opacity(0.75) : Color.dcMuted)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(
            message.isMine ? Color.dcLink : (showSender ? senderTint.opacity(0.14) : Color.dcBubbleOther),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }
}

/// Reusable people search list. `onPick` does the async work (create/invite) and
/// returns an error string on failure; the sheet dismisses on success.
struct PeopleSearchSheet: View {
    var title: String
    var onPick: (Recipient) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Recipient] = []
    @State private var busy = false
    @State private var error: String?
    private let api = DcampAPI.shared

    var body: some View {
        NavigationStack {
            List(results) { r in
                Button {
                    busy = true
                    Task { if let e = await onPick(r) { error = e; busy = false } else { dismiss() } }
                } label: {
                    HStack(spacing: 10) {
                        Avatar(person: r.person, size: 30)
                        Text(r.name).foregroundStyle(Color.dcInk)
                        Spacer()
                        if busy { ProgressView() } else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.dcMuted) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(busy)
            }
            .overlay {
                if results.isEmpty {
                    ContentUnavailableView(T("Find someone"), systemImage: "person.2",
                                           description: Text(T("Search people by name.")))
                }
            }
            .searchable(text: $query, prompt: Text(T("Search people")))
            .onChange(of: query) { _, q in Task { await runSearch(q) } }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } } }
            .alert(T("Something went wrong"), isPresented: .constant(error != nil)) {
                Button(T("OK")) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func runSearch(_ q: String) async {
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = []; return }
        if let r = try? await api.pingRecipients(query: q) { results = r }
    }
}

/// New DM — multi-select people (chips) then start a 1:1 or group conversation.
struct NewDMView: View {
    var onCreated: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Recipient] = []
    @State private var selected: [Recipient] = []
    @State private var busy = false
    @State private var error: String?
    private let api = DcampAPI.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !selected.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selected) { r in
                                HStack(spacing: 4) {
                                    Text(r.name).dcFont(size: 13, weight: .semibold)
                                    Image(systemName: "xmark.circle.fill").dcFont(size: 12)
                                }
                                .foregroundStyle(Color.dcAccentInk)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Color.dcAccent.opacity(0.12), in: Capsule())
                                .onTapGesture { selected.removeAll { $0.id == r.id } }
                            }
                        }.padding(10)
                    }
                    Divider()
                }
                List(results) { r in
                    Button { toggle(r) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected(r) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected(r) ? Color.dcAccent : Color.dcMuted)
                            Avatar(person: r.person, size: 30)
                            Text(r.name).foregroundStyle(Color.dcInk)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .overlay {
                    if results.isEmpty {
                        ContentUnavailableView(T("Find people"), systemImage: "person.2",
                                               description: Text(T("Search by name; pick one or more.")))
                    }
                }
            }
            .searchable(text: $query, prompt: Text(T("Search people")))
            .onChange(of: query) { _, q in Task { await run(q) } }
            .navigationTitle(selected.count > 1 ? T("New group message") : T("New message"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Start")) { start() }.disabled(selected.isEmpty || busy).fontWeight(.semibold)
                }
            }
            .alert(T("Something went wrong"), isPresented: .constant(error != nil)) {
                Button(T("OK")) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func isSelected(_ r: Recipient) -> Bool { selected.contains { $0.id == r.id } }
    private func toggle(_ r: Recipient) {
        if isSelected(r) { selected.removeAll { $0.id == r.id } } else { selected.append(r) }
    }
    private func run(_ q: String) async {
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = []; return }
        if let r = try? await api.pingRecipients(query: q) { results = r }
    }
    private func start() {
        busy = true
        Task {
            do { onCreated(try await api.dmCreate(participantIDs: selected.map(\.id))); dismiss() }
            catch { self.error = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; busy = false }
        }
    }
}
