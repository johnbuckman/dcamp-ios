import XCTest
@testable import dcamp

/// "Since your last visit" is whole days, 1…30, like dcamp.js defaultSummaryDays.
final class SummaryWindowTests: XCTestCase {
    func testDaysSinceAVisit() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func ago(_ hours: Double) -> Int { Int(now.timeIntervalSince1970 - hours * 3600) }
        XCTAssertEqual(SummaryLoader.daysSince(ago(1), now: now), 1)      // a few hours: 1 day
        XCTAssertEqual(SummaryLoader.daysSince(ago(24), now: now), 1)
        XCTAssertEqual(SummaryLoader.daysSince(ago(30), now: now), 2)     // a day and a bit: 2
        XCTAssertEqual(SummaryLoader.daysSince(ago(24 * 90), now: now), 30)   // capped at 30
    }
}
