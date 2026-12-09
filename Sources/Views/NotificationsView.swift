import SwiftUI

/// Localized notification-kind label (the model's `kindLabel` is English-only and,
/// living outside the Views layer, isn't registered for translation). Kept here so
/// the phrases land in `UIStringCatalog`.
@MainActor func notifKindLabel(_ notif: Notif) -> String {
    switch notif.kind {
    case "mention": return T("mentioned you")
    case "dm": return T("sent you a message")
    case "comment_own": return T("replied to your thread")
    case "comment_followed": return T("commented on a thread you follow")
    case "moved": return T("moved your post to its own thread")
    default: return T("new activity")
    }
}

/// The bell and "Recent activity", like the web (dcamp.js fillBell / #/activity). Both read the
/// recent-activity feed (same list + read state as the web). The bell shows only the UNREAD
/// rows: "You're all caught up" when there are none, and "See all activity" at the bottom opens
/// the full feed: unread first (dotted), then an "Earlier" separator and the read history.
/// The home page's Recent activity button opens the full feed directly. Tapping a row marks it
/// read and hands its route to `onOpen`.
struct NotificationsView: View {
    let store: NotificationsStore
    var onOpen: (String) -> Void
    /// Show the whole feed (Recent activity) rather than the bell's unread rows. MainView owns
    /// it: Recent activity sets it before presenting, See all activity sets it from here, and the
    /// sheet's onDismiss resets it so the next bell tap opens on unread.
    @Binding var showAll: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session

    init(store: NotificationsStore, showAll: Binding<Bool>, onOpen: @escaping (String) -> Void) {
        self.store = store
        self.onOpen = onOpen
        _showAll = showAll
    }

    private var rows: [ActivityItem] { showAll ? store.feed : store.feed.filter { !$0.isRead } }

    private var firstReadID: String? {
        guard showAll, store.feed.contains(where: { !$0.isRead }) else { return nil }
        return store.feed.first(where: { $0.isRead })?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                if rows.isEmpty, let error = store.feedError {
                    // Nothing to show and the load failed: say so, never a false "all caught up"
                    // (even when an older, all-read feed is still cached).
                    ContentUnavailableView {
                        Label(T("Couldn't load recent activity"), systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button(T("Try again")) { Task { await store.loadFeed() } }.disabled(store.loadingFeed)
                    }
                    .accessibilityIdentifier("activity-load-error")
                } else if rows.isEmpty && (store.loadingFeed || !store.loadedOnce) {
                    // Not loaded yet (or reloading an empty list): no verdict until the server answers.
                    ProgressView()
                } else if rows.isEmpty {
                    if showAll {
                        ContentUnavailableView(T("No recent activity yet."), systemImage: "clock.arrow.circlepath")
                    } else {
                        ContentUnavailableView(T("You’re all caught up"),
                                               systemImage: "bell.slash",
                                               description: Text(T("New mentions, replies and messages will appear here.")))
                    }
                } else {
                    List {
                        if store.feedError != nil {
                            // A refresh or Load more failed over rows already shown.
                            Button { Task { await store.loadFeed() } } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                    Text(T("Couldn't refresh recent activity")).font(.footnote.weight(.semibold))
                                    Spacer(minLength: 4)
                                    Text(T("Try again")).font(.footnote.weight(.semibold)).foregroundStyle(Color.dcAccent)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(store.loadingFeed)
                            .accessibilityIdentifier("activity-refresh-error")
                        }
                        ForEach(rows) { item in
                            if item.id == firstReadID {
                                Text(T("Earlier")).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                    .textCase(.uppercase).listRowSeparator(.hidden)
                            }
                            Button { open(item) } label: { ActivityRow(item: item) }
                                .buttonStyle(.plain)
                        }
                        if showAll && store.canLoadMore {
                            Button {
                                Task { await store.loadFeed(limit: store.feedLimit + 80) }
                            } label: {
                                HStack { Spacer(); Label(T("Load more"), systemImage: "chevron.down"); Spacer() }
                            }
                            .disabled(store.loadingFeed)
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await store.loadFeed() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !showAll {
                    // the web bell's footer: always there, caught up or not
                    VStack(spacing: 0) {
                        Divider()
                        Button { withAnimation { showAll = true } } label: {
                            Label(T("See all activity"), systemImage: "clock.arrow.circlepath")
                                .font(.body.weight(.semibold)).foregroundStyle(Color.dcAccent)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("see-all-activity")
                    }
                    .background(.bar)
                }
            }
            .navigationTitle(showAll ? T("Recent activity") : T("Notifications"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.feed.contains(where: { !$0.isRead }) {
                        Button(T("Mark all read")) { Task { await store.markAllRead() } }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // Plain green text, not the iOS 26 prominent black-pill glass button.
                    Button { dismiss() } label: {
                        Text(T("Done")).fontWeight(.semibold).foregroundStyle(Color.dcAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .task { await store.loadFeed(limit: 80) }
            .errorAlert(T("Couldn't mark all read"), message: Bindable(store).actionError)
            .onChange(of: store.needsSignIn) { _, lost in
                guard lost else { return }
                store.needsSignIn = false
                Task { await session.authLost() }
            }
        }
    }

    private func open(_ item: ActivityItem) {
        Task { await store.markRead(item) }
        // The reactions roundup opens "Reactions on your posts", like the web (dcamp.js 9112).
        let route = item.kind == "boostsum" ? "#/reactions" : item.route
        guard let route, !route.isEmpty else { return }
        onOpen(route)
        dismiss()
    }
}

/// One feed row: avatar + kind badge, thread title (with "@mentioned you in:" / "Re:"
/// prefix and "+N more"), preview, and "when · who" — mirroring the web's act-row.
struct ActivityRow: View {
    let item: ActivityItem

    private var title: String {
        let base = (item.subject?.isEmpty == false ? item.subject! : (item.actor?.name ?? ""))
        switch item.kind {
        case "comment_own", "comment_followed": return T("Re:") + " " + base
        default: return base
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Avatar(person: item.actor, size: 40)
                Image(systemName: item.icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 19, height: 19)
                    .background(Color(hex: item.badgeHex) ?? Color.accentColor, in: Circle())
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    .offset(x: 5, y: -5)
            }
            VStack(alignment: .leading, spacing: 3) {
                if item.kind == "mention" {
                    Text(T("@mentioned you in:")).font(.caption.weight(.semibold)).foregroundStyle(Color(hex: "#7c3aed") ?? .purple)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !item.isRead { Circle().fill(Color.red).frame(width: 7, height: 7) }
                    Text(PlainText.strip(title)).font(.subheadline.weight(.semibold)).lineLimit(2)
                        .accessibilityIdentifier("notification-title-\(item.id)")
                    if item.moreCount > 0 {
                        Text("+\(item.moreCount) " + T("more"))
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
                if let p = item.preview, !p.isEmpty {
                    Text(PlainText.strip(p)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        .accessibilityIdentifier("notification-preview-\(item.id)")
                }
                Text(RelativeTime.string(item.createdAt) + ((item.actor?.name).map { " · " + $0 } ?? ""))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityIdentifier("notification-meta-\(item.id)")
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .opacity(item.isRead ? 0.75 : 1)
    }
}

struct NotifRow: View {
    let notif: Notif

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Avatar(person: notif.actor, size: 40)
                Image(systemName: notif.icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(Color.accentColor, in: Circle())
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    .offset(x: 4, y: 4)
            }
            VStack(alignment: .leading, spacing: 3) {
                (Text(notif.actor?.name ?? T("Someone")).fontWeight(.semibold)
                 + Text(" \(notifKindLabel(notif))").foregroundColor(.secondary))
                    .font(.subheadline)
                if let preview = notif.preview, !preview.isEmpty {
                    Text(PlainText.strip(preview))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(RelativeTime.string(notif.createdAt))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

/// Cheap HTML→text for notification previews.
enum PlainText {
    /// Whether composer HTML has anything to post: text, or an image / attachment on
    /// its own (a photo with no caption is a real post, as on the web).
    static func hasContent(_ html: String) -> Bool {
        // An attachment counts when it points at an upload (url/href); a lone horizontal
        // rule or empty table attachment doesn't.
        !strip(html).isEmpty || html.contains("<img")
            || html.range(of: "data-trix-attachment=\"[^\"]*&quot;(url|href)&quot;", options: .regularExpression) != nil
    }

    static func strip(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return collapse(Inline.decodeEntities(s))
    }

    /// Runs of whitespace → one space, trimmed (what a browser shows for a title).
    static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Toolbar bell with an unread count badge.
struct NotificationsBell: View {
    let count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: count > 0 ? "bell.badge" : "bell")
                    .symbolRenderingMode(count > 0 ? .multicolor : .monochrome)
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .dcFont(size: 10, weight: .bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                        .offset(x: 10, y: -8)
                }
            }
        }
        .accessibilityLabel(count > 0 ? T("Notifications, {n} unread").replacingOccurrences(of: "{n}", with: "\(count)") : T("Notifications"))
        .accessibilityIdentifier("open-notifications")
    }
}
