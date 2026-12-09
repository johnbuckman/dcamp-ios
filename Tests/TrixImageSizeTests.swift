import XCTest
@testable import dcamp

/// A picture's recorded size lets its box be reserved before it loads, so a page held
/// at a reply doesn't move as the photos above it arrive.
final class TrixImageSizeTests: XCTestCase {
    private func size(_ html: String) -> CGSize?? {
        for case .image(_, let s) in TrixParser.parse(html) { return .some(s) }
        return nil
    }

    func testTrixUploadSizeFromTheImgTag() {
        let html = #"<figure class="attachment attachment--preview" data-trix-attachment="{&quot;contentType&quot;:&quot;image/jpeg&quot;,&quot;height&quot;:900,&quot;width&quot;:1200}"><img src="https://decentespresso.com/support/dcamp/attachments/u5/a.jpg" width="1200" height="900"><figcaption></figcaption></figure>"#
        XCTAssertEqual(size(html), CGSize(width: 1200, height: 900))
    }

    func testSizeFromTheAttachmentJSONWhenTheImgHasNone() {
        let html = #"<figure data-trix-attachment="{&quot;width&quot;:640,&quot;height&quot;:480}"><img src="https://decentespresso.com/support/dcamp/attachments/u5/b.png"></figure>"#
        XCTAssertEqual(size(html), CGSize(width: 640, height: 480))
    }

    func testABareImgInTextKeepsItsSize() {
        let html = #"<div>Look:<br><img src="https://example.com/c.jpg" width="300" height="600"></div>"#
        XCTAssertEqual(size(html), CGSize(width: 300, height: 600))
    }

    func testNoSizeWhenThePostHasNone() {
        XCTAssertEqual(size(#"<div><img src="https://example.com/d.jpg"></div>"#), .some(nil))
        XCTAssertEqual(size(#"<div><img src="https://example.com/e.jpg" width="0" height="10"></div>"#), .some(nil))
        XCTAssertEqual(size(#"<div><img src="https://example.com/f.jpg" style="max-width: 100%"></div>"#), .some(nil),
                       "max-width isn't a width")
    }
}
