import XCTest
@testable import dcamp

/// Merging a poll's newest window into paged-in DM history, and DM message routes.
@MainActor
final class DMHistoryTests: XCTestCase {
    private func msgs(_ ids: [Int]) -> [DMMessage] { ids.map { DMMessage(id: $0) } }

    func testWindowKeepsTheHistoryPagedInAboveIt() {
        let loaded = msgs(Array(1...60))                  // 20 paged-in + the old window 21...60
        let r = DMThreadStore.merge(loaded: loaded, window: msgs(Array(23...62)))
        XCTAssertEqual(r.messages.map(\.id), Array(1...62))
        XCTAssertFalse(r.dropped)
    }

    func testServerOrderIsKeptEvenWhenIdsRunBackwards() {
        // Imported history can have ids running backwards in time (gotcha 13).
        let r = DMThreadStore.merge(loaded: msgs([900, 800, 50, 60]), window: msgs([50, 60, 61]))
        XCTAssertEqual(r.messages.map(\.id), [900, 800, 50, 60, 61])
    }

    func testNoOverlapTakesTheWindowRatherThanLeaveAGap() {
        let r = DMThreadStore.merge(loaded: msgs(Array(1...40)), window: msgs(Array(100...139)))
        XCTAssertEqual(r.messages.map(\.id), Array(100...139))
        XCTAssertTrue(r.dropped)
        XCTAssertFalse(DMThreadStore.merge(loaded: [], window: msgs([1, 2])).dropped)
    }

    func testDMRoutes() {
        XCTAssertEqual(DcampRoute.dmDest(from: "#/pings/12?m=345"), .dmAt(12, 345))
        XCTAssertEqual(DcampRoute.dmDest(from: "#/pings/12"), .dm(12))
        XCTAssertNil(DcampRoute.dmMessageID(from: "#/chat?m=5"))      // a chat line, not a DM
        XCTAssertNil(DcampRoute.dmDest(from: "#/message/7"))
        // The web's clean DM path carries the viewer's id first: the convo is the second number.
        XCTAssertEqual(DcampRoute.dmID(from: "/dcamp/dm/5/12"), 12)
        XCTAssertEqual(DcampRoute.dmDest(from: "/dcamp/dm/5/12?m=345"), .dmAt(12, 345))
        XCTAssertEqual(DcampRoute.dmID(from: "/dcamp/dm/12"), 12)
        // Only a real m= query item names the message.
        XCTAssertNil(DcampRoute.dmMessageID(from: "#/pings/12?from=9"))
        XCTAssertEqual(DcampRoute.dmMessageID(from: "#/pings/12?x=1&m=7"), 7)
    }

    func testDMSearchHitsAreRecognised() {
        // The server's search type for a DM is "ping"; it fell through to the thread branch.
        XCTAssertEqual(SearchHit(type: "ping", id: 345, link: "#/pings/12?m=345").typeLabel, "DM")
    }
}
