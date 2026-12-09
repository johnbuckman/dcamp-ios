import XCTest
import SwiftUI
@testable import dcamp

/// Highlighted text keeps a dark ink, so it stays readable on the pale highlight in dark mode.
final class HighlightInkTests: XCTestCase {
    private func run(_ html: String, _ word: String) -> AttributedString.Runs.Run? {
        let a = Inline.parse(html)
        return a.runs.first { String(a[$0.range].characters).contains(word) }
    }

    func testHighlightWithoutTextColourGetsDarkInk() {
        let r = run(#"<span style="background-color: #fef08a;">lit</span> plain"#, "lit")
        XCTAssertNotNil(r?.backgroundColor)
        XCTAssertEqual(r?.foregroundColor, Inline.highlightInk)
        XCTAssertNil(run(#"<span style="background-color: #fef08a;">lit</span> plain"#, "plain")?.foregroundColor,
                     "text after the highlight keeps the theme colour")
    }

    func testExplicitTextColourWinsOverTheInk() {
        let r = run(#"<span style="color: #e11d48; background-color: #bae6fd;">red</span>"#, "red")
        XCTAssertNotNil(r?.foregroundColor)
        XCTAssertNotEqual(r?.foregroundColor, Inline.highlightInk)
    }

    func testNestedColourInsideAHighlightWins() {
        let r = run(#"<span style="background-color: #bbf7d0;"><span style="color: #2563eb;">blue</span></span>"#, "blue")
        XCTAssertNotNil(r?.foregroundColor)
        XCTAssertNotEqual(r?.foregroundColor, Inline.highlightInk)
    }

    func testPlainMarkKeepsTheThemeColour() {
        // A bare <mark> gets a translucent yellow that's dark in dark mode: no forced ink.
        let r = run("<mark>found</mark>", "found")
        XCTAssertNotNil(r?.backgroundColor)
        XCTAssertNil(r?.foregroundColor)
    }
}
