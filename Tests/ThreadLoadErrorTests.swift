import XCTest
@testable import dcamp

/// Which failed first loads a topic retries by itself (ThreadDetailView.isTransient).
final class ThreadLoadErrorTests: XCTestCase {
    private func err(_ code: String?) -> Error { DcampAPI.APIError(message: "x", code: code) }

    func testPassingFailuresAreRetried() {
        for code in ["network", "http", "http500", "http503", nil] {
            XCTAssertTrue(ThreadDetailView.isTransient(err(code)), "\(code ?? "nil")")
        }
        XCTAssertTrue(ThreadDetailView.isTransient(URLError(.timedOut)))
    }

    func testLastingFailuresWaitForTryAgain() {
        for code in ["api", "decode", "http404", "http403"] {
            XCTAssertFalse(ThreadDetailView.isTransient(err(code)), code)
        }
    }
}
