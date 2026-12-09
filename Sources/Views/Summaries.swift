import SwiftUI

/// Loads an AI summary for a given target + window. Shared by the inline bar and
/// the pinned sidebar.
enum SummaryLoader {
    /// Returns the summary HTML and, for the home summary, the "you were mentioned" block.
    ///
    /// Day summaries are shared and generated once per day: everybody reads that
    /// cached copy rather than each paying for their own. So we PEEK the shared
    /// cache first (an indexed SELECT, no AI) and show the cached summary when it
    /// exists — only generating a fresh one on a cache miss (John's request: use the
    /// cached daily summary, don't recalculate unless necessary).
    static func load(_ kind: SummaryKind, days: Int) async throws -> (html: String, mine: String?) {
        if let cached = try? await fetch(kind, days: days, peek: true),
           let h = cached.summary, !h.isEmpty {
            return (h, (cached.mine?.isEmpty == false) ? cached.mine : nil)
        }
        let r = try await fetch(kind, days: days, peek: false)
        return (r.summary ?? "<p>No activity in this window.</p>", (r.mine?.isEmpty == false) ? r.mine : nil)
    }

    private static func fetch(_ kind: SummaryKind, days: Int, peek: Bool) async throws -> SummaryResult {
        let api = DcampAPI.shared
        switch kind {
        case .home: return try await api.homeSummary(days: days, peek: peek)
        case .forum(let id, _): return try await api.forumSummary(projectID: id, days: days, peek: peek)
        case .thread(let id): return try await api.threadSummary(messageID: id, days: days, peek: peek)
        case .chat: return try await api.chatSummary(days: days, peek: peek)
        }
    }

    /// The cached summary for a window, if one exists: a peek costs no AI call.
    static func peek(_ kind: SummaryKind, days: Int) async -> SummaryResult? {
        guard let r = try? await fetch(kind, days: days, peek: true), r.summary?.isEmpty == false else { return nil }
        return r
    }

    /// What to show for a failed summary: nil when there's nothing to say (cancelled, or
    /// the login expired, which signs the member out).
    @MainActor static func message(for error: Error, session: SessionStore) async -> String? {
        if Task.isCancelled { return nil }
        if (error as? DcampAPI.APIError)?.isAuthLost == true { await session.authLost(); return nil }
        return error.localizedDescription
    }

    /// Whole days since a visit, 1…30 (dcamp.js defaultSummaryDays).
    static func daysSince(_ epoch: Int, now: Date = Date()) -> Int {
        let d = Int((now.timeIntervalSince1970 - Double(epoch)) / 86400 + 0.999_999)
        return max(1, min(30, d))
    }
}

/// The ✨ summary bar, like the web's summarizeBar:
/// - the window starts at "since your last visit (N days)" when the visit is known,
///   else the past 7 days, and can be any of 1–30 days;
/// - each window is peeked first (no AI): an existing summary reads "Show summary"
///   and appears as soon as that window is picked; otherwise "Summarize" makes one;
/// - the summary says which window it covers and when it was made ("as of …").
/// On iPad, "Show in sidebar" pins it to a persistent side panel.
struct SummarizeBar<Extra: View>: View {
    let kind: SummaryKind
    /// The viewer's previous visit (epoch), for "since your last visit". The home
    /// bar asks the server instead (home_summary_info).
    var lastVisit: Int? = nil
    /// Shown right after the window picker, before Show summary (the home page's New
    /// pill on a phone, where that line has room to spare and nothing then shifts when
    /// its count comes and goes).
    var besideWindow: AnyView? = nil
    /// Something else opened under the bar (the home page's New list): close the summary,
    /// as the web does. `onExpand` is told when the member opens the summary, so that can
    /// close; a summary that arrives by itself (a peek) doesn't open while the other is
    /// open (it's loaded, so opening it later is instant).
    var otherOpen = false
    var onExpand: () -> Void = {}
    /// Shown after the buttons (on home: the New pill on iPad/Mac, then Email summaries).
    @ViewBuilder var extra: () -> Extra

    @Environment(SummaryPin.self) private var pin
    @Environment(\.horizontalSizeClass) private var hSize

    enum Window: Hashable { case visit, days(Int) }

    @State private var window: Window = .days(7)
    @State private var daysSinceVisit: Int?
    @State private var userPicked = false
    @State private var expanded = false
    /// Why the last Summarize failed; shown in the panel with Try again.
    @State private var loadError: String?
    @Environment(SessionStore.self) private var session
    @State private var html: String?
    @State private var mine: String?
    @State private var asOf: Int?
    @State private var shownWindow: Window?     // the window `html` belongs to
    /// The window a Summarize is building. The spinner shows only while that window is
    /// picked: another window's cached summary isn't hidden behind it, and one build
    /// ending doesn't stop another's spinner.
    @State private var building: Window?
    private var loading: Bool { building == window }
    @State private var probe: Task<Void, Never>?

    private var windowDays: Int {
        switch window { case .visit: daysSinceVisit ?? 7; case .days(let d): d }
    }
    private var haveSummary: Bool { html != nil && shownWindow == window }

    var body: some View {
        bar
            .onChange(of: otherOpen) { _, open in if open { expanded = false } }
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(hSpacing: 10, vSpacing: 8) {
                Menu {
                    if let n = daysSinceVisit {
                        Button(Self.visitLabel(n)) { pick(.visit) }
                    }
                    ForEach(1...30, id: \.self) { d in
                        Button(Self.daysLabel(d)) { pick(.days(d)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(label(window)).dcFont(size: 14, weight: .medium)
                        Image(systemName: "chevron.down").dcFont(size: 10)
                    }
                    .foregroundStyle(Color.dcInkSoft)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.dcPanel, in: Capsule())
                    .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
                }
                .accessibilityIdentifier("summary-window")
                if let besideWindow { besideWindow }
                Button(expanded ? T("Hide summary") : haveSummary ? T("Show summary") : T("Summarize")) { toggle() }
                    .buttonStyle(DCPrimaryButtonStyle())
                    .accessibilityIdentifier("summary-go")
                if expanded && hSize == .regular {
                    Button { pinToSidebar() } label: { Label(T("Show in sidebar"), systemImage: "sidebar.left") }
                        .dcFont(size: 13)
                }
                extra()
            }

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text(header).dcFont(size: 13, weight: .semibold).foregroundStyle(Color.dcMuted)
                    // Home summary; only with this window's summary, not over another's spinner or error.
                    if let mine, shownWindow == window, loadError == nil, !loading { MentionedCallout(html: mine) }
                    Group {
                        if loading {
                            HStack(spacing: 8) { ProgressView(); Text(T("Summarizing…")).dcFont(.footnote).foregroundStyle(Color.dcMuted) }
                                .frame(maxWidth: .infinity).padding(.vertical, 20)
                        } else if let loadError {
                            SummaryErrorView(message: loadError) { Task { await reload() } }
                        } else if let html {
                            TrixContentView(html: html, paragraphSpacing: 8).dcFont(size: 15)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: DC.radius))
                .overlay(RoundedRectangle(cornerRadius: DC.radius).stroke(Color.dcLine, lineWidth: 1))
            }
        }
        // Work out "since your last visit", then peek the starting window (no auto-show:
        // the button just says "Show summary" when one exists, like the web).
        .task(id: lastVisit) {
            if case .home = kind {
                let info = await DcampAPI.shared.homeSummaryInfo()
                if info.first != true, let h = info.hours, h > 0 {
                    daysSinceVisit = max(1, min(30, (h + 23) / 24))
                }
            } else if let lastVisit, lastVisit > 0 {
                daysSinceVisit = SummaryLoader.daysSince(lastVisit)
            }
            if !userPicked, daysSinceVisit != nil { window = .visit }
            await peek(show: false)
        }
    }

    /// "Summary · since your last visit · as of 3h ago" / "Summary · past 7 days".
    private var header: String {
        var h = shownWindow == .visit ? T("Summary · since your last visit")
                                      : T("Summary") + " · " + Self.daysLabel(windowDays)
        if let asOf { h += " · " + T("as of") + " " + RelativeTime.string(asOf) }
        return h
    }

    private func label(_ w: Window) -> String {
        switch w { case .visit: Self.visitLabel(daysSinceVisit ?? 1); case .days(let d): Self.daysLabel(d) }
    }

    /// Localized "past N days" label. Uses a `{n}` template (like the web's `tn`)
    /// so the number's position is chosen by the translation, not hard-coded.
    static func daysLabel(_ d: Int) -> String {
        let tmpl = d == 1 ? T("past {n} day") : T("past {n} days")
        return tmpl.replacingOccurrences(of: "{n}", with: "\(d)")
    }
    static func visitLabel(_ d: Int) -> String {
        let n = (d == 1 ? T("{n} day") : T("{n} days")).replacingOccurrences(of: "{n}", with: "\(d)")
        return T("since your last visit") + " (" + n + ")"
    }

    /// A new window: drop the old summary, and show this one at once if it exists.
    private func pick(_ w: Window) {
        userPicked = true
        guard w != window else { return }
        window = w
        expanded = false
        loadError = nil
        probe?.cancel()
        // A topic's peek (dcamp_summary_peek) ignores the window and returns the
        // latest cached summary, which would be shown under the wrong "past N days"
        // header. For topics, Summarize builds the picked window instead.
        if case .thread = kind { return }
        probe = Task { await peek(show: true) }
    }

    private func peek(show: Bool) async {
        let w = window, d = windowDays
        guard let r = await SummaryLoader.peek(kind, days: d), !Task.isCancelled, w == window else { return }
        html = r.summary; mine = (r.mine?.isEmpty == false) ? r.mine : nil; asOf = r.asOf; shownWindow = w
        loadError = nil
        if show && !otherOpen { expanded = true }
    }

    private func toggle() {
        if expanded { expanded = false; return }
        expanded = true
        onExpand()
        // Already peeked or made (no API call), or still being made: don't start a second build.
        if haveSummary || building == window { return }
        Task { await reload() }
    }
    private func reload() async {
        let w = window
        building = w; loadError = nil
        defer { if building == w { building = nil } }
        do {
            let r = try await SummaryLoader.load(kind, days: windowDays)
            // Another window was picked meanwhile: what's shown is that one's, not this.
            guard w == window else { return }
            html = r.html; mine = r.mine; asOf = nil; shownWindow = w; loadError = nil
        } catch {
            let message = await SummaryLoader.message(for: error, session: session)
            guard w == window else { return }
            loadError = message
        }
    }
    private func pinToSidebar() {
        pin.bookmarks = false
        pin.kind = kind; pin.days = windowDays; pin.title = kind.label
        expanded = false
    }
}

extension SummarizeBar where Extra == EmptyView {
    init(kind: SummaryKind, lastVisit: Int? = nil) {
        self.init(kind: kind, lastVisit: lastVisit, extra: { EmptyView() })
    }
}

/// The "You were mentioned" callout above the home summary (inline and in the sidebar).
struct MentionedCallout: View {
    let html: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(T("You were mentioned"), systemImage: "at.circle.fill")
                .dcFont(size: 13, weight: .bold).foregroundStyle(Color.dcAccentInk)
            TrixContentView(html: html, paragraphSpacing: 8).dcFont(size: 14)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.dcAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Persistent iPad side panel showing the pinned summary.
struct SummarySidebarView: View {
    @Environment(SummaryPin.self) private var pin
    @Environment(SessionStore.self) private var session
    @State private var html: String?
    @State private var mine: String?
    @State private var loading = true
    @State private var loadError: String?
    @State private var retries = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(.yellow)
                Text(pin.title).dcFont(size: 15, weight: .bold).foregroundStyle(Color.dcInk).lineLimit(1)
                Spacer()
                Button { pin.clear() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.dcMuted) }
            }
            .padding(12)
            Divider().background(Color.dcLine)
            ScrollView {
                if loading {
                    ProgressView().padding(.top, 40)
                } else if let loadError {
                    // Through .task(id:), so pinning another summary cancels the retry.
                    SummaryErrorView(message: loadError) { retries += 1 }.padding(14)
                } else if let html {
                    VStack(alignment: .leading, spacing: 10) {
                        if let mine { MentionedCallout(html: mine) }
                        TrixContentView(html: html, paragraphSpacing: 8).dcFont(size: 14)
                    }
                    .padding(14)
                }
            }
        }
        .background(Color.dcBg)
        .task(id: "\(pinKey)#\(retries)") { await load() }
    }

    private var pinKey: String { "\(String(describing: pin.kind))-\(pin.days)" }
    private func load() async {
        guard let kind = pin.kind else { return }
        // A newer pin replaced this load (its .task was cancelled): leave the panel to it.
        loading = true; defer { if !Task.isCancelled { loading = false } }
        loadError = nil
        do {
            let r = try await SummaryLoader.load(kind, days: pin.days)
            guard !Task.isCancelled else { return }
            html = r.html; mine = r.mine
        } catch {
            guard let message = await SummaryLoader.message(for: error, session: session) else { return }
            html = nil; mine = nil
            loadError = message
        }
    }
}

/// A summary that couldn't be made: say so, with Try again (not an empty panel).
struct SummaryErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(T("Couldn't load the summary."), systemImage: "exclamationmark.triangle")
                .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcInk)
                .accessibilityIdentifier("summary-error")   // on the title: a container's id replaces its children's
            Text(message).dcFont(.footnote).foregroundStyle(Color.dcMuted)
            Button(T("Try again"), action: retry)
                .buttonStyle(DCPrimaryButtonStyle())
                .accessibilityIdentifier("summary-retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Summaries-by-email page

/// The full "Summaries by email" page: choose sources + frequency, preview the
/// activity digest, email a sample, and toggle the email subscription.
struct EmailSummariesView: View {
    @Environment(SessionStore.self) private var session
    @State private var period = "week"
    @State private var emailEnabled = false
    @State private var selectedSources: Set<String> = []
    @State private var digest: String?
    @State private var loading = false
    @State private var sampleSentAt: Date?
    @State private var loaded = false
    private let api = DcampAPI.shared

    private var sourceOptions: [(String, String)] {
        // The 4 forums (by id) plus the Chat Room, mirroring the web.
        session.boards.filter(\.isCore).map { (String($0.id), $0.name) } + [("chat", T("Chat Room"))]
    }
    private var sourcesCSV: String { selectedSources.sorted().joined(separator: ",") }

    var body: some View {
        Form {
            Section(T("Frequency")) {
                Picker(T("Send me a summary"), selection: $period) {
                    Text(T("Daily")).tag("day"); Text(T("Weekly")).tag("week"); Text(T("Monthly")).tag("month")
                }.pickerStyle(.segmented)
                Toggle(T("Email me summaries"), isOn: $emailEnabled)
                if emailEnabled { Text(signupLabel).dcFont(.caption).foregroundStyle(Color.dcMuted) }
            }
            Section(T("Include")) {
                ForEach(sourceOptions, id: \.0) { id, name in
                    Toggle(name, isOn: Binding(
                        get: { selectedSources.contains(id) },
                        set: { on in if on { selectedSources.insert(id) } else { selectedSources.remove(id) } }
                    ))
                }
            }
            Section {
                Button { Task { await save() } } label: { Text(T("Save summary settings")) }
                Button { Task { await sendSample() } } label: {
                    Label(sampleSentAt == nil ? T("Email me a sample") : T("Sample sent"), systemImage: "paperplane")
                }.disabled(sampleSentAt != nil && Date().timeIntervalSince(sampleSentAt!) < 60)
            }
            Section(T("Preview")) {
                if loading { HStack { ProgressView(); Text(T("Generating…")).foregroundStyle(Color.dcMuted) } }
                else if let d = digest { TrixContentView(html: d, paragraphSpacing: 8).dcFont(size: 14) }
                else { Button(T("Preview my digest")) { Task { await preview() } } }
            }
        }
        .scrollContentBackground(.hidden).background(Color.dcBg)
        .navigationTitle(T("Summaries by email")).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: period) { _, _ in digest = nil }
    }

    private var signupLabel: String {
        switch period {
        case "day": return T("You’re signed up for daily summaries.")
        case "month": return T("You’re signed up for monthly summaries.")
        default: return T("You’re signed up for weekly summaries.")
        }
    }

    private func load() async {
        guard !loaded else { return }
        let p = await api.summaryPrefsGet()
        period = p.period ?? "week"
        emailEnabled = (p.emailEnabled ?? 0) != 0
        selectedSources = Set((p.sources ?? "").split(separator: ",").map(String.init))
        loaded = true
    }
    private func preview() async {
        loading = true; defer { loading = false }
        digest = (await api.activitySummary(sources: sourcesCSV, period: period)).summary
    }
    private func save() async {
        await api.summaryPrefsSave(sources: sourcesCSV, period: period, emailEnabled: emailEnabled)
    }
    private func sendSample() async {
        await api.summaryEmailSample(sources: sourcesCSV, period: period)
        sampleSentAt = Date()
    }
}
