import UIKit

#if targetEnvironment(macCatalyst)
// Mac Catalyst (seen on macOS 27): holding an arrow key in a text field moves the
// cursor once and stops. The system keeps reporting the held key (a "stationary"
// press every ~85 ms), but UITextField / UITextView ignore it, so nothing repeats.
// That happens in a bare SwiftUI TextField too, in both the iPad and Mac idioms;
// AppKit apps repeat normally.
//
// Every key press passes through UIApplication.sendEvent. SwiftUI won't take a
// custom UIApplication subclass (it ignores NSPrincipalClass and always runs
// SwiftUIApplication), and window gesture recognizers never see key presses, so
// at launch we interpose on sendEvent of the app's actual class. Every event still
// goes to the original; we only watch arrow presses and, while one is held in a
// text field, move the cursor ourselves at the user's Key Repeat delay and rate.

extension UIApplication {
    /// Call once at launch.
    @MainActor static func installArrowKeyRepeat() {
        let cls: AnyClass = type(of: UIApplication.shared)
        let original = #selector(UIApplication.sendEvent(_:))
        let replacement = #selector(UIApplication.dcArrowRepeat_sendEvent(_:))
        guard let o = class_getInstanceMethod(cls, original),
              let r = class_getInstanceMethod(UIApplication.self, replacement) else { return }
        // Add to the concrete class if it doesn't override sendEvent itself, so the
        // swap never touches UIApplication's own implementation for other classes.
        if class_addMethod(cls, original, method_getImplementation(r), method_getTypeEncoding(r)) {
            class_replaceMethod(cls, replacement, method_getImplementation(o), method_getTypeEncoding(o))
        } else {
            method_exchangeImplementations(o, r)
        }
    }

    @objc fileprivate func dcArrowRepeat_sendEvent(_ event: UIEvent) {
        if let presses = event as? UIPressesEvent {
            MainActor.assumeIsolated { ArrowKeyRepeater.shared.observe(presses.allPresses) }
        }
        dcArrowRepeat_sendEvent(event)   // the original sendEvent (implementations are swapped)
    }
}

@MainActor
final class ArrowKeyRepeater {
    static let shared = ArrowKeyRepeater()

    private static let arrows: Set<UIKeyboardHIDUsage> = [
        .keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow, .keyboardDownArrow,
    ]

    private var timer: Timer?
    private var heldKey: UIKeyboardHIDUsage?
    private var extend = false        // ⇧: grow the selection
    private var byWord = false        // ⌥: a word at a time
    private var anchor: UITextPosition?
    private weak var input: UIResponder?

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ArrowKeyRepeater.shared.stop() }
        }
    }

    func observe(_ presses: Set<UIPress>) {
        for press in presses {
            guard let key = press.key else { continue }
            switch press.phase {
            case .began:
                stop()   // any new key (or modifier) ends a repeat, as on the Mac
                start(key)
            case .ended, .cancelled:
                if key.keyCode == heldKey { stop() }
            default:
                break    // .stationary while held: the timer does the repeating
            }
        }
    }

    private func start(_ key: UIKey) {
        guard Self.arrows.contains(key.keyCode),
              key.modifierFlags.isDisjoint(with: [.command, .control]),   // ⌘/⌃ jumps don't repeat
              let field = UIResponder.dcFirstResponder,
              field is UITextField || field is UITextView,   // not the web composer
              field is UITextInput else { return }
        heldKey = key.keyCode
        extend = key.modifierFlags.contains(.shift)
        byWord = key.modifierFlags.contains(.alternate)
        input = field
        anchor = nil
        let (delay, interval) = Self.repeatTiming()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                let repeater = ArrowKeyRepeater.shared
                guard repeater.heldKey != nil else { return }
                repeater.step()
                repeater.timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
                    MainActor.assumeIsolated { ArrowKeyRepeater.shared.step() }
                }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        heldKey = nil
        anchor = nil
        input = nil
    }

    /// One repeat: move the caret (or the moving end of a ⇧ selection) one step.
    private func step() {
        guard let responder = input, responder.isFirstResponder,
              let text = responder as? UITextInput, let key = heldKey,
              let range = text.selectedTextRange else { stop(); return }
        let forward = key == .keyboardRightArrow || key == .keyboardDownArrow
        if extend, anchor == nil { anchor = forward ? range.start : range.end }   // the end that stays put
        let from = forward ? range.end : range.start
        guard let to = Self.position(after: from, key: key, byWord: byWord, in: text) else { return }
        if extend, let anchor {
            let before = text.compare(to, to: anchor) == .orderedAscending
            text.selectedTextRange = before ? text.textRange(from: to, to: anchor) : text.textRange(from: anchor, to: to)
        } else {
            text.selectedTextRange = text.textRange(from: to, to: to)
        }
    }

    private static func position(after p: UITextPosition, key: UIKeyboardHIDUsage, byWord: Bool,
                                 in text: UITextInput) -> UITextPosition? {
        switch key {
        case .keyboardLeftArrow, .keyboardRightArrow:
            let dir: UITextLayoutDirection = key == .keyboardLeftArrow ? .left : .right
            if byWord { return text.tokenizer.position(from: p, toBoundary: .word, inDirection: .layout(dir)) }
            return text.position(from: p, in: dir, offset: 1)
        case .keyboardUpArrow:
            return text.position(from: p, in: .up, offset: 1)
        default:
            return text.position(from: p, in: .down, offset: 1)
        }
    }

    /// The user's Key Repeat delay and rate (System Settings › Keyboard), from AppKit's
    /// NSEvent, which Catalyst can't import but can reach at runtime.
    static func repeatTiming() -> (delay: TimeInterval, interval: TimeInterval) {
        let ns = NSClassFromString("NSEvent") as AnyObject?
        let delay = (ns?.value(forKey: "keyRepeatDelay") as? NSNumber)?.doubleValue ?? 0
        let interval = (ns?.value(forKey: "keyRepeatInterval") as? NSNumber)?.doubleValue ?? 0
        return (delay > 0 ? delay : 0.5, interval > 0 ? interval : 0.083)
    }
}

extension UIResponder {
    private static weak var dcFound: UIResponder?
    /// The current first responder (a nil-targeted action goes to it first).
    static var dcFirstResponder: UIResponder? {
        dcFound = nil
        UIApplication.shared.sendAction(#selector(dcCaptureFirstResponder), to: nil, from: nil, for: nil)
        return dcFound
    }
    @objc private func dcCaptureFirstResponder() { UIResponder.dcFound = self }
}
#endif
