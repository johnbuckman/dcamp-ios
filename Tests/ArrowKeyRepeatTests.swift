#if targetEnvironment(macCatalyst)
import UIKit
import XCTest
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
