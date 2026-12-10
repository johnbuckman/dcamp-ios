import SwiftUI

/// Full-text search across threads, comments, chat and DMs, like the web's search page —
/// with facets (type, forum, posted by, experts-only), sort, term highlighting, row
/// metadata, and an inline "Ask Derek" answer panel. The server's `people` are the authors
/// of the matches (a filter, as on the web), not a search of member names. Every match is shown, ranked,
/// like the web (dcamp.js dropped its weak-results fold on 2026-10-26).
struct SearchView: View {
    @Binding var path: [Dest]
    @Environment(Router.self) private var router
    @Environment(SessionStore.self) private var session
    @State private var query = ""
    @State private var response = SearchResponse()
    @State private var searching = false
    @State private var task: Task<Void, Never>?

    @State private var types: Set<String> = Set(Self.typeKeys)
    @State private var years = 1                 // "Within": 1…10 years, 0 = all time; the web starts at 1 year
    @State private var sortNewest = false
    /// Forums and authors picked (empty = all), as the web's Forums / People checkboxes.
    /// Experts only and picking authors exclude each other, as on the web.
    @State private var selectedForums: Set<Int> = []
    @State private var selectedPeople: Set<Int> = []
    @State private var expertsOnly = false       // all members by default; experts is opt-in
    @State private var showAllPeople = false     // authors capped at peopleCap rows so results stay in view
    private let peopleCap = 5

    // Ask-Derek
    @State private var derekAnswer: String? = nil
    @State private var derekLoading = false
    @State private var derekError: String?
    @State private var derekTask: Task<Void, Never>?
    @State private var showHelp = false
    @State private var searchActive = false     // the search field has focus
    @State private var searchError: String?
    @State private var openError: String?

    private let api = DcampAPI.shared
    // NB: the server's DM search facet key is "pings" (not "dms").
    // Blog and Docs are their own types on the server (every blog post and doc), as on the web.
    static let typeKeys = ["messages", "comments", "chat", "pings", "blog", "docs"]
    private var allTypes: [(String, String)] {
        [("messages", T("Threads")), ("comments", T("Comments")), ("chat", T("Chat")), ("pings", T("DMs")),
         ("blog", T("Blog")), ("docs", T("Docs"))]
    }

    // MARK: derived

    /// Every match, ranked by the server's score (or newest first). No fold for weaker
    /// hits: one outlier repeating a common word could hide all the real ones.
    private var visibleResults: [SearchHit] {
        var r = response.results.filter {
            Self.passes($0, forums: selectedForums, people: selectedPeople, expertsOnly: expertsOnly,
                        experts: response.experts ?? [], me: session.me?.id)
        }
        if sortNewest { r.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) } }
        else { r.sort { ($0.score ?? 0) > ($1.score ?? 0) } }
        return r
    }
    /// dcamp.js `visible(r)`: Experts only (experts and you) or the picked authors; the
    /// picked forums, where chat and DMs (no forum) always pass.
    static func passes(_ hit: SearchHit, forums: Set<Int>, people: Set<Int>, expertsOnly: Bool,
                       experts: [Int], me: Int?) -> Bool {
        if expertsOnly { if !byExpert(hit, experts: experts, me: me) { return false } }
        else if !people.isEmpty, !people.contains(hit.author?.id ?? -1) { return false }
        if !forums.isEmpty, let f = hit.forumId, f != 0, !forums.contains(f) { return false }
        return true
    }

    var body: some View {
        List {
            if query.count >= 2 {
                Section { askDerekPanel }
            }
            Section { filterBar }
            // In the list, under the filters: as an overlay it was drawn over them at large sizes.
            if showsEmptyState {
                Section { emptyState.frame(maxWidth: .infinity) }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if !response.people.isEmpty && !response.results.isEmpty {
                postedBySection
            }
            if !visibleResults.isEmpty || filteredOut {
                Section(T("Results") + " (\(visibleResults.count))") {
                    ForEach(visibleResults, id: \.uid) { hit in
                        Button { open(hit) } label: { SearchHitRow(hit: hit, terms: queryTerms) }
                    }
                    if filteredOut {
                        Text(T("No matches.")).foregroundStyle(Color.dcMuted)
                            .accessibilityIdentifier("search-filtered-out")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.dcBg)
        .searchable(text: $query, isPresented: $searchActive, prompt: Text(T("Search messages, comments, chat, your DMs…")))
        .task {
            // Opened from the search button: put the cursor in the field, like the web.
            // (A short wait: activating it mid-push is ignored.)
            guard query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            searchActive = true
        }
        .onChange(of: query) { _, q in schedule(q); derekAnswer = nil; derekError = nil; derekTask?.cancel(); derekLoading = false }
        .onChange(of: years) { _, _ in schedule(query) }
        .navigationTitle(T("Search"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showHelp = true } label: { Image(systemName: "info.circle") }
            }
        }
        .rootSheet(isPresented: $showHelp) { SearchHelpSheet() }
        .alert(T("Couldn’t open"), isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button(T("OK")) { openError = nil }
        } message: { Text(openError ?? "") }
        #if DEBUG
        .onAppear {   // headless harness: DCAMP_SHOT_QUERY pre-fills the query
            let env = ProcessInfo.processInfo.environment
            if query.isEmpty, let q = env["DCAMP_SHOT_QUERY"] { query = q }
        }
        #endif
    }

    // MARK: Posted by

    /// The matches' authors, as the web's People facet: tap to show only their posts
    /// (several can be picked; All clears). Their avatar opens their card.
    private var postedBySection: some View {
        // One row per person: the server keys authors on the raw id, so a merged login and its
        // master (or several deleted authors, id 0) can arrive twice with the same id.
        var seen = Set<Int>()
        let people = response.people.filter { seen.insert($0.id).inserted }
        // One list row holding a plain stack, not a list row per person: the Mac's list reuses
        // row cells, and when a pick also reshaped the results below, lower rows kept their
        // old checkmark (missing, or left on someone no longer picked) though the filter was
        // right. A stack in one row redraws with every change.
        return Section {
          VStack(spacing: 0) {
            PostedByRow(selected: selectedPeople.isEmpty && !expertsOnly, id: "search-people-all",
                        onTap: { selectedPeople = []; expertsOnly = false }) {
                Text(T("Everyone")).foregroundStyle(Color.dcInk)
            }
            ForEach(showAllPeople ? people : Array(people.prefix(peopleCap))) { person in
                Divider()
                PostedByRow(selected: selectedPeople.contains(person.id), id: "search-person-\(person.id)",
                            onAvatar: { router.personID = person.id }, avatar: person,
                            onTap: { togglePerson(person.id) }) {
                    HStack(spacing: 10) {
                        Text(person.name).foregroundStyle(Color.dcInk).lineLimit(1)
                        // one-line row: keep the badge on one line, truncate the name
                        // (MachineBadge wraps only inside AuthorLine's FlowLayout)
                        MachineBadge(person: person).lineLimit(1).fixedSize()
                        if isExpert(person.id) {
                            Image(systemName: "star.fill").dcFont(.caption2).foregroundStyle(Color.dcAccent)
                        }
                    }
                }
                .contextMenu { Button(T("View profile")) { router.personID = person.id } }
            }
            if !showAllPeople && people.count > peopleCap {
                Divider()
                Button { showAllPeople = true } label: {
                    Text(T("Show all {n} people").replacingOccurrences(of: "{n}", with: "\(people.count)"))
                        .dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcAccentInk)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
          }
          .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } header: {
            Text(T("Posted by") + " (\(people.count))")
        }
    }

    /// Picking authors turns Experts only off, as on the web (they exclude each other).
    private func togglePerson(_ id: Int) {
        expertsOnly = false
        if selectedPeople.contains(id) { selectedPeople.remove(id) } else { selectedPeople.insert(id) }
    }

    // MARK: Ask-Derek

    @ViewBuilder private var askDerekPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = derekAnswer {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(Color.dcAccent)
                    Text(T("Derek says")).dcFont(size: 14, weight: .bold).foregroundStyle(Color.dcInk)
                }
                TrixContentView(html: a, onRoute: routeToken, paragraphSpacing: 8).dcFont(size: 15)
            } else {
                if let derekError {
                    Text(derekError).dcFont(size: 14).foregroundStyle(.red)
                        .accessibilityIdentifier("derek-error")
                }
                Button { askDerek() } label: {
                    HStack(spacing: 8) {
                        if derekLoading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "sparkles") }
                        Text(derekLoading ? T("Derek is thinking…") : T("Ask Derek about “{q}”").replacingOccurrences(of: "{q}", with: query))
                            .dcFont(size: 15, weight: .semibold)
                    }
                    .foregroundStyle(Color.dcAccentInk)
                }
                .disabled(derekLoading)
            }
        }
        .padding(.vertical, 2)
    }

    private func askDerek() {
        derekTask?.cancel()
        derekAnswer = nil; derekError = nil; derekLoading = true
        let q = Self.serverQuery(query)
        derekTask = Task {
            // Like the web: start, then poll every 0.7s for up to ~180s (Derek can be slow);
            // any failure or timeout says so instead of quietly resetting the button.
            @MainActor func fail(_ e: Error? = nil) {
                derekLoading = false
                derekError = (e as? DcampAPI.APIError)?.message ?? T("Derek couldn’t answer.")
            }
            do {
                let start = try await api.derekSearchStart(q)
                guard let token = start.token, !token.isEmpty else { return fail() }
                for _ in 0..<Self.derekPolls {
                    try await Task.sleep(nanoseconds: 700_000_000)
                    let poll = try await api.derekSearchPoll(token: token)
                    if poll.isDone {
                        derekAnswer = (poll.answer?.isEmpty == false) ? poll.answer : "<p>" + T("No answer found.") + "</p>"
                        derekLoading = false
                        return
                    }
                }
                fail()
            } catch {
                if Task.isCancelled || error is CancellationError { return }   // a new query took over
                fail(error)
            }
        }
    }

    // MARK: filters

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    DCFilterPill(icon: "checklist", title: T("All"), active: types.count == Self.typeKeys.count) {
                        // As the web's All box: all on, or (when they all are) all off.
                        types = types.count == Self.typeKeys.count ? [] : Set(Self.typeKeys)
                        schedule(query)
                    }
                    .accessibilityIdentifier("search-types-all")
                    ForEach(allTypes, id: \.0) { key, label in
                        DCFilterPill(icon: "line.3.horizontal.decrease", title: label, active: types.contains(key)) {
                            if types.contains(key) { types.remove(key) } else { types.insert(key) }
                            schedule(query)
                        }
                    }
                    Menu {
                        Picker(T("Within"), selection: $years) {
                            ForEach(1...10, id: \.self) { y in Text(Self.yearsLabel(y)).tag(y) }
                            Text(T("All time")).tag(0)
                        }
                    } label: { DCFilterPill(icon: "calendar", title: Self.yearsLabel(years), active: years != 0) {}.allowsHitTesting(false) }
                    .accessibilityIdentifier("search-within")
                    Menu {
                        Picker(T("Sort"), selection: $sortNewest) {
                            Text(T("Relevance")).tag(false); Text(T("Newest")).tag(true)
                        }
                    } label: { DCFilterPill(icon: "arrow.up.arrow.down", title: sortNewest ? T("Newest") : T("Relevance"), active: false) {}.allowsHitTesting(false) }
                }
            }
            if let forums = response.forums, forums.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        DCFilterPill(icon: "square.grid.2x2", title: T("All forums"), active: selectedForums.isEmpty) { selectedForums = [] }
                        ForEach(forums) { f in
                            // Several can be picked, like the web's Forums checkboxes; chat and DMs stay.
                            DCFilterPill(icon: "bubble.left", title: f.name, active: selectedForums.contains(f.id)) {
                                if selectedForums.contains(f.id) { selectedForums.remove(f.id) } else { selectedForums.insert(f.id) }
                            }
                            .accessibilityIdentifier("search-forum-\(f.id)")
                        }
                    }
                }
            }
            // With the authors, as on the web (it counts you as an expert, so it's never empty).
            if !response.people.isEmpty {
                Toggle(isOn: $expertsOnly) { Text(T("Experts only")).dcFont(size: 13, weight: .semibold) }
                    .toggleStyle(.button).tint(.dcAccent).dcFont(.caption)
                    .onChange(of: expertsOnly) { _, on in if on { selectedPeople = [] } }
                    .accessibilityIdentifier("search-experts-only")
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
    }

    /// True when `emptyState` has something to show (no empty section above the results).
    private var showsEmptyState: Bool {
        searching || query.count < 2 || searchError != nil || (visibleResults.isEmpty && !filteredOut)
    }
    /// The search found something but the picked people / forums hide all of it. Like the
    /// web ("Results: 0"), that's said in the results' place: a box above the filters moved
    /// the people list under the pointer, so the next click landed on someone else.
    private var filteredOut: Bool { !response.results.isEmpty && visibleResults.isEmpty }
    @ViewBuilder private var emptyState: some View {
        if searching {
            ProgressView()
        } else if query.count >= 2, let searchError {
            ContentUnavailableView(T("Search failed"), systemImage: "exclamationmark.triangle",
                                   description: Text(searchError))
        } else if query.count >= 2 && visibleResults.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if query.count < 2 {
            ContentUnavailableView(T("Search dcamp"), systemImage: "magnifyingglass",
                                   description: Text(T("Find threads, comments, chat and DMs.")))
        }
    }

    // MARK: search + routing

    /// The query as the server reads it. macOS (and iOS) smart punctuation turns a typed
    /// `"` into “ ”, which the server's `"exact phrase"` operator doesn't recognise, so a
    /// quoted search silently ran as loose words. A browser field never substitutes.
    static func serverQuery(_ q: String) -> String {
        q.replacingOccurrences(of: "[“”„‟″]", with: "\"", options: .regularExpression)
    }
    /// Words to highlight: the search operators (`+word -word "phrase" word*`) stripped,
    /// like dcamp.js.
    private var queryTerms: [String] {
        Self.serverQuery(query).lowercased()
            .replacingOccurrences(of: "[+\\-\"*()~<>]", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 2 }
    }
    private func isExpert(_ id: Int) -> Bool { (response.experts ?? []).contains(id) }
    static func byExpert(_ hit: SearchHit, experts: [Int], me: Int?) -> Bool {
        guard let id = hit.author?.id else { return false }
        return id == me || experts.contains(id)
    }
    /// The `types` the server is asked for, in a stable order.
    static func typesParam(_ types: Set<String>) -> String { typeKeys.filter(types.contains).joined(separator: ",") }
    /// ~180s of 0.7s polls, as on the web (dcamp.js: 260 tries).
    static let derekPolls = 260
    static func yearsLabel(_ y: Int) -> String {
        y == 0 ? T("All time") : y == 1 ? T("Within 1 year") : T("Within {n} years").replacingOccurrences(of: "{n}", with: "\(y)")
    }

    private func schedule(_ q: String) {
        task?.cancel()
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { response = SearchResponse(); return }
        // No type picked shows nothing, like the web (it used to quietly search them all).
        guard !types.isEmpty else { response = SearchResponse(); searchError = nil; return }
        task = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            searching = true; defer { searching = false }
            let t = Self.typesParam(types)
            do {
                let r = try await api.search(Self.serverQuery(q), types: t, years: years)
                guard !Task.isCancelled else { return }   // a newer query has taken over
                response = r; selectedForums = []; selectedPeople = []; showAllPeople = false; searchError = nil
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                // Don't leave the previous query's results under the new text.
                response = SearchResponse()
                searchError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            }
        }
    }

    private func routeToken(_ token: String) {
        if let id = DcampRoute.messageID(from: token) { path.append(.thread(id)) }
        else if let id = DcampRoute.personID(from: token) { router.personID = id }
    }

    private func open(_ hit: SearchHit) {
        switch hit.type {
        case "chat": path.append((DcampRoute.chatLineID(from: hit.link) ?? hit.id).map { .chatAt($0) } ?? .chat)
        case "ping", "pings", "dm":
            // The server's DM hit type is "ping" (dcamp.js typeLabel); before, it fell to
            // the thread branch below and the tap did nothing. A DM hit links to its
            // message ("#/pings/12?m=345"): open the conversation there.
            // No fallback to hit.id: for a "ping" hit that's the MESSAGE id, and opening
            // it as a conversation id would land in someone else's thread.
            if let dest = DcampRoute.dmDest(from: hit.link) { path.append(dest) }
            else { openError = T("This result can’t be opened.") }
        default:   // message + comment → parent thread
            if let mid = DcampRoute.messageID(from: hit.link) ?? (hit.type == "message" ? hit.id : nil) {
                path.append(.thread(mid))
            }
        }
    }
}

// MARK: - Row

struct SearchHitRow: View {
    let hit: SearchHit
    var terms: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TypePill(type: hit.type)
                Text(highlighted(hit.title ?? T("Untitled"))).dcFont(size: 15, weight: .semibold)
                    .foregroundStyle(Color.dcInk).lineLimit(1)
                if hit.isUntranslated {
                    Text(T("(not yet translated)")).dcFont(size: 10).foregroundStyle(Color.dcMuted)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
                }
            }
            if let s = hit.snippet, !s.isEmpty {
                Text(highlighted(PlainText.strip(s))).dcFont(size: 13).foregroundStyle(Color.dcInkSoft).lineLimit(2)
            }
            metaLine
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var metaLine: some View {
        let bits: [String] = [hit.author?.name, hit.forum, hit.createdAt.map { RelativeTime.string($0) }].compactMap { $0 }.filter { !$0.isEmpty }
        if !bits.isEmpty {
            Text(bits.joined(separator: " · ")).dcFont(size: 11).foregroundStyle(Color.dcMuted).lineLimit(1)
        }
    }

    /// Bold + accent the query terms inside `text`.
    private func highlighted(_ text: String) -> AttributedString {
        var attr = AttributedString(text)
        guard !terms.isEmpty else { return attr }
        let lower = text.lowercased()
        for term in terms {
            var start = lower.startIndex
            while let r = lower.range(of: term, range: start..<lower.endIndex) {
                if let ar = Range(r, in: attr) {
                    attr[ar].foregroundColor = .dcAccentInk
                    attr[ar].inlinePresentationIntent = .stronglyEmphasized
                }
                start = r.upperBound
                if start >= lower.endIndex { break }
            }
        }
        return attr
    }
}

struct TypePill: View {
    let type: String?
    var body: some View {
        Text(label).dcFont(size: 10, weight: .bold).foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(tint.opacity(0.12), in: Capsule())
    }
    private var label: String {
        switch type {
        case "comment": return T("COMMENT"); case "chat": return T("CHAT"); case "ping", "pings", "dm": return T("DM")
        case "blog": return T("BLOG"); case "docs": return T("DOCS"); default: return T("THREAD")
        }
    }
    private var tint: Color {
        switch type { case "comment": return .dcLink; case "chat": return .dcAccent; case "ping", "pings", "dm": return Color(red: 0.55, green: 0.36, blue: 0.86); case "blog", "docs": return .dcLink; default: return .dcInkSoft }
    }
}

struct SearchHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(T("Plain words are ranked by relevance. For finer control:")).dcFont(size: 14)
                    op("+word", T("result must contain it"))
                    op("-word", T("must not contain it"))
                    op("\"exact phrase\"", T("match the whole phrase"))
                    op("word*", T("wildcard prefix (desc* → descale, descaling…)"))
                    op("+espresso -decaf", T("combine operators"))
                } header: { Text(T("Search tips")) } footer: {
                    Text(T("Using any of + - \" * switches to boolean mode."))
                }
                Section {
                    Label(T("Within narrows to recent years; All time searches everything."), systemImage: "calendar")
                    Label(T("“Experts only” shows posts by recognised experts (and you)."), systemImage: "star.fill")
                    Label(T("Ask Derek for an AI answer drawn from the whole forum."), systemImage: "sparkles")
                }
            }
            .navigationTitle(T("Search help")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func op(_ code: String, _ what: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(code).dcFont(.callout, design: .monospaced).foregroundStyle(Color.dcAccentInk)
            Text(what).dcFont(size: 14).foregroundStyle(Color.dcInkSoft)
        }
    }
}

/// A "Posted by" row: a click anywhere but the avatar picks the row. The checkmark sits
/// outside the button and comes from `selected`, a plain input: drawn inside the button's
/// label in a list row it didn't always redraw, so it showed people who weren't picked
/// (and missed some who were) while the results were filtered correctly.
private struct PostedByRow<Label: View>: View {
    let selected: Bool
    let id: String
    var onAvatar: (() -> Void)? = nil
    var avatar: Person? = nil
    let onTap: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: 0) {
            if let avatar, let onAvatar {
                Button(action: onAvatar) {
                    Avatar(person: avatar, size: 32).frame(minWidth: 44, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(T("View profile") + ", " + avatar.name)
                .padding(.trailing, 4)
            }
            // The row has no padding of its own: the button fills it top to bottom, so clicks
            // above or below the name count too.
            Button(action: onTap) {
                label().padding(.trailing, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier(id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .trailing) {
                Image(systemName: "checkmark").dcFont(size: 14, weight: .semibold).foregroundStyle(Color.dcAccent)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)   // clicks on it reach the button
            }
        }
        .frame(minHeight: 52)
    }
}
