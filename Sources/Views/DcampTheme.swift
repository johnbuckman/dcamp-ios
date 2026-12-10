import SwiftUI
import UIKit

/// Build a Color that resolves differently in light vs dark (matches dcamp.css's
/// :root vs :root[data-theme=dark] palette).
private func dcDynamic(_ light: (Double, Double, Double), _ dark: (Double, Double, Double)) -> Color {
    Color(UIColor { tc in
        let c = tc.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    })
}

// Design tokens mirrored from dcamp's dcamp.css. Light is warm "paper"; the dark
// palette mirrors :root[data-theme=dark] (warm-dark panels, softer accent #2c8a54).
extension Color {
    static let dcBg         = dcDynamic((0.992, 0.976, 0.953), (0.102, 0.090, 0.075)) // #fdf9f3 / #1a1712
    static let dcPanel      = dcDynamic((1.000, 1.000, 1.000), (0.141, 0.125, 0.102)) // #ffffff / #24201a
    static let dcInk        = dcDynamic((0.110, 0.110, 0.110), (0.949, 0.937, 0.914)) // #1c1c1c / #f2efe9
    static let dcInkSoft    = dcDynamic((0.420, 0.420, 0.420), (0.722, 0.698, 0.659)) // #6b6b6b / #b8b2a8
    static let dcMuted      = dcDynamic((0.541, 0.522, 0.475), (0.588, 0.561, 0.510)) // #8a8579 / #968f82
    static let dcLine       = dcDynamic((0.925, 0.902, 0.859), (0.200, 0.184, 0.157)) // #ece6db / #332f28
    static let dcLineStrong = dcDynamic((0.867, 0.835, 0.780), (0.278, 0.255, 0.216)) // #ddd5c7 / #474137
    static let dcAccent     = dcDynamic((0.086, 0.639, 0.290), (0.173, 0.541, 0.329)) // #16a34a / #2c8a54
    static let dcAccentInk  = dcDynamic((0.059, 0.478, 0.216), (0.376, 0.784, 0.529)) // #0f7a37 / #60c887
    static let dcLink       = dcDynamic((0.122, 0.435, 0.839), (0.400, 0.639, 0.925)) // #1f6fd6 / #66a3ec
    // Elements that always carry white text, so they must stay dark in BOTH modes:
    static let dcDecentBg   = dcDynamic((0.110, 0.110, 0.110), (0.302, 0.278, 0.235)) // DECENT pill
    // Others' DM bubble — light grey / warm dark-grey (dcInk text stays readable on both):
    static let dcBubbleOther = dcDynamic((0.941, 0.929, 0.898), (0.216, 0.196, 0.165))
}

/// User-selectable appearance. Persisted locally in @AppStorage("dcamp_theme") and
/// synced to the server as the web's `dcamp_theme` ui-pref ("" == system).
enum ThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self { case .system: return "System"; case .light: return "Light"; case .dark: return "Dark" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
    }
    /// Value sent to `ui_prefs_save` (matches the web: empty string for system).
    var serverValue: String { self == .system ? "" : rawValue }
    /// Normalize a server/bootstrap value into a mode ("" / unknown → system).
    static func from(_ raw: String?) -> ThemeMode {
        switch raw { case "light": return .light; case "dark": return .dark; default: return .system }
    }
}

/// A device-local override. System keeps following the user's iOS Text Size,
/// including the per-app Control Center setting.
enum TextSizePreference: String, CaseIterable, Identifiable {
    case system, small, standard, large, extraLarge, extraExtraLarge
    var id: String { rawValue }

    var dynamicTypeSize: DynamicTypeSize? {
        switch self {
        case .system: return nil
        case .small: return .small
        case .standard: return .large
        case .large: return .xLarge
        case .extraLarge: return .xxxLarge
        case .extraExtraLarge: return .accessibility1
        }
    }

    static let key = "dcamp_text_size"
    static var saved: TextSizePreference {
        UserDefaults.standard.string(forKey: key).flatMap(TextSizePreference.init(rawValue:)) ?? .system
    }

    /// The Mac's multiplier for the same choice. Dynamic Type overrides don't resize Catalyst
    /// text, so the Mac scales the app's text directly (`dcTextScale`), by the ratio of the
    /// iOS body size at that Dynamic Type size to the standard 17 pt (15, 19, 23, 28 pt).
    var macScale: Double {
        switch self {
        case .system, .standard: return 1
        case .small: return 15.0 / 17
        case .large: return 19.0 / 17
        case .extraLarge: return 23.0 / 17
        case .extraExtraLarge: return 28.0 / 17
        }
    }

    /// The choices offered on the Mac, smallest first. Standard is left out: with no
    /// system Text Size to follow there, it would look exactly like Default.
    static let macChoices: [TextSizePreference] = [.small, .system, .large, .extraLarge, .extraExtraLarge]
    private var macIndex: Int { Self.macChoices.firstIndex(of: self == .standard ? .system : self) ?? 1 }
    var bigger: TextSizePreference? { macIndex + 1 < Self.macChoices.count ? Self.macChoices[macIndex + 1] : nil }
    var smaller: TextSizePreference? { macIndex > 0 ? Self.macChoices[macIndex - 1] : nil }
}

/// View ▸ Default Font Size / Bigger / Smaller (⌘0 ⌘+ ⌘−, as in Safari and Mail): shortcuts
/// for My settings → Text size, stepping through the same choices. (⌘= also means Bigger:
/// a hidden key command in AppDelegate's `buildMenu`, as a US keyboard needs ⇧ to type +.)
struct MacTextSizeCommands: View {
    @AppStorage(TextSizePreference.key) private var raw = TextSizePreference.system.rawValue
    private var size: TextSizePreference { TextSizePreference(rawValue: raw) ?? .system }

    var body: some View {
        Divider()
        Button(T("Default Font Size")) { raw = TextSizePreference.system.rawValue }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(size.macScale == 1)
        Button(T("Bigger")) { if let s = size.bigger { raw = s.rawValue } }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(size.bigger == nil)
        Button(T("Smaller")) { if let s = size.smaller { raw = s.rawValue } }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(size.smaller == nil)
        Divider()
    }
}

private struct DCTextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    /// The Mac's text size multiplier (always 1 on iOS, which uses Dynamic Type instead).
    var dcTextScale: CGFloat {
        get { self[DCTextScaleKey.self] }
        set { self[DCTextScaleKey.self] = newValue }
    }
}

struct DCTextSizePreference: ViewModifier {
    // Read the actual iOS setting, rather than a parent environment that may
    // already contain our override (or a presentation-time snapshot of it).
    @State private var systemSize = DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large
    @AppStorage private var preferenceRaw: String

    init(store: UserDefaults = .standard) {
        _preferenceRaw = AppStorage(wrappedValue: TextSizePreference.system.rawValue,
                                    TextSizePreference.key, store: store)
    }

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        // My settings → Text size (or the View menu), as a multiplier.
        let scale = CGFloat((TextSizePreference(rawValue: preferenceRaw) ?? .system).macScale)
        content
            .environment(\.dcTextScale, scale)
            // Text with no font of its own (list rows, buttons, pickers) scales too. Only
            // when bigger or smaller: this also reaches section headers, which keep their own
            // style at the default size, so Default looks exactly as before.
            .font(scale == 1 ? nil : .system(size: UIFont.preferredFont(forTextStyle: .body).pointSize * scale))
        #else
        content
            .dynamicTypeSize(TextSizePreference(rawValue: preferenceRaw)?.dynamicTypeSize ?? systemSize)
            .onAppear {
                systemSize = DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large
            }
            .onReceive(NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)) { _ in
                systemSize = DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large
            }
        #endif
    }
}

enum DC {
    static let radius: CGFloat = 14
    // The web's central column (dcamp.css `--maxw`): content is fluid up to this and
    // then centers, so a wider window uses the space instead of stranding it in margins.
    static let maxContentWidth: CGFloat = 1560
}

// MARK: - Card

extension View {
    /// Every presentation gets its own preference observer: UIKit may preserve
    /// a sheet's environment independently from the screen that presents it.
    func dcSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                               @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().modifier(DCTextSizePreference())
        }
    }

    func dcSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                   @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss) { item in
            content(item).modifier(DCTextSizePreference())
        }
    }

    func dcFullScreenCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                         @ViewBuilder content: @escaping () -> Content) -> some View {
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss) {
            content().modifier(DCTextSizePreference())
        }
    }

    /// Preserve the web-inspired point sizes at the default setting while following
    /// Dynamic Type, including app-specific changes from Control Center's Text Size.
    /// The curve is picked by size (`dcTextStyle(forSize:)`): 19pt and up, which by
    /// convention is only used for headings, scales on a heading curve, which grows less
    /// at the accessibility sizes than body text (Title about 2x, body about 3x). Scaled
    /// like body text, a 22pt heading broke mid-word ("Reaction/s"). Pass `relativeTo:`
    /// to choose the curve yourself. Every curve gives the same size at the default setting.
    func dcFont(size: CGFloat, weight: Font.Weight = .regular,
                relativeTo textStyle: Font.TextStyle? = nil) -> some View {
        modifier(DCScaledFont(size: size, weight: weight, relativeTo: textStyle ?? dcTextStyle(forSize: size)))
    }

    /// A text style (`.caption`, `.subheadline`…) that also follows the Mac's Text size
    /// setting. Use it instead of `.font(.caption)`: on iOS it is exactly that.
    func dcFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, design: Font.Design = .default) -> some View {
        modifier(DCStyleFont(style: style, weight: weight, design: design))
    }

    /// White rounded panel with dcamp's warm border + soft shadow.
    func dcCard(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .background(Color.dcPanel)
            .clipShape(RoundedRectangle(cornerRadius: DC.radius))
            .overlay(RoundedRectangle(cornerRadius: DC.radius).stroke(Color.dcLine, lineWidth: 1))
            .shadow(color: Color(red: 0.16, green: 0.12, blue: 0.04).opacity(0.05), radius: 10, x: 0, y: 4)
    }

    /// Constrain to the centered content column used across the app.
    func dcColumn() -> some View {
        frame(maxWidth: DC.maxContentWidth).frame(maxWidth: .infinity)
    }
}

/// The Dynamic Type curve a custom size scales on (see `dcFont`). The buckets don't follow
/// Apple's base sizes exactly: 21–27pt uses Title (Apple's Title 1, base 28), not Title 2
/// (base 22). HeadingScaleTests pins them, boundaries included.
func dcTextStyle(forSize size: CGFloat) -> Font.TextStyle {
    switch size {
    case 28...: return .largeTitle
    case 21..<28: return .title
    case 19..<21: return .title3
    default: return .body
    }
}

private struct DCScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    @Environment(\.dcTextScale) private var scale
    let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight, relativeTo textStyle: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight))
    }
}

private struct DCStyleFont: ViewModifier {
    let style: Font.TextStyle
    let weight: Font.Weight?
    var design: Font.Design = .default
    @Environment(\.dcTextScale) private var scale

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        // The style's size on the Mac, scaled: unchanged at the standard setting.
        content.font(.system(size: UIFont.preferredFont(forTextStyle: style.uiKit).pointSize * scale,
                             weight: weight ?? style.defaultWeight, design: design))
        #else
        content.font(.system(style, design: design, weight: weight))
        #endif
    }
}

private extension Font.TextStyle {
    var uiKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
    /// Headline is semibold by default; the rest regular.
    var defaultWeight: Font.Weight { self == .headline ? .semibold : .regular }
}

// MARK: - Badges

/// Green outlined pill: machine + "since YEAR" (dcamp's .owner-badge).
struct MachineBadge: View {
    let person: Person?
    var body: some View {
        if let p = person, let m = p.machine, !m.isEmpty {
            HStack(spacing: 3) {
                Image(systemName: "cup.and.saucer.fill").dcFont(size: 8)
                Text(p.since.map { "\(m) since \($0)" } ?? m)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .dcFont(size: 11, weight: .bold)
            .foregroundStyle(Color.dcAccentInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Color.dcPanel, in: Capsule())
            .overlay(Capsule().stroke(Color.dcLineStrong, lineWidth: 1))
        }
    }
}

/// Wrapping row layout so an author line (name + badges + date) flows onto
/// multiple lines on narrow screens instead of squashing.
struct FlowLayout: Layout {
    var hSpacing: CGFloat = 8
    var vSpacing: CGFloat = 6
    /// Wrap tolerance. sizeThatFits returns the exact widest row, but the bounds we
    /// are then placed in can come back a fraction narrower (pixel rounding), which
    /// wrapped a row's last item (a chat line's "· 4mo ago") onto a row the height
    /// never counted, drawing it over the message text.
    private static let slack: CGFloat = 1

    private func size(of subview: LayoutSubview, fitting maxWidth: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        // Keep compact items at their natural width, but let oversized text wrap
        // within the column instead of drawing outside the layout's bounds.
        guard ideal.width > maxWidth + Self.slack else { return ideal }
        return subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, maxLineW: CGFloat = 0
        for v in subviews {
            let s = size(of: v, fitting: maxW)
            if x > 0 && x + s.width > maxW + Self.slack { maxLineW = max(maxLineW, x - hSpacing); x = 0; y += lineH + vSpacing; lineH = 0 }
            x += s.width + hSpacing; lineH = max(lineH, s.height)
        }
        maxLineW = max(maxLineW, x - hSpacing)
        return CGSize(width: min(maxLineW, maxW), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0
        for v in subviews {
            let s = size(of: v, fitting: maxW)
            if x > 0 && x + s.width > maxW + Self.slack { x = 0; y += lineH + vSpacing; lineH = 0 }
            v.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading, proposal: ProposedViewSize(s))
            x += s.width + hSpacing; lineH = max(lineH, s.height)
        }
    }
}

/// Dark "DECENT" pill (dcamp's .decent-badge).
struct DecentBadge: View {
    let person: Person?
    var body: some View {
        if person?.decent == true {
            Text("DECENT")
                .dcFont(size: 10, weight: .heavy).tracking(0.6)
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 1.5)
                .background(Color.dcDecentBg, in: Capsule())
        }
    }
}

/// Author line used on posts/comments/chat: name + DECENT + machine + date.
struct AuthorLine: View {
    let person: Person?
    var date: Int? = nil
    var tappable: Bool = true
    /// Thread rows: the reply count flows after the date rather than in a
    /// column beside the badges, where it stacked.
    var commentCount: Int? = nil
    @Environment(Router.self) private var router

    var body: some View {
        FlowLayout(hSpacing: 8, vSpacing: 5) {
            Text(person?.name ?? "")
                .dcFont(size: 14, weight: .semibold)
                .foregroundStyle(Color.dcInkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { if tappable, let id = person?.id { router.personID = id } }
            DecentBadge(person: person)
            MachineBadge(person: person)
            if let date {
                Text("· \(RelativeTime.string(date))")
                    .dcFont(size: 13).foregroundStyle(Color.dcMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let n = commentCount, n > 0 {
                HStack(spacing: 6) {
                    Text("·")
                    Label("\(n)", systemImage: "bubble.right")
                }
                .dcFont(size: 13).foregroundStyle(Color.dcMuted)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Small building blocks

/// Uppercase muted section label ("OTHER", "Forums").
struct DCSectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .dcFont(size: 12, weight: .bold).tracking(0.5)
            .foregroundStyle(Color.dcMuted)
    }
}

/// Green primary button used app-wide (Continue, Send, New message, Summarize).
struct DCPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .dcFont(size: 15, weight: .bold)
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.dcAccent.opacity(configuration.isPressed ? 0.85 : 1), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Rounded outline pill toggle used for forum filters (Popular / I posted / …).
struct DCFilterPill: View {
    let icon: String
    let title: String
    var active: Bool = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).dcFont(size: 12)
                Text(title).dcFont(size: 13, weight: .semibold)
            }
            .foregroundStyle(active ? Color.dcAccentInk : Color.dcInkSoft)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(active ? Color.dcAccent.opacity(0.12) : Color.dcPanel, in: Capsule())
            .overlay(Capsule().stroke(active ? Color.dcAccent.opacity(0.5) : Color.dcLineStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
