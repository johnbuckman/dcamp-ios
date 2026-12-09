import XCTest
@testable import dcamp

/// `new_for_you` decoding (the contract in johnbuckman/dcamp-ios#11) and the form
/// fields the app sends. No request leaves the process: a stub URLProtocol answers.
final class NewForYouTests: XCTestCase {
    /// John's documented response, plus a second row the way a never-opened topic comes.
    static let contractJSON = """
    {"ok":true,
     "items":[
      {"mid":12670,"subject":"Hot water calibration","slug":"hot-water","project_id":2,"forum":"General",
       "unread":4,"is_new_topic":false,"latest_at":1796479438,"first_unread_cid":181402,
       "latest_author":{"id":7,"name":"Example member"},"preview":"first 160 chars"},
      {"mid":12583,"subject":"New topic","project_id":3,"unread":1,"is_new_topic":true,
       "latest_at":1796096113,"first_unread_cid":null,"latest_author":null}
     ],
     "total_topics":37,"total_unread":211,"snapshot":1796480000,"next_cursor":null}
    """

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    func testDecodesTheContract() throws {
        let page = try decoder().decode(NewForYouPage.self, from: Data(Self.contractJSON.utf8))
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.totalTopics, 37)
        XCTAssertEqual(page.totalUnread, 211)
        XCTAssertEqual(page.snapshot, 1_796_480_000)
        XCTAssertNil(page.nextCursor)

        let opened = page.items[0]
        XCTAssertEqual(opened.mid, 12670)
        XCTAssertEqual(opened.unreadCount, 4)
        XCTAssertFalse(opened.isNew)
        XCTAssertEqual(opened.firstUnreadCid, 181402)
        XCTAssertEqual(opened.latestAuthor?.name, "Example member")
        XCTAssertEqual(opened.forum, "General")
        XCTAssertEqual(opened.destination, .comment(12670, 181402))

        let fresh = page.items[1]
        XCTAssertTrue(fresh.isNew)
        XCTAssertNil(fresh.firstUnreadCid)
        XCTAssertNil(fresh.latestAuthor)
        XCTAssertNil(fresh.forum)
        XCTAssertNil(fresh.preview)
        XCTAssertEqual(fresh.destination, .thread(12583), "a never-opened topic starts at the top")
    }

    func testDecodesZeroOneFlagsAndACursor() throws {
        let json = #"{"ok":true,"items":[{"mid":1,"is_new_topic":1,"latest_at":5}],"total_topics":1,"snapshot":9,"next_cursor":"5,1"}"#
        let page = try decoder().decode(NewForYouPage.self, from: Data(json.utf8))
        XCTAssertTrue(page.items[0].isNew)
        XCTAssertEqual(page.nextCursor, "5,1")
    }

    func testEmptyList() throws {
        let json = #"{"ok":true,"items":[],"total_topics":0,"total_unread":0,"snapshot":9,"next_cursor":null}"#
        let page = try decoder().decode(NewForYouPage.self, from: Data(json.utf8))
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertEqual(page.totalTopics, 0)
    }

    func testAPageWithoutItemsIsEmpty() throws {
        let json = #"{"ok":true,"total_topics":0,"snapshot":9,"next_cursor":null}"#
        let page = try decoder().decode(NewForYouPage.self, from: Data(json.utf8))
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertEqual(page.snapshot, 9)
    }

    // MARK: - Form fields

    private func api() -> DcampAPI {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CaptureProtocol.self]
        return DcampAPI(session: URLSession(configuration: cfg))
    }

    override func setUp() {
        super.setUp()
        CaptureProtocol.reset()
    }

    func testListSendsLimitAndCursor() async throws {
        CaptureProtocol.response = Self.contractJSON
        _ = try await api().newForYou(limit: 1, before: "1796096113,12583")
        let form = try XCTUnwrap(CaptureProtocol.lastForm)
        XCTAssertEqual(form["action"], "new_for_you")
        XCTAssertEqual(form["limit"], "1")
        XCTAssertEqual(form["before"], "1796096113,12583")

        _ = try await api().newForYou()
        XCTAssertEqual(CaptureProtocol.lastForm?["limit"], "50")
        XCTAssertNil(CaptureProtocol.lastForm?["before"], "the first page sends no cursor")
    }

    func testRowMarksCarryTheShownLatestAt() async throws {
        let page = try decoder().decode(NewForYouPage.self, from: Data(Self.contractJSON.utf8))
        try await api().newForYouRead(page.items)
        let form = try XCTUnwrap(CaptureProtocol.lastForm)
        XCTAssertEqual(form["action"], "new_for_you_read")
        XCTAssertEqual(form["items"], "12670:1796479438,12583:1796096113")
        XCTAssertNil(form["all"])
    }

    func testNoRowsSendsNothing() async throws {
        try await api().newForYouRead([])
        XCTAssertNil(CaptureProtocol.lastForm)
    }

    func testMarkAllIsBoundedBySnapshot() async throws {
        try await api().newForYouReadAll(through: 1_796_480_000)
        let form = try XCTUnwrap(CaptureProtocol.lastForm)
        XCTAssertEqual(form["action"], "new_for_you_read")
        XCTAssertEqual(form["all"], "1")
        XCTAssertEqual(form["through"], "1796480000")
        XCTAssertNil(form["items"])
    }

    func testServerRefusalThrows() async {
        CaptureProtocol.response = #"{"ok":false,"error":"nope"}"#
        do {
            try await api().newForYouReadAll(through: 1)
            XCTFail("an ok:false reply must throw so the app can say the mark failed")
        } catch {}
    }
}

/// Answers every request with `response` and records the form it was sent.
final class CaptureProtocol: URLProtocol {
    nonisolated(unsafe) static var response = #"{"ok":true}"#
    nonisolated(unsafe) static var lastForm: [String: String]?

    static func reset() { response = #"{"ok":true}"#; lastForm = nil }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastForm = Self.form(from: request)
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func form(from request: URLRequest) -> [String: String] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
        }
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }
}
