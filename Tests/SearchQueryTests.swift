import XCTest
@testable import dcamp

/// Smart punctuation turns a typed `"` into “ ”; the server's phrase operator needs `"`.
final class SearchQueryTests: XCTestCase {
    func testCurlyQuotesBecomeStraight() {
        XCTAssertEqual(SearchView.serverQuery("“RS Extract support”"), "\"RS Extract support\"")
        XCTAssertEqual(SearchView.serverQuery("„burr“ grinder"), "\"burr\" grinder")
        XCTAssertEqual(SearchView.serverQuery("+niche -zero word*"), "+niche -zero word*")
    }
}
