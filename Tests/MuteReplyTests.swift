import XCTest
@testable import dcamp

/// A `thread_mute` reply must confirm the state asked for, as a plain flag; anything else is
/// an error, for an unmute as much as a mute.
final class MuteReplyTests: XCTestCase {
    private func read(_ json: String, mute: Bool) throws -> (muted: Bool, following: Bool?) {
        try DcampAPI.muteReply(Data(json.utf8), requested: mute)
    }
    private func assertRejected(_ json: String, mute: Bool, _ why: String, line: UInt = #line) {
        XCTAssertThrowsError(try read(json, mute: mute), why, line: line) { error in
            XCTAssertEqual((error as? DcampAPI.APIError)?.code, "decode", line: line)
        }
    }

    func testConfirmedRepliesAreRead() throws {
        var r = try read(#"{"ok":true,"muted":1,"following":0}"#, mute: true)
        XCTAssertEqual(r.muted, true); XCTAssertEqual(r.following, false)
        r = try read(#"{"ok":true,"muted":false,"following":"1"}"#, mute: false)
        XCTAssertEqual(r.muted, false); XCTAssertEqual(r.following, true)
        XCTAssertEqual(try read(#"{"ok":true,"muted":"true"}"#, mute: true).muted, true)
        XCTAssertEqual(try read(#"{"ok":true,"muted":"0"}"#, mute: false).muted, false)
        XCTAssertNil(try read(#"{"ok":true,"muted":1}"#, mute: true).following, "following left out")
    }

    func testMissingOrContradictingMutedIsAnError() {
        assertRejected(#"{"ok":true}"#, mute: true, "no muted")
        assertRejected(#"{"ok":true}"#, mute: false, "no muted, unmuting")
        assertRejected(#"{"ok":true,"muted":0,"following":1}"#, mute: true, "the server says it isn't muted")
        assertRejected(#"{"ok":true,"muted":1}"#, mute: false, "the server says it's still muted")
    }

    /// A lenient read takes any unrecognised value as off, which would pass an unmute.
    func testUnreadableMutedIsAnErrorEvenWhenUnmuting() {
        for v in [#""yes""#, "2", "[]", "{}", "null", #""""#] {
            assertRejected(#"{"ok":true,"muted":\#(v)}"#, mute: false, "muted:\(v)")
            assertRejected(#"{"ok":true,"muted":\#(v)}"#, mute: true, "muted:\(v)")
        }
    }
}
