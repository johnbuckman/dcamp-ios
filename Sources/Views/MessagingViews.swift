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

/// The quote dcamp.js commitQuote inserts: "@Author wrote:" (a mention, then a link
/// to the source) above a blockquote of the quoted text as plain text.
enum QuoteHTML {
    @MainActor static func make(_ html: String, aid: Int?, aname: String?, src: String?) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
        }
        let body = "<blockquote>" + esc(PlainText.strip(html))
            .replacingOccurrences(of: "\n+", with: "<br>", options: .regularExpression) + "</blockquote>"
        guard let aid, let aname, !aname.isEmpty else { return body }
        let wrote = (src?.isEmpty == false) ? "<a href=\"\(esc(src!))\">\(esc(T("wrote"))):</a>" : "\(esc(T("wrote"))):"
        return "<a href=\"#/p/\(aid)\">@\(esc(aname))</a> \(wrote)<br>" + body
    }
}

/// The blinking block after a bot reply that is still being written (the web's
/// `.streaming .content::after`).
struct StreamingCaret: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let on = Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            RoundedRectangle(cornerRadius: 1).frame(width: 7, height: 16).opacity(on ? 0.55 : 0)
        }
        // A blinking view is fully transparent half the time, which hides it from
        // VoiceOver; a steady representation says it's still being written.
        .accessibilityRepresentation { Text(T("Writing…")) }
        .accessibilityIdentifier("streaming-caret")
    }
}

/// How chat lines group (dcamp.js viewChat append): a line by the same author as
/// the one before continues it (no avatar, name or divider), and a time is shown
/// only when it reads differently from the last one shown.
struct ChatGroupedLine: Identifiable {
    let line: ChatLine
    let continuation: Bool
    let showTime: Bool
    var id: Int { line.id }

    @MainActor static func group(_ lines: [ChatLine]) -> [ChatGroupedLine] {
        var out: [ChatGroupedLine] = []
        var prevAuthor: Int?
        var prevWhen = ""
        for l in lines {
            let cont = prevAuthor != nil && prevAuthor == l.author?.id
            let when = RelativeTime.string(l.createdAt)
            out.append(ChatGroupedLine(line: l, continuation: cont, showTime: when != prevWhen))
            prevAuthor = l.author?.id
            prevWhen = when
        }
        return out
    }
}

/// A flat author-headed message row (chat + DM + comments), matching the web:
/// name + DECENT + machine badge on top, rendered body below.
struct LineRow: View {
    let author: Person?
    let html: String
    let createdAt: Int?
    var translated: String? = nil
    /// Same author as the line above: no avatar or name (chat grouping).
    var continuation = false
    var showTime = true
    var streaming = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if continuation { Color.clear.frame(width: 36, height: 1) }
            else { Avatar(person: author, size: 36, tappable: true) }   // web shows a per-line avatar
            VStack(alignment: .leading, spacing: 5) {
                if !continuation { AuthorLine(person: author, date: showTime ? createdAt : nil) }
                TranslatableText(original: html, translated: translated, paragraphSpacing: 4).dcFont(size: 15)
                if streaming { StreamingCaret().foregroundStyle(Color.dcInk) }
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
        followStreaming()
    }
    func stop() { realtime.stop(); streamTask?.cancel(); streamTask = nil }
    func reload() async {
        if let r = try? await api.chatLines() {
            lines = r.lines; lastID = r.lastId ?? lines.last?.id ?? 0
        }
        followStreaming()
    }
    /// While a bot reply is being written, poll every 0.8 s so it types itself out
    /// (dcamp.js startChatStream); back to the normal pace once it's done.
    private var streamTask: Task<Void, Never>?
    private func followStreaming() {
        guard streamTask == nil, lines.contains(where: { ($0.streaming ?? 0) != 0 }) else { return }
        streamTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled else { return }
                _ = await self.poll()
                if !self.lines.contains(where: { ($0.streaming ?? 0) != 0 }) { break }
            }
            // A cancelled loop (stop()) leaves the handle alone: a restart may own it now.
            if !Task.isCancelled { self?.streamTask = nil }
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
        followStreaming()
        return !r.lines.isEmpty
    }
    var sendError: String?
    func send(html: String) async -> Bool {
        guard PlainText.hasContent(html) else { return false }   // a photo-only message counts
        UserActivity.touch()
        do { try await api.chatPost(bodyHTML: html); await reload(); return true }
        catch { sendError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; return false }
    }
}

struct ChatView: View {
    @State private var actionError: String?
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

    private func deleteLine(_ id: Int) {
        Task {
            do { try await api.chatDelete(id: id); await store.reload() }
            catch { actionError = DMListView.message(error) }
        }
    }

    /// Quote a whole line into the composer, as shown (translated when it is). Like
    /// the web, a chat or DM quote names the author but links no source.
    private func quote(_ line: ChatLine) {
        let shown = (line.bodyTr?.isEmpty == false) ? line.bodyTr! : line.html
        composerModel.insertQuote(QuoteHTML.make(shown, aid: line.author?.id, aname: line.author?.name, src: nil))
    }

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
                            ForEach(ChatGroupedLine.group(store.lines)) { g in
                                let line = g.line
                                // A divider only between authors (dcamp.css .chat-line.cont).
                                if g.continuation == false, line.id != store.lines.first?.id {
                                    Divider().background(Color.dcLine)
                                }
                                // Chat lines have NO reactions on the web (boosts are messages/comments only).
                                HStack(alignment: .top) {
                                    LineRow(author: line.author, html: line.html, createdAt: line.createdAt, translated: line.bodyTr,
                                            continuation: g.continuation, showTime: g.showTime,
                                            streaming: (line.streaming ?? 0) != 0)
                                    if session.isAdmin {
                                        Menu {
                                            Button { editingLine = line } label: { Label(T("Edit"), systemImage: "pencil") }
                                            Button(role: .destructive) { deleteLine(line.id) } label: { Label(T("Delete"), systemImage: "trash") }
                                        } label: {   // full-size tap target (see ThreadDetailView.commentMenu)
                                            Image(systemName: "ellipsis").foregroundStyle(Color.dcMuted)
                                                .frame(minWidth: 44, minHeight: 32).contentShape(Rectangle())
                                        }
                                        .fixedSize()
                                    }
                                }
                                .padding(.top, g.continuation ? 0 : 6)
                                .padding(.bottom, 4)
                                .background(highlighted == line.id ? Color.yellow.opacity(0.25) : Color.clear)
                                .id(line.id)
                                .contextMenu {
                                    if session.canPost {
                                        Button { quote(line) } label: { Label(T("Quote & reply"), systemImage: "quote.opening") }
                                    }
                                    Button { copyChatLink(line.id) } label: { Label(T("Link to this"), systemImage: "link") }
                                }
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
                        .dcFont(.footnote).foregroundStyle(Color.dcMuted)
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
        .errorAlert(T("Couldn’t delete"), message: $actionError)
    }
}

// Direct messages -----------------------------------------------------------

struct DMListView: View {
    @State private var actionError: String?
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
    @State private var confirmMarkAll = false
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
        // Coming back to the list (or, on iPad, opening another conversation) refreshes
        // it, like the web: reading a conversation clears its unread pip, and a sent
        // message moves it to the top. Before, the list only loaded when empty.
        .task {
            if convos.isEmpty { await reload() } else { await refresh() }
            reopenLast()
        }
        .errorAlert(T("Couldn’t archive"), message: $actionError)
        .task(id: selected) {
            guard selected != nil else { return }
            // Let the opened thread record the read; a newer selection cancels this one.
            guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            await refresh()
        }
    }

    /// The last conversation you had open, reopened when the list shows beside it
    /// (dcamp.js select(): auto-open dcamp_last_dm if it's still in the list).
    static var lastOpened: Int? {
        get {
            let v = UserDefaults.standard.object(forKey: "dcamp_last_dm")
            return (v as? Int) ?? (v as? String).flatMap { Int($0) }
        }
        set { UserDefaults.standard.set(newValue, forKey: "dcamp_last_dm") }
    }
    private func reopenLast() {
        guard twoPane, selected == nil, let last = Self.lastOpened, convos.contains(where: { $0.id == last }) else { return }
        selected = last
    }

    private var listTitle: some View {
        Text(T("Direct Messages")).dcFont(size: 22, weight: .heavy).foregroundStyle(Color.dcInk)
    }
    @ViewBuilder private var listActions: some View {
        if convos.contains(where: { $0.unreadCount > 0 }) {
            Button { confirmMarkAll = true } label: {
                Label(T("Mark all read"), systemImage: "checkmark.circle").dcFont(size: 14, weight: .semibold)
            }
            .buttonStyle(.plain).foregroundStyle(Color.dcAccent).padding(.trailing, 10)
        }
        if session.canPost {   // read-only members can't start one (web parity)
            Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.plain).foregroundStyle(Color.dcAccent)
        }
    }

    private var listColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // One line when it fits; at large text sizes the actions go under the title
                // (side by side they squeezed both into mid-word breaks: "Dire/ct", "Mar/k").
                ViewThatFits(in: .horizontal) {
                    HStack { listTitle; Spacer(); listActions }
                    VStack(alignment: .leading, spacing: 8) { listTitle; HStack(spacing: 16) { listActions } }
                }
                .confirmationDialog(T("Mark all your direct messages as read?"), isPresented: $confirmMarkAll, titleVisibility: .visible) {
                    Button(T("Mark all read")) {
                        for i in convos.indices { convos[i].unread = 0 }
                        Task { await api.markAllDMsRead() }
                    }
                    Button(T("Cancel"), role: .cancel) {}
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
                                    Task {
                                        do { try await api.dmArchive(convoID: c.id); await reload() }
                                        catch { actionError = Self.message(error) }
                                    }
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

    /// The server's message for a failed action, else the system's.
    static func message(_ error: Error) -> String {
        (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
    }

    private func open(_ id: Int) {
        // Opening a conversation reads it (the server sets last_read_at when the
        // thread loads), so clear its badge here too instead of waiting for a reload.
        if let i = convos.firstIndex(where: { $0.id == id }) { convos[i].unread = 0 }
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

    /// Re-fetch the newest page and merge it in without losing pages already scrolled
    /// in: fresh rows replace their old copies and go to the top, in server order.
    private func refresh() async {
        guard !loading else { return }
        guard let r = try? await api.dmConversations(offset: 0, limit: pageSize, q: query.trimmingCharacters(in: .whitespaces)) else { return }
        convos = Self.mergeFirstPage(r.conversations, into: convos)
        if offset < r.conversations.count { offset = r.conversations.count; hasMore = r.hasMore }
    }

    /// The newest page first, in server order, then the rest already loaded, without
    /// the conversations the page brought back up.
    static func mergeFirstPage(_ fresh: [DMConversation], into existing: [DMConversation]) -> [DMConversation] {
        let ids = Set(fresh.map(\.id))
        return fresh + existing.filter { !ids.contains($0.id) }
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
            DMAvatarStack(members: convo.members)
            VStack(alignment: .leading, spacing: 2) {
                Text(convo.title).dcFont(size: 16, weight: .bold).foregroundStyle(Color.dcInk).lineLimit(1)
                Text(convo.preview).dcFont(size: 14).foregroundStyle(Color.dcInkSoft).lineLimit(1)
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

/// Up to three members' avatars, overlapping (dcamp.css .dm-avs).
struct DMAvatarStack: View {
    let members: [Person]
    var body: some View {
        let shown = Array(members.prefix(3))
        let size: CGFloat = shown.count > 1 ? 34 : 44
        HStack(spacing: -10) {
            ForEach(shown) { p in
                Avatar(person: p, size: size)
                    .overlay(Circle().stroke(Color.dcPanel, lineWidth: 2))
            }
        }
        .frame(minWidth: 44, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown.map(\.name).joined(separator: ", "))
        .accessibilityIdentifier("dm-avatars")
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
    /// The last older-page load failed (shown as a "Try again" row at the top).
    private(set) var olderFailed = false
    /// The conversation couldn't be loaded at all.
    var loadError: String?
    private var convoID = 0
    private let api = DcampAPI.shared
    private let realtime: RealtimeService = PollingRealtime()
    /// The thread's `mark` (time of its latest edit/delete) already applied. A refresh
    /// only replaces the newest window, so when the mark moves, the history paged in
    /// above it is brought up to date through dm_changes.
    private var knownMark = 0
    private var changesTask: Task<Void, Never>?

    func start(convoID: Int) async {
        // Coming back to this conversation (a pushed screen popped, the app came
        // back): merge the fresh window in, keeping the history already paged in.
        let returning = self.convoID == convoID && !thread.messages.isEmpty
        self.convoID = convoID
        do {
            let t = try await api.dmThread(convoID: convoID)
            if returning { apply(t) } else { thread = t; hasOlder = (t.hasMore ?? 0) != 0; knownMark = t.mark ?? 0 }
            loadError = nil
        } catch {
            if thread.messages.isEmpty { loadError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription }
        }
        realtime.start(interval: 6) { [weak self] in await self?.pollTick() ?? false }
        followStreaming()
    }
    func stop() { realtime.stop(); streamTask?.cancel(); streamTask = nil }
    func reload() async { if let t = try? await api.dmThread(convoID: convoID) { apply(t) } }

    /// While a bot reply is being written, refresh every 0.8 s so it types itself
    /// out (dcamp.js startStreamTimer); the normal pace resumes when it's done.
    private var streamTask: Task<Void, Never>?
    private var isStreaming: Bool { thread.messages.contains { ($0.streaming ?? 0) != 0 } }
    private func followStreaming() {
        guard streamTask == nil, isStreaming else { return }
        streamTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled else { return }
                await self.reload()
                if !self.isStreaming { break }
            }
            // A cancelled loop (stop()) leaves the handle alone: a restart may own it now.
            if !Task.isCancelled { self?.streamTask = nil }
        }
    }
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
        // First fill (the first load failed) or a gap: the window is all we have.
        if merged.dropped || thread.messages.isEmpty { hasOlder = (window.hasMore ?? 0) != 0 }
        if !window.messages.isEmpty { loadError = nil }
        thread = window
        thread.messages = merged.messages
        followStreaming()
        if let m = window.mark, m > knownMark { pullChanges() }
    }

    /// Apply the edits and deletes made since `knownMark` to every loaded message.
    private func pullChanges() {
        guard changesTask == nil else { return }
        let since = knownMark, convo = convoID
        changesTask = Task { [weak self] in
            defer { self?.changesTask = nil }
            guard let self, let c = try? await self.api.dmChanges(convoID: convo, since: since),
                  self.convoID == convo else { return }
            self.apply(changes: c)
        }
    }
    func apply(changes c: DMChanges) {
        if let m = c.mark, m > knownMark { knownMark = m }
        let gone = Set(c.deleted)
        if !gone.isEmpty { thread.messages.removeAll { gone.contains($0.id) } }
        for e in c.edited {
            guard let i = thread.messages.firstIndex(where: { $0.id == e.id }) else { continue }
            thread.messages[i].body = e.body
            thread.messages[i].editedAt = e.editedAt
            thread.messages[i].lang = e.lang
            thread.messages[i].bodyTr = e.bodyTr
        }
    }

    /// Your edit was saved: show it now (the next refresh would too).
    func edited() async {
        await reload()
        if let c = try? await api.dmChanges(convoID: convoID, since: knownMark) { apply(changes: c) }
    }
    var actionError: String?
    func delete(_ id: Int) async {
        do {
            try await api.dmDelete(id: id)
            thread.messages.removeAll { $0.id == id }
            await reload()
        } catch { actionError = DMListView.message(error) }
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
        let page: DMThread
        do { page = try await api.dmThread(convoID: convoID, before: (ca, oldest.id)) }
        catch { olderFailed = true; return false }
        olderFailed = false
        // A poll replaced the list meanwhile (more than a window arrived): this page
        // belonged above the old top, so inserting it now would leave a gap.
        guard thread.messages.first?.id == oldest.id else { return false }
        hasOlder = (page.hasMore ?? 0) != 0
        let have = Set(thread.messages.map(\.id))
        let older = page.messages.filter { !have.contains($0.id) }
        thread.messages.insert(contentsOf: older, at: 0)
        return !older.isEmpty
    }
    var sendError: String?
    func send(html: String) async -> Bool {
        guard PlainText.hasContent(html) else { return false }   // a photo-only message counts
        UserActivity.touch()
        do {
            try await api.dmSend(convoID: convoID, bodyHTML: html)
            await reload(); return true
        }
        catch { sendError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; return false }
    }
}

struct DMThreadView: View {
    @State private var actionError: String?
    let convoID: Int
    @Environment(SessionStore.self) private var session
    /// Open at this message (a search result), paging history in until it's loaded.
    var focusMessage: Int? = nil
    @State private var store = DMThreadStore()
    @State private var atTop = false         // the start of what's loaded is in view: page in older
    @State private var flashID: Int?         // the search result, highlighted briefly
    @State private var atBottom = true       // the newest message is in view: follow new ones
    @State private var viewportHeight: CGFloat = 0
    @State private var notice: String?
    @State private var holdingPlace = false  // a page is landing above: ignore "at the top" until the reader is put back
    @State private var showInvite = false
    @State private var removing: Person?      // asked to confirm (dcamp.js "Remove <name>?")
    @State private var editingDM: DMMessage?
    @State private var deletingDM: DMMessage? // asked to confirm first
    @State private var didInitialScroll = false
    // Owned as @State so it survives the 6s poll re-renders (see ChatView) — else a
    // fresh ComposerModel per render has a nil webView and Send reads empty → no-op.
    @State private var composerModel = ComposerModel()
    @Environment(SessionStore.self) private var sessionStore
    private let api = DcampAPI.shared

    /// Quote a whole message into the composer, as shown (translated when it is).
    private func quote(_ m: DMMessage) {
        let shown = (m.bodyTr?.isEmpty == false) ? m.bodyTr! : m.html
        composerModel.insertQuote(QuoteHTML.make(shown, aid: m.sender?.id, aname: m.sender?.name, src: nil))
    }

    /// Edit / Delete: your own messages (admins: anyone's), never a bot's reply or one
    /// still being written: the web's rule (dcamp.js dmNode), and the server's.
    private func canChange(_ m: DMMessage) -> Bool {
        session.canPost && (m.isMine || session.isAdmin) && (m.streaming ?? 0) == 0 && m.sender?.bot != true
    }
    /// The web's clean DM link: /dcamp/dm/<viewer>/<conversation>?m=<message>.
    private func copyDMLink(_ m: DMMessage) {
        let viewer = session.me?.id ?? 0
        UIPasteboard.general.string = "\(AppConfig.assetBase)/dcamp/dm/\(viewer)/\(convoID)?m=\(m.id)"
    }
    /// One message: its bubble, the ⋯ menu beside it, and the same actions on long-press.
    /// (Its own function: inline, it made DMThreadView.body too big to type-check.)
    private func dmRow(_ m: DMMessage) -> some View {
        DMBubble(message: m, showSender: store.thread.members.count > 2) {
            Menu { dmActions(m) } label: {   // full-size tap target (see ChatView)
                Image(systemName: "ellipsis").foregroundStyle(Color.dcMuted.opacity(0.7))
                    .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel(T("Actions"))
            .accessibilityIdentifier("dm-menu-\(m.id)")
        }
        .contextMenu { dmActions(m) }
    }
    /// The same actions on long-press (contextMenu) and in the ⋯ menu beside the bubble.
    @ViewBuilder private func dmActions(_ m: DMMessage) -> some View {
        if session.canPost {
            Button { quote(m) } label: { Label(T("Quote & reply"), systemImage: "quote.opening") }
        }
        Button { copyDMLink(m) } label: { Label(T("Link to this"), systemImage: "link") }
        if canChange(m) {
            Button { editingDM = m } label: { Label(T("Edit"), systemImage: "pencil") }
            Button(role: .destructive) { deletingDM = m } label: { Label(T("Delete"), systemImage: "trash") }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Plain VStack (not lazy): LazyVStack + defaultScrollAnchor(.bottom)
                    // loops forever placing subviews (100% CPU update storm) once the
                    // thread overflows the viewport — ChatView's VStack+anchor works.
                    VStack(spacing: 10) {
                        // Where the start of the loaded thread sits (atTop → page in older).
                        Color.clear.frame(height: 1).background(GeometryReader { g in
                            Color.clear.preference(key: DMTopEdgeKey.self, value: g.frame(in: .named("dmScroll")).minY)
                        })
                        if store.loadingOlder {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 4)
                        } else if store.olderFailed {
                            Button { Task { await store.loadOlder() } } label: {
                                Label(T("Couldn’t load earlier messages. Try again"), systemImage: "arrow.clockwise")
                                    .dcFont(size: 13).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain).foregroundStyle(Color.dcAccentInk).padding(.vertical, 4)
                        }
                        ForEach(store.thread.messages) { m in
                            dmRow(m)
                                .background(flashID == m.id ? Color.dcAccent.opacity(0.15) : .clear,
                                            in: RoundedRectangle(cornerRadius: 14))
                                .animation(.easeOut(duration: 0.6), value: flashID)
                                .id(m.id)
                        }
                        // Where the end of the thread sits in the viewport (atBottom).
                        Color.clear.frame(height: 1).background(GeometryReader { g in
                            Color.clear.preference(key: DMBottomEdgeKey.self, value: g.frame(in: .named("dmScroll")).minY)
                        })
                    }
                    .padding(16)
                    .dcColumn()
                }
                .coordinateSpace(name: "dmScroll")
                .background(GeometryReader { g in
                    Color.clear.onAppear { viewportHeight = g.size.height }
                        .onChange(of: g.size.height) { _, h in viewportHeight = h }
                })
                .modifier(DMScrollEdges(viewportHeight: viewportHeight,
                                        holdingPlace: holdingPlace || !didInitialScroll,
                                        atTop: $atTop, atBottom: $atBottom))
                // Open directly at the most recent message (no visible scroll from
                // the top); only animate to the bottom for NEW messages after that.
                .defaultScrollAnchor(.bottom)
                // Follow new messages at the END only: paging history in at the top
                // changes the count too, and must not yank the view to the bottom.
                .onChange(of: store.thread.messages.last?.id) {
                    guard let last = store.thread.messages.last else { return }
                    if didInitialScroll {
                        // Not while reading history or a search result: only when already
                        // at the bottom, or for your own message (dcamp.js "stick").
                        if atBottom || last.isMine { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    } else {
                        didInitialScroll = true      // first fill: already at the bottom via the anchor
                    }
                }
                // At the top and not already loading: page in older messages, then put
                // the reader back on the message that was first so the view doesn't jump
                // (dcamp.js loadOlder). Keyed on both flags so reaching the top again while
                // a page is still landing loads the next one when it's done, instead of
                // being missed. No scrollPosition(id:) binding: on iOS 17+ it didn't hold
                // the place when rows were inserted above, and it overrode the correction.
                .onChange(of: atTop && !holdingPlace) { _, ready in
                    guard ready, store.hasOlder, !store.olderFailed, focusMessage == nil || flashID != nil,
                          let first = store.thread.messages.first?.id else { return }
                    holdingPlace = true
                    Task {
                        if await store.loadOlder() {
                            var still = Transaction(); still.disablesAnimations = true
                            try? await Task.sleep(for: .milliseconds(30))   // let the new rows lay out
                            withTransaction(still) { proxy.scrollTo(first, anchor: .top) }
                            // Let the scroll view report that it left the top before the next
                            // page may start; else `atTop` is still true here and it cascades.
                            try? await Task.sleep(for: .milliseconds(150))
                        }
                        holdingPlace = false
                    }
                }
                .task(id: store.thread.messages.isEmpty) {
                    // A search result: page back until its message is loaded, then show it.
                    guard let target = focusMessage, !store.thread.messages.isEmpty, flashID == nil else { return }
                    // Capped: a deleted message must not page in a whole imported history.
                    var pages = 0
                    while !store.thread.messages.contains(where: { $0.id == target }), store.hasOlder, pages < 50 {
                        guard await store.loadOlder() else { break }
                        pages += 1
                    }
                    guard store.thread.messages.contains(where: { $0.id == target }) else {
                        flashID = -1
                        notice = store.olderFailed ? T("Couldn’t load earlier messages.")
                                                   : T("That message isn’t in this conversation any more.")
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                    proxy.scrollTo(target, anchor: .center)
                    flashID = target
                    try? await Task.sleep(for: .seconds(2))
                    flashID = -1        // done: the highlight fades; -1 also lets top-paging run
                }
            }
            if session.canPost {
                InlineComposer(placeholder: T("Write a direct message… (rich text, @mention)"), model: composerModel, draftKey: "dm:\(convoID)") { html in
                    await store.send(html: html)
                }
            } else {   // read-only members can read DMs but not reply (web parity)
                HStack(spacing: 8) {
                    Image(systemName: "lock").foregroundStyle(Color.dcMuted)
                    Text(T("You have read-only access — direct messages are for current Decent machine owners."))
                        .dcFont(.footnote).foregroundStyle(Color.dcMuted)
                        .fixedSize(horizontal: false, vertical: true)   // wrap and show all of it; never truncate at large sizes
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.dcBg)
            }
            // Only a Basecamp-backed conversation, and only when you're linked (dcamp.js).
            if sessionStore.bcLinked, store.thread.bcSynced?.on == true {
                Text(T("What you write will be cross-posted to Basecamp."))
                    .dcFont(.caption).foregroundStyle(Color.dcMuted)
                    .fixedSize(horizontal: false, vertical: true)   // wrap instead of truncating (was cut to "cross-posted t…")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .background(Color.dcBg)
                    .accessibilityIdentifier("dm-bc-note")
            }
        }
        .background(Color.dcBg)
        .navigationTitle(store.thread.members.map(\.name).joined(separator: ", "))
        .navigationBarTitleDisplayMode(.inline)
        .alert(T("Couldn’t load conversation"), isPresented: Binding(get: { store.loadError != nil }, set: { if !$0 { store.loadError = nil } })) {
            Button(T("Try again")) { store.loadError = nil; Task { await store.start(convoID: convoID) } }
            Button(T("OK"), role: .cancel) { store.loadError = nil }
        } message: { Text(store.loadError ?? "") }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice).dcFont(.subheadline, weight: .semibold).multilineTextAlignment(.center)
                    .foregroundStyle(Color.dcInk).padding(12)
                    .background(Color.dcPanel, in: Capsule()).shadow(radius: 4).padding(.bottom, 90)
            }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(notice?.count ?? 0 > 80 ? 6 : 3)); notice = nil } catch {}
        }
        .alert(T("Couldn’t send"), isPresented: Binding(get: { store.sendError != nil }, set: { if !$0 { store.sendError = nil } })) {
            Button(T("OK")) { store.sendError = nil }
        } message: { Text(store.sendError ?? "") }
        .toolbar {
            if session.canPost { ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // Derek (the AI assistant) is one-on-one only: no inviting others in.
                    if !store.thread.members.contains(where: \.bot) {
                        Button { showInvite = true } label: { Label(T("Invite"), systemImage: "person.badge.plus") }
                    }
                    if store.thread.members.count > 1 {
                        Menu(T("Remove")) {
                            ForEach(store.thread.members) { p in
                                Button(p.name) { removing = p }
                            }
                        }
                    }
                } label: { Image(systemName: "person.2") }
                .accessibilityIdentifier("dm-people-menu")
            } }
        }
        .modifier(DMEditDelete(store: store, editing: $editingDM, deleting: $deletingDM))
        .rootSheet(isPresented: $showInvite) {
            NewDMView(inviteTo: convoID) { _ in Task { await store.reload() } }
        }
        .confirmationDialog(removing.map { T("Remove") + " " + $0.name + "?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { p in
            Button(T("Remove"), role: .destructive) {
                Task {
                    do { try await api.dmRemove(convoID: convoID, personID: p.id); await store.reload() }
                    catch { actionError = DMListView.message(error) }
                }
            }
            Button(T("Cancel"), role: .cancel) {}
        }
        .task(id: convoID) {
            DMListView.lastOpened = convoID     // reopened next time on iPad (dcamp.js dcamp_last_dm)
            await store.start(convoID: convoID)
        }
        .onDisappear { store.stop() }
        .errorAlert(T("Something went wrong"), message: $actionError)
    }
}

/// The Edit sheet, the Delete confirmation and their error, for DMThreadView (kept
/// out of its body, which is at the type checker's limit).
private struct DMEditDelete: ViewModifier {
    let store: DMThreadStore
    @Binding var editing: DMMessage?
    @Binding var deleting: DMMessage?

    func body(content: Content) -> some View {
        content
            .rootSheet(item: $editing) { m in
                ComposeView(mode: .editDM(message: m)) { _ in Task { await store.edited() } }
            }
            .confirmationDialog(T("Delete this message? It will be removed for everyone in this conversation."),
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { m in
                Button(T("Delete"), role: .destructive) { Task { await store.delete(m.id) } }
                Button(T("Cancel"), role: .cancel) {}
            }
            .errorAlert(T("Something went wrong"), message: Bindable(store).actionError)
    }
}

/// Whether a DM thread is scrolled to the start of what's loaded (page in older) or
/// to its end (follow new messages, like the web's 80 px "stick"). iOS 18+ reads the
/// scroll geometry: there, geometry preferences from inside a ScrollView are reported
/// once and not again while scrolling. iOS 17 uses the edge markers' preferences.
/// Only flips the flags, so scrolling doesn't re-render the thread every frame.
private struct DMScrollEdges: ViewModifier {
    var viewportHeight: CGFloat
    /// A page is landing above: on iOS 18+ keep the visible messages where they are as
    /// rows are inserted (even mid-drag, when a programmatic scroll would be ignored).
    /// Also true until the first fill: the thread starts empty, and anchoring that
    /// growth at the top opened the DM at its oldest loaded message (which then paged
    /// in more history at once) instead of the newest.
    var holdingPlace: Bool
    @Binding var atTop: Bool
    @Binding var atBottom: Bool

    private struct Edges: Equatable { var top: Bool; var bottom: Bool }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
            .defaultScrollAnchor(holdingPlace ? .bottom : .top, for: .sizeChanges)
            .onScrollGeometryChange(for: Edges.self) { g in
                let y = g.contentOffset.y + g.contentInsets.top
                let visibleBottom = g.contentOffset.y + g.containerSize.height - g.contentInsets.bottom
                return Edges(top: y < 60, bottom: visibleBottom >= g.contentSize.height - 80)
            } action: { _, e in
                if e.top != atTop { atTop = e.top }
                if e.bottom != atBottom { atBottom = e.bottom }
            }
        } else {
            content
                .onPreferenceChange(DMTopEdgeKey.self) { y in
                    let near = y > -60
                    if near != atTop { atTop = near }
                }
                .onPreferenceChange(DMBottomEdgeKey.self) { y in
                    let near = y <= viewportHeight + 80
                    if near != atBottom { atBottom = near }
                }
        }
    }
}

/// The y of the start of a DM thread in its scroll view's coordinate space.
private struct DMTopEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The y of the end of a DM thread in its scroll view's coordinate space.
private struct DMBottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// iMessage-style DM bubble (own = blue/right, others = grey/left), matching the
/// dcamp web DM thread.
struct DMBubble<Accessory: View>: View {
    let message: DMMessage
    var showSender: Bool = false          // group conversations (>2 people)
    /// Beside the bubble, on the side away from the avatar (the ⋯ menu).
    let accessory: Accessory

    init(message: DMMessage, showSender: Bool = false, @ViewBuilder accessory: () -> Accessory) {
        self.message = message; self.showSender = showSender; self.accessory = accessory()
    }

    // Bigger avatars where there's room (iPad / Mac Catalyst = .pad idiom); keep the
    // compact size on iPhone, where screen width is limited.
    private var avatarSize: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 28 : 56 }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.isMine {
                Spacer(minLength: 44)
                accessory
                bubble
                Avatar(person: message.sender, size: avatarSize, tappable: true)
            } else {
                Avatar(person: message.sender, size: avatarSize, tappable: true)
                bubble
                accessory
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
            if (message.streaming ?? 0) != 0 {
                StreamingCaret().foregroundStyle(message.isMine ? Color.white : Color.dcInk)
            }
            Text(RelativeTime.string(message.createdAt) + (message.isEdited ? " · " + T("edited") : ""))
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

extension DMBubble where Accessory == EmptyView {
    init(message: DMMessage, showSender: Bool = false) {
        self.init(message: message, showSender: showSender) { EmptyView() }
    }
}

/// The people picker (dcamp.js peoplePicker): pick up to 50 people, then start a
/// conversation, or, with `inviteTo`, add them to that one and let them see the
/// last N days of it (default 1).
struct NewDMView: View {
    var inviteTo: Int? = nil
    /// The conversation started (or invited to).
    var onCreated: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Recipient] = []
    @State private var selected: [Recipient] = []
    @State private var busy = false
    @State private var error: String?
    @State private var days = 1
    private let api = DcampAPI.shared
    static let maxPeople = 50

    private var inviting: Bool { inviteTo != nil }
    private var actionTitle: String {
        (inviting ? T("Add to conversation") : T("Start conversation")) + (selected.isEmpty ? "" : " (\(selected.count))")
    }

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
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name).foregroundStyle(Color.dcInk)
                                if let e = r.email, !e.isEmpty {
                                    Text(e).dcFont(.caption).foregroundStyle(Color.dcMuted)
                                }
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .overlay {
                    if results.isEmpty {
                        ContentUnavailableView(T("Find people"), systemImage: "person.2",
                                               description: Text(T("Search owners or people by name / email…")))
                    }
                }
                // The action lives down here, not in the navigation bar: on iPhone the
                // bar hides while the search field is active, which took the button
                // with it until you cancelled the search (the web's is always shown).
                Divider()
                if inviting {
                    Stepper(value: $days, in: 0...3650) {
                        Text(T("Allow the new people to see") + " \(days) " + T("days of this conversation"))
                            .dcFont(.subheadline)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .accessibilityIdentifier("invite-days")
                } else {
                    // Nudge people toward the AI answerbot, like the web's picker.
                    Text(T("Tip: chat with Derek, our espresso-savvy AI answerbot"))
                        .dcFont(.footnote).foregroundStyle(Color.dcMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 10)
                }
                Button { start() } label: {
                    Text(actionTitle).frame(maxWidth: .infinity)
                }
                .buttonStyle(DCPrimaryButtonStyle())
                .disabled(selected.isEmpty || busy)
                .opacity(selected.isEmpty || busy ? 0.5 : 1)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("picker-start")
            }
            .searchable(text: $query, prompt: Text(T("Search owners or people by name / email…")))
            .onChange(of: query) { _, q in Task { await run(q) } }
            .navigationTitle(inviting ? T("Add people to this conversation") : T("New conversation"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
            }
            .alert(T("Something went wrong"), isPresented: .constant(error != nil)) {
                Button(T("OK")) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    // Same person: by id, or by email (an owner resolved through dm_resolve changes
    // id from "e<email>" to "p<id>", but its search row keeps the old one).
    private func same(_ a: Recipient, _ b: Recipient) -> Bool {
        a.id == b.id || (!(a.email ?? "").isEmpty && a.email == b.email)
    }
    private func isSelected(_ r: Recipient) -> Bool { selected.contains { same($0, r) } }
    private func toggle(_ r: Recipient) {
        if isSelected(r) { selected.removeAll { same($0, r) }; return }
        guard !busy else { return }
        guard selected.count < Self.maxPeople else { error = T("That's the limit (50 people)."); return }
        if r.personId != nil { selected.append(r); return }
        // A Decent owner not yet in dcamp: get them a dcamp id first, like the web.
        busy = true
        Task {
            defer { busy = false }
            do {
                let id = try await api.personID(for: r)
                var picked = r; picked.personId = id
                if !selected.contains(where: { $0.personId == id }) { selected.append(picked) }
            } catch { self.error = DMListView.message(error) }
        }
    }
    private func run(_ q: String) async {
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = []; return }
        if let r = try? await api.pingRecipients(query: q) { results = r }
    }
    private func start() {
        busy = true
        Task {
            do {
                let ids = selected.compactMap(\.personId)
                if let convo = inviteTo {
                    try await api.dmInvite(convoID: convo, participantIDs: ids, days: days)
                    onCreated(convo)
                } else {
                    onCreated(try await api.dmCreate(participantIDs: ids))
                }
                dismiss()
            }
            catch { self.error = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription; busy = false }
        }
    }
}
