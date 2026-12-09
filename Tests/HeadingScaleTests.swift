import SwiftUI
import UIKit
import XCTest
@testable import dcamp

/// Headings scale on Apple's heading curves, not the body curve: at the accessibility sizes a
/// 22pt heading scaled like body text (about 3x) broke mid-word ("Reaction/s"; with the title
/// and its actions sharing one row, also "Dire/ct").
final class HeadingScaleTests: XCTestCase {
    func testHeadingSizesUseHeadingCurves() {
        XCTAssertEqual(dcTextStyle(forSize: 32), .largeTitle)
        XCTAssertEqual(dcTextStyle(forSize: 28), .largeTitle)
        XCTAssertEqual(dcTextStyle(forSize: 22), .title)
        XCTAssertEqual(dcTextStyle(forSize: 19), .title3)
        XCTAssertEqual(dcTextStyle(forSize: 17), .body)
        XCTAssertEqual(dcTextStyle(forSize: 14), .body)
        // Boundaries: the 18pt wordmark stays on body; 20/21 and 27/28 switch curves.
        XCTAssertEqual(dcTextStyle(forSize: 18), .body)
        XCTAssertEqual(dcTextStyle(forSize: 20), .title3)
        XCTAssertEqual(dcTextStyle(forSize: 21), .title)
        XCTAssertEqual(dcTextStyle(forSize: 27), .title)
    }

    /// The point of it: at the largest size a 22pt heading grows far less than body text.
    func testHeadingCurveGrowsLessThanBodyAtLargestSize() {
        let biggest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let title = UIFontMetrics(forTextStyle: .title1).scaledValue(for: 22, compatibleWith: biggest)
        let body = UIFontMetrics(forTextStyle: .body).scaledValue(for: 22, compatibleWith: biggest)
        XCTAssertLessThan(title, body * 0.8, "title \(title) vs body \(body)")
    }
}
