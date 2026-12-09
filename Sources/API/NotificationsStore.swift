import SwiftUI
import UserNotifications

/// Notification state, two lanes (same split as the web):
/// - **Bell + inbox** = the recent-activity feed (`activity_feed` / `activity_unread` /
///   `activity_read`). Read state lives on the server (`dcamp_notifs.read_at`), so an
///   item read on the web is read here too, and opening a thread clears its replies.
/// - **Foreground toast** = `notif_poll` (unseen, never-toasted notifications). Each
///   one is toasted once and acked with `notif_seen` — `seen` is ONLY the toast queue
///   and is independent of the feed's read state.
@MainActor
@Observable
final class NotificationsStore {
    var feed: [ActivityItem] = []
    var unread = 0
    var feedLimit = 80
    var loadingFeed = false
    /// A feed load has succeeded since launch. Until then the bell shows progress or the
    /// load error, never "You're all caught up".
    var loadedOnce = false
    /// Why the last feed load failed; nil once one loads. With nothing to show it replaces
    /// the list (never a false "You're all caught up"); over a list it's a "Couldn't refresh" row.
    var feedError: String?
    /// Mark all read failed (the rows stay unread); the view shows it and clears it.
    var actionError: String?
    /// Called when an answer says the login expired (MainView signs the member out). A
    /// callback, not a flag the sheet watches: a row's mark can answer after the sheet closed.
    var onAuthLost: (@MainActor () -> Void)?
    /// The newest freshly-arrived notification to toast (MainView observes it).
    var toast: Notif?

    private let api = DcampAPI.shared
    private let realtime: RealtimeService = PollingRealtime()

    func start() {
        realtime.start(interval: 20) { [weak self] in
            await self?.poll() ?? false
        }
    }

    func stop() { realtime.stop() }

    /// true when a new notification arrived
    @discardableResult
    func poll() async -> Bool {
        var got = false
        if let fresh = try? await api.notifPoll(), !fresh.isEmpty {
            if let newest = fresh.max(by: { $0.id < $1.id }) { toast = newest }
            await api.notifSeen(ids: fresh.map(\.id))
            got = true
        }
        await refreshUnread()
        return got
    }

    func refreshUnread() async {
        guard let n = try? await api.activityUnread() else { return }
        unread = n
        updateBadge()
    }

    func loadFeed(limit: Int? = nil) async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DCAMP_SHOT_SCREEN"] == "textsize" {
            feed = [ActivityItem(kind: "mention", subject: "Coffee discussion", createdAt: 1_790_000_000,
                                 preview: "A notification preview with enough words to show the selected text size.",
                                 read: 0, more: 2, ids: "text-size-fixture",
                                 actor: Person(id: -2, name: "Test Member"))]
            unread = 1
            loadedOnce = true
            return
        }
        #endif
        let previousLimit = feedLimit
        if let limit { feedLimit = limit }
        loadingFeed = true; defer { loadingFeed = false }
        let r: ActivityFeedResult
        do { r = try await api.activityFeed(limit: feedLimit) } catch {
            // A failed Load more must leave its button (and the rows it counted) as they were.
            feedLimit = previousLimit
            // Closing the sheet or a pull-to-refresh cancels the request; DcampAPI reports that
            // as a network error, so ask the task rather than the error.
            if Task.isCancelled { return }
            if let e = error as? DcampAPI.APIError, e.isAuthLost { onAuthLost?(); return }
            feedError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            return
        }
        feedError = nil
        loadedOnce = true
        feed = r.items
        unread = r.unread ?? unread
        updateBadge()
    }

    /// More rows may exist when the server filled the whole window (it caps at 200).
    var canLoadMore: Bool { feed.count >= feedLimit && feedLimit < 200 }

    /// Mark one row read (its notif ids, or the reaction roundup). New-topic rows have
    /// no ids — they clear when the thread is opened (server-side visit hook).
    func markRead(_ item: ActivityItem) async {
        if item.isRead { return }
        let ids = item.ids ?? ""
        let boosts = item.kind == "boostsum"
        // Never empty ids without boosts here: that marks the WHOLE bell read.
        if !ids.isEmpty || boosts {
            // Failed: the row stays unread, here as on the server (quietly, like the web's bellRead).
            do { try await api.activityRead(ids: ids, boosts: boosts) } catch {
                if let e = error as? DcampAPI.APIError, e.isAuthLost { onAuthLost?() }
                return
            }
        }
        if let i = feed.firstIndex(where: { $0.id == item.id }) { feed[i].read = 1 }
        // re-count after the thread visit has had a moment to land server-side
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await refreshUnread() }
    }

    /// Everything in the bell read (empty ids: the whole bell, on purpose). Only on success
    /// do the rows and the badge change; a failure is reported and leaves them unread.
    func markAllRead() async {
        do { try await api.activityRead() } catch {
            if let e = error as? DcampAPI.APIError, e.isAuthLost { onAuthLost?(); return }
            actionError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            return
        }
        for i in feed.indices { feed[i].read = 1 }
        unread = 0
        updateBadge()
    }

    private func updateBadge() {
        let count = unread
        Task {
            // Only touch the app badge once the user has actually granted
            // notifications — calling setBadgeCount while status is undetermined
            // pops the permission prompt prematurely.
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard settings.authorizationStatus == .authorized else { return }
            try? await UNUserNotificationCenter.current().setBadgeCount(count)
        }
    }
}
