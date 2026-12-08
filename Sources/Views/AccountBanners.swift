import SwiftUI

/// The notices the web shows above every page, from bootstrap (dcamp.js boot):
/// - the server's status banner (`status`);
/// - "Your Basecamp login has expired" (`bc_link_expired`): pings, bookmarks and
///   posting under your own name depend on it. The app can't renew a Basecamp link
///   itself (that's a browser sign-in), so it opens dcamp's settings on the web;
///   "Not now" hides it until the next launch;
/// - "Welcome back — your account has been reopened." (`reopened`), for a few seconds.
struct AccountBanners: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            if let status = session.statusBanner {
                Text(status)
                    .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
                    .frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.yellow.opacity(0.25))
                    .accessibilityIdentifier("status-banner")
            }
            if session.bcLinkExpired && !session.bcBannerDismissed { basecampBanner }
            if session.reopened {
                Label(T("Welcome back — your account has been reopened."), systemImage: "hand.wave")
                    .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcAccentInk)
                    .frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.dcAccent.opacity(0.12))
                    .task {
                        try? await Task.sleep(for: .seconds(6))
                        withAnimation { session.reopened = false }
                    }
            }
        }
    }

    private var basecampBanner: some View {
        let noAccess = session.bcLinkNoAccess
        return VStack(alignment: .leading, spacing: 6) {
            Label(noAccess ? T("Your linked Basecamp account can’t open Decent’s Basecamp")
                           : T("Your Basecamp login has expired"),
                  systemImage: "exclamationmark.triangle.fill")
                .dcFont(size: 15, weight: .bold).foregroundStyle(Color.dcInk)
            Text(noAccess
                 ? T("dcamp can’t bring in your Basecamp pings and bookmarks, and your posts are sent to Basecamp as “dcamp”. Link again from dcamp’s settings on the web.")
                 : T("dcamp can no longer bring in your Basecamp pings and bookmarks, and your posts are sent to Basecamp as “dcamp” instead of under your name. Renew your login from dcamp’s settings on the web."))
                .dcFont(size: 14).foregroundStyle(Color.dcInkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    if let url = URL(string: AppConfig.assetBase + "/dcamp/settings") { openURL(url) }
                } label: { Label(T("Open settings on the web"), systemImage: "safari") }
                .buttonStyle(DCPrimaryButtonStyle())
                Button(T("Not now")) { withAnimation { session.bcBannerDismissed = true } }
                    .dcFont(size: 14).foregroundStyle(Color.dcMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.14))
        .accessibilityIdentifier("basecamp-expired-banner")
    }
}
