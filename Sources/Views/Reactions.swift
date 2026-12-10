import SwiftUI

/// Reaction (boost) row: the emoji people left (one per person) + an add button.
/// Tapping an existing one toggles the viewer's reaction; "+" opens the picker.
/// `onChange` should re-fetch the parent so counts refresh.
struct BoostBar: View {
    let type: String        // "message" | "comment" | "chat"
    let id: Int
    let boosts: Boosts
    var onChange: () async -> Void

    @State private var picking = false
    private let api = DcampAPI.shared

    var body: some View {
        // Wraps like the web's `.boosts{flex-wrap:wrap}`. A plain HStack squeezed every
        // pill into one line, so text notes wrapped a character per line and emoji clipped.
        FlowLayout(hSpacing: 6, vSpacing: 6) {
            ForEach(boosts.list) { b in
                // A reaction people left is plain emoji, shown once per person (two hearts
                // = ❤️❤️), not a pill with a count: a pill reads as a button (John,
                // 2026-12-10; the web and Android match). Only the add button is boxed.
                Button { toggle(b.content) } label: {
                    HStack(spacing: 3) {
                        // Text notes (server caps them at 40 chars) are 12pt bold like the
                        // web's `.boost.text`, shown once with "×N"; one line, tail-truncated.
                        Text(b.isText ? b.display : Self.run(b.display, b.count))
                            .dcFont(size: b.isText ? 12 : 15, weight: b.isText ? .bold : .regular)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 220)
                        if let extra = Self.extra(b) {
                            Text(extra).dcFont(size: 12, weight: .semibold).foregroundStyle(Color.dcInkSoft)
                        }
                    }
                    .padding(.horizontal, 2).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(b.display), \(b.count)")
                .accessibilityAddTraits(b.content == boosts.mine ? .isSelected : [])
            }
            Button { picking = true } label: {
                Text("😊+").dcFont(size: 13, weight: .bold)
                    .foregroundStyle(Color.dcMuted)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Color.dcPanel, in: Capsule())
                    .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Add a reaction"))
            .modifier(PickerPopover(isPresented: $picking) { emoji in picking = false; toggle(emoji) })
        }
    }

    /// At most this many copies of one emoji; the rest is "+N", as on the web.
    static let runMax = 8
    static func run(_ glyph: String, _ count: Int) -> String {
        String(repeating: glyph, count: min(max(count, 1), runMax))
    }
    /// The small grey note after a reaction: "×N" for a text note several people left,
    /// "+N" past `runMax` copies of an emoji, else nothing.
    static func extra(_ b: Boost) -> String? {
        if b.isText { return b.count > 1 ? "×\(b.count)" : nil }
        return b.count > runMax ? "+\(b.count - runMax)" : nil
    }

    /// Anchored popover (like the web's pickEmoji), NOT a sheet — on Mac Catalyst the
    /// sheet's Cancel didn't respond until the mouse moved. A popover dismisses on outside
    /// tap, so there's no Cancel button to get stuck. Anchored on the add button so the
    /// arrow still points at it when the bar wraps. The system picks above/below: a fixed
    /// `arrowEdge: .bottom` (honoured since iOS 18) forced it above and clipped its top
    /// when the button sat high on screen. iOS 17 ignores arrowEdge on iOS anyway.
    private struct PickerPopover: ViewModifier {
        @Binding var isPresented: Bool
        var onPick: (String) -> Void

        func body(content: Content) -> some View {
            if #available(iOS 18.0, macCatalyst 18.0, *) {
                content.popover(isPresented: $isPresented, arrowEdge: nil) { picker }
            } else {
                content.popover(isPresented: $isPresented) { picker }
            }
        }

        private var picker: some View {
            EmojiPicker(onPick: onPick)
                .modifier(DCTextSizePreference())
                .presentationCompactAdaptation(.popover)
        }
    }

    private func toggle(_ content: String) {
        Task { await api.boostToggle(type: type, id: id, content: content); await onChange() }
    }
}

private extension Boost {
    /// A short text note rather than an emoji — same test as the web's `isTextBoost`.
    var isText: Bool { !content.hasPrefix("fa:") && display.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) }
}

/// Emoji reaction picker — mirrors the web's designed picker (`pickEmoji`): a search
/// field over category-grouped emoji, in an anchored popover. Searching flattens to
/// keyword-matched results; otherwise the categories are browsable (Boosts first,
/// espresso/tea leading the food group), matching `window.DCAMP_EMOJI`.
struct EmojiPicker: View {
    var onPick: (String) -> Void
    @State private var query = ""

    // (emoji, search keywords) grouped by category. Boosts = the web's quick favourites.
    @MainActor private static var categories: [(String, [(String, String)])] {
        [
        (T("Boosts"), [("👍","thumbs up like yes good"),("🎉","party tada celebrate"),("❤️","heart love"),("😄","smile happy"),("🙏","thanks pray please"),("🔥","fire hot lit"),("👀","eyes look watching"),("🚀","rocket launch ship"),("💯","hundred perfect"),("😮","wow surprised"),("👏","clap applause"),("✅","check done yes"),("🙌","raise hands praise"),("💪","strong muscle")]),
        (T("Smileys"), [("😀","grin happy"),("😊","blush smile"),("🙂","slight smile"),("😉","wink"),("😍","heart eyes love"),("🥰","adore love"),("😎","cool sunglasses"),("🤩","star struck"),("🤔","thinking hmm"),("😅","sweat laugh"),("😂","laugh cry"),("🤣","rofl"),("🙃","upside down"),("😴","sleep tired"),("😢","sad cry"),("😭","sob cry"),("🥳","party celebrate"),("🤯","mind blown"),("🫠","melting"),("🤗","hug")]),
        (T("Gestures"), [("👎","thumbs down no"),("👌","ok perfect"),("✌️","peace victory"),("🤙","call shaka"),("🤞","fingers crossed hope"),("👋","wave hi bye"),("🤝","handshake deal"),("👉","point"),("✍️","write note")]),
        (T("Coffee & food"), [("☕","coffee espresso"),("🍵","tea matcha"),("🫖","teapot"),("🧊","ice cold"),("🍫","chocolate"),("🍩","donut"),("🥛","milk"),("🍪","cookie"),("🧁","cupcake"),("🥐","croissant")]),
        (T("Objects"), [("⭐️","star favorite"),("⚡️","lightning fast power"),("💡","idea bulb"),("🧠","brain smart"),("📈","chart up growth"),("🛠️","tools fix"),("🧪","test experiment"),("🎯","target goal"),("🥇","gold medal first"),("🔧","wrench fix"),("⚙️","gear settings"),("🔋","battery power")]),
        (T("Symbols"), [("❌","x no wrong"),("❓","question"),("❗","exclaim important"),("➕","plus add"),("♻️","recycle"),("⚠️","warning"),("🔔","bell notify"),("💬","comment chat"),("🏆","trophy win")]),
        ]
    }

    private let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 8)

    private var matches: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var out: [String] = []
        for (_, items) in Self.categories {
            for (e, kw) in items where kw.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { out.append(e) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").dcFont(size: 13).foregroundStyle(Color.dcMuted)
                TextField(T("Search emoji"), text: $query).textFieldStyle(.plain).dcFont(size: 15)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.dcPanel, in: RoundedRectangle(cornerRadius: 8))

            ScrollView {
                if query.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Self.categories, id: \.0) { name, items in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name.uppercased()).dcFont(size: 11, weight: .bold).foregroundStyle(Color.dcMuted)
                                LazyVGrid(columns: cols, spacing: 6) {
                                    ForEach(items, id: \.0) { e, _ in emojiButton(e) }
                                }
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: cols, spacing: 6) {
                        ForEach(matches, id: \.self) { emojiButton($0) }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 320, height: 380)
        .background(Color.dcBg)
    }

    private func emojiButton(_ e: String) -> some View {
        Button { onPick(e) } label: {
            Text(e).font(.system(size: 24)).frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
    }
}
