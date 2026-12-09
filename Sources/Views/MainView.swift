import SwiftUI
import Combine

struct PersonRef: Identifiable { let id: Int }

/// Navigation destinations for the single-column stack (mirrors the web app,
/// which is one centered column with a persistent top bar — not master/detail).
enum Dest: Hashable { case board(Int), thread(Int), comment(Int, Int), chat, chatAt(Int), dms, dm(Int), dmAt(Int, Int), search, find, bookmarks, reactions, newForYou }

/// App shell: a `NavigationStack` over the warm-paper forums home, matching the
/// dcamp web layout. Notifications + account live in the top bar.
struct MainView: View {
    @Environment(SessionStore.self) private var session
    @Environment(Router.self) private var router
    @Environment(UIStrings.self) private var strings
    @Environment(SummaryPin.self) private var summaryPin
    @Environment(\.horizontalSizeClass) private var hSize

    @State private var path: [Dest] = []
    @State private var showAccount = false
    @State private var showNotifs = false
    @State private var notifsShowAll = false   // the notifications sheet shows the full feed (Recent activity, or the bell's See all activity); reset when it closes
    @State private var showBookmarks = false
    @State private var bookmarks = BookmarksStore()
    @State private var pendingBookmark: BookmarkItem?
    @State private var pendingAllBookmarks = false
    @State private var notifStore = NotificationsStore()
    @State private var toastNotif: Notif?
    @State private var pendingNotifRoute: String?   // opened from the inbox sheet; pushed on dismiss
    @State private var showHelp = false
    @State private var rootPresenter = RootPresenter()   // sheets of pushed screens on the Mac (gotcha 15)
    @State private var newStore = NewForYouStore()
    @State private var sidebarOpened: Dest?    // the screen the docked New panel opened last

    var body: some View {
        VStack(spacing: 0) {
        AccountBanners()
        HStack(spacing: 0) {
            if hSize == .regular && summaryPin.visible {
                Group {
                    if summaryPin.bookmarks { BookmarkSidebarView(onOpen: openBookmark) }
                    else if summaryPin.newForYou {
                        NewForYouSidebarView(store: newStore, route: path) { openNewEntry($0, fromSidebar: true) }
                    }
                    else { SummarySidebarView() }
                }.frame(width: 340)
                Divider()
            }
            stack
        }
        }
        .tint(Color.dcAccent)
        .overlay(alignment: .top) {
            if let n = toastNotif {
                NotifToast(notif: n) { openNotif(n) }
                    .padding(.horizontal, 12).padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: toastNotif?.id)
        .onChange(of: notifStore.toast?.id) { _, _ in
            // Toast each freshly-arrived notification (notif_poll already acked it).
            guard let newest = notifStore.toast else { return }
            toastNotif = newest
            let id = newest.id
            Task { try? await Task.sleep(nanoseconds: 4_000_000_000); if toastNotif?.id == id { toastNotif = nil } }
        }
        // Settings is a full-screen page (like the web), not a small window overlay.
        .dcFullScreenCover(isPresented: $showAccount) { SettingsView().environment(session).environment(router) }
        .dcSheet(isPresented: $showNotifs, onDismiss: {
            notifsShowAll = false   // the bell button only sets showNotifs, so reset here: the next bell tap opens on unread
            // push AFTER the sheet is gone (pushing mid-dismiss is dropped — gotcha 7)
            if let r = pendingNotifRoute { pendingNotifRoute = nil; openRoute(r) }
        }) {
            NotificationsView(store: notifStore, showAll: $notifsShowAll) { pendingNotifRoute = $0 }
                .environment(session).environment(router)
        }
        .dcSheet(isPresented: $showBookmarks, onDismiss: {
            // Like notifications, navigate only after the native sheet has dismissed.
            if pendingAllBookmarks { openBookmarks() }
            else if let item = pendingBookmark { openBookmark(item) }
            pendingAllBookmarks = false; pendingBookmark = nil
        }) {
            RecentBookmarksView(onOpen: { pendingBookmark = $0 }, onSeeAll: { pendingAllBookmarks = true })
                .environment(bookmarks)
        }
        .dcSheet(item: personSheet) { ref in
            PersonCardView(personID: ref.id).environment(session).environment(router)
        }
        .dcSheet(isPresented: $showHelp) { HelpView() }
        // A New mark that fails to send (a held row, or a part of Mark all read), on the
        // New page or after leaving it.
        .alert(T("Couldn't mark as read"), isPresented: Binding(get: { newStore.actionError != nil },
                                                             set: { if !$0 { newStore.actionError = nil } })) {
            Button(T("OK"), role: .cancel) {}
        } message: {
            Text(newStore.actionError ?? "")
        }
        // Sheets that pushed screens ask for via `rootSheet` (Mac only; see RootSheet.swift).
        .sheet(item: rootPresenter.binding(fullScreen: false), onDismiss: { rootPresenter.didDismiss() }) { $0.content }
        .fullScreenCover(item: rootPresenter.binding(fullScreen: true), onDismiss: { rootPresenter.didDismiss() }) { $0.content }
        .onAppear {
            // A New or bell answer that says the sign-in is gone signs out, as other screens
            // do. Set on appear, before the home screen's first count can answer.
            let signOut: @MainActor () -> Void = { [session] in Task { await session.authLost() } }
            newStore.onAuthLost = signOut
            notifStore.onAuthLost = signOut
        }
        .task { await startLive() }
        .onChange(of: router.threadID) { _, id in if let id { path.append(.thread(id)); router.threadID = nil } }
        .onChange(of: router.dmID) { _, id in if let id { path.append(.dm(id)); router.dmID = nil } }
        .onChange(of: router.commentTarget) { _, t in
            if let t { path.append(.comment(t.messageID, t.commentID)); router.commentTarget = nil }
        }
        .onChange(of: router.chatLine) { _, line in
            guard let line else { return }
            path.append(line > 0 ? .chatAt(line) : .chat); router.chatLine = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .dcampOpenRoute)) { note in
            let route = note.userInfo?["route"] as? String
            if let d = DcampRoute.topicDest(route) { path.append(d) }
            else if let dest = DcampRoute.dmDest(from: route) { path.append(dest) }
            else if let id = DcampRoute.personID(from: route) { router.personID = id }
            else if DcampRoute.isChat(route) { router.open(route: route) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dcampPushTokenReady)) { _ in
            Task { await PushManager.shared.registerToken() }
        }
        .environment(bookmarks)
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            ForumsHomeView(path: $path,
                           newCount: newStore.count, refreshNew: { await newStore.refreshCount() },
                           newStore: newStore, openNewEntry: { openNewEntry($0) })
                .navigationDestination(for: Dest.self) { dest in
                    destination(dest).dcWideBack().modifier(DCTextSizePreference())
                        .toolbar {
                            if dest != .search { ToolbarItem(placement: .topBarTrailing) { searchButton } }
                            ToolbarItem(placement: .topBarTrailing) { bookmarksButton }
                        }
                }
                .dcampChrome(notifStore: notifStore, newStore: newStore, showNotifs: $showNotifs, showAccount: $showAccount,
                             showBookmarks: $showBookmarks, showHelp: $showHelp, openSearch: openSearch)
        }
        .environment(\.dcHome, DCHomeAction(depth: path.count) { path.removeAll() })
        // Only the stack's screens route their sheets to the top level (RootSheet.swift);
        // sheets MainView itself presents don't inherit this and present locally.
        .environment(rootPresenter)
    }

    @ViewBuilder private func destination(_ dest: Dest) -> some View {
        switch dest {
        case .board(let id):
            if let board = session.boards.first(where: { $0.id == id }) {
                ThreadListView(board: board, path: $path)
            }
        case .thread(let id): ThreadDetailView(messageID: id).id(id)
        case .comment(let mid, let cid): ThreadDetailView(messageID: mid, commentAnchor: cid).id("\(mid):\(cid)")
        case .chat: ChatView()
        case .chatAt(let line): ChatView(focusLine: line).id(line)
        case .dms: DMListView(path: $path)
        case .dm(let id): DMThreadView(convoID: id).id(id)
        case .dmAt(let id, let message): DMThreadView(convoID: id, focusMessage: message).id("\(id):\(message)")
        case .search: SearchView(path: $path)
        case .find: FindForumsView()
        case .bookmarks: BookmarksView(onOpen: openBookmark)
        case .newForYou: NewForYouView(store: newStore, path: $path, openRoute: openRoute) { openNewEntry($0) }
        case .reactions: ReactionsView(onOpen: openRoute) { Task { await notifStore.refreshUnread() } }
        }
    }

    private var personSheet: Binding<PersonRef?> {
        Binding(get: { router.personID.map(PersonRef.init) }, set: { router.personID = $0?.id })
    }

    /// Search, as in the web's top bar (index.html `#search-link`). With Search already in
    /// the stack (Search → a result → Search), go back to it, query and results intact,
    /// rather than stack an empty second one.
    private func openSearch() {
        if let i = path.lastIndex(of: .search) { path.removeSubrange((i + 1)...) }
        else { path.append(.search) }
    }

    private var searchButton: some View {
        Button(action: openSearch) {
            Image(systemName: "magnifyingglass").frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .accessibilityLabel(T("Search"))
        .accessibilityIdentifier("open-search")
    }

    private var bookmarksButton: some View {
        Button { showBookmarks = true } label: {
            Image(systemName: "bookmark").frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .accessibilityLabel(T("Bookmarks"))
        .accessibilityIdentifier("open-bookmarks")
    }

    private func openBookmarks() {
        if path.last == .bookmarks {
            Task { await bookmarks.load(bookmarks.all) }
        } else {
            path.append(.bookmarks)
        }
    }

    /// Open a row of New (the page or the docked panel): a topic at its first unread reply,
    /// a mention's route, a DM, or the Reactions page (which clears the roundup itself).
    /// From the docked panel, a row replaces the screen the panel opened last (if it's still
    /// on top), so working down the list doesn't stack topics: Back goes home.
    private func openNewEntry(_ item: NewForYouEntry, fromSidebar: Bool = false) {
        newStore.noteOpened(item)
        if fromSidebar, let last = sidebarOpened, path.last == last { path.removeLast() }
        switch item {
        case .topic(let t, _): path.append(t.destination)
        case .mention(let m): openRoute(m.route ?? "")
        case .dm(let d): path.append(.dm(d.id))
        case .reactions: path.append(.reactions)
        }
        sidebarOpened = fromSidebar ? path.last : nil
    }

    private func openBookmark(_ item: BookmarkItem) {
        if item.commentId > 0 { path.append(.comment(item.messageId, item.commentId)) }
        else { path.append(.thread(item.messageId)) }
    }

    private func openNotif(_ n: Notif) {
        toastNotif = nil
        if let r = n.route { openRoute(r) }
        Task { await notifStore.refreshUnread() }
    }

    /// Navigate to a dcamp route ("#/message/1?c=2", "#/pings/5", "#/chat", "#/p/9").
    private func openRoute(_ route: String) {
        if route.hasSuffix("/bookmarks") { openBookmarks(); return }
        if route.hasSuffix("/reactions") { path.append(.reactions); return }
        if let d = DcampRoute.topicDest(route) { path.append(d) }
        else if let dest = DcampRoute.dmDest(from: route) { path.append(dest) }
        else if let id = DcampRoute.personID(from: route) { router.personID = id }
        else if DcampRoute.isChat(route) || route.contains("/chat") {
            let line = DcampRoute.chatLineID(from: route)
            path.append(line.map { .chatAt($0) } ?? .chat)
        }
    }

    private func startLive() async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DCAMP_SHOT_SCREEN"] == "textsize" {
            showAccount = true
            return
        }
        if ThreadReadingFixture.mode != nil {
            path = [.thread(ThreadReadingFixture.messageID)]
            return
        }
        if BookmarkFixture.enabled {
            strings.lang = session.lang
            if session.lang != "en" { await strings.load() }
            let screen = ProcessInfo.processInfo.environment["DCAMP_BOOKMARKS_SCREEN"]
            if screen == "thread" { path = [.thread(100)] }
            else if screen == "reply" { path = [.comment(101, 1036)] }      // a link to a reply (New, the bell)
            else if screen == "big" { path = [.thread(102)] }               // a long topic (400 replies)
            else if screen == "person" { router.personID = -6 }
            else if screen == "dm-people" { path = [.dm(21)] }
            else if screen == "dm-derek" { path = [.dm(22)] }
            else if screen == "reactions" { path = [.reactions] }
            else if screen == "dm" { path = [.dm(7)] }
            else if screen == "dm-search" { path = [.dmAt(7, 5)] }
            else if screen == "search" { path = [.search] }
            else if screen == "chat" { path = [.chat] }
            else if screen == "dms" { path = [.dms] }
            else if screen == "bell" { notifsShowAll = false; showNotifs = true }
            else if screen == "activity" { notifsShowAll = true; showNotifs = true }
            else if screen == "new" { path = [.newForYou] }
            else if screen == "new-sidebar" { summaryPin.clear(); summaryPin.newForYou = true; summaryPin.title = "New" }
            else if screen == "anchored-navigation" {
                router.threadSiblings = [100, 101]
                path = [.comment(100, 12)]
            }
            else if screen != "home" && screen != "bell" && screen != "activity" && screen != "new-sidebar" { path = [.bookmarks] }
            return
        }
        #endif
        strings.lang = session.lang
        await strings.load()
        notifStore.start()

        #if DEBUG
        // Screenshot harness: skip the push prompt and jump to a screen so the
        // redesign can be captured headlessly in the Simulator.
        let env = ProcessInfo.processInfo.environment
        if let screen = env["DCAMP_SHOT_SCREEN"] {
            switch screen {
            case "board": path = [.board(Int(env["DCAMP_SHOT_BOARD"] ?? "") ?? 1)]
            case "problems": path = [.board(4)]
            case "thread": path = [.thread(Int(env["DCAMP_SHOT_THREAD"] ?? "") ?? 11670)]
            case "shortthread": path = [.thread(230)]
            case "chat": path = [.chat]
            case "dms": path = [.dms]
            case "dm": path = [.dm(125)]
            case "search": path = [.search]
            case "settings": showAccount = true
            case "notifs": showNotifs = true
            case "bookmarks": path = [.bookmarks]
            case "help": showHelp = true
            case "ipadsummary": summaryPin.kind = .home; summaryPin.title = "dcamp summary"
            default: break
            }
            return
        }
        #endif

        if let route = PushManager.shared.pendingRoute {
            PushManager.shared.pendingRoute = nil
            if let d = DcampRoute.topicDest(route) { path.append(d) }
            else if let dest = DcampRoute.dmDest(from: route) { path.append(dest) }
            else if let id = DcampRoute.personID(from: route) { router.personID = id }
            else if DcampRoute.isChat(route) { router.open(route: route) }
        }
        await PushManager.shared.enablePush()
    }
}

// MARK: - Persistent top-bar chrome (brand + search + bell + account)

private struct DcampChrome: ViewModifier {
    let notifStore: NotificationsStore
    let newStore: NewForYouStore
    @Binding var showNotifs: Bool
    @Binding var showAccount: Bool
    @Binding var showBookmarks: Bool
    @Binding var showHelp: Bool
    let openSearch: () -> Void
    @Environment(SessionStore.self) private var session
    @State private var confirmMarkAll = false
    @State private var markAllError: String?

    func body(content: Content) -> some View {
        content
            .background(Color.dcBg)
            .confirmationDialog(T("Mark everything as read?"), isPresented: $confirmMarkAll, titleVisibility: .visible) {
                Button(T("Mark all read")) {
                    Task {
                        // New has its own read stamp (#11): mark it through a fresh snapshot.
                        var newFailed: String?
                        do { try await newStore.markEverything() } catch {
                            if (error as? DcampAPI.APIError)?.isAuthLost == true { await session.authLost(); return }
                            newFailed = error.localizedDescription
                        }
                        await DcampAPI.shared.markEverythingRead(forumIDs: session.boards.map(\.id))
                        if let newFailed { markAllError = newFailed }
                        // The bell and DMs were just read: drop New's mention/DM rows and re-count
                        // (the count alone no longer re-reads them).
                        await newStore.afterMarkEverything()
                        await session.refresh()
                        await notifStore.refreshUnread()
                        NotificationCenter.default.post(name: .dcampMarkedAllRead, object: nil)
                    }
                }
                Button(T("Cancel"), role: .cancel) {}
            } message: {
                Text(T("This clears the unread counts on every forum, the chat room, your direct messages, the bell and New."))
            }
            .alert(T("Couldn't mark New as read"), isPresented: Binding(get: { markAllError != nil },
                                                                     set: { if !$0 { markAllError = nil } })) {
                Button(T("OK"), role: .cancel) {}
            } message: {
                Text(markAllError ?? "")
            }
            // Custom top bar (not the system navigation toolbar): the brand must render
            // FLAT — never inside the iOS 26 glass pill that reads as a tappable button
            // (John: the top-left is not a button and must never look like one). The bell
            // and avatar ARE buttons, so they keep their own affordance.
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image("DcampMark").resizable().aspectRatio(contentMode: .fit).frame(height: 22)
                // The wordmark is a logo: it stops growing at XXXL and never wraps (at the
                // accessibility sizes it broke into one letter per line beside the buttons).
                Text("dcamp").dcFont(size: 18, weight: .heavy).foregroundStyle(Color.dcInk)
                    .lineLimit(1).fixedSize()
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            Spacer()
            Button(action: openSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 18))
                    .foregroundStyle(Color.dcInkSoft).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Search"))
            .accessibilityIdentifier("open-search")
            // Help, as in the web's top bar (index.html #help-link); it was only in Settings.
            Button { showHelp = true } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 18))
                    .foregroundStyle(Color.dcInkSoft).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Help"))
            .accessibilityIdentifier("open-help")
            NotificationsBell(count: notifStore.unread) { showNotifs = true }
            Button { showBookmarks = true } label: {
                Image(systemName: "bookmark").font(.system(size: 18))
                    .foregroundStyle(Color.dcInkSoft).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Bookmarks"))
            .accessibilityIdentifier("open-bookmarks")
            // The avatar opens a menu like the web's picture menu: My settings, then
            // Mark all read (it was a button on the home page until 1.30).
            Menu {
                Button { showAccount = true } label: { Label(T("My settings"), systemImage: "gearshape") }
                    .accessibilityIdentifier("open-settings")
                Button { confirmMarkAll = true } label: { Label(T("Mark all read"), systemImage: "checkmark") }
            } label: { Avatar(person: session.me, size: 28) }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel(T("Your account"))
                .accessibilityIdentifier("open-account-menu")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.dcBg)
    }
}

private extension View {
    func dcampChrome(notifStore: NotificationsStore, newStore: NewForYouStore, showNotifs: Binding<Bool>, showAccount: Binding<Bool>,
                     showBookmarks: Binding<Bool>, showHelp: Binding<Bool>, openSearch: @escaping () -> Void) -> some View {
        modifier(DcampChrome(notifStore: notifStore, newStore: newStore, showNotifs: showNotifs, showAccount: showAccount,
                             showBookmarks: showBookmarks, showHelp: showHelp, openSearch: openSearch))
    }
}

/// "Back to the home page" for the leading toolbar: `depth` = screens pushed above
/// home (the button only shows from 2 deep; at 1 deep Back already goes home).
struct DCHomeAction {
    var depth = 0
    var goHome: () -> Void = {}
}

extension EnvironmentValues {
    @Entry var dcHome = DCHomeAction()
}

struct DCHomeButton: View {
    @Environment(\.dcHome) private var home
    var body: some View {
        if home.depth >= 2 {
            Button { home.goHome() } label: {
                Image(systemName: "house")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 34)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(T("Home"))
        }
    }
}

/// A wider back button (the iOS 26 system back was too small a tap target, esp.
/// with a mouse on Catalyst). Swipe-back still works — see the UINavigationController
/// extension below, which keeps the interactive pop gesture alive with the default
/// button hidden.
struct DCBackButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 54, height: 34)
                .contentShape(Rectangle())
        }
    }
}

extension View {
    /// Replace the system back button with DCBackButton (a bigger tap target).
    func dcWideBack() -> some View {
        navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { DCHomeButton() }
                ToolbarItem(placement: .topBarLeading) { DCBackButton() }
            }
    }
}

// Keep the interactive swipe-back gesture working even though we hide the default
// back button (navigationBarBackButtonHidden otherwise disables it). The count>1
// guard stops it firing at the root. Standard, safe pattern.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

// MARK: - Forums home (card grid)

// ForumsHomeView (the card grid + edit mode) lives in HomeView.swift.

/// Board metadata → icon + tint, mirroring the web's per-forum badges.
enum ForumStyle {
    static func icon(_ board: Board) -> String {
        if board.kind == "blog" { return "newspaper.fill" }
        if board.kind == "docs" { return "book.fill" }
        switch board.slug {
        case "general-forum": return "bubble.left.and.bubble.right.fill"
        case "most-popular-topics": return "flame.fill"
        case "problems": return "wrench.and.screwdriver.fill"
        case "programmer-s-forum": return "chevron.left.forwardslash.chevron.right"
        default: return "bubble.left.fill"
        }
    }
    static func tint(_ board: Board) -> Color {
        Color(hex: board.color) ?? Color.dcAccent
    }
}

struct ForumCard: View {
    let board: Board
    var onMarkRead: (() -> Void)? = nil   // long-press the unread pip → "Mark all read"
    var onOpen: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: ForumStyle.icon(board))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(ForumStyle.tint(board), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 6) {
                Text(T(board.name)).dcFont(size: 19, weight: .bold).foregroundStyle(Color.dcInk)
                // Unread pip: new threads since this member's last visit (web `p.new_since`).
                if let ns = board.newSince, ns > 0 {
                    UnreadPip(count: ns, onMarkRead: onMarkRead, onOpen: onOpen)
                }
            }
            if let d = board.description, !d.isEmpty {
                Text(T(d)).dcFont(size: 15).foregroundStyle(Color.dcInkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let n = board.messageCount {
                Text("\(T("Messages")): \(n)").dcFont(size: 14).foregroundStyle(Color.dcMuted).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity, alignment: .topLeading)
        .dcCard()
    }
}

struct OtherCard: View {
    let icon: String; let tint: Color; let title: String; let subtitle: String
    var badge: Int = 0
    var stat: String? = nil
    var onMarkRead: (() -> Void)? = nil   // long-press the badge → "Mark all read"
    var onOpen: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(tint, in: RoundedRectangle(cornerRadius: 10))
                Spacer()
                if badge > 0 {
                    UnreadPip(count: badge, color: .red, fontSize: 13, onMarkRead: onMarkRead, onOpen: onOpen)
                }
            }
            Text(title).dcFont(size: 19, weight: .bold).foregroundStyle(Color.dcInk)
            Text(subtitle).dcFont(size: 15).foregroundStyle(Color.dcInkSoft)
            if let stat { Text(stat).dcFont(size: 14).foregroundStyle(Color.dcMuted).padding(.top, 2) }
        }
        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity, alignment: .topLeading)
        .dcCard()
    }
}

// MARK: - Foreground notification toast

struct NotifToast: View {
    let notif: Notif
    var onTap: () -> Void
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if notif.actor != nil { Avatar(person: notif.actor, size: 32) }
                else { Image(systemName: notif.icon).foregroundStyle(Color.dcAccent).frame(width: 32) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(notif.actor?.name ?? "dcamp").dcFont(size: 14, weight: .bold).foregroundStyle(Color.dcInk)
                    Text(notifKindLabel(notif)).dcFont(size: 13).foregroundStyle(Color.dcInkSoft).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").dcFont(.caption).foregroundStyle(Color.dcMuted)
            }
            .padding(12)
            .frame(maxWidth: 520)
            .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.dcLine, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Account sheet

struct AccountSheet: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Avatar(person: session.me, size: 52)
                        VStack(alignment: .leading) {
                            Text(session.me?.name ?? "—").dcFont(.headline)
                            if session.isAdmin { Text(T("Admin")).dcFont(.caption).foregroundStyle(.secondary) }
                        }
                    }.padding(.vertical, 4)
                }
                Section {
                    Button(role: .destructive) { Task { await session.logout(); dismiss() } } label: {
                        Label(T("Sign out"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .navigationTitle(T("Account")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { dismiss() } } }
        }
    }
}


extension Notification.Name {
    /// Posted after the avatar menu's "Mark all read" so the home page re-reads its DM count.
    static let dcampMarkedAllRead = Notification.Name("dcampMarkedAllRead")
}
