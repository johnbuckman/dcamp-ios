import SwiftUI

/// One line of a person's activity: a topic they posted, a comment, or a chat line,
/// merged newest first (dcamp.js personActivityRows).
struct PersonActivityRow: Identifiable, Equatable {
    enum Kind { case posted, commented, chatted }
    var kind: Kind
    var label: String
    var snippet: String?
    var date: Int
    var route: String
    var id: String { route }

    @MainActor static func rows(_ messages: [CardMessage], _ comments: [CardMessage], _ chat: [CardMessage]) -> [PersonActivityRow] {
        func pick(_ tr: String?, _ orig: String?) -> String { (tr?.isEmpty == false ? tr : orig) ?? "" }
        func snip(_ html: String) -> String? {
            let t = PlainText.strip(html).trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : String(t.prefix(90))
        }
        var rows = messages.map {
            PersonActivityRow(kind: .posted, label: pick($0.subjectTr, $0.subject), date: $0.createdAt ?? 0,
                              route: "#/message/\($0.id)")
        }
        rows += comments.map {
            PersonActivityRow(kind: .commented, label: pick($0.messageSubjectTr, $0.messageSubject),
                              snippet: snip(pick($0.bodyTr, $0.body)), date: $0.createdAt ?? 0,
                              route: "#/message/\($0.messageId ?? 0)?c=\($0.id)")
        }
        rows += chat.map {
            PersonActivityRow(kind: .chatted, label: T("Chat Room"), snippet: snip(pick($0.bodyTr, $0.body)),
                              date: $0.createdAt ?? 0, route: "#/chat?m=\($0.id)")
        }
        return rows.sorted { $0.date > $1.date }
    }
}

struct PersonActivityRowView: View {
    let row: PersonActivityRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: row.kind == .posted ? "square.and.pencil" : "bubble.left")
                Text(kindText)
                Text("·")
                Text(RelativeTime.string(row.date))
            }
            .dcFont(.caption2).foregroundStyle(.secondary)
            (Text(row.label.isEmpty ? T("(untitled)") : row.label).foregroundStyle(.primary)
             + Text(row.snippet.map { " — " + $0 } ?? "").foregroundStyle(.secondary))
                .dcFont(.subheadline).lineLimit(2)
        }
        .contentShape(Rectangle())
    }

    private var kindText: String {
        switch row.kind { case .posted: T("posted"); case .commented: T("commented"); case .chatted: T("chatted") }
    }
}

/// "See all activity": the person's full recent activity (`person_activity`).
struct PersonActivityView: View {
    let person: Person
    var onOpen: (PersonActivityRow) -> Void
    @State private var rows: [PersonActivityRow]?
    @State private var error: String?

    var body: some View {
        List {
            if let rows {
                if rows.isEmpty { Text(T("No activity.")).foregroundStyle(.secondary) }
                ForEach(rows) { r in
                    Button { onOpen(r) } label: { PersonActivityRowView(row: r) }.buttonStyle(.plain)
                }
            } else if let error {
                ContentUnavailableView(T("Couldn’t load activity"), systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(person.name + " — " + T("Recent activity"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let a = try await DcampAPI.shared.personActivity(id: person.id)
                rows = PersonActivityRow.rows(a.messages, a.comments, a.chat)
            } catch {
                self.error = (error as? DcampAPI.APIError)?.message ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Espressos and cocktails

/// A shared espresso: a small pressure/flow/weight graph, the profile, the beans,
/// and when (dcamp.js fillMemberShots). Opens the full shot on the web.
struct ShotRow: View {
    let shot: MemberShot

    var body: some View {
        HStack(spacing: 12) {
            ShotSparkline(curves: ShotPreview.decode(shot.preview))
                .frame(width: 84, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(shot.profile?.isEmpty == false ? shot.profile! : T("Espresso"))
                    .dcFont(.subheadline, weight: .semibold).foregroundStyle(.primary).lineLimit(2)
                if !shot.beanText.isEmpty {
                    Text(shot.beanText).dcFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let ts = shot.ts { Text(RelativeTime.string(ts)).dcFont(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right.square").dcFont(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

/// The shot preview blob: 40 points × 4 channels (pressure, flow, weight,
/// temperature) of little-endian int16, scaled by 100, 100, 10, 10 (ported from
/// dcamp.js decodeShotPreview, itself from the espresso site's shot_history.js).
struct ShotPreview: Equatable {
    var pressure: [Double]
    var flow: [Double]
    var weight: [Double]

    static let points = 40
    static func decode(_ b64: String?) -> ShotPreview? {
        guard let b64, let data = Data(base64Encoded: b64), data.count >= points * 4 * 2 else { return nil }
        let scale: [Double] = [100, 100, 10, 10]
        var channels: [[Double]] = []
        data.withUnsafeBytes { raw in
            for ch in 0..<3 {
                channels.append((0..<points).map { i in
                    let k = (ch * points + i) * 2
                    let v = Int16(bitPattern: UInt16(raw[k]) | UInt16(raw[k + 1]) << 8)
                    return Double(v) / scale[ch]
                })
            }
        }
        return ShotPreview(pressure: channels[0], flow: channels[1], weight: channels[2])
    }
}

struct ShotSparkline: View {
    let curves: ShotPreview?

    var body: some View {
        Canvas { ctx, size in
            guard let c = curves else { return }
            // The web's scales and colours: weight 0–36 g, flow 0–4 ml/s, pressure 0–10 bar.
            line(c.weight, max: 36, color: Color(red: 0.71, green: 0.33, blue: 0.04).opacity(0.5), width: 1.3, ctx, size)
            line(c.flow, max: 4, color: Color(red: 0.15, green: 0.39, blue: 0.92).opacity(0.85), width: 1.3, ctx, size)
            line(c.pressure, max: 10, color: Color(red: 0.06, green: 0.61, blue: 0.49), width: 1.6, ctx, size)
        }
        .background(Color.dcBg, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    private func line(_ vals: [Double], max: Double, color: Color, width: CGFloat,
                      _ ctx: GraphicsContext, _ size: CGSize) {
        guard vals.count > 1 else { return }
        var path = Path()
        for (i, v) in vals.enumerated() {
            let x = 1 + (size.width - 2) * CGFloat(i) / CGFloat(vals.count - 1)
            let y = size.height - 2 - (size.height - 4) * CGFloat(Swift.max(0, Swift.min(1, v / max)))
            i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
        }
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineJoin: .round))
    }
}

/// A cocktail they made: picture, name, when. Opens the recipe on the web.
struct CocktailRow: View {
    let cocktail: MemberCocktail

    var body: some View {
        HStack(spacing: 12) {
            // pdt_cdn image paths can be root-relative: resolve against the server
            AsyncImage(url: Person.absURL(cocktail.img)) { img in
                img.resizable().scaledToFill()
            } placeholder: { Color.dcBg }
            .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(cocktail.name ?? "").dcFont(.subheadline, weight: .semibold).foregroundStyle(.primary).lineLimit(1)
                if let ts = cocktail.ts { Text(RelativeTime.string(ts)).dcFont(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right.square").dcFont(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
