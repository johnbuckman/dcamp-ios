import SwiftUI

/// App-wide navigation router for links tapped inside rendered content
/// (mentions → person card, cross-post → thread). Injected once; read anywhere.
@MainActor
@Observable
final class Router {
    var personID: Int?
    var threadID: Int?
    var dmID: Int?
    var threadSiblings: [Int] = []      // ordered thread ids of the board being browsed → prev/next nav
    /// A link shared into dcamp from another app's share sheet, waiting for the
    /// user to pick a DM conversation (MainView presents ShareToDMView for it).
    var pendingShare: SharedLink?

    /// `dcamp-share://dm?url=…&title=…`, sent by the share extension. Returns
    /// false for any other URL.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard url.scheme == "dcamp-share",
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let link = c.queryItems?.first(where: { $0.name == "url" })?.value,
              let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return false }
        let title = c.queryItems?.first(where: { $0.name == "title" })?.value ?? ""
        pendingShare = SharedLink(url: link, title: title)
        return true
    }

    /// Set to open the Chat Room: the chat line to show, or 0 for the latest lines.
    var chatLine: Int?

    /// Set to open a topic at one of its comments.
    var commentTarget: CommentRef?

    func open(route token: String?) {
        if let pid = DcampRoute.personID(from: token) { personID = pid }
        else if let mid = DcampRoute.messageID(from: token) {
            if let cid = DcampRoute.commentID(from: token), cid > 0 { commentTarget = CommentRef(messageID: mid, commentID: cid) }
            else { threadID = mid }
        }
        else if DcampRoute.isChat(token) { chatLine = DcampRoute.chatLineID(from: token) ?? 0 }
    }
}

struct CommentRef: Equatable { var messageID: Int; var commentID: Int }

struct SharedLink: Identifiable, Equatable {
    let id = UUID()
    var url: String
    var title: String
}

/// The summary pinned to the iPad side panel (the web's "Show in sidebar").
@MainActor
@Observable
final class SummaryPin {
    var kind: SummaryKind?
    var bookmarks = false
    var newForYou = false        // the New page, docked (its "Show in sidebar")
    var days: Int = 7
    var title: String = "Summary"
    var visible: Bool { kind != nil || bookmarks || newForYou }
    func clear() { kind = nil; bookmarks = false; newForYou = false }
}

/// Summary target, shared by the summarize bar and the pinned sidebar.
enum SummaryKind: Equatable {
    case home, forum(Int, String), thread(Int), chat
    var label: String {
        switch self {
        case .home: return "dcamp summary"
        case .forum(_, let name): return name
        case .thread: return "Thread summary"
        case .chat: return "Chat summary"
        }
    }
}

/// Server-driven UI strings (ui_map). `t(_:default:)` returns the localized string
/// for the viewer's language, falling back to the English default. Loaded once
/// after login; English viewers get an empty map and always fall back.
@MainActor
@Observable
final class UIStrings {
    /// Shared instance — injected into the environment (for reactive views) AND read by
    /// the global `T(_:)` helper, so the two never diverge.
    static let shared = UIStrings()

    private var map: [String: String] = [:]
    var lang = "en"
    /// Bumped each time the map (re)loads. Views that paint before `load()` finishes
    /// (e.g. the home card grid at launch) read this so they re-render once the
    /// server ui_map arrives — the global `T()` short-circuits on `lang=="en"` before
    /// touching `map`, so it doesn't by itself create an observation dependency.
    private(set) var revision = 0

    func load() async {
        guard lang != "en", !lang.isEmpty else { map = [:]; return }
        // 1. Pull the server's FULL ui_map — the few-hundred already-registered UI
        //    strings for this language, including admin-authored labels the app never
        //    hard-codes: board names + descriptions, category names, etc. (This is what
        //    the web merges at bootstrap; without it, board names stayed English.)
        var m = (try? await DcampAPI.shared.uiMap()) ?? [:]
        // 2. Overlay the app's own chrome catalog so any string not yet in the map gets
        //    registered + translated on demand (then cached server-side).
        let catalog = await DcampAPI.shared.uiStrings(UIStringCatalog.all, lang: lang)
        for (k, v) in catalog { m[k] = v }
        map = m
        revision += 1
    }

    /// Localize a UI string. Falls back to English when there's no translation
    /// (the server's ui_map is populated by a translation backfill).
    func t(_ english: String) -> String {
        guard lang != "en", !lang.isEmpty else { return english }
        return map[english] ?? english
    }
}

/// Localize a UI-chrome string literal. Use in view bodies: `Text(T("Forums"))`.
/// Reads the shared UIStrings; falls back to English until the server ui_map backfill runs.
@MainActor func T(_ english: String) -> String { UIStrings.shared.t(english) }

/// The languages dcamp supports (matches the server's dcamp_all_langs).
struct AppLanguage: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }
    static let all: [AppLanguage] = [
        .init(code: "",         name: "Default"),
        .init(code: "en",       name: "English"),
        .init(code: "fr",       name: "Français"),
        .init(code: "de",       name: "Deutsch"),
        .init(code: "es",       name: "Español"),
        .init(code: "kr",       name: "한국어"),
        .init(code: "zh-hans",  name: "简体中文"),
        .init(code: "zh-hant",  name: "繁體中文"),
        .init(code: "ar",       name: "العربية"),
    ]
    static var isRTL: (String) -> Bool { { $0 == "ar" } }
}
