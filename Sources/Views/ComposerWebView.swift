import SwiftUI
import WebKit

/// Catalyst-only: the native keyboard manager turns ⌥⌫/⌘⌫/⌥⌦/⌘⌦ into sync edit
/// commands on the WKWebView, which deadlocks the main thread (UIKeyboardTaskQueue
/// beachball — diag 2026-08-28). We claim those key equivalents as UIKeyCommands on
/// the composer's host view (key-command matching is where the native manager grabs
/// them, so our commands win) and perform the delete in JS instead.
final class ComposerKeyMonitor {
    weak var webView: WKWebView?
    private(set) var editorFocused = false

    func setEditorFocused(_ f: Bool) { editorFocused = f }

    func delete(boundary: String, dir: String) {
        webView?.evaluateJavaScript("dcampDeleteTo('\(boundary)', '\(dir)')")
    }
}

/// Host view for the composer WKWebView. Exposes the delete-word/line key commands
/// so UIKit routes them to us (→ JS) instead of the WKWebView's native edit commands.
final class ComposerHostView: UIView {
    weak var monitor: ComposerKeyMonitor?

    // Forward-delete (⌦) arrives here with HID keyCode 76 before the native keyboard
    // manager can claim it. Swallow ⌥⌦/⌘⌦/⌃⌦ (word/line forward delete) and do them
    // in JS — the "\u{F728}" UIKeyCommand never matches on Catalyst, but presses do.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for p in presses {
            guard let k = p.key, k.keyCode == .keyboardDeleteForward else { continue }
            let mods = k.modifierFlags
            if mods.contains(.alternate) || mods.contains(.command) || mods.contains(.control) {
                let boundary = (mods.contains(.alternate) || mods.contains(.control)) ? "word" : "line"
                monitor?.delete(boundary: boundary, dir: "forward")
                return   // swallow the press — native manager never sees it
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override var keyCommands: [UIKeyCommand]? {
        guard let monitor, monitor.editorFocused else { return nil }
        return [
            UIKeyCommand(input: "\u{7F}",  modifierFlags: .alternate, action: #selector(dcDeleteWordBackward)),
            UIKeyCommand(input: "\u{7F}",  modifierFlags: .command,   action: #selector(dcDeleteLineBackward)),
            // forward delete (⌦) is intercepted in pressesBegan (keyCode 76) — the
            // "\u{F728}" keyEquivalent never matches on Catalyst.
        ]
    }

    @objc private func dcDeleteWordBackward() { monitor?.delete(boundary: "word", dir: "backward") }
    @objc private func dcDeleteLineBackward() { monitor?.delete(boundary: "line", dir: "backward") }
}

/// Bridges the bundled Trix editor (Resources/editor/editor.html) into SwiftUI.
/// Keeps `model.html` current via the JS `composer` message handler, and lets
/// Swift insert uploaded images.
@MainActor
@Observable
final class ComposerModel {
    var html = ""
    var contentLength = 0
    var contentHeight: CGFloat = 0     // editor content height reported by the WebView (auto-grow)
    /// The Trix toolbar's height as editor.html reports it (it grows with the text size; about
    /// 55pt at the default size). 44 is only a placeholder until the first report.
    var toolbarHeight: CGFloat = 44
    var ready = false
    var editorFocused = false      // editor has the caret (JS focus event) — drives keyboard scrolling
    var mentionQuery: String?      // non-nil while typing "@query"
    var submitRequested = 0        // bumped by ⌘↵ in the editor; observed by the host
    var draftKey: String?          // e.g. "thread:123" — enables per-context draft persistence
    var pendingUploads = 0         // attachments still uploading; sending waits for them
    var uploadError: String?       // last failed attachment upload, shown by the host
    /// Uploads an attachment, returning its host-relative URL. Tests swap in a fake.
    static var uploader: (Data, String, String) async throws -> String = { data, name, mime in
        try await DcampAPI.shared.uploadImage(data, filename: name, mime: mime)
    }
    weak var webView: WKWebView?

    var isEmpty: Bool { contentLength == 0 }

    // MARK: - Drafts (per-context, persisted in UserDefaults)

    private func defaultsKey(_ k: String) -> String { "dcamp.draft.\(k)" }

    /// Restore a saved draft into the editor (call once the editor is ready).
    func loadDraft() {
        guard let k = draftKey,
              let saved = UserDefaults.standard.string(forKey: defaultsKey(k)),
              PlainText.hasContent(saved) else { return }
        loadHTML(saved)
        if Self.focusOnLoad.remove(k) != nil { focus() }
    }

    /// Draft keys whose composer should take focus when it next restores its draft
    /// (a link just shared into that DM: the cursor waits on the empty first line).
    static var focusOnLoad: Set<String> = []

    /// Put `html` into a context's saved draft, after anything already drafted
    /// there, so the composer shows it when that screen opens. Nothing is sent.
    static func appendToDraft(key: String, html: String, focus: Bool = true) {
        let dk = "dcamp.draft.\(key)"
        let existing = UserDefaults.standard.string(forKey: dk) ?? ""
        let merged = PlainText.hasContent(existing) ? existing + html : html
        UserDefaults.standard.set(merged, forKey: dk)
        if focus { focusOnLoad.insert(key) }
    }

    /// Persist the current editor contents as this context's draft (or clear it if empty).
    func saveDraft() async {
        guard let k = draftKey else { return }
        let current = await currentHTML()
        if !PlainText.hasContent(current) { UserDefaults.standard.removeObject(forKey: defaultsKey(k)) }
        else { UserDefaults.standard.set(current, forKey: defaultsKey(k)) }
    }

    /// Drop the saved draft (call after a successful post/send).
    func clearDraft() {
        guard let k = draftKey else { return }
        UserDefaults.standard.removeObject(forKey: defaultsKey(k))
    }

    func insertMention(id: Int, name: String) {
        webView?.evaluateJavaScript("dcampInsertMention(\(id), \(jsString(name)))")
        mentionQuery = nil
    }

    func insertImage(absoluteURL: String) {
        let js = "dcampInsertImage(\(jsString(absoluteURL)))"
        webView?.evaluateJavaScript(js)
    }

    func focus() { webView?.evaluateJavaScript("dcampFocus()") }

    func loadHTML(_ html: String) {
        webView?.evaluateJavaScript("dcampLoadHTML(\(jsString(html)))")
        self.html = html
    }

    /// Quotes asked for before the editor is up and its draft restored: inserted
    /// then. Sent earlier, one would be lost (the JS isn't there yet) or wiped
    /// (restoring the draft replaces the editor's contents).
    private var pendingQuotes: [String] = []
    private(set) var restored = false

    func insertQuote(_ html: String) {
        guard restored, let webView else { pendingQuotes.append(html); return }
        webView.evaluateJavaScript("dcampInsertQuote(\(jsString(html)))")
    }

    /// The editor is ready and holds its draft: send any quotes that waited.
    func markRestored() {
        restored = true
        let waiting = pendingQuotes
        pendingQuotes = []
        waiting.forEach(insertQuote)
    }

    /// Swap a pasted bare URL's visible text for the fetched page title.
    func swapUrlTitle(url: String, title: String) {
        webView?.evaluateJavaScript("dcampSwapUrlTitle(\(jsString(url)), \(jsString(title)))")
    }

    /// Apply text colour / highlight to the selection (nil clears that channel).
    func setColor(fg: String?, bg: String?) {
        let f = fg.map { jsString($0) } ?? "null"
        let b = bg.map { jsString($0) } ?? "null"
        webView?.evaluateJavaScript("dcampSetColor(\(f), \(b))")
    }
    func clearColor() { webView?.evaluateJavaScript("dcampClearColor()") }
    func insertHR() { webView?.evaluateJavaScript("dcampInsertHR()") }

    /// Read the editor's current HTML directly (Trix keeps the hidden input in
    /// sync even if change events don't reach Swift), so posting never depends on
    /// the change-event plumbing.
    func currentHTML() async -> String {
        let fallback = html
        return await withCheckedContinuation { cont in
            guard let webView else { cont.resume(returning: fallback); return }
            webView.evaluateJavaScript("dcampGetHTML()") { result, _ in
                cont.resume(returning: (result as? String) ?? fallback)
            }
        }
    }

    func clear() {
        webView?.evaluateJavaScript("dcampClear()")
        html = ""; contentLength = 0
    }

    func setPlaceholder(_ text: String) {
        webView?.evaluateJavaScript("dcampSetPlaceholder(\(jsString(text)))")
    }

    private func jsString(_ s: String) -> String { Self.jsLiteral(s) }

    /// A Swift string as a JavaScript string literal.
    nonisolated static func jsLiteral(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}

/// Inline rich-text composer (embedded Trix + toolbar + Send), matching the web
/// chat/DM composers. `onSend` receives the HTML; the editor clears afterward.
struct InlineComposer: View {
    var placeholder: String
    var model: ComposerModel = ComposerModel()
    var draftKey: String? = nil          // enables per-context draft persistence
    /// Returns whether the send succeeded — the editor keeps the text (and draft)
    /// on failure so a rejected send never silently discards what was typed.
    var onSend: (String) async -> Bool

    @State private var sending = false

    /// Auto-grow: the WebView reports its text height and its toolbar height, and the
    /// composer is toolbar + text, from a 120pt floor up to toolbar + 236 (236pt of text),
    /// then scrolls internally (#9). The toolbar's buttons grow with the text size (about
    /// 55pt at the default size, far taller at the accessibility sizes); the old fixed 44pt
    /// allowance let the toolbar cover the text area. At the default size an empty composer
    /// is still about 120pt; with more text it runs about 11pt taller than with the old 44pt allowance.
    private var composerHeight: CGFloat {
        min(max(model.contentHeight + model.toolbarHeight, 120), model.toolbarHeight + 236)
    }

    var body: some View {
        VStack(spacing: 8) {
            ComposerWebView(model: model)
                .frame(height: composerHeight)
                .animation(.easeOut(duration: 0.12), value: composerHeight)
                .background(Color.dcPanel)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.dcLineStrong, lineWidth: 1))
            HStack {
                // Colour + horizontal-rule controls now live in the Trix toolbar
                // (editor.html buildToolbar), matching the web composer.
                if model.pendingUploads > 0 {
                    ProgressView().controlSize(.small)
                    Text(T("Uploading…")).dcFont(size: 13).foregroundStyle(Color.dcMuted)
                }
                Spacer()
                Button(T("Send")) { send() }
                .buttonStyle(DCPrimaryButtonStyle())
                .disabled(sending || model.pendingUploads > 0)
                .opacity(sending || model.pendingUploads > 0 ? 0.5 : 1)
            }
        }
        // Over the whole composer, not just the editor: as a child of the editor the
        // Send row was drawn on top of the list and cut the last suggestion off.
        // Just below the toolbar, which grows with the text size.
        .overlay(alignment: .top) { MentionOverlay(model: model).padding(.top, model.toolbarHeight + 8).padding(.horizontal, 8) }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.dcBg)
        .onChange(of: model.submitRequested) { _, _ in send() }   // ⌘↵ from the editor
        .alert(T("Upload failed"), isPresented: Binding(get: { model.uploadError != nil }, set: { if !$0 { model.uploadError = nil } })) {
            Button(T("OK")) { model.uploadError = nil }
        } message: { Text(model.uploadError ?? "") }
        .onDisappear { Task { await model.saveDraft() } }
        .task {
            // Wait for the Trix editor to initialize, then apply placeholder + restore any draft.
            for _ in 0..<40 {
                if model.ready {
                    model.setPlaceholder(placeholder)
                    model.draftKey = draftKey
                    model.loadDraft()
                    model.markRestored()
                    break
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    private func send() {
        guard !sending, model.pendingUploads == 0 else { return }
        sending = true
        Task {
            // Our own uploads go back to host-relative paths, as the web stores them.
            let html = AppConfig.relativizeOwnAssets(await model.currentHTML())
            if PlainText.hasContent(html) {
                // Clear ONLY on success — a failed send (e.g. server rejects it)
                // must not wipe the user's text, which read as "Send does nothing".
                if await onSend(html) {
                    model.clear()
                    model.clearDraft()
                }
            }
            sending = false
        }
    }
}

/// Native @mention suggestion list shown over the composer while typing "@query".
struct MentionOverlay: View {
    let model: ComposerModel
    @State private var results: [Person] = []
    @State private var task: Task<Void, Never>?
    @State private var listHeight: CGFloat = 0
    private let api = DcampAPI.shared
    private let maxListHeight: CGFloat = 200        // ~4 rows; the rest scrolls

    var body: some View {
        Group {
            if model.mentionQuery != nil && !results.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(results.prefix(6)) { p in
                            Button { model.insertMention(id: p.id, name: p.name) } label: {
                                HStack(spacing: 8) {
                                    Avatar(person: p, size: 24)
                                    Text(p.name).foregroundStyle(Color.dcInk).lineLimit(1)
                                    Spacer()
                                    MachineBadge(person: p).lineLimit(1).fixedSize()
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mentionSuggestion")
                            Divider()
                        }
                    }
                    .background(GeometryReader { g in Color.clear.preference(key: MentionListHeight.self, value: g.size.height) })
                }
                // Sized to its rows but capped (and bounce always on) so the list owns
                // vertical drags — as a bare VStack a swipe on it scrolled the page behind.
                .frame(height: min(max(listHeight, 1), maxListHeight))
                .scrollBounceBehavior(.always)
                .background(Color.dcPanel)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.dcLineStrong, lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .accessibilityIdentifier("mentionList")
                .onPreferenceChange(MentionListHeight.self) { listHeight = $0 }
            }
        }
        .onChange(of: model.mentionQuery) { _, q in search(q) }
    }

    private func search(_ q: String?) {
        task?.cancel()
        guard let q, q.count >= 1 else { results = []; return }
        task = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            // The server can list the same person more than once (seen: 3× "John Buckman").
            var seen = Set<Int>()
            results = ((try? await api.mentionSearch(q)) ?? []).filter { seen.insert($0.id).inserted }
        }
    }
}

private struct MentionListHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ComposerWebView: UIViewRepresentable {
    let model: ComposerModel
    @ScaledMetric(relativeTo: .body) private var scaledBodySize: CGFloat = 17
    @Environment(\.dcTextScale) private var textScale
    private var bodyFontSize: CGFloat { scaledBodySize * textScale }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    static func dismantleUIView(_ uiView: ComposerHostView, coordinator: Coordinator) {
        coordinator.cancelUploads()
    }

    func makeUIView(context: Context) -> ComposerHostView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "composer")
        #if targetEnvironment(macCatalyst)
        // ArrowKeyRepeat drives held arrow/Delete keys on the Mac; tell the page to drop
        // WebKit's own repeats there (only there: iPad keyboards rely on them).
        cfg.userContentController.addUserScript(WKUserScript(source: "window.dcampSwiftRepeats = true;",
                                                             injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #endif
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.keyboardDismissMode = .interactive
        // The composer is a fixed-height rich-text box, not a scroll surface — the
        // stray vertical scroll indicator (visible on Catalyst) just looks broken.
        web.scrollView.showsVerticalScrollIndicator = false
        web.scrollView.showsHorizontalScrollIndicator = false
        model.webView = web
        context.coordinator.keyMonitor.webView = web
        applyTheme(to: web)
        context.coordinator.updateFontSize(bodyFontSize)

        let host = ComposerHostView()
        host.monitor = context.coordinator.keyMonitor
        web.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: host.topAnchor),
            web.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])

        if let url = editorURL() {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return host
    }

    func updateUIView(_ uiView: ComposerHostView, context: Context) {
        guard let web = uiView.subviews.compactMap({ $0 as? WKWebView }).first else { return }
        applyTheme(to: web)
        context.coordinator.updateFontSize(bodyFontSize)
    }

    /// Keep the embedded Trix editor's light/dark appearance in sync with the app's
    /// theme override (its CSS uses `color-scheme`/`canvas`, which follow this).
    private func applyTheme(to web: WKWebView) {
        switch ThemeMode(rawValue: UserDefaults.standard.string(forKey: "dcamp_theme") ?? "system") ?? .system {
        case .light:  web.overrideUserInterfaceStyle = .light
        case .dark:   web.overrideUserInterfaceStyle = .dark
        case .system: web.overrideUserInterfaceStyle = .unspecified
        }
    }

    private func editorURL() -> URL? {
        Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "editor")
            ?? Bundle.main.url(forResource: "editor", withExtension: "html")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let model: ComposerModel
        let keyMonitor = ComposerKeyMonitor()
        private var fontSize: CGFloat = 17
        init(model: ComposerModel) { self.model = model }

        func updateFontSize(_ size: CGFloat) {
            guard fontSize != size else { return }
            fontSize = size
            applyFontSize()
        }

        private func applyFontSize() {
            // Change presentation in place: reloading the editor would lose the
            // current draft, selection, and undo history.
            model.webView?.evaluateJavaScript("window.dcampSetFontSize?.(\(fontSize))")
        }

        /// Attachments the editor has handed us that haven't finished uploading, counted
        /// from the moment one is added (before its file is read), so Send waits for it.
        private var pending: Set<String> = [] { didSet { model.pendingUploads = pending.count } }
        private var tasks: [String: Task<Void, Never>] = [:]

        /// A file the editor got from the paperclip, a paste or a drop: upload it with the
        /// app's sign-in and give the editor its URL (absolute for the preview; sending
        /// strips the host again, like a photo picked in ComposeView).
        private func upload(_ body: [String: Any]) {
            guard let id = body["id"] as? String, pending.contains(id),
                  let b64 = body["data"] as? String else { return }
            let name = (body["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "file"
            let mime = body["mime"] as? String ?? "application/octet-stream"
            evaluate("dcampUploadProgress(\(ComposerModel.jsLiteral(id)), 50)")
            tasks[id] = Task { @MainActor [weak self] in
                // Decoding a large file is slow: not on the main thread.
                let data = await Task.detached { Data(base64Encoded: b64) }.value
                guard let self, !Task.isCancelled else { return }
                defer { finish(id) }
                guard let data, !data.isEmpty else { fail(id, T("The file is empty or couldn’t be read.")); return }
                do {
                    let url = try await ComposerModel.uploader(data, name, mime)
                    guard !Task.isCancelled else { return }
                    evaluate("dcampUploadDone(\(ComposerModel.jsLiteral(id)), \(ComposerModel.jsLiteral(AppConfig.assetBase + url)))") {
                        // The editor is gone (reloaded or crashed): the URL can't be placed.
                        [weak self] in self?.model.uploadError = T("The attachment couldn’t be added. Please try again.")
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                    fail(id, (error as? DcampAPI.APIError)?.message ?? error.localizedDescription)
                }
            }
        }

        private func fail(_ id: String, _ message: String) {
            evaluate("dcampUploadFailed(\(ComposerModel.jsLiteral(id)))")
            model.uploadError = message
        }

        private func finish(_ id: String) {
            pending.remove(id)
            tasks[id] = nil
        }

        /// The editor is going away: stop its uploads rather than finish them for nobody.
        func cancelUploads() {
            tasks.values.forEach { $0.cancel() }
            tasks = [:]
            pending = []
        }

        private func evaluate(_ js: String, onError: (() -> Void)? = nil) {
            model.webView?.evaluateJavaScript(js) { _, error in
                if error != nil { onError?() }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            switch body["type"] as? String {
            case "ready":
                model.ready = true
                applyFontSize()
            case "focus":
                keyMonitor.setEditorFocused(body["on"] as? Bool ?? false)
                model.editorFocused = body["on"] as? Bool ?? false
            case "change":
                model.html = body["html"] as? String ?? ""
                model.contentLength = body["length"] as? Int ?? 0
                // Read as numbers, not Ints, so a non-integer height would still parse (editor.html
                // rounds both up today). Write only
                // on a change: our own frame change fires a JS resize that re-reports the same
                // heights, which would otherwise churn the layout.
                if let h = (body["height"] as? NSNumber)?.doubleValue, h > 0, CGFloat(h) != model.contentHeight { model.contentHeight = CGFloat(h) }
                if let t = (body["toolbar"] as? NSNumber)?.doubleValue, t > 0, CGFloat(t) != model.toolbarHeight { model.toolbarHeight = CGFloat(t) }
            case "mention":
                model.mentionQuery = body["q"] as? String
            case "submit":
                model.submitRequested += 1
            case "uploadStart":
                if let id = body["id"] as? String { pending.insert(id) }
            case "upload":
                upload(body)
            case "uploadCancel":
                if let id = body["id"] as? String { tasks[id]?.cancel(); finish(id) }
            case "uploadError":
                if let id = body["id"] as? String { finish(id) }
                model.uploadError = (body["reason"] as? String) == "tooLarge"
                    ? T("This file is too large to upload (the limit is 25 MB).")
                    : T("The file couldn’t be read.")
            case "urltitle":
                if let url = body["url"] as? String {
                    Task {
                        let title = await DcampAPI.shared.urlTitle(url)
                        if !title.isEmpty { model.swapUrlTitle(url: url, title: title) }
                    }
                }
            default:
                break
            }
        }
    }
}
