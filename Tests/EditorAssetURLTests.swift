import XCTest
@testable import dcamp

/// Editing a post: its host-relative images must load in the (file://) editor and be
/// stored relative again on save.
final class EditorAssetURLTests: XCTestCase {
    private let stored = #"<figure data-trix-attachment="{&quot;contentType&quot;:&quot;image/png&quot;,&quot;url&quot;:&quot;/support/dcamp/uploads/a.png&quot;}"><img src="/support/dcamp/uploads/a.png"></figure>"#
        + #"<a href="/downloads">downloads</a> <a href="https://example.com/support/dcamp/x">x</a>"#

    func testLoadsAbsoluteAndRoundTripsToTheStoredHTML() {
        let loaded = AppConfig.absolutizeOwnAssets(stored)
        let base = AppConfig.assetBase
        XCTAssertTrue(loaded.contains(#"src="\#(base)/support/dcamp/uploads/a.png""#))
        XCTAssertTrue(loaded.contains("&quot;url&quot;:&quot;\(base)/support/dcamp/uploads/a.png&quot;"))
        // Not our assets: other paths and other hosts are left alone.
        XCTAssertTrue(loaded.contains(#"href="/downloads""#))
        XCTAssertTrue(loaded.contains(#"href="https://example.com/support/dcamp/x""#))
        XCTAssertEqual(AppConfig.relativizeOwnAssets(loaded), stored)
    }

    func testRawJSONAndSingleQuotedAttributes() {
        let raw = #"<figure data-trix-attachment='{"url":"/support/dcamp/uploads/b.jpg"}'><img src='/support/dcamp/uploads/b.jpg'></figure>"#
        let loaded = AppConfig.absolutizeOwnAssets(raw)
        XCTAssertTrue(loaded.contains(#""url":"\#(AppConfig.assetBase)/support/dcamp/uploads/b.jpg""#))
        XCTAssertTrue(loaded.contains("src='\(AppConfig.assetBase)/support/dcamp/uploads/b.jpg'"))
        // And back: whatever form it was loaded in, it's stored host-relative again.
        XCTAssertEqual(AppConfig.relativizeOwnAssets(loaded), raw)
    }
}
