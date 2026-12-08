#if targetEnvironment(macCatalyst)
import UIKit
import XCTest
import WebKit
@testable import dcamp

/// The held-arrow repeat on the Mac (ArrowKeyRepeat.swift). A held key can't be
/// simulated, so each test plays the system's part: it starts a repeat with the
/// selection from before the press, makes the system's own first move, then calls
/// `step()` for each repeat the timer would have made.
@MainActor
final class ArrowKeyRepeatTests: XCTestCase {
    private var window: UIWindow!
    private let repeater = ArrowKeyRepeater.shared

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.makeKey()
        repeater.resetForTests()
    }

    override func tearDown() async throws {
        repeater.resetForTests()
        window.isHidden = true
        window = nil
    }

    private func field(_ text: String) -> UITextField {
        let f = UITextField(frame: CGRect(x: 10, y: 10, width: 380, height: 30))
        f.text = text
        window.rootViewController!.view.addSubview(f)
        XCTAssertTrue(f.becomeFirstResponder())
        return f
    }

    private func textView(_ text: String) -> UITextView {
        let v = UITextView(frame: CGRect(x: 10, y: 10, width: 380, height: 300))
        v.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        v.text = text
        window.rootViewController!.view.addSubview(v)
        v.layoutIfNeeded()
        XCTAssertTrue(v.becomeFirstResponder())
        return v
    }

    private func select(_ t: UITextInput, _ from: Int, _ to: Int) {
        let s = t.position(from: t.beginningOfDocument, offset: from)!
        let e = t.position(from: t.beginningOfDocument, offset: to)!
        t.selectedTextRange = t.textRange(from: s, to: e)
    }

    private func selection(_ t: UITextInput) -> (Int, Int) {
        let r = t.selectedTextRange!
        return (t.offset(from: t.beginningOfDocument, to: r.start), t.offset(from: t.beginningOfDocument, to: r.end))
    }

    private func press(_ t: UIResponder, _ key: UIKeyboardHIDUsage, _ mods: UIKeyModifierFlags = []) -> Bool {
        repeater.startRepeat(in: t, keyCode: key, modifiers: mods, scheduleTimer: false)
    }

    func testLeftAndRightMoveOneCharacterPerRepeat() {
        let f = field("abcdefghij")
        select(f, 5, 5)
        XCTAssertTrue(press(f, .keyboardLeftArrow))
        select(f, 4, 4)                       // the system's own first move
        repeater.step(); repeater.step()
        XCTAssertEqual(selection(f).0, 2)
        XCTAssertEqual(selection(f).1, 2)

        repeater.resetForTests()
        XCTAssertTrue(press(f, .keyboardRightArrow))
        select(f, 3, 3)
        repeater.step()
        XCTAssertEqual(selection(f).0, 4)
    }

    func testOptionMovesByWord() {
        let f = field("one two three four")
        select(f, 18, 18)
        XCTAssertTrue(press(f, .keyboardLeftArrow, .alternate))
        select(f, 14, 14)                     // system: to the start of "four"
        repeater.step()
        XCTAssertEqual(selection(f).0, 8)     // start of "three"
        repeater.step()
        XCTAssertEqual(selection(f).0, 4)     // start of "two"

        repeater.resetForTests()
        select(f, 0, 0)
        XCTAssertTrue(press(f, .keyboardRightArrow, .alternate))
        select(f, 3, 3)                       // system: end of "one"
        repeater.step()
        XCTAssertEqual(selection(f).0, 7)     // end of "two"
    }

    func testShiftGrowsFromTheCaret() {
        let f = field("abcdefghij")
        select(f, 5, 5)
        XCTAssertTrue(press(f, .keyboardLeftArrow, .shift))
        select(f, 4, 5)
        repeater.step(); repeater.step()
        XCTAssertEqual(selection(f).0, 2)
        XCTAssertEqual(selection(f).1, 5)
    }

    func testShiftShrinksASelectionFromItsMovingEnd() {
        // Selected 5..10 with ⇧→, then ⇧← held: the right end moves back, 5 stays.
        let f = field("abcdefghijkl")
        select(f, 5, 10)
        XCTAssertTrue(press(f, .keyboardLeftArrow, .shift))
        select(f, 5, 9)
        repeater.step(); repeater.step()
        XCTAssertEqual(selection(f).0, 5)
        XCTAssertEqual(selection(f).1, 7)
    }

    func testShiftCrossesTheAnchor() {
        let f = field("abcdefghij")
        select(f, 5, 6)
        XCTAssertTrue(press(f, .keyboardLeftArrow, .shift))
        select(f, 5, 5)                       // the moving end reached the anchor
        repeater.step(); repeater.step()
        XCTAssertEqual(selection(f).0, 3)
        XCTAssertEqual(selection(f).1, 5)
    }

    func testDownKeepsTheStartingColumnThroughAShortLine() {
        let v = textView("abcdefgh\nab\nabcdefgh")
        select(v, 6, 6)                       // column 6 on line 1
        XCTAssertTrue(press(v, .keyboardDownArrow))
        select(v, 11, 11)                     // system: end of the short line "ab"
        repeater.step()
        XCTAssertEqual(selection(v).0, 18)    // column 6 on line 3, not column 2
    }

    func testOptionDownMovesByParagraph() {
        let v = textView("one\ntwo\nthree")
        select(v, 0, 0)
        XCTAssertTrue(press(v, .keyboardDownArrow, .alternate))
        select(v, 3, 3)                       // system: end of the first paragraph
        repeater.step()
        XCTAssertEqual(selection(v).0, 7)     // end of "two"
    }

    func testDoesNotStartForCommandControlVerticalInAFieldOrNonTextResponders() {
        let f = field("abcdef")
        select(f, 3, 3)
        XCTAssertFalse(press(f, .keyboardLeftArrow, .command))
        XCTAssertFalse(press(f, .keyboardLeftArrow, .control))
        XCTAssertFalse(press(f, .keyboardUpArrow))          // one line: ↑ jumps to the start
        XCTAssertFalse(press(f, .keyboardA))
        XCTAssertFalse(press(UIView(), .keyboardLeftArrow))  // e.g. the web composer
        XCTAssertNil(repeater.heldKey)
    }

    func testLeavesIMECompositionAlone() {
        let f = field("abc")
        select(f, 3, 3)
        f.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotNil(f.markedTextRange)
        XCTAssertFalse(press(f, .keyboardLeftArrow))
    }

    func testStopsWhenTheFieldLosesFocus() {
        let f = field("abcdef")
        select(f, 4, 4)
        XCTAssertTrue(press(f, .keyboardLeftArrow))
        f.resignFirstResponder()
        repeater.step()
        XCTAssertNil(repeater.heldKey)
        XCTAssertEqual(selection(f).0, 4)
    }

    func testStopsWhenTheHeldKeyReportsGoQuiet() {
        // A lost key-up: no .stationary heartbeat, so it must not run on forever.
        let f = field("abcdef")
        select(f, 4, 4)
        XCTAssertTrue(press(f, .keyboardLeftArrow))
        let quiet = expectation(description: "heartbeat timeout")
        DispatchQueue.main.asyncAfter(deadline: .now() + ArrowKeyRepeater.heartbeatTimeout + 0.1) { quiet.fulfill() }
        wait(for: [quiet], timeout: 2)
        repeater.step()
        XCTAssertNil(repeater.heldKey)
        XCTAssertEqual(selection(f).0, 4)
    }

    func testTurnsItselfOffWhenSomethingElseMovesTheCursor() {
        let f = field("abcdefghij")
        select(f, 8, 8)
        XCTAssertTrue(press(f, .keyboardLeftArrow))
        select(f, 7, 7)
        repeater.step()                       // ours: 6
        select(f, 5, 5)                       // the system repeating natively
        repeater.step()
        XCTAssertTrue(repeater.disabledForSession)
        XCTAssertNil(repeater.heldKey)
        XCTAssertEqual(selection(f).0, 5)     // no double move
        XCTAssertFalse(press(f, .keyboardLeftArrow))
    }

    // MARK: Delete (⌫ / ⌦)

    func testBackspaceDeletesOneCharacterPerRepeat() {
        let f = field("abcdefghij")
        select(f, 5, 5)
        XCTAssertTrue(press(f, .keyboardDeleteOrBackspace))
        f.deleteBackward()                    // the system's own first delete
        repeater.step(); repeater.step()
        XCTAssertEqual(f.text, "abfghij")
        XCTAssertEqual(selection(f).0, 2)
    }

    func testForwardDeleteDeletesAfterTheCaret() {
        let v = textView("abcdef")
        select(v, 2, 2)
        XCTAssertTrue(press(v, .keyboardDeleteForward))
        v.text = "abdef"; select(v, 2, 2)     // the system's own first delete
        repeater.step()
        XCTAssertEqual(v.text, "abef")
        XCTAssertEqual(selection(v).0, 2)
        select(v, 4, 4)                       // at the end: nothing more to delete
        repeater.resetForTests()
        XCTAssertTrue(press(v, .keyboardDeleteForward))
        repeater.step()
        XCTAssertEqual(v.text, "abef")
    }

    func testWordAndLineDeletesDoNotRepeat() {
        let f = field("one two")
        XCTAssertFalse(press(f, .keyboardDeleteOrBackspace, .alternate))
        XCTAssertFalse(press(f, .keyboardDeleteOrBackspace, .command))
        XCTAssertFalse(press(f, .keyboardDeleteForward, .alternate))
    }

    func testDeleteTurnsItselfOffWhenSomethingElseDeletes() {
        let f = field("abcdefghij")
        select(f, 8, 8)
        XCTAssertTrue(press(f, .keyboardDeleteOrBackspace))
        f.deleteBackward()
        repeater.step()                       // ours: "abcdefij"... caret 6
        XCTAssertEqual(f.text, "abcdefij")
        f.deleteBackward()                    // the system repeating too
        repeater.step()
        XCTAssertEqual(f.text, "abcdeij")     // we didn't delete a second one
        XCTAssertTrue(repeater.deleteDisabledForSession)
        // Arrows keep repeating: only Delete is switched off.
        XCTAssertFalse(repeater.disabledForSession)
        XCTAssertFalse(press(f, .keyboardDeleteOrBackspace))
        XCTAssertTrue(press(f, .keyboardLeftArrow))
    }

    // MARK: The web composer (Trix in a WKWebView)

    /// The bundled editor page, loaded and ready, with `text` in it.
    private func composer(_ text: String) async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 10, y: 10, width: 380, height: 300))
        window.rootViewController!.view.addSubview(web)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "editor")
                                ?? Bundle.main.url(forResource: "editor", withExtension: "html"))
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!(document.querySelector('trix-editor') && document.querySelector('trix-editor').editor && window.dcampRepeatKey)")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        _ = try await web.evaluateJavaScript("var e = document.querySelector('trix-editor'); e.focus(); e.editor.loadHTML('\(text)'); true")
        return web
    }
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func trixText(_ web: WKWebView) async throws -> String {
        let s = try await js(web, "document.querySelector('trix-editor').editor.getDocument().toString()") as? String ?? ""
        return s.hasSuffix("\n") ? String(s.dropLast()) : s
    }
    private func trixCaret(_ web: WKWebView) async throws -> Int {
        (try await js(web, "document.querySelector('trix-editor').editor.getSelectedRange()[0]") as? NSNumber)?.intValue ?? -1
    }
    private func setCaret(_ web: WKWebView, _ i: Int) async throws {
        _ = try await js(web, "document.querySelector('trix-editor').editor.setSelectedRange([\(i), \(i)]); true")
    }

    func testComposerRepeatsDeleteAndArrowsInThePage() async throws {
        let web = try await composer("abcdefghij")
        try await setCaret(web, 6)
        _ = try await js(web, "dcampRepeatKey('backspace', false, false)")
        _ = try await js(web, "dcampRepeatKey('backspace', false, false)")
        var text = try await trixText(web)
        XCTAssertEqual(text, "abcdghij")
        _ = try await js(web, "dcampRepeatKey('delete', false, false)")
        text = try await trixText(web)
        XCTAssertEqual(text, "abcdhij")
        _ = try await js(web, "dcampRepeatKey('left', false, false)")
        try await Task.sleep(for: .milliseconds(200))       // Trix follows selectionchange
        let caret = try await trixCaret(web)
        XCTAssertEqual(caret, 3)
        // Without the Mac flag (an iPad keyboard: nothing in Swift repeats) WebKit's
        // own repeat must act.
        let iPad = try await js(web, "var ev = new KeyboardEvent('keydown', {key: 'Backspace', repeat: true, bubbles: true, cancelable: true}); document.querySelector('trix-editor').dispatchEvent(ev); ev.defaultPrevented") as? Bool
        XCTAssertEqual(iPad, false)
        // On the Mac (ComposerWebView sets the flag) a repeat keydown from WebKit itself
        // is cancelled: ours are the only repeats.
        _ = try await js(web, "window.dcampSwiftRepeats = true; true")
        let ignored = try await js(web, "var ev = new KeyboardEvent('keydown', {key: 'Backspace', repeat: true, bubbles: true, cancelable: true}); document.querySelector('trix-editor').dispatchEvent(ev); ev.defaultPrevented") as? Bool
        XCTAssertEqual(ignored, true)
        let first = try await js(web, "var ev = new KeyboardEvent('keydown', {key: 'Backspace', bubbles: true, cancelable: true}); document.querySelector('trix-editor').dispatchEvent(ev); ev.defaultPrevented") as? Bool
        XCTAssertEqual(first, false)          // the first press is WebKit's as usual
    }

    func testAComposerResponderRepeatsThroughThePage() async throws {
        let web = try await composer("abcdefghij")
        try await setCaret(web, 5)
        // The key goes to WebKit's content view, inside the WKWebView.
        let content = try XCTUnwrap(web.scrollView.subviews.first { String(describing: type(of: $0)).contains("Content") })
        XCTAssertTrue(ArrowKeyRepeater.enclosingWebView(content) === web)
        XCTAssertTrue(press(content, .keyboardDeleteOrBackspace))
        XCTAssertFalse(press(content, .keyboardDeleteOrBackspace, .alternate))
        // Native fields switching Delete off doesn't touch the composer.
        let f = field("abc"); select(f, 3, 3)
        XCTAssertTrue(press(f, .keyboardDeleteOrBackspace))
    }

    func testRepeatTimingIsPositive() {
        let t = ArrowKeyRepeater.repeatTiming()
        XCTAssertGreaterThan(t.delay, 0)
        XCTAssertGreaterThan(t.interval, 0)
    }

    func testHookIsInstalledAndASecondInstallKeepsIt() throws {
        func sendEvent() throws -> IMP {
            let m = try XCTUnwrap(class_getInstanceMethod(type(of: UIApplication.shared), #selector(UIApplication.sendEvent(_:))))
            return method_getImplementation(m)
        }
        let hook = try XCTUnwrap(UIApplication.arrowRepeatHook, "AppDelegate didn't install it at launch")
        XCTAssertEqual(try sendEvent(), hook)
        UIApplication.installArrowKeyRepeat()   // must not swap it back out
        XCTAssertEqual(try sendEvent(), hook)
    }
}
#endif
