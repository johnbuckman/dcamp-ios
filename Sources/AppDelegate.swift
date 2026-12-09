import UIKit
import UserNotifications

extension Notification.Name {
    /// Posted with a `route` String in userInfo (e.g. "/message/123") when a push is tapped.
    static let dcampOpenRoute = Notification.Name("dcampOpenRoute")
}

// A UIResponder (not just NSObject) so the Mac menu bar asks it for `buildMenu`.
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    #if targetEnvironment(macCatalyst)
    /// ⌘= as well as ⌘+ for View ▸ Bigger, hidden like Terminal's: on a US keyboard + needs ⇧.
    /// (Checked on a real Mac: a hidden key command still fires here.)
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let bigger = UIKeyCommand(input: "=", modifierFlags: .command, action: #selector(dcTextBigger(_:)))
        bigger.attributes = .hidden
        builder.insertChild(UIMenu(options: .displayInline, children: [bigger]), atEndOfMenu: .view)
    }

    @objc func dcTextBigger(_ sender: Any?) {
        let defaults = UserDefaults.standard
        let now = defaults.object(forKey: MacTextSize.key) as? Double ?? 1
        if let next = MacTextSize.bigger(now) { defaults.set(next, forKey: MacTextSize.key) }
    }
    #endif

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UserActivity.install()   // pollers back off while nobody is using the app
        #if targetEnvironment(macCatalyst)
        UIApplication.installArrowKeyRepeat()   // held arrow keys repeat in text fields (ArrowKeyRepeat.swift)
        #endif

        // If launched from a notification, stash the route so the web view can apply it.
        if let payload = launchOptions?[.remoteNotification] as? [AnyHashable: Any],
           let route = PushManager.route(from: payload) {
            PushManager.shared.pendingRoute = route
        }
        return true
    }

    // MARK: - APNs registration

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        PushManager.shared.didRegister(token: token)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("[dcamp] APNs registration failed: \(error.localizedDescription)")
    }

    // MARK: - Foreground & tap handling

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        // Show banners while the app is in the foreground.
        [.banner, .sound, .badge]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let payload = response.notification.request.content.userInfo
        if let route = PushManager.route(from: payload) {
            await MainActor.run {
                NotificationCenter.default.post(name: .dcampOpenRoute,
                                                object: nil,
                                                userInfo: ["route": route])
            }
        }
    }
}
