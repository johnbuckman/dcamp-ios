import SwiftUI
import WebKit
import XCTest
@testable import dcamp

/// Files added to the bundled Trix editor (paperclip, paste or drop) are uploaded by
/// the app and get a real URL; failures remove the attachment and report it.
@MainActor
final class ComposerAttachmentTests: XCTestCase {
    private var window: UIWindow?
    private let realUploader = ComposerModel.uploader

    override func tearDown() async throws {
        ComposerModel.uploader = realUploader
        window?.isHidden = true
        window = nil
    }

    private func editor() async throws -> (ComposerModel, WKWebView) {
        let model = ComposerModel()
        let host = UIHostingController(rootView: ComposerWebView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let w = UIWindow(windowScene: scene)
        w.frame = CGRect(x: 0, y: 0, width: 390, height: 500)
        w.rootViewController = host
        w.isHidden = false
        host.view.layoutIfNeeded()
        window = w
        try await waitUntil { model.ready }
        return (model, try XCTUnwrap(model.webView))
    }

    /// Hand Trix a 1×1 PNG as a File, the way a paste, a drop or the paperclip does.
    private func addFile(_ web: WKWebView, name: String = "dot.png") async throws {
        _ = try await web.evaluateJavaScript("""
            (function () {
              var b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";
              var bytes = Uint8Array.from(atob(b64), function (c) { return c.charCodeAt(0); });
              editorEl.editor.insertFile(new File([bytes], "\(name)", { type: "image/png" }));
              return true;
            })()
            """)
    }

    func testAddedFileIsUploadedAndSentHostRelative() async throws {
        var received: (Data, String, String)?
        ComposerModel.uploader = { data, name, mime in
            received = (data, name, mime)
            return "/support/dcamp/uploads/test-dot.png"
        }
        let (model, web) = try await editor()
        try await addFile(web)
        try await waitUntil { received != nil && model.pendingUploads == 0 }

        let (data, name, mime) = try XCTUnwrap(received)
        XCTAssertEqual(data.count, 70)                 // the PNG's real bytes came through
        XCTAssertEqual(name, "dot.png")
        XCTAssertEqual(mime, "image/png")

        let html = await model.currentHTML()
        XCTAssertTrue(html.contains(AppConfig.assetBase + "/support/dcamp/uploads/test-dot.png"), html)
        let sent = AppConfig.relativizeOwnAssets(html)
        XCTAssertFalse(sent.contains(AppConfig.assetBase + "/support/dcamp/"), sent)
        XCTAssertTrue(sent.contains("/support/dcamp/uploads/test-dot.png"), sent)
        XCTAssertTrue(PlainText.hasContent(sent))      // a photo with no caption can be sent
        XCTAssertNil(model.uploadError)
    }

    func testFailedUploadRemovesTheAttachmentAndReportsIt() async throws {
        ComposerModel.uploader = { _, _, _ in throw DcampAPI.APIError(message: "file is too large to upload", code: "http") }
        let (model, web) = try await editor()
        try await addFile(web)
        try await waitUntil { model.uploadError != nil && model.pendingUploads == 0 }
        XCTAssertEqual(model.uploadError, "file is too large to upload")
        let html = await model.currentHTML()
        XCTAssertFalse(html.contains("data-trix-attachment"), html)
    }

    func testSendWaitsWhileAnUploadIsInFlight() async throws {
        let gate = AsyncStream<Void>.makeStream()
        ComposerModel.uploader = { _, _, _ in
            for await _ in gate.stream { break }
            return "/support/dcamp/uploads/slow.png"
        }
        let (model, web) = try await editor()
        try await addFile(web)
        try await waitUntil { model.pendingUploads == 1 }
        XCTAssertEqual(model.pendingUploads, 1)        // Send / Post are disabled while > 0
        gate.continuation.yield()
        try await waitUntil { model.pendingUploads == 0 }
        let html = await model.currentHTML()
        XCTAssertTrue(html.contains("/support/dcamp/uploads/slow.png"), html)
    }

    func testHasContent() {
        XCTAssertFalse(PlainText.hasContent("<div><br></div>"))
        XCTAssertTrue(PlainText.hasContent("<div>hi</div>"))
        XCTAssertTrue(PlainText.hasContent(#"<figure data-trix-attachment="{}"><img src="/a.png"></figure>"#))
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out")
        throw NSError(domain: "ComposerAttachmentTests", code: 1)
    }
}
