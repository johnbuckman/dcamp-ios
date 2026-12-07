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
                        Section { actionButtons(card) }
                        if !card.messages.isEmpty {
                            Section(T("Threads")) {
                                ForEach(card.messages) { m in
                                    Button { open(messageID: m.id) } label: {
                                        activityRow(m.subject ?? T("Thread"), m.createdAt)
                                    }
                                }
                            }
                        }
                        if !card.comments.isEmpty {
                            Section(T("Comments")) {
                                ForEach(card.comments) { c in
                                    Button { open(messageID: c.messageId ?? c.id) } label: {
                                        activityRow(c.messageSubject ?? PlainText.strip(c.body ?? T("Comment")), c.createdAt)
                                    }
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
            .alert(actionError?.title ?? "", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button(T("OK")) { actionError = nil }
            } message: { Text(actionError?.message ?? "") }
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
    @State private var actionError: (title: String, message: String)?
    @State private var opening = false

    /// Your own card offers no Message / Mute / Report, like the web.
    private func isMe(_ card: PersonCard) -> Bool { session.me?.id == card.person.id }

    @ViewBuilder private func actionButtons(_ card: PersonCard) -> some View {
        if isMe(card) {
            Text(T("This is you")).foregroundStyle(.secondary)
        } else {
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
        }
    }

    /// Show a failed action, or sign out if the login has expired (like ShareToDMView).
    private func fail(_ title: String, _ error: Error) {
        if let e = error as? DcampAPI.APIError, e.isAuthLost { Task { await session.authLost() }; return }
        actionError = (title, (error as? DcampAPI.APIError)?.message ?? error.localizedDescription)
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

    private func header(_ card: PersonCard) -> some View {
        HStack(spacing: 14) {
            Avatar(person: card.person, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.person.name).font(.title3.bold())
                if let m = card.person.machine, !m.isEmpty {
                    Label(m, systemImage: "cup.and.saucer").font(.caption).foregroundStyle(.secondary)
                }
                if let city = card.city, !city.isEmpty {
                    Label(city, systemImage: "mappin.and.ellipse").font(.caption).foregroundStyle(.secondary)
                }
                if let about = card.person.about, !about.isEmpty {
                    Text(about).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private func activityRow(_ title: String, _ epoch: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).lineLimit(1).foregroundStyle(.primary)
            Text(RelativeTime.string(epoch)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func open(messageID: Int) {
        dismiss()
        router.threadID = messageID
    }

    private func load() async {
        loading = true; defer { loading = false }
        card = try? await api.personCard(id: personID)
        muted = (card?.muted ?? 0) != 0
    }
}
