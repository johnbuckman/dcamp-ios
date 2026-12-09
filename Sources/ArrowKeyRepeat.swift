import UIKit
import WebKit
import os

#if targetEnvironment(macCatalyst)
// Mac Catalyst (seen on macOS 27): holding an arrow key in a text field moves the
// cursor once and stops. The system keeps reporting the held key (a `.stationary`
// press about every 85 ms), but UITextField ignores it. A bare SwiftUI app with one
// TextField does the same in both the iPad and Mac idioms; AppKit apps repeat.
//
// Every key press passes through UIApplication.sendEvent. SwiftUI ignores
// NSPrincipalClass (UIApplication.shared is always SwiftUIApplication), and a
// gesture recognizer on the window didn't receive key presses, so at launch we
// interpose on sendEvent of the app's actual class. Every event still reaches the
// original. We look at every key press (any new key ends a repeat), and while an
// arrow or Delete (⌫/⌦) is held in a UITextField or UITextView we move the cursor or
// delete ourselves at the user's Key Repeat delay and rate. In the web composer
// (Trix in a WKWebView) the same keys are repeated in JavaScript (editor.html
// dcampRepeatKey): native edit commands on a WKWebView can deadlock on Catalyst
// (see ComposerKeyMonitor).
//
// A repeat ends on key-up/cancel, any other key-down (modifiers included), the
// app resigning active, the field losing focus, the system's held-key reports
// stopping (a lost key-up), or something else moving the cursor between our steps.
// That last one also switches the workaround off for the session: it is what an
// Apple fix would look like (CLAUDE.md gotcha 17). In the composer there's no such
// sign to watch (WebKit sometimes hands the page a repeating keydown without acting
// on it), so the page ignores WebKit's own repeat keydowns instead and ours stay the
// only repeats there.

private let log = Logger(subsystem: "com.decentespresso.dcamp", category: "ArrowKeyRepeat")

extension UIApplication {
    private static var arrowRepeatInstalled = false
    /// Our sendEvent implementation, as installed (tests check it's still in place).
    private(set) static var arrowRepeatHook: IMP?

    /// Call at launch. Safe to call again: a second swap would put the original
    /// sendEvent back and silently turn the hook off.
    @MainActor static func installArrowKeyRepeat() {
        guard !arrowRepeatInstalled else { return }
        let cls: AnyClass = type(of: UIApplication.shared)
        let original = #selector(UIApplication.sendEvent(_:))
        let replacement = #selector(UIApplication.dcArrowRepeat_sendEvent(_:))
        guard let o = class_getInstanceMethod(cls, original),
              let r = class_getInstanceMethod(UIApplication.self, replacement) else {
            log.error("couldn't find sendEvent on \(String(describing: cls), privacy: .public); arrow keys won't repeat")
            assertionFailure("ArrowKeyRepeat: sendEvent lookup failed")
            return
        }
        // If the app's class only inherits sendEvent, add ours to that class alone (so
        // UIApplication's own implementation is untouched); otherwise swap its override.
        arrowRepeatHook = method_getImplementation(r)
        if class_addMethod(cls, original, method_getImplementation(r), method_getTypeEncoding(r)) {
            class_replaceMethod(cls, replacement, method_getImplementation(o), method_getTypeEncoding(o))
        } else {
            method_exchangeImplementations(o, r)
        }
        arrowRepeatInstalled = true
    }

    @objc dynamic func dcArrowRepeat_sendEvent(_ event: UIEvent) {
        if let presses = event as? UIPressesEvent {
            MainActor.assumeIsolated {
                ArrowKeyRepeater.shared.observe(presses.allPresses)
                // A key press is the member using the app, like a tap: keyboard scrolling
                // (Page Down, space, arrows) lets go of a topic's held place, and pollers
                // keep their pace. (If this file goes, move this line to a sendEvent hook.)
                if presses.allPresses.contains(where: { $0.phase == .began }) { UserActivity.touch() }
            }
        }
        dcArrowRepeat_sendEvent(event)   // the original sendEvent (implementations are swapped)
    }
}

@MainActor
final class ArrowKeyRepeater {
    static let shared = ArrowKeyRepeater()

    /// Set when something other than us moved the cursor during a repeat (Apple
    /// fixed the bug, or a different idiom repeats natively): no more repeats.
    private(set) var disabledForSession = false        // arrows in native fields
    private(set) var deleteDisabledForSession = false  // ⌫/⌦ in native fields

    /// Where the held key is being repeated.
    private weak var webView: WKWebView?   // set: the composer, in JavaScript; nil: a native field
    private var lastLength: Int?           // document length after our last step (native fields)

    private var timer: Timer?
    private(set) var heldKey: UIKeyboardHIDUsage?
    private var extend = false          // ⇧: grow or shrink the selection
    private var byWord = false          // ⌥: ←/→ by word, ↑/↓ by paragraph
    private weak var input: UIResponder?
    /// The selection just before the key went down; the system's own first move
    /// tells us which end of a ⇧ selection is moving.
    private var before: (start: UITextPosition, end: UITextPosition)?
    private var anchor: UITextPosition?   // the end of a ⇧ selection that stays put
    private var head: UITextPosition?     // the moving end (or the caret)
    private var goalX: CGFloat?           // ↑/↓ keep the column they started in
    private var lastSet: (start: UITextPosition, end: UITextPosition)?
    /// Last time the system reported the held key. While a key is held it sends a
    /// `.stationary` press about every 85 ms; silence means we missed the key-up.
    private(set) var lastHeartbeat = Date.distantPast
    static let heartbeatTimeout: TimeInterval = 0.5

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ArrowKeyRepeater.shared.stop() }
        }
    }

    /// Called for every key press, before the text field sees it.
    func observe(_ presses: Set<UIPress>) {
        for press in presses {
            guard let key = press.key else { continue }
            switch press.phase {
            case .began:
                stop()   // any new key-down (modifiers included) ends a repeat
                // The press names the view handling it (in the composer, WebKit's
                // content view; a nil-targeted action only reaches the WKWebView).
                let field = press.responder ?? UIResponder.dcFirstResponder
                if let field { startRepeat(in: field, keyCode: key.keyCode, modifiers: key.modifierFlags) }
            case .stationary:
                if key.keyCode == heldKey { lastHeartbeat = Date() }
            case .ended, .cancelled:
                if key.keyCode == heldKey { stop() }
            default:
                break
            }
        }
    }

    /// Begin a repeat for an arrow pressed in `field`. Returns false when it doesn't
    /// apply. `scheduleTimer: false` lets tests drive `step()` themselves.
    @discardableResult
    func startRepeat(in field: UIResponder, keyCode: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags,
                     scheduleTimer: Bool = true) -> Bool {
        let vertical = keyCode == .keyboardUpArrow || keyCode == .keyboardDownArrow
        let delete = Self.isDelete(keyCode)
        guard [.keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow, .keyboardDownArrow].contains(keyCode) || delete,
              modifiers.isDisjoint(with: [.command, .control]),     // ⌘/⌃ jump to an end: nothing to repeat
              !(delete && modifiers.contains(.alternate))           // ⌥⌫/⌥⌦ delete a word per press
        else { return false }

        // The web composer: repeat in JavaScript (its WKContentView is a UITextInput
        // too, but native edits there can deadlock, and WebKit owns the selection).
        if let web = Self.enclosingWebView(field) {
            begin(keyCode, modifiers: modifiers, in: field)
            webView = web
            if scheduleTimer { scheduleRepeats() }
            return true
        }

        guard !(delete ? deleteDisabledForSession : disabledForSession),
              let text = field as? UITextInput,
              // Only native fields. The web composer's WKContentView is a UITextInput
              // too, but WebKit handles its own keys (and wasn't tested with this).
              field is UITextView || (field is UITextField && !vertical),   // ↑/↓ in one line just jump to an end
              text.markedTextRange == nil,                          // IME composition: leave it alone
              let range = text.selectedTextRange else { return false }
        begin(keyCode, modifiers: modifiers, in: field)
        before = (range.start, range.end)
        let forward = keyCode == .keyboardRightArrow || keyCode == .keyboardDownArrow
        goalX = vertical ? text.caretRect(for: forward ? range.end : range.start).midX : nil
        if scheduleTimer { scheduleRepeats() }
        return true
    }

    private func begin(_ keyCode: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags, in field: UIResponder) {
        heldKey = keyCode
        extend = modifiers.contains(.shift) && !Self.isDelete(keyCode)
        byWord = modifiers.contains(.alternate)
        input = field
        webView = nil
        before = nil
        anchor = nil
        head = nil
        lastSet = nil
        lastLength = nil
        lastHeartbeat = Date()
    }

    static func isDelete(_ k: UIKeyboardHIDUsage) -> Bool { k == .keyboardDeleteOrBackspace || k == .keyboardDeleteForward }

    /// The WKWebView a first responder belongs to (WebKit's WKContentView sits inside it).
    static func enclosingWebView(_ r: UIResponder) -> WKWebView? {
        var v = r as? UIView
        while let view = v { if let w = view as? WKWebView { return w }; v = view.superview }
        return nil
    }

    private func scheduleRepeats() {
        let (delay, interval) = Self.repeatTiming()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                let repeater = ArrowKeyRepeater.shared
                guard repeater.heldKey != nil else { return }
                repeater.step()
                guard repeater.heldKey != nil else { return }
                repeater.timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
                    MainActor.assumeIsolated { ArrowKeyRepeater.shared.step() }
                }
            }
        }
    }

    #if DEBUG
    /// Tests only: clear the session switch-offs between cases.
    func resetForTests() { stop(); disabledForSession = false; deleteDisabledForSession = false }
    #endif

    func stop() {
        timer?.invalidate()
        timer = nil
        heldKey = nil
        input = nil
        webView = nil
        lastLength = nil
        before = nil
        anchor = nil
        head = nil
        goalX = nil
        lastSet = nil
    }

    /// One repeat: move the caret (or the moving end of a ⇧ selection) one step, or
    /// delete one character.
    func step() {
        if let webView { return webStep(webView) }
        guard let responder = input, responder.isFirstResponder,
              let text = responder as? UITextInput, let key = heldKey,
              text.markedTextRange == nil,
              Date().timeIntervalSince(lastHeartbeat) < Self.heartbeatTimeout,
              let range = text.selectedTextRange else { stop(); return }

        // Something else moved the cursor since our last step: the system repeats
        // natively now. Stop for good rather than move twice per repeat.
        let length = text.offset(from: text.beginningOfDocument, to: text.endOfDocument)
        if let lastSet, !(Self.same(range.start, lastSet.start, in: text) && Self.same(range.end, lastSet.end, in: text))
            || lastLength.map({ $0 != length }) == true {
            let isDel = Self.isDelete(key)
            log.notice("\(isDel ? "text" : "cursor", privacy: .public) changed by something else during a repeat; disabling \(isDel ? "Delete" : "arrow", privacy: .public) repeats for this session")
            if isDel { deleteDisabledForSession = true } else { disabledForSession = true }
            stop()
            return
        }

        if Self.isDelete(key) {
            deleteStep(key, range: range, in: text)
            return
        }

        let forward = key == .keyboardRightArrow || key == .keyboardDownArrow
        if head == nil {   // first step: the system has made its own first move by now
            if extend, let before {
                let startMoved = !Self.same(range.start, before.start, in: text)
                let endMoved = !Self.same(range.end, before.end, in: text)
                // The end the system's first move left alone is the anchor; if it
                // can't be told (nothing moved, or both did), go by direction.
                let movingIsStart = startMoved != endMoved ? startMoved : !forward
                anchor = movingIsStart ? range.end : range.start
                head = movingIsStart ? range.start : range.end
            } else {
                head = forward ? range.end : range.start
            }
        }
        guard let from = head, let to = position(after: from, key: key, in: text),
              !Self.same(to, from, in: text) else { return }   // at an edge: wait for key-up
        head = to
        let newRange: UITextRange?
        if extend, let anchor {
            newRange = text.compare(to, to: anchor) == .orderedAscending
                ? text.textRange(from: to, to: anchor) : text.textRange(from: anchor, to: to)
        } else {
            newRange = text.textRange(from: to, to: to)
        }
        guard let newRange else { return }
        text.selectedTextRange = newRange
        lastSet = (newRange.start, newRange.end)
        lastLength = text.offset(from: text.beginningOfDocument, to: text.endOfDocument)
    }

    /// ⌫ deletes the selection or the character before the caret; ⌦ the selection or
    /// the character after it.
    private func deleteStep(_ key: UIKeyboardHIDUsage, range: UITextRange, in text: UITextInput) {
        if key == .keyboardDeleteOrBackspace {
            text.deleteBackward()
        } else {
            let target = range.isEmpty
                ? text.position(from: range.end, offset: 1).flatMap { text.textRange(from: range.start, to: $0) }
                : range
            if let target, !target.isEmpty { text.replace(target, withText: "") }
        }
        if let r = text.selectedTextRange { lastSet = (r.start, r.end) }
        lastLength = text.offset(from: text.beginningOfDocument, to: text.endOfDocument)
    }

    /// One repeat in the web composer, done by the page (editor.html dcampRepeatKey).
    private func webStep(_ webView: WKWebView) {
        guard let key = heldKey, input?.isFirstResponder == true,
              Date().timeIntervalSince(lastHeartbeat) < Self.heartbeatTimeout,
              let name = Self.webKeyName(key) else { stop(); return }
        webView.evaluateJavaScript("window.dcampRepeatKey && dcampRepeatKey('\(name)', \(extend), \(byWord))",
                                   completionHandler: nil)
    }

    static func webKeyName(_ key: UIKeyboardHIDUsage) -> String? {
        switch key {
        case .keyboardLeftArrow: "left"
        case .keyboardRightArrow: "right"
        case .keyboardUpArrow: "up"
        case .keyboardDownArrow: "down"
        case .keyboardDeleteOrBackspace: "backspace"
        case .keyboardDeleteForward: "delete"
        default: nil
        }
    }

    /// Where one more press of `key` would put the moving end.
    func position(after p: UITextPosition, key: UIKeyboardHIDUsage, in text: UITextInput) -> UITextPosition? {
        switch key {
        case .keyboardLeftArrow, .keyboardRightArrow:
            let dir: UITextLayoutDirection = key == .keyboardLeftArrow ? .left : .right
            if byWord { return Self.wordStep(from: p, forward: dir == .right, in: text) }
            return text.position(from: p, in: dir, offset: 1)
        default:
            let down = key == .keyboardDownArrow
            if byWord {   // ⌥↑/↓: to the next paragraph boundary, past the one we're on
                let dir: UITextDirection = .storage(down ? .forward : .backward)
                if let b = text.tokenizer.position(from: p, toBoundary: .paragraph, inDirection: dir),
                   !Self.same(b, p, in: text) { return b }
                guard let nudged = text.position(from: p, offset: down ? 1 : -1) else { return nil }
                return text.tokenizer.position(from: nudged, toBoundary: .paragraph, inDirection: dir)
            }
            // One line up/down at the column the repeat started in.
            let caret = text.caretRect(for: p)
            guard !caret.isNull, !caret.isInfinite, caret.height > 0 else {
                return text.position(from: p, in: down ? .down : .up, offset: 1)
            }
            let y = down ? caret.maxY + caret.height / 2 : caret.minY - caret.height / 2
            return text.closestPosition(to: CGPoint(x: goalX ?? caret.midX, y: y))
        }
    }

    /// ⌥←/→ as on the Mac: skip spaces and punctuation, then go to the start (←) or
    /// end (→) of the word. The tokenizer's word boundary alone stops at the nearest
    /// edge, so ⌥← from the start of a word stopped at the end of the one before.
    /// (Storage order: left-to-right text.)
    private static func wordStep(from p: UITextPosition, forward: Bool, in text: UITextInput) -> UITextPosition? {
        let dir: UITextDirection = .storage(forward ? .forward : .backward)
        let edge = forward ? text.endOfDocument : text.beginningOfDocument
        var q = p
        while !same(q, edge, in: text), !text.tokenizer.isPosition(q, withinTextUnit: .word, inDirection: dir),
              let next = text.position(from: q, offset: forward ? 1 : -1) {
            q = next
        }
        return text.tokenizer.position(from: q, toBoundary: .word, inDirection: dir) ?? q
    }

    private static func same(_ a: UITextPosition, _ b: UITextPosition, in text: UITextInput) -> Bool {
        text.compare(a, to: b) == .orderedSame
    }

    /// The user's Key Repeat delay and rate (System Settings › Keyboard), from AppKit's
    /// NSEvent, which Catalyst can't import but can reach at runtime. Checked before
    /// reading: KVC on a missing key raises an exception Swift can't catch.
    static func repeatTiming() -> (delay: TimeInterval, interval: TimeInterval) {
        func read(_ key: String) -> Double? {
            guard let ns = NSClassFromString("NSEvent") as? NSObject.Type,
                  ns.responds(to: NSSelectorFromString(key)) else { return nil }
            return ((ns as AnyObject).value(forKey: key) as? NSNumber)?.doubleValue
        }
        let delay = read("keyRepeatDelay") ?? 0, interval = read("keyRepeatInterval") ?? 0
        if delay > 0, interval > 0 { return (delay, interval) }
        // Guesses close to the macOS defaults (measured: 0.417 s and 0.083 s).
        log.notice("couldn't read the Key Repeat settings from NSEvent; using defaults")
        return (delay > 0 ? delay : 0.5, interval > 0 ? interval : 0.083)
    }
}

extension UIResponder {
    private static weak var dcFound: UIResponder?
    /// The current first responder, if any (a nil-targeted action goes to it first;
    /// with none, it may reach the window or the app, which callers must allow for).
    static var dcFirstResponder: UIResponder? {
        dcFound = nil
        UIApplication.shared.sendAction(#selector(dcCaptureFirstResponder), to: nil, from: nil, for: nil)
        return dcFound
    }
    @objc private func dcCaptureFirstResponder() { UIResponder.dcFound = self }
}
#endif
