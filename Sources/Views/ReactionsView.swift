import SwiftUI

/// "Reactions on your posts" (dcamp.js viewReactions): every post or comment of yours
/// that got reactions in the past 30 days, one card each, newest first, showing who
/// reacted and how; reactions since the roundup was last cleared are marked new.
/// Opening the page clears the roundup in the bell, like the web.
struct ReactionsView: View {
    var onOpen: (String) -> Void
    var onSeen: () -> Void = {}

    @State private var groups: [ReactionGroup] = []
    @State private var loading = true
    @State private var error: String?
    private let api = DcampAPI.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(T("Reactions on your posts"), systemImage: "heart")
                        .dcFont(size: 22, weight: .heavy).foregroundStyle(Color.dcInk)
                    Text(T("Past 30 days, newest first.")).dcFont(size: 14).foregroundStyle(Color.dcMuted)
                }
                if loading && groups.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
                } else if let error {
                    ContentUnavailableView {
                        Label(T("Couldn’t load reactions"), systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button(T("Try again")) { Task { await load() } }
                    }
                } else if groups.isEmpty {
                    ContentUnavailableView(T("No reactions on your posts in the past 30 days."), systemImage: "heart")
                        .padding(.top, 20)
                } else {
                    ForEach(groups) { g in
                        Button { if let r = g.route, !r.isEmpty { onOpen(r) } } label: { card(g) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reaction-group")
                    }
                }
            }
            .padding(18)
            .dcColumn()
        }
        .background(Color.dcBg)
        .navigationTitle(T("Reactions"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func card(_ g: ReactionGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if g.new > 0 { Circle().fill(Color.dcAccent).frame(width: 8, height: 8) }
                Text(Self.title(g)).dcFont(size: 16, weight: .semibold).foregroundStyle(Color.dcInk)
                    .multilineTextAlignment(.leading)
            }
            if let s = g.snippet, !s.isEmpty {
                Text(PlainText.strip(s)).dcFont(size: 14).foregroundStyle(Color.dcInkSoft).lineLimit(2)
            }
            FlowLayout(hSpacing: 8, vSpacing: 6) {
                ForEach(g.reactors) { r in
                    HStack(spacing: 5) {
                        Avatar(person: r.person, size: 20)
                        Text(r.person?.name ?? "").dcFont(size: 13)
                        if r.isTextNote {   // a short note, not an emoji: quote it so it isn't read as the name
                            Text("“" + r.display + "”").dcFont(size: 13).italic().foregroundStyle(Color.dcInkSoft)
                        } else {
                            Text(r.display).dcFont(size: 14)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(r.isNew ? Color.dcAccent.opacity(0.12) : Color.dcBg, in: Capsule())
                }
            }
            Text(Self.meta(g)).dcFont(size: 12).foregroundStyle(Color.dcMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dcCard()
    }

    /// "Your comment on “…”" for a comment, else the post's subject.
    static func title(_ g: ReactionGroup) -> String {
        if g.type == "comment" {
            return T("Your comment on “{s}”").replacingOccurrences(of: "{s}", with: g.subject ?? "")
        }
        return (g.subject?.isEmpty == false) ? g.subject! : T("Untitled")
    }

    /// "3 reactions · 1 new · 2h ago".
    static func meta(_ g: ReactionGroup) -> String {
        var parts = [g.count == 1 ? T("1 reaction") : T("{n} reactions").replacingOccurrences(of: "{n}", with: "\(g.count)")]
        if g.new > 0 { parts.append(T("{n} new").replacingOccurrences(of: "{n}", with: "\(g.new)")) }
        if let t = g.lastAt { parts.append(RelativeTime.string(t)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        loading = true; defer { loading = false }
        do {
            groups = try await api.reactionsFeed().groups
            error = nil
            // Seen now: clear the reaction roundup in the bell (dcamp.js activity_read boosts=1).
            if (try? await api.activityRead(ids: "", boosts: true)) != nil { onSeen() }
        } catch {
            if groups.isEmpty { self.error = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription }
        }
    }
}
