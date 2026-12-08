import SwiftUI
import AVKit

/// Renders parsed Trix HTML as native SwiftUI. Internal `dcamp://route` links are
/// handed to `onRoute`; external links open in the browser.
struct TrixContentView: View {
    let html: String
    /// Optional override for message links (used for in-place thread navigation).
    /// Person links (`#/p/id`) always route through the shared Router.
    var onRoute: ((String) -> Void)? = nil
    /// Gap between adjacent text blocks, mirroring the web's per-context `p` margin:
    /// 0 for thread/comment bodies (`.content p{margin:0}`: their blank lines are
    /// explicit `<p><br></p>` spacers), 4 chat, 6 DM bubble, 8 summaries/Derek.
    var paragraphSpacing: CGFloat = 0

    @Environment(Router.self) private var router
    private var blocks: [TrixBlock] { TrixParser.parse(html) }

    var body: some View {
        let blocks = self.blocks
        VStack(alignment: .leading, spacing: 0) {
            // Offsets, not TrixBlock.id: spacers (and repeated paragraphs) share ids.
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                TrixBlockView(block: block, paragraphSpacing: paragraphSpacing)
                    .padding(.top, i == 0 ? 0 : Self.gap(blocks[i - 1], block, paragraphSpacing))
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "dcamp", url.host == "route" {
                let token = (URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "t" })?.value ?? "")
                    .removingPercentEncoding ?? ""
                if DcampRoute.personID(from: token) != nil || DcampRoute.isChat(token) {
                    router.open(route: token)              // mention → person card; chat citation → Chat Room
                } else if let (board, slug) = DcampRoute.cleanMsgParts(from: token) {
                    // Clean summary anchor "/dcamp/<board>/<slug>": resolve to a message
                    // id, then open the thread (in-place if we're inside one, else via
                    // the router → pushes the thread; on iPad the summary stays pinned).
                    Task {
                        if let id = await DcampAPI.shared.resolveMsg(board: board, slug: slug) {
                            await MainActor.run {
                                if let onRoute { onRoute("/message/\(id)") } else { router.threadID = id }
                            }
                        }
                    }
                } else if let onRoute {
                    onRoute(token)                          // in-place message nav
                } else {
                    router.open(route: token)               // message → router
                }
                return .handled
            }
            return .systemAction   // external links → browser
        })
    }

    /// Vertical gap above `next`. Text→text is the context's paragraph spacing (the
    /// web's collapsed margins); media/tables/rules get the web's `.dc-att{margin:12px 0}`
    /// breathing room, and headings a little extra above.
    static func gap(_ prev: TrixBlock, _ next: TrixBlock, _ paragraphSpacing: CGFloat) -> CGFloat {
        if prev.isMedia || next.isMedia { return max(paragraphSpacing, 10) }
        if case .heading = next { return max(paragraphSpacing, 8) }
        if case .heading = prev { return max(paragraphSpacing, 4) }
        return paragraphSpacing
    }
}

private extension TrixBlock {
    var isMedia: Bool {
        switch self {
        case .image, .video, .youtube, .table, .rule: return true
        default: return false
        }
    }
}

/// Renders content that may be machine-translated: shows the translation by
/// default (like the web) with a "Show original" toggle when one exists.
struct TranslatableText: View {
    let original: String
    var translated: String?
    var onRoute: ((String) -> Void)? = nil
    var paragraphSpacing: CGFloat = 0
    @State private var showOriginal = false

    private var hasTranslation: Bool {
        guard let t = translated, !t.isEmpty else { return false }
        return t != original
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TrixContentView(html: (hasTranslation && !showOriginal) ? translated! : original, onRoute: onRoute,
                            paragraphSpacing: paragraphSpacing)
            if hasTranslation {
                Button(showOriginal ? T("Show translation") : T("Translated · Show original")) {
                    showOriginal.toggle()
                }
                .font(.caption).foregroundStyle(Color.dcLink)
            }
        }
    }
}

extension EnvironmentValues {
    /// When set, links and @mentions render in this colour instead of their own
    /// blue/green — for content on a coloured background (the sender's own blue
    /// DM bubble, where a blue link was invisible).
    @Entry var dcLinkOverride: Color? = nil
}

/// One rendered block. A concrete type (not an opaque `some View`) so `.quote`
/// can recurse into nested blocks.
struct TrixBlockView: View {
    let block: TrixBlock
    var paragraphSpacing: CGFloat = 0
    @Environment(\.dcLinkOverride) private var linkOverride

    /// Recolour link runs (links + mentions both carry `.link`) when an override is set.
    private func links(_ a: AttributedString) -> AttributedString {
        guard let c = linkOverride else { return a }
        var a = a
        for run in a.runs where run.link != nil { a[run.range].foregroundColor = c }
        return a
    }

    var body: some View {
        switch block {
        case .paragraph(let a):
            Text(links(a)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)

        case .spacer(let lines):
            // Blank lines at the current font size (Text(" ") = exactly one line).
            Text(Array(repeating: " ", count: lines).joined(separator: "\n"))
                .accessibilityHidden(true)

        case .heading(let a, let level):
            Text(links(a))
                // One step below the system title sizes so a body <h1> never outranks
                // the thread subject (24pt heavy) — on the web they're the same 26px.
                .font(level <= 1 ? .title2.bold() : (level == 2 ? .title3.bold() : .headline))
                .fixedSize(horizontal: false, vertical: true)

        case .quote(let inner):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.4)).frame(width: 3)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { i, b in
                        TrixBlockView(block: b, paragraphSpacing: paragraphSpacing)
                            .padding(.top, i == 0 ? 0 : TrixContentView.gap(inner[i - 1], b, paragraphSpacing))
                    }
                }
            }
            .padding(.vertical, 2)
            .foregroundStyle(.secondary)

        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ordered ? "\(idx + 1)." : "•")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        Text(links(item)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .image(let url, let size):
            ZoomableTrixImage(url: url, recordedSize: size)

        case .video(let url):
            VideoBlockView(url: url)

        case .youtube(let id, let portrait):
            YouTubeCard(id: id, portrait: portrait)

        case .table(let rows):
            TrixTableView(rows: rows)

        case .rule:
            Divider()
        }
    }

    static func placeholder(system: String, text: String?) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(.quaternary)
            VStack(spacing: 6) {
                Image(systemName: system).font(.title2)
                if let text { Text(text).font(.caption) }
            }
            .foregroundStyle(.secondary)
        }
        .frame(width: 220, height: 150)
    }
}

/// Renders a parsed table as a bordered grid (first row treated as a header).
/// Scrolls horizontally so wide tables never break the content column.
struct TrixTableView: View {
    let rows: [[AttributedString]]
    private var cols: Int { rows.map(\.count).max() ?? 0 }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    HStack(spacing: 0) {
                        ForEach(0..<cols, id: \.self) { c in
                            Text(c < row.count ? row[c] : AttributedString(""))
                                .dcFont(size: 14, weight: r == 0 ? .bold : .regular)
                                .frame(minWidth: 90, maxWidth: 240, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                                .background(r == 0 ? Color.dcPanel : Color.clear)
                                .overlay(Rectangle().stroke(Color.dcLine, lineWidth: 0.5))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.dcLineStrong, lineWidth: 1))
        }
    }
}

/// YouTube embed rendered as a native thumbnail with a play button; tapping opens
/// the video (YouTube app or browser).
struct YouTubeCard: View {
    let id: String
    var portrait = false     // phone-portrait video / Short → 9:16 card, not pillar-boxed 16:9
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(URL(string: "https://www.youtube.com/watch?v=\(id)")!)
        } label: {
            // A real 16:9 (or 9:16) card, at most 480pt wide like the web player.  It
            // used to be a fixed 200pt high and as wide as possible, so on a wide Mac
            // window (DMs especially) it became a huge, heavily cropped strip.  The
            // black box sets the size; the thumbnail only fills it (an overlay can't
            // grow the layout the way a scaledToFill child of a ZStack did).
            Color.black
                .aspectRatio(portrait ? 9.0 / 16.0 : 16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: portrait ? 225 : 480)
                .overlay {
                    AsyncImage(url: URL(string: "https://img.youtube.com/vi/\(id)/hqdefault.jpg")) { phase in
                        if case .success(let img) = phase { img.resizable().scaledToFill() }
                        else { Color.black }
                    }
                }
                .overlay {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

/// A video attachment (member phone clip / screen recording) that wasn't offloaded
/// to YouTube — previously rendered as a bare "attachment" link the native app
/// couldn't play. Shows a play card; tapping opens a full-screen AVKit player.
/// (Attachment URLs are fetched the same way as inline images, which already work.)
struct VideoBlockView: View {
    let url: URL
    @State private var playing = false
    private var name: String { url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent }

    var body: some View {
        Button { playing = true } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.black)
                VStack(spacing: 8) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 52)).foregroundStyle(.white.opacity(0.92)).shadow(radius: 6)
                    Text(name).font(.caption).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 14)
                }
            }
            .frame(height: 200).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .rootFullScreenCover(isPresented: $playing) { VideoPlayerSheet(url: url) }
    }
}

/// Full-screen player for a tapped video attachment; autoplays, ✕ to close.
struct VideoPlayerSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
                .ignoresSafeArea()
                .onAppear { let p = AVPlayer(url: url); player = p; p.play() }
                .onDisappear { player?.pause(); player = nil }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30)).foregroundStyle(.white.opacity(0.9)).shadow(radius: 4)
                    }
                    .padding(16)
                }
                Spacer()
            }
        }
    }
}

/// An inline content image, capped so it never fills the whole bubble/column, that
/// opens a full-screen pinch-zoom viewer on tap — matching the web's zoom-in
/// behaviour on chat/DM/comment/thread images. Hugs its content so a DM bubble
/// wraps the photo instead of stretching full width.
struct ZoomableTrixImage: View {
    let url: URL
    /// The picture's size as the post records it; nil for most imported posts.
    var recordedSize: CGSize? = nil
    @State private var showFull = false
    @State private var useOriginal = false
    @State private var retries = 0          // failed loads of the original so far
    @State private var attempt = 0          // bumps the AsyncImage identity to force a reload
    /// Within about a screen of the visible area: only then is the picture fetched, so a
    /// long topic opened at a reply doesn't download every photo above it.
    @State private var near = false

    /// Inline display uses a width-capped .avif variant (fast to fetch); the
    /// zoom viewer always opens the full original. If the scaled variant fails to
    /// load we fall back to the original inline too, so images never break.
    /// A failure is often transient (a slow first-time server encode, a dropped
    /// request on a flaky network), so the original is retried with a short backoff
    /// before we give up and show "Image unavailable".
    private var displayURL: URL { useOriginal ? url : AppConfig.scaledImageURL(url) }
    private static let maxRetries = 2
    private static let maxWidth: CGFloat = 320
    private static let maxHeight: CGFloat = 420

    /// Width over height, when known: the picture's box is then reserved before it
    /// loads, so nothing below it moves when it arrives.
    private var aspect: CGFloat? {
        guard let s = recordedSize, s.width > 0, s.height > 0 else { return nil }
        return s.width / s.height
    }

    var body: some View {
        Group {
            if near { picture }
            else {
                placeholder(progress: false).background(NearScreenProbe { near = true })
                    .accessibilityIdentifier("trix-image-waiting")
            }
        }
        .rootFullScreenCover(isPresented: $showFull) { ImageZoomViewer(url: url) }
    }

    private var picture: some View {
        AsyncImage(url: displayURL) { phase in
            switch phase {
            case .success(let img):
                sized(img.resizable())
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dcLine, lineWidth: 1))
                    .contentShape(Rectangle())
                    .onTapGesture { showFull = true }
            case .failure:
                if useOriginal && retries >= Self.maxRetries {
                    TrixBlockView.placeholder(system: "photo", text: T("Image unavailable"))
                } else if useOriginal {
                    // the original failed too → wait a moment and try it again
                    placeholder(progress: true)
                        .task(id: attempt) {
                            try? await Task.sleep(nanoseconds: UInt64(1_500_000_000 * (retries + 1)))
                            retries += 1; attempt += 1
                        }
                } else {
                    // scaled variant failed → retry with the untouched original
                    placeholder(progress: true)
                        .onAppear { useOriginal = true }
                }
            default:
                placeholder(progress: true)
            }
        }
        .id(attempt)
    }

    /// The loaded picture: in its reserved box when the size is known, else fitted.
    @ViewBuilder private func sized(_ img: Image) -> some View {
        if let r = aspect {
            img.aspectRatio(r, contentMode: .fit).frame(maxWidth: min(Self.maxWidth, Self.maxHeight * r))
        } else {
            img.scaledToFit().frame(maxWidth: Self.maxWidth, maxHeight: Self.maxHeight)
        }
    }

    /// Before the picture arrives: its own box when the size is known, else the
    /// standard placeholder.
    @ViewBuilder private func placeholder(progress: Bool) -> some View {
        if let r = aspect {
            RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                .overlay { if progress { ProgressView() } else { Image(systemName: "photo").font(.title2).foregroundStyle(.secondary) } }
                .aspectRatio(r, contentMode: .fit)
                .frame(maxWidth: min(Self.maxWidth, Self.maxHeight * r))
        } else if progress {
            TrixBlockView.placeholder(system: "photo", text: nil).overlay(ProgressView())
        } else {
            TrixBlockView.placeholder(system: "photo", text: nil)
        }
    }

}

/// Calls `onNear` once its view is within two screens of the visible part of the scroll
/// view. `onGeometryChange` runs its action only when the near/far answer flips, so a
/// page full of waiting photos costs nothing per scroll frame (an earlier version kept
/// each photo's frame in view state, which made long topics choppy to scroll). The
/// first check waits a moment so a page that opens part-way down (at a linked reply)
/// isn't judged from where it was laid out first.
private struct NearScreenProbe: View {
    let onNear: () -> Void
    @State private var near = false
    @State private var settled = false

    var body: some View {
        Color.clear
            .onGeometryChange(for: Bool.self) { g in
                let view = g.frame(in: .scrollView)
                guard let visible = g.bounds(of: .scrollView) else { return true }   // not in a scroll view
                let h = max(visible.height, 1)
                return view.maxY > visible.minY - 2 * h && view.minY < visible.maxY + 2 * h
            } action: { isNear in
                near = isNear
                if settled && isNear { onNear() }
            }
            .task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                settled = true
                if near { onNear() }
            }
    }
}

/// Full-screen image viewer: pinch to zoom, drag to pan, double-tap to toggle,
/// tap the ✕ (or swipe down) to close.
struct ImageZoomViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { v in scale = min(max(lastScale * v, 1), 6) }
                                .onEnded { _ in lastScale = scale; if scale <= 1 { withAnimation { offset = .zero; lastOffset = .zero } } }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { v in if scale > 1 { offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) } }
                                .onEnded { v in
                                    if scale > 1 { lastOffset = offset }
                                    else if v.translation.height > 80 { dismiss() }   // swipe down to close
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation {
                                if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero }
                                else { scale = 2.5; lastScale = 2.5 }
                            }
                        }
                case .failure:
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.7))
                default:
                    ProgressView().tint(.white)
                }
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30)).foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 4)
                    }
                    .padding(16)
                }
                Spacer()
            }
        }
    }
}
