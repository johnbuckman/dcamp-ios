import SwiftUI

/// A person's profile: identity + machine + location + recent activity. Presented
/// as a sheet when a mention or avatar is tapped.
struct PersonCardView: View {
    let personID: Int

    @Environment(Router.self) private var router
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var card: PersonCard?
    @State private var loading = false
    private let api = DcampAPI.shared

    var body: some View {
        NavigationStack {
            Group {
                if let card {
                    List {
                        Section { header(card) }
                        if !isMe(card) { Section { actionButtons(card) } }
                        let rows = PersonActivityRow.rows(card.messages, card.comments, card.chat)
                        if !rows.isEmpty {
                            Section(T("Recent activity")) {
                                ForEach(rows.prefix(5)) { r in
                                    Button { open(r) } label: { PersonActivityRowView(row: r) }
                                        .buttonStyle(.plain).accessibilityIdentifier("person-activity-row")
                                }
                                if rows.count > 5 {
                                    NavigationLink(T("See all activity")) {
                                        PersonActivityView(person: card.person) { open($0) }
                                    }
                                }
                            }
                        }
                        if !shots.isEmpty {
                            Section(T("Recent espressos")) {
                                ForEach(shots) { shot in
                                    Button { openWeb(shot.url) } label: { ShotRow(shot: shot) }
                                        .buttonStyle(.plain).accessibilityIdentifier("person-shot")
                                }
                            }
                        }
                        if !cocktails.isEmpty {
                            Section(T("Recent cocktails")) {
                                ForEach(cocktails) { c in
                                    Button { openWeb(c.url) } label: { CocktailRow(cocktail: c) }
                                        .buttonStyle(.plain).accessibilityIdentifier("person-cocktail")
                                }
                                if let more = cocktailsMore {
                                    Button(T("More") + " →") { openWeb(more) }
                                }
                            }
                        }
                    }
                } else if loading {
                    ProgressView()
                } else {
                    ContentUnavailableView(T("Couldn’t load profile"), systemImage: "person.slash")
                }
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                        .foregroundStyle(Color.dcInk).padding(12)
                        .background(Color.dcPanel, in: Capsule()).shadow(radius: 4).padding(12)
                        .accessibilityIdentifier("person-notice")
                }
            }
            .task(id: notice) {
                guard notice != nil else { return }
                do { try await Task.sleep(for: .seconds(3)); notice = nil } catch {}
            }
            .errorAlert(actionErrorTitle, message: $actionError)
            .navigationTitle(card?.person.name ?? T("Profile"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { dismiss() } } }
        }
        .task { await load() }
    }

    @State private var muted = false
    @State private var reporting = false
    @State private var reportReason = ""
    @State private var busy = false
    @State private var notice: String?
    @State private var actionError: String?
    @State private var actionErrorTitle = ""
    @State private var opening = false
    @State private var moderated = false
    @State private var shots: [MemberShot] = []
    @State private var cocktails: [MemberCocktail] = []
    @State private var cocktailsMore: String?
    @Environment(\.openURL) private var openURL

    /// Your own card offers no Message / Mute / Report, like the web.
    private func isMe(_ card: PersonCard) -> Bool { session.me?.id == card.person.id }

    @ViewBuilder private func actionButtons(_ card: PersonCard) -> some View {
        do {
            // Read-only members can't start a DM (the web hides the button too).
            if session.canPost {
                Button {
                    opening = true
                    Task {
                        defer { opening = false }
                        do { let convo = try await api.dmDirect(personID: card.person.id); dismiss(); router.dmID = convo }
                        catch { fail(T("Couldn’t open the conversation"), error) }
                    }
                } label: {
                    let first = card.person.name.split(separator: " ").first.map(String.init) ?? card.person.name
                    Label(T("Direct message") + " " + first, systemImage: "envelope")
                }
                .disabled(opening)   // one tap, one conversation
            }

            Button { toggleMute(card) } label: {
                Label(muted ? T("Unmute") : T("Mute"), systemImage: muted ? "speaker.wave.2" : "speaker.slash")
            }
            .disabled(busy)

            Button(role: .destructive) { reporting = true } label: { Label(T("Report"), systemImage: "flag") }
                .alert(T("Report this person"), isPresented: $reporting) {
                    TextField(T("Why are you reporting this person?"), text: $reportReason)
                    Button(T("Submit report"), role: .destructive) { report(card) }
                        .disabled(reportReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(T("Cancel"), role: .cancel) { reportReason = "" }
                } message: {
                    Text(T("Please explain why you would like to report this person, and why you think they have been posting inappropriately. Your report is sent to the moderators."))
                }

            // Admins: hold every new post of theirs for review (person_card sends
            // `moderated` to admins only).
            if session.isAdmin {
                Button { toggleModerate(card) } label: {
                    Label(moderated ? T("Un-moderate") : T("Moderate"), systemImage: "hammer")
                }
                .disabled(busy)
            }
        }
    }

    private func toggleModerate(_ card: PersonCard) {
        let want = !moderated
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.personModerate(id: card.person.id, on: want)
                moderated = want
                notice = want ? T("Now moderated. Every post they make will be held for review.") : T("No longer moderated.")
            } catch { fail(want ? T("Couldn’t moderate") : T("Couldn’t un-moderate"), error) }
        }
    }

    /// Show a failed action, or sign out if the login has expired (like ShareToDMView).
    private func fail(_ title: String, _ error: Error) {
        if let e = error as? DcampAPI.APIError, e.isAuthLost { Task { await session.authLost() }; return }
        actionErrorTitle = title
        actionError = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
    }

    private func toggleMute(_ card: PersonCard) {
        let want = !muted
        busy = true
        Task {
            defer { busy = false }
            do {
                if want { try await api.personMute(id: card.person.id) } else { try await api.personUnmute(id: card.person.id) }
                muted = want
                notice = want ? T("Muted. Their posts and messages are now hidden from you.") : T("Unmuted.")
            } catch { fail(want ? T("Couldn’t mute") : T("Couldn’t unmute"), error) }
        }
    }

    private func report(_ card: PersonCard) {
        let reason = reportReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { return }
        Task {
            do {
                // The web sends the page you were on; the app has none, so send this
                // person's web profile page (dcamp.js tokenToPath: /dcamp/p/<id>).
                try await api.reportPerson(id: card.person.id, reason: reason,
                                           url: AppConfig.assetBase + "/dcamp/p/\(card.person.id)")
                reportReason = ""
                notice = T("Thank you. Your report has been sent to the moderators.")
            } catch {
                // The report dialog may still be closing; an alert shown during that is lost.
                try? await Task.sleep(for: .milliseconds(500))
                fail(T("Couldn’t send the report"), error)
            }
        }
    }

    /// Like the web's card head: avatar, badges, name, staff line, about, an id line
    /// ("This is you" · dcamp id · your decent user id; admins also see the email
    /// and decent id) and where they are.
    private func header(_ card: PersonCard) -> some View {
        let p = card.person
        return HStack(alignment: .top, spacing: 14) {
            Avatar(person: p, size: 64)
            VStack(alignment: .leading, spacing: 5) {
                if p.decent || (p.machine?.isEmpty == false) || p.member {
                    FlowLayout(hSpacing: 6, vSpacing: 4) {
                        DecentBadge(person: p)
                        if p.machine?.isEmpty == false { MachineBadge(person: p) }
                        else if p.member {
                            Label(T("owner"), systemImage: "mug.fill")
                                .dcFont(size: 11, weight: .bold).foregroundStyle(Color.dcAccentInk)
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(Color.dcAccent.opacity(0.12), in: Capsule())
                        }
                    }
                }
                Text(p.name).font(.title3.bold())
                if p.decent { Text(T("Decent Espresso staff")).font(.caption).foregroundStyle(.secondary) }
                if let about = p.about, !about.isEmpty {
                    Text(about).font(.footnote).foregroundStyle(.secondary)
                }
                Text(idLine(card)).font(.caption2).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("person-ids")
                if let place = Self.place(city: card.city, countryCode: card.countryCode) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                        Text(place)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
    }

    private func idLine(_ card: PersonCard) -> String {
        var parts: [String] = []
        if isMe(card) { parts.append(T("This is you")) }
        if session.isAdmin, let e = card.adminEmail, !e.isEmpty { parts.append(e) }
        parts.append(T("dcamp id") + " \(card.person.id)")
        if session.isAdmin, let d = card.decentId { parts.append(T("decent id") + " " + d) }
        else if isMe(card), let u = session.myUserID { parts.append(T("decent user id") + " " + u) }
        return parts.joined(separator: " · ")
    }

    /// "City, Country", the country by name in the viewer's language.
    static func place(city: String?, countryCode: String?) -> String? {
        let code = countryCode?.trimmingCharacters(in: .whitespaces) ?? ""
        let country = code.isEmpty ? nil : (Locale.current.localizedString(forRegionCode: code) ?? code)
        let parts = [city, country].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func open(_ row: PersonActivityRow) {
        dismiss()
        router.open(route: row.route)
    }

    private func openWeb(_ url: String?) {
        guard let url, let u = URL(string: url) else { return }
        openURL(u)
    }

    private func load() async {
        loading = true; defer { loading = false }
        card = try? await api.personCard(id: personID)
        muted = card?.muted ?? false
        moderated = card?.moderated ?? false
        // Like the web: the card shows at once; shots and cocktails fill in after.
        async let s = try? api.memberShots(id: personID)
        async let c = try? api.memberCocktails(id: personID)
        shots = await s?.shots ?? []
        let ck = await c
        cocktails = ck?.cocktails ?? []
        cocktailsMore = ck?.moreUrl
    }
}
