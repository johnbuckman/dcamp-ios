import SwiftUI
import UIKit

/// Thread view: summarize bar, a message card (avatar + subject + author/machine
/// line + body + reactions + ⋯ menu), and author-headed comments with reactions
/// and their own ⋯ menus.
struct ThreadDetailView: View {
    let messageID: Int
    let commentAnchor: Int?

    @Environment(SessionStore.self) private var session
    @Environment(Router.self) private var router
    @Environment(ForumFilterStore.self) private var forumFilter
    @Environment(BookmarksStore.self) private var bookmarks
    @Environment(\.dismiss) private var dismiss
    @State private var showFilter = false
    @State private var currentID: Int
    @State private var message: MessageDetail?
    @State private var comments: [Comment] = []
    @State private var lastVisit: Int?
    /// lastVisit as it was when this topic was opened. Every `message` call records a
    /// new visit, so a later load (Load all, after an edit) returns "a few seconds ago"
    /// and would hide the since-last-visit divider; keep the first one per topic.
    @State private var lastVisitFor: Int?
    /// Where the topic opened (top / first unread / bottom), decided once after its
    /// first load. Recomputing it each render made "No new messages" appear after
    /// Load all or a filter change even though the replies were unread.
    @State private var entryPosition: ThreadReadingPosition?
    /// False from opening until the page is at its starting place (a linked reply, the
    /// first unread, the end, or the top), so it never shows the top first and then jumps.
    @State private var positioned = false
    /// The place being held while the page settles (photos above it load and grow).
    /// Let go at the next height change after the member touches, scrolls or clicks
    /// or presses a key (`UserActivity`), or once `ScrollPin.lifetime` has passed.
    @State private var pin: ScrollPin?
    /// The topic whose starting place has been set (only once it has loaded). Coming Back
    /// to this screen reruns its task: it then refreshes without hiding the page or moving it.
    @State private var positionedFor: Int?
    /// "<topic>:<total>" the refresh last re-read the whole topic for (see `ThreadPoll.Update.needsReload`):
    /// once per total, so a count the server never matches can't bring back a full read every 3 s.
    @State private var reloadedFor: String?
    @State private var reloadFailures = 0
    /// Refreshes that found nothing shown and failed to load it, and ticks left to skip.
    @State private var emptyFails = 0
    @State private var emptyWait = 0
    @State private var showAll = false          // "Load all messages" pressed for this thread
    @State private var collapsedTotal: Int?     // real comment count while the server sent a collapsed window
    @State private var collapsedHead = 10       // how many of `comments` are the head (the rest is the tail)
    @State private var loadingAll = false
    @State private var loading = false
    @State private var loadGen = 0               // newest load(); an older one finishing doesn't clear `loading`
    @State private var loadError: String?        // a load failed with nothing shown yet: shown in place of the topic, with Try again
    @State private var loadErrorTransient = true // worth retrying by itself (network, 5xx); a missing topic isn't
    @State private var retrying = false          // Try again is running (its own spinner; quiet retries don't grey it)
    @State private var jumpTo: Int?              // a link to a reply in this topic: scroll to it
    @State private var rowChanges = 0            // bumped when Follow/Mute land, so an older reload can't undo them
    @State private var editingMessage: MessageDetail?
    @State private var editingComment: Comment?
    @State private var composerModel = ComposerModel()
    @State private var scrollTick = 0
    @State private var prevComposerHeight: CGFloat = 9999   // start high so the initial load never counts as growth
    @State private var pendingDeleteMessage: MessageDetail?
    @State private var pendingDeleteComment: Comment?
    @State private var offtopic: (commentID: Int, subject: String)?
    @State private var showOfftopic = false
    @State private var movingOfftopic = false
    @State private var moveError: String?
    @State private var composeError: String?
    @State private var bookmarkError: String?
    @State private var bookmarkNotice: String?          // short confirmation bar: bookmark, follow, mute, status, move
    @State private var following: Bool?          // nil = not offered (signed out / older server)
    // Follow and Mute share one server row; see rowBusy.
    @State private var followBusy = false
    @State private var muteBusy = false
    @State private var muted: Bool?             // nil = not offered (signed out / older server): no Mute item
    @State private var statusBusy = false
    @State private var actionError: String?
    @State private var actionErrorTitle = ""

    private let api = DcampAPI.shared

    init(messageID: Int, commentAnchor: Int? = nil) {
        self.messageID = messageID
        self.commentAnchor = commentAnchor
        _currentID = State(initialValue: messageID)
    }

    // Prev/next thread navigation across the board's ordered thread list.
    private var siblingIndex: Int? { router.threadSiblings.firstIndex(of: currentID) }
    private var prevSibling: Int? { guard let i = siblingIndex, i > 0 else { return nil }; return router.threadSiblings[i - 1] }
    private var nextSibling: Int? { guard let i = siblingIndex, i < router.threadSiblings.count - 1 else { return nil }; return router.threadSiblings[i + 1] }
    private func goto(_ id: Int) { message = nil; comments = []; loadError = nil; resetCollapse(); reloadedFor = nil; reloadFailures = 0; emptyFails = 0; emptyWait = 0; currentID = id }
    private func resetCollapse() { showAll = false; collapsedTotal = nil; collapsedHead = 10 }
    /// Comments the server left out of a collapsed thread (0 when uncollapsed).
    private var hiddenMiddle: Int { max(0, (collapsedTotal ?? 0) - comments.count) }

    /// Comments after the forum Country filter: when the filter is on with a
    /// country selection, hide comments whose author isn't in the chosen countries
    /// (blank/unknown country counts as non-matching), mirroring the web thread.
    private var visibleComments: [Comment] {
        guard forumFilter.active, !forumFilter.countries.isEmpty else { return comments }
        let set = Set(forumFilter.countries.map { $0.uppercased() })
        return comments.filter { set.contains(($0.authorCountry ?? "").uppercased()) }
    }
    private var hiddenCount: Int { comments.count - visibleComments.count }

    /// The first comment among `shown` posted after the viewer's previous visit (for the marker).
    private func firstUnread(in shown: [Comment]) -> Int? {
        guard let lv = lastVisit, lv > 0 else { return nil }
        return shown.first(where: { ($0.createdAt ?? 0) > lv })?.id
    }

    private var initialReadingPosition: ThreadReadingPosition {
        guard let message else { return .top }
        return .initial(message: message, comments: comments, visibleComments: visibleComments,
                        lastVisit: lastVisit, commentAnchor: currentID == messageID ? commentAnchor : nil)
    }

    /// Thread-view filter chip: shows the remembered filter as an on/off toggle and,
    /// while on, notes how many comments it hid. Tap the label to edit the filter.
    @ViewBuilder private var threadFilterChip: some View {
        if forumFilter.selected {
            HStack(spacing: 8) {
                let note = (forumFilter.on && !forumFilter.countries.isEmpty && hiddenCount > 0) ? " · \(hiddenCount) hidden" : ""
                DCFilterPill(icon: "line.3.horizontal.decrease", title: forumFilter.label + note, active: forumFilter.on) {
                    showFilter = true
                }
                DCFilterPill(icon: forumFilter.on ? "checkmark.circle" : "circle",
                             title: forumFilter.on ? T("Filter on") : T("Filter off"), active: forumFilter.on) {
                    forumFilter.toggleOn()
                }
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SummarizeBar(kind: .thread(currentID), lastVisit: lastVisit)
                    .id("summary-\(currentID)")   // string id: comment rows use Int ids for scrollTo. goto/off-topic move switch topics in place: never carry the last topic's summary
                threadFilterChip
                if let m = message {
                    messageCard(m)
                    // Worked out once per render, not once per row (that was n² on long topics).
                    let shown = visibleComments
                    let firstUnreadID = firstUnread(in: shown)
                    if !shown.isEmpty {
                        let shownCount = hiddenMiddle > 0 ? shown.count + hiddenMiddle : shown.count
                        Text((shownCount == 1 ? T("{n} comment") : T("{n} comments")).replacingOccurrences(of: "{n}", with: "\(shownCount)"))
                            .dcFont(size: 16, weight: .bold).foregroundStyle(Color.dcInk).padding(.top, 4)
                        // Lazy: only replies near the screen exist. With every reply alive, each
                        // Mac scroll-wheel event hover-hit-tested all of their views, which froze
                        // long topics (a 6 s spin on a few hundred replies).
                        LazyVStack(spacing: 0) {
                            ForEach(shown) { c in
                                if c.id == firstUnreadID { SinceLastVisitDivider() }
                                commentRow(c).id("c-\(c.id)")
                                Divider().background(Color.dcLine)
                                if hiddenMiddle > 0, c.id == headBoundaryID { loadAllRow }
                            }
                        }
                        .dcCard(padding: 4)
                    }
                    if entryPosition == .bottom {
                        Label(T("No new messages"), systemImage: "checkmark.circle")
                            .dcFont(.subheadline).foregroundStyle(Color.dcMuted)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .accessibilityIdentifier("thread-caught-up")
                    }
                    composerSection.id("composer")
                    Color.clear.frame(height: 1).id("thread-bottom")
                } else if let loadError {   // stays up during the quiet retries (no spinner flicker)
                    ContentUnavailableView {
                        Label(T("Couldn’t load this thread"), systemImage: "exclamationmark.triangle")
                    } description: { Text(loadError) } actions: {
                        Button {
                            Task { retrying = true; await load(); retrying = false }
                        } label: {
                            if retrying { ProgressView() } else { Text(T("Try again")) }
                        }
                        .disabled(retrying)
                    }
                    .accessibilityIdentifier("thread-load-error")
                }
            }
            .padding(18).dcColumn()
            .opacity(positioned || (message == nil && loadError != nil) ? 1 : 0)   // #23's load error shows during its retries
            // Content above the starting place grows as its photos load: hold the place.
            .background(GeometryReader { g in
                Color.clear.onChange(of: g.size.height) { _, _ in holdPin(proxy) }
            })
        }
        .background(Color.dcBg)
        .scrollContentBackground(.hidden)
        .overlay { if loadError == nil && ((loading && message == nil) || !positioned) { ProgressView() } }
        .navigationTitle(message?.displaySubject ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // errorAlert (Components.swift) keeps this modifier chain light enough to type-check.
        .errorAlert(T("Couldn’t post"), message: $composeError)
        .errorAlert(T("Couldn’t update bookmark"), message: $bookmarkError)
        .errorAlert(actionErrorTitle, message: $actionError)
        .overlay(alignment: .bottom) {
            if let bookmarkNotice {
                Text(bookmarkNotice).dcFont(.subheadline, weight: .semibold)
                    .foregroundStyle(Color.dcInk).padding(12)
                    .background(Color.dcPanel, in: Capsule()).shadow(radius: 4).padding(12)
                    .accessibilityIdentifier("bookmark-notice")
            }
        }
        .task(id: bookmarkNotice) {
            guard bookmarkNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); bookmarkNotice = nil } catch {}
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if siblingIndex != nil {
                    // Wider tap targets (John: the prev/next buttons were too small).
                    Button { if let p = prevSibling { goto(p) } } label: {
                        Image(systemName: "chevron.up").frame(width: 44, height: 30).contentShape(Rectangle())
                    }.disabled(prevSibling == nil)
                        .accessibilityIdentifier("previous-topic")
                    Button { if let n = nextSibling { goto(n) } } label: {
                        Image(systemName: "chevron.down").frame(width: 44, height: 30).contentShape(Rectangle())
                    }.disabled(nextSibling == nil)
                        .accessibilityIdentifier("next-topic")
                }
            }
        }
        .rootSheet(isPresented: $showFilter) {
            FilterSheet(onApply: {}).environment(session).environment(forumFilter)
        }
        .rootSheet(item: $editingMessage) { m in
            ComposeView(mode: .editThread(message: m)) { _ in Task { await load() } }
        }
        .rootSheet(item: $editingComment) { c in
            ComposeView(mode: .editComment(comment: c)) { _ in Task { await load() } }
        }
        .onChange(of: scrollTick) { withAnimation { proxy.scrollTo("composer", anchor: .bottom) } }
        .onChange(of: jumpTo) { _, id in
            guard let id else { return }
            withAnimation { proxy.scrollTo("c-\(id)", anchor: .top) }   // its start, to read down from
            jumpTo = nil
        }
        // As the bottom composer grows while typing, keep it (and the cursor) on screen
        // instead of letting it run off the bottom of the page. Only reacts to GROWTH while
        // the editor has the caret: a saved draft also re-reports a new height when the page
        // is resized (rotation, a narrower Mac window) or the text size changes, and that
        // must not pull a reader down to the composer.
        .onChange(of: composerModel.contentHeight) { _, h in
            if composerModel.editorFocused, h > prevComposerHeight + 1 {
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("composer", anchor: .bottom) }
            }
            prevComposerHeight = h
        }
        // The composer is the LAST thing in this scroll view, so the keyboard's safe-area
        // inset alone leaves it underneath the keyboard. When the editor takes focus (the
        // keyboard is about to show) pull it back into view, once the keyboard has settled.
        .onChange(of: composerModel.editorFocused) { _, focused in
            guard focused else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard composerModel.editorFocused else { return }   // blurred or navigated away meanwhile
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("composer", anchor: .bottom) }
            }
        }
        .confirmationDialog(T("Delete this post?"), isPresented: Binding(get: { pendingDeleteMessage != nil }, set: { if !$0 { pendingDeleteMessage = nil } }), titleVisibility: .visible) {
            Button(T("Delete"), role: .destructive) { if let m = pendingDeleteMessage { pendingDeleteMessage = nil; deleteMessage(m) } }
            Button(T("Cancel"), role: .cancel) { pendingDeleteMessage = nil }
        } message: { Text(T("This removes the whole thread. This can’t be undone.")) }
        .confirmationDialog(T("Delete this comment?"), isPresented: Binding(get: { pendingDeleteComment != nil }, set: { if !$0 { pendingDeleteComment = nil } }), titleVisibility: .visible) {
            Button(T("Delete"), role: .destructive) { if let c = pendingDeleteComment { pendingDeleteComment = nil; deleteComment(c) } }
            Button(T("Cancel"), role: .cancel) { pendingDeleteComment = nil }
        } message: { Text(T("This can’t be undone.")) }
        .alert(T("Couldn’t move the comment"), isPresented: Binding(get: { moveError != nil }, set: { if !$0 { moveError = nil } })) {
            Button(T("OK")) { moveError = nil }
        } message: { Text(moveError ?? "") }
        .confirmationDialog(T("Move to its own thread?"), isPresented: $showOfftopic, titleVisibility: .visible) {
            Button(T("Move it")) { if let o = offtopic { moveOfftopic(o.commentID, subject: o.subject) } }
            Button(T("Keep it here"), role: .cancel) {}
        } message: {
            if let s = offtopic?.subject, !s.isEmpty {
                Text(T("This comment looks like it’s about something else. Move it to its own thread?") + "\n\n" + T("New thread") + ": “" + s + "”")
            } else {
                Text(T("This comment looks like it’s about something else. Move it to its own thread?"))
            }
        }
        .task(id: currentID) {
            let first = positionedFor != currentID
            if first { entryPosition = nil; pin = nil; positioned = false }
            await load()
            guard !Task.isCancelled else { return }   // a newer task owns the page now
            guard first else { positioned = true; return await poll() }
            // A failed first load is retried quietly (its error stays on screen) until it, or
            // Try again, works; only then is there a place to open at. Only errors that may pass
            // (network, server errors) are retried, every 3 s and backing off to a minute; a
            // missing topic or an unreadable reply waits for Try again.
            var ticks = 0, wait = Self.autoRetryTicks   // quarter seconds: a Try again that works is noticed quickly
            while message == nil, loadError != nil, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                ticks += 1
                if ticks >= wait, loadErrorTransient, message == nil, !loading, !Task.isCancelled {
                    await load()
                    ticks = 0; wait = min(wait * 2, 240)
                }
            }
            guard !Task.isCancelled else { return }
            entryPosition = initialReadingPosition
            // Deep links take priority, then unread replies. Already-read topics
            // open at the end, where the caught-up message makes their state clear.
            // Hidden until it's there: a short wait for layout, then a jump nobody sees.
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            switch entryPosition ?? .top {
            case .comment(let id):
                // Always its start at the top, to read down from (centring it put a long
                // reply's start above the screen).
                pin = ScrollPin(id: "c-\(id)", anchor: .top)
            case .bottom:
                pin = ScrollPin(id: "thread-bottom", anchor: .bottom)
            case .top:
                break
            }
            if let pin { proxy.scrollTo(pin.id, anchor: pin.anchor) }
            positioned = true
            if message != nil { positionedFor = currentID }   // only a topic that loaded has its place
            await poll()
        }
        }
    }

    /// Live updates: new comments + streaming @derek/@deepseek replies.
    private func poll() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { break }
            await pollUpdate()
        }
    }

    /// Put the held place back after the page's height changed, unless the member has
    /// done anything since it was set (then they're in charge of the scroll) or the pin is
    /// older than `ScrollPin.lifetime`.
    private func holdPin(_ proxy: ScrollViewProxy) {
        guard let p = pin else { return }
        // Let go once the member does anything, and in any case after a few seconds:
        // a late change shouldn't pull the page out from under them.
        guard UserActivity.last < p.since, Date().timeIntervalSince(p.since) < ScrollPin.lifetime else { pin = nil; return }
        proxy.scrollTo(p.id, anchor: p.anchor)
    }

    // MARK: message card

    private func messageCard(_ m: MessageDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Avatar(person: m.author, size: 46, tappable: true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if m.pinned == 1 { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                        Text(m.displaySubject).dcFont(size: 24, weight: .heavy).foregroundStyle(Color.dcInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("thread-subject")
                    }
                    AuthorLine(person: m.author, date: m.createdAt)
                }
                Spacer(minLength: 0)
                messageMenu(m)
            }
            // Full width, like the web's byline: beside the avatar the three-way status
            // switch didn't fit on an iPhone and its labels were cut off.
            topicMeta(m)
            TranslatableText(original: m.html, translated: m.bodyTr, onRoute: route).dcFont(size: 16)
            BoostBar(type: "message", id: m.id, boosts: m.boosts ?? Boosts()) { await load() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dcCard()
    }

    /// Under the byline, like the web: the category pill, or on Problems the author's
    /// (or an admin's) Unsolved / Solved / Closed switch; then the Follow toggle.
    @ViewBuilder private func topicMeta(_ m: MessageDetail) -> some View {
        let canSetStatus = isProblemsThread(m) && canModify(m.author?.id)
        let pill = m.categoryName.flatMap { $0.isEmpty ? nil : $0 }
        if canSetStatus || pill != nil || following != nil {
            FlowLayout(hSpacing: 8) {
                if canSetStatus { statusSwitch(m) }
                else if let pill { CategoryPill(name: pill, emoji: m.categoryEmoji) }
                if let following { followButton(following) }
            }
        }
    }

    /// The server's status tokens; Closed is "notaproblem" (dcamp.js statusTokenFor).
    private static let statusOptions: [(token: String, label: String, icon: String)] = [
        ("unsolved", "Unsolved", "smallcircle.filled.circle"),
        ("solved", "Solved", "checkmark.circle"),
        ("notaproblem", "Closed", "xmark.circle"),
    ]
    static func statusToken(_ categoryName: String?) -> String {
        switch categoryName { case "Solved": "solved"; case "Closed": "notaproblem"; default: "unsolved" }
    }

    private func statusSwitch(_ m: MessageDetail) -> some View {
        let current = Self.statusToken(m.categoryName)
        return HStack(spacing: 0) {
            ForEach(Self.statusOptions, id: \.token) { opt in
                let on = opt.token == current
                Button { setStatus(opt.token, for: m) } label: {
                    Label(T(opt.label), systemImage: opt.icon)
                        .dcFont(size: 13, weight: on ? .semibold : .regular)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(on ? Color.white : Color.dcInkSoft)
                        .background(on ? Color.dcAccent : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(statusBusy)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("status-\(opt.token)")
            }
        }
        .padding(2)
        .background(Color.dcPanel, in: Capsule())
        .overlay(Capsule().stroke(Color.dcLine))
    }

    private func followButton(_ on: Bool) -> some View {
        Button { toggleFollow() } label: {
            Label(on ? T("Following") : T("Follow"), systemImage: on ? "checkmark" : "bell")
                .dcFont(size: 13, weight: .semibold)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(on ? Color.dcAccentInk : Color.dcInkSoft)
                .background(Color.dcPanel, in: Capsule())
                .overlay(Capsule().stroke(on ? Color.dcAccent : Color.dcLine))
        }
        .buttonStyle(.plain)
        .disabled(rowBusy)
        .accessibilityHint(on ? T("Stop notifications for new comments on this thread") : T("Get notified of new comments on this thread"))
        .accessibilityIdentifier("thread-follow")
    }

    private func messageMenu(_ m: MessageDetail) -> some View {
        AnchoredMenu { anchor in
            Button { copyLink() } label: { Label(T("Copy link"), systemImage: "link") }
            Button { anchor.share(url: permalink(), title: m.displaySubject) } label: {
                Label(T("Share"), systemImage: "square.and.arrow.up")
            }
            if session.me != nil { bookmarkAction() }
            if session.me != nil, let isMuted = muted {
                // Mute: no notifications for this thread and it's left out of your summaries.
                Button { toggleMute(isMuted) } label: {
                    Label(isMuted ? T("Unmute thread") : T("Mute thread"),
                          systemImage: isMuted ? "speaker.wave.2" : "speaker.slash")
                }
                .disabled(rowBusy)
            }
            if session.canPost {
                Button { quote(m.html, aid: m.author?.id, aname: m.author?.name, src: "#/message/\(currentID)") } label: { Label(T("Quote & reply"), systemImage: "quote.opening") }
            }
            if canModify(m.author?.id) {
                Button { editingMessage = m } label: { Label(T("Edit"), systemImage: "pencil") }
                if session.isAdmin {
                    Button { pin(m) } label: { Label(m.pinned == 1 ? T("Unpin") : T("Pin"), systemImage: "pin") }
                }
                Button(role: .destructive) { pendingDeleteMessage = m } label: { Label(T("Delete"), systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis").dcFont(size: 18).foregroundStyle(Color.dcMuted).padding(6)
        }
        .accessibilityIdentifier("message-actions")
    }

    // MARK: comment row

    private func commentRow(_ c: Comment) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(person: c.author, size: 34, tappable: true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    AuthorLine(person: c.author, date: c.createdAt)
                    Spacer(minLength: 0)
                    commentMenu(c)
                }
                TranslatableText(original: c.html, translated: c.bodyTr, onRoute: route).dcFont(size: 16)
                BoostBar(type: "comment", id: c.id, boosts: c.boosts ?? Boosts()) { await load() }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commentMenu(_ c: Comment) -> some View {
        AnchoredMenu { anchor in
            Button { copyLink(commentID: c.id) } label: { Label(T("Copy link"), systemImage: "link") }
            Button { anchor.share(url: permalink(commentID: c.id), title: commentShareTitle(c)) } label: {
                Label(T("Share"), systemImage: "square.and.arrow.up")
            }
            if session.me != nil && c.streaming != 1 { bookmarkAction(commentID: c.id) }
            if session.canPost {
                Button { quote(c.html, aid: c.author?.id, aname: c.author?.name, src: "#/message/\(currentID)?c=\(c.id)") } label: { Label(T("Quote & reply"), systemImage: "quote.opening") }
            }
            if canModify(c.author?.id) {
                Button { editingComment = c } label: { Label(T("Edit"), systemImage: "pencil") }
                Button(role: .destructive) { pendingDeleteComment = c } label: { Label(T("Delete"), systemImage: "trash") }
            }
        } label: {
            // A full-size tap target that the author line beside it can't squeeze: on
            // iOS 27 the 24x14pt button never opened its menu.
            Image(systemName: "ellipsis").dcFont(size: 15).foregroundStyle(Color.dcMuted)
                .frame(minWidth: 44, minHeight: 32).contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityIdentifier("comment-actions-\(c.id)")
    }

    /// A Follow or Mute request is in flight. Each reply sets both states (Follow's by inference:
    /// Follow unmutes, Unfollow mutes), so letting them overlap could paint whichever reply landed
    /// last, not what the server applied last.
    private var rowBusy: Bool { followBusy || muteBusy }

    private func toggleMute(_ isMuted: Bool) {
        guard !rowBusy else { return }
        muteBusy = true
        let id = currentID
        Task {
            defer { muteBusy = false }
            do {
                let r = try await api.threadMute(messageID: id, mute: !isMuted)
                guard currentID == id else { return }   // moved on to another topic meanwhile
                muted = r.muted
                rowChanges += 1
                // The Follow toggle shows it at once: muting unfollows, whether or not the reply says so.
                if following != nil { following = r.following ?? (r.muted ? false : following) }
                bookmarkNotice = r.muted ? T("Muted: no notifications, and this thread is left out of your summaries.") : T("Unmuted.")
            } catch {
                guard currentID == id else { return }   // about a topic no longer shown
                fail(isMuted ? T("Couldn’t unmute thread") : T("Couldn’t mute thread"), error)
                // The server may have applied it anyway (an unclear reply, a timeout after the
                // change): show its state rather than guess.
                // Quietly: if it fails too, the mute's own alert stays the one shown.
                if (error as? DcampAPI.APIError)?.isAuthLost != true { await load(quiet: true) }
            }
        }
    }

    private func bookmarkAction(commentID: Int = 0) -> some View {
        let target = BookmarkTarget(messageID: currentID, commentID: commentID)
        let saved = bookmarks.isBookmarked(target)
        return Button {
            Task {
                do {
                    try await bookmarks.set(target, on: !saved)
                    bookmarkNotice = saved ? T("Bookmark removed") : T("Bookmarked")
                } catch { bookmarkError = error.localizedDescription }
            }
        } label: {
            Label(saved ? T("Remove bookmark") : T("Bookmark"), systemImage: saved ? "bookmark.slash" : "bookmark")
        }
        .disabled(bookmarks.pending != nil)
        .accessibilityIdentifier("bookmark-toggle-\(target.key)")
    }

    /// Inline comment composer at the end of the thread (or a read-only notice),
    /// matching the web where the Trix composer sits at the bottom of the thread.
    @ViewBuilder private var composerSection: some View {
        if session.canPost {
            VStack(alignment: .leading, spacing: 8) {
                Text(T("Add a comment")).dcFont(size: 15, weight: .semibold).foregroundStyle(Color.dcInk)
                InlineComposer(placeholder: T("Write a comment… (rich text, @mention)"), model: composerModel, draftKey: "thread:\(currentID)") { html in
                    do {
                        let r = try await api.createComment(messageID: currentID, bodyHTML: html)
                        await load()
                        // Don't hold the send for the (slow, AI) off-topic check: the comment is
                        // posted, so clear the composer now and ask in the background, like the web.
                        if session.offtopicOn, let cid = r.id { Task { await checkOfftopic(commentID: cid) } }
                        return true
                    } catch {
                        composeError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
                        return false
                    }
                }
                // Rounded panel drawn as a background, not .clipShape: clipping cut the
                // @mention popup off at the card edge (only ~3 of 6 suggestions visible).
                .background(RoundedRectangle(cornerRadius: DC.radius)
                    .fill(Color.dcPanel)
                    .overlay(RoundedRectangle(cornerRadius: DC.radius).stroke(Color.dcLine, lineWidth: 1)))
            }
            .padding(.top, 6)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "lock").foregroundStyle(Color.dcMuted)
                Text(T("You have read-only access — posting is for current Decent machine owners."))
                    .dcFont(.footnote).foregroundStyle(Color.dcMuted)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .dcCard()
        }
    }

    // MARK: actions

    private func canModify(_ authorID: Int?) -> Bool {
        guard let authorID else { return false }
        return session.me?.id == authorID || session.isAdmin
    }

    /// True only for threads on the "Problems" board — where message_set_status
    /// (unsolved/solved/notaproblem) is meaningful. Mirrors the web's isProblemsProject.
    private func isProblemsThread(_ m: MessageDetail) -> Bool {
        guard let pid = m.projectId else { return false }
        return session.boards.first(where: { $0.id == pid })?.name == "Problems"
    }

    /// Public web permalink to this thread (or one comment in it) — shared by Copy link and Share.
    /// Same clean path the web builds (dcamp.js tokenToPath): /dcamp/<board-slug>/<thread-slug>[/<cid>];
    /// board slug falls back to "f<pid>" like the web. Without a thread slug, use the legacy hash link.
    private func permalink(commentID: Int? = nil) -> URL {
        var s: String
        if let m = message, let slug = m.slug, !slug.isEmpty, let pid = m.projectId {
            let board = session.boards.first(where: { $0.id == pid })?.slug ?? ""
            s = "https://decentespresso.com/dcamp/\(board.isEmpty ? "f\(pid)" : board)/\(slug)"
            if let commentID { s += "/\(commentID)" }
        } else {
            s = "https://decentespresso.com/support/dcamp/#/message/\(currentID)"
            if let commentID { s += "?c=\(commentID)" }
        }
        return URL(string: s) ?? URL(string: "https://decentespresso.com/dcamp/")!
    }
    private func copyLink(commentID: Int? = nil) {
        UIPasteboard.general.string = permalink(commentID: commentID).absoluteString
    }
    /// Share-sheet preview title for a comment: "Comment — Author" (falls back to the thread subject).
    private func commentShareTitle(_ c: Comment) -> String {
        if let name = c.author?.name, !name.isEmpty { return "\(T("Comment")) — \(name)" }
        return message?.displaySubject ?? T("Comment")
    }
    /// Insert a web-parity quote into the reply composer + scroll to it: an "@Author wrote:"
    /// attribution line (author mention + source link) then a blockquote of the plain-text
    /// selection — mirroring dcamp.js insertQuote.
    private func quote(_ html: String, aid: Int?, aname: String?, src: String?) {
        composerModel.insertQuote(QuoteHTML.make(html, aid: aid, aname: aname, src: src))
        scrollTick += 1
    }
    private func setStatus(_ token: String, for m: MessageDetail) {
        guard token != Self.statusToken(m.categoryName), !statusBusy else { return }
        statusBusy = true
        Task {
            defer { statusBusy = false }
            do {
                let r = try await api.messageSetStatus(id: m.id, status: token)
                guard message?.id == m.id else { return }   // moved on to another topic meanwhile
                if let id = r.categoryId {
                    message?.categoryId = id
                    message?.categoryName = r.categoryName ?? Self.statusOptions.first { $0.token == token }?.label
                    message?.categoryEmoji = r.categoryEmoji
                } else {
                    await load()   // no category in the reply: don't keep the old id (an edit would restore it)
                }
                bookmarkNotice = T("Status updated")
            } catch { fail(T("Couldn’t update status"), error) }
        }
    }

    /// Show a failed action, or sign out if the login has expired (like ShareToDMView).
    private func fail(_ title: String, _ error: Error) {
        if let e = error as? DcampAPI.APIError, e.isAuthLost { Task { await session.authLost() }; return }
        actionErrorTitle = title
        let message = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
        actionError = message == DcampAPI.unreadableReply ? T("Couldn’t read the reply from the server.") : message
    }
    private func toggleFollow() {
        guard let on = following, !rowBusy else { return }
        followBusy = true
        let topic = currentID
        Task {
            defer { followBusy = false }
            do {
                let now = try await api.threadFollow(id: topic, follow: !on)
                guard currentID == topic else { return }   // moved on to another topic meanwhile
                following = now
                rowChanges += 1
                if muted != nil { muted = !now }   // Follow unmutes, Unfollow mutes (same server row)
                bookmarkNotice = now ? T("Following this thread.")
                    : T("You won’t be notified about this thread any more, and it’s left out of your summaries.")
            } catch { fail(T("Couldn’t follow thread"), error) }
        }
    }

    private func pin(_ m: MessageDetail) {
        Task {
            do { try await api.messagePin(id: m.id, pinned: m.pinned != 1); await load() }
            catch { fail(m.pinned == 1 ? T("Couldn’t unpin") : T("Couldn’t pin"), error) }
        }
    }
    /// After a comment posts, ask the server whether it reads as off-topic; if so
    /// offer to split it into its own thread. Only when the server has it on (`offtopic_on`), like the web.
    private func checkOfftopic(commentID: Int) async {
        let topic = currentID
        let s = await api.offtopicSuggest(commentID: commentID)
        // only if the reader is still on that topic (not over one they moved on to)
        if s.suggested, topic == currentID { offtopic = (commentID, s.subject ?? ""); showOfftopic = true }
    }
    private func moveOfftopic(_ cid: Int, subject: String) {
        guard !movingOfftopic else { return }
        movingOfftopic = true
        bookmarkNotice = T("Moving…")
        Task {
            defer { movingOfftopic = false }
            do {
                let r = try await api.offtopicMove(commentID: cid, subject: subject)
                bookmarkNotice = T("Moved to its own thread")
                if let newID = r.newMessageId { message = nil; resetCollapse(); currentID = newID }   // open the new thread in place
                else { await load() }
            } catch {
                bookmarkNotice = nil
                moveError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            }
        }
    }
    private func deleteMessage(_ m: MessageDetail) {
        Task {
            do { try await api.messageStatus(id: m.id, status: "deleted"); dismiss() }
            catch { fail(T("Couldn’t delete"), error) }   // stay on the topic: it wasn't deleted
        }
    }
    private func deleteComment(_ c: Comment) {
        Task {
            do { try await api.commentDelete(id: c.id); await load() }
            catch { fail(T("Couldn’t delete"), error) }
        }
    }

    /// A link in a post. Another topic opens in place; a link to this topic (the "wrote:"
    /// link of a quoted reply) keeps it and scrolls to the reply, loading the whole topic
    /// first if that reply is in the collapsed middle. (Clearing the topic and setting the
    /// same id left a blank page: the opening task only reruns when the id changes.)
    private func route(_ token: String) {
        guard let id = DcampRoute.messageID(from: token) else { return }
        guard id == currentID else { goto(id); return }
        guard let cid = DcampRoute.commentID(from: token), cid > 0 else { return }
        if visibleComments.contains(where: { $0.id == cid }) { jumpTo = cid; return }
        guard hiddenMiddle > 0, !loadingAll else { return }
        loadingAll = true
        showAll = true
        Task {
            if await load() { jumpTo = cid } else { showAll = false }
            loadingAll = false
        }
    }

    /// `message` params: all=1 once "Load all messages" was pressed; c=<cid> for a deep
    /// link into the opening thread, so the server never collapses away the anchor. Every
    /// `load()` (opening, coming back to the screen, Load all, after an edit) sends these;
    /// the 3-second refresh uses `ThreadPoll.params`.
    private var messageParams: [String: String] {
        var p = ["id": String(currentID)]
        if showAll { p["all"] = "1" }
        if let a = commentAnchor, currentID == messageID { p["c"] = String(a) }
        return p
    }

    /// Load (or reload) the topic. If nothing is shown yet, a failure shows an error with Try
    /// again in place of the topic. A failed reload (after pin, delete, edit, "Load all"…) keeps
    /// what's shown and says so in an alert. An expired login signs out; a cancelled request, or
    /// one for a topic left meanwhile, stays silent. `quiet`: a failed reload says nothing
    /// (the refresh's re-read, the check after a failed mute: their own error, if any, is
    /// already shown). Returns whether it loaded.
    @discardableResult
    private func load(quiet: Bool = false) async -> Bool {
        loadGen &+= 1
        let gen = loadGen
        loading = true; defer { if loadGen == gen { loading = false } }
        let startedEmpty = message == nil
        #if DEBUG
        if ThreadReadingFixture.mode != nil {
            let response = ThreadReadingFixture.response
            message = response.message
            comments = response.comments ?? []
            lastVisit = response.lastVisit
            applyCollapse(response)
            return true
        }
        #endif
        let revision = bookmarks.revision, requestedID = currentID, rowRevision = rowChanges
        do {
            let resp: MessageResponse = try await api.call("message", messageParams)
            guard currentID == requestedID else { return false }   // moved on to another topic meanwhile
            bookmarks.applyThread(resp.bookmarks, messageID: requestedID, at: revision)
            message = resp.message
            comments = resp.comments ?? []
            // A Follow/Mute that landed while this was in flight is newer than this reply.
            if rowChanges == rowRevision {
                following = session.me == nil ? nil : resp.following?.on
                muted = session.me == nil ? nil : resp.muted?.on
            }
            if lastVisitFor != requestedID { lastVisit = resp.lastVisit; lastVisitFor = requestedID }
            applyCollapse(resp)
            loadError = nil
            return true
        } catch {
            // Cancelled (left the screen, or the opening task restarted) or now on another
            // topic: nothing to report. (DcampAPI reports a cancelled request as a network
            // error, so Task.isCancelled is the check that works.)
            if Task.isCancelled || currentID != requestedID { return false }
            if let e = error as? DcampAPI.APIError, e.isAuthLost { await session.authLost(); return false }
            let text = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            if message == nil { loadError = text; loadErrorTransient = Self.isTransient(error) }
            else if !startedEmpty, !quiet { fail(T("Couldn’t refresh thread"), error) }
            // (started with nothing shown and another load got there first: nothing to report)
            return false
        }
    }
    private func applyCollapse(_ resp: MessageResponse) {
        if resp.isCollapsed {
            collapsedTotal = resp.total
            collapsedHead = resp.head ?? 10
        } else {
            collapsedTotal = nil
        }
    }
    private func loadAll() {
        loadingAll = true
        showAll = true
        Task {
            if !(await load()) { showAll = false }   // didn't load: back to the collapsed window the poll merges into
            loadingAll = false
        }
    }

    /// Worth retrying by itself: can't reach the server, or a server error. An answer the
    /// server refused (`api`: a missing or private topic, say), a reply it can't read
    /// (`decode`) or a 4xx won't change by itself.
    static func isTransient(_ error: Error) -> Bool {
        guard let code = (error as? DcampAPI.APIError)?.code else { return true }
        if code == "api" || code == "decode" { return false }
        if code.hasPrefix("http4") { return false }
        return true
    }
    /// Quarter seconds before the first quiet retry of a failed first load (3 s). Tests can
    /// slow it (`DCAMP_THREAD_RETRY_SECS`, offline fixture only) to prove Try again works.
    private static var autoRetryTicks: Int {
        #if DEBUG
        if BookmarkFixture.enabled, let s = ProcessInfo.processInfo.environment["DCAMP_THREAD_RETRY_SECS"].flatMap(Double.init) {
            return max(1, Int(s * 4))
        }
        #endif
        return 12
    }

    /// Last comment of the collapsed head window — the "Load all" row goes after it.
    private var headBoundaryID: Int? {
        guard hiddenMiddle > 0, collapsedHead > 0, comments.count >= collapsedHead else { return nil }
        return comments[collapsedHead - 1].id
    }
    private var loadAllRow: some View {
        Button { loadAll() } label: {
            HStack(spacing: 8) {
                if loadingAll { ProgressView().controlSize(.small) } else { Image(systemName: "ellipsis") }
                Text(T("Load all messages") + " (\(hiddenMiddle))").dcFont(size: 14, weight: .semibold)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .foregroundStyle(Color.dcAccentInk)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loadingAll)
        .overlay(alignment: .bottom) { Divider().background(Color.dcLine) }
    }

    /// Poll for new/streaming comments without flashing the whole view. Only
    /// reassigns when something actually changed (count or a streaming body).
    /// A COLLAPSED thread polls append-only (merge by id): the fresh response is again
    /// head+tail, so a plain replace would shuffle the window and never removes the
    /// unshown middle — new comments are appended, changed bodies updated in place.
    private func pollUpdate() async {
        #if DEBUG
        if ThreadReadingFixture.mode != nil { return }
        #endif
        // Nothing shown: load it rather than poll (the opening task's retries have ended).
        // A failure that won't pass by itself waits for Try again.
        // Failures back off like the opening retries: 3 s, then 6, 12… up to a minute.
        if message == nil {
            if emptyWait > 0 { emptyWait -= 1; return }
            if !loading, loadError == nil || loadErrorTransient {
                await load()
                if message == nil { emptyFails += 1; emptyWait = min(1 << min(emptyFails, 5), 20) - 1 }
            }
            return
        }
        emptyFails = 0; emptyWait = 0
        let revision = bookmarks.revision, requestedID = currentID
        let resp: MessageResponse
        do { resp = try await api.call("message", ThreadPoll.params(requestedID)) }
        catch {
            // Polls stay quiet, except an expired login: sign out rather than poll forever.
            if let e = error as? DcampAPI.APIError, e.isAuthLost, currentID == requestedID { await session.authLost() }
            return
        }
        guard currentID == requestedID else { return }   // ignore a reply for another topic
        bookmarks.applyThread(resp.bookmarks, messageID: requestedID, at: revision)
        let u = ThreadPoll.merge(shown: comments, collapsedTotal: collapsedTotal, response: resp)
        let key = "\(requestedID):\(resp.total ?? -1)"
        if u.needsReload, reloadedFor != key {
            // The whole topic again (messageParams: c= / all=1), quietly: a refresh never
            // shows an alert. Once per total; a failed read is tried on the next two
            // refreshes, then left until the total changes (it can be ~1 MB).
            if await load(quiet: true) { reloadedFor = key; reloadFailures = 0 }
            else {
                reloadFailures += 1
                if reloadFailures >= 3 { reloadedFor = key; reloadFailures = 0 }
            }
            return
        }
        if let c = u.comments { comments = c }
        if collapsedTotal != u.collapsedTotal { collapsedTotal = u.collapsedTotal }
        if resp.message.boosts?.list.count != message?.boosts?.list.count { message = resp.message }
    }
}

/// The topic's 3-second refresh.
enum ThreadPoll {
    /// Always the plain topic, never `all=1` or `c=`, whatever opened it. For a long topic
    /// the server answers those with every reply: one live topic's was 923 KB
    /// and took 3–7 s, and resending it every 3 s kept the topic downloading for as long
    /// as it was open. The plain answer is the first and last few replies, ~40 KB, which
    /// is where a new or still-streaming reply shows up.
    static func params(_ id: Int) -> [String: String] { ["id": String(id)] }

    struct Update {
        /// The replies to show, or nil when nothing changed.
        var comments: [Comment]?
        /// Replies in the topic while only some are shown; nil when all of them are.
        var collapsedTotal: Int?
        /// Every reply is meant to be shown, but the short answer can't bring them all: the
        /// topic's total says some are missing between its first and last few (more arrived
        /// than its tail holds: the app slept, refreshes failed, a burst of replies), some
        /// were deleted, or no replies are shown though the answer is collapsed. Read the whole topic again, once.
        var needsReload = false
    }

    /// Fold a poll's answer into what's on screen.
    /// - An uncollapsed answer to an uncollapsed view replaces it (a deleted reply goes).
    /// - A collapsed answer is merged: changed replies are updated, new ones added at the
    ///   end, and nothing is removed. A collapsed view follows the server's `total`; a
    ///   collapsed view whose answer is no longer collapsed takes it whole.
    /// - With every reply shown (Load all, or opened at a reply), the merge stays whole
    ///   (`collapsedTotal` nil) and asks for `needsReload` when its count doesn't match
    ///   the server's total.
    static func merge(shown: [Comment], collapsedTotal: Int?, response resp: MessageResponse) -> Update {
        let fresh = resp.comments ?? []
        guard resp.isCollapsed || collapsedTotal != nil else {
            let changed = fresh.count != shown.count ||
                zip(fresh, shown).contains { $0.body != $1.body || $0.streaming != $1.streaming }
            return Update(comments: changed ? fresh : nil, collapsedTotal: nil)
        }
        var merged = shown
        var changed = false
        let index = Dictionary(shown.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for c in fresh {
            if let i = index[c.id] {
                if merged[i].body != c.body || merged[i].streaming != c.streaming { merged[i] = c; changed = true }
            } else { merged.append(c); changed = true }
        }
        guard collapsedTotal != nil else {
            let missing = shown.isEmpty || (resp.total.map { $0 != merged.count } ?? false)
            return Update(comments: changed ? merged : nil, collapsedTotal: nil, needsReload: missing)
        }
        if resp.isCollapsed { return Update(comments: changed ? merged : nil, collapsedTotal: max(resp.total ?? 0, merged.count)) }
        return Update(comments: fresh, collapsedTotal: nil)    // the topic got short enough to show whole
    }
}

/// "New since your last visit" divider inserted before the first unread comment.
struct SinceLastVisitDivider: View {
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.dcAccent.opacity(0.35)).frame(height: 1)
            Text(T("New since your last visit"))
                .dcFont(size: 11, weight: .bold).foregroundStyle(Color.dcAccentInk).fixedSize()
            Rectangle().fill(Color.dcAccent.opacity(0.35)).frame(height: 1)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// A place in the thread held while it settles (see `ThreadDetailView.pin`).
struct ScrollPin: Equatable {
    let id: String
    let anchor: UnitPoint
    let since = Date()
    static let lifetime: TimeInterval = 8
}
