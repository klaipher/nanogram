import XCTest
import UIKit
import LegacyComponents

final class TGImageRendererTests: XCTestCase {
    func testPaintingCropPreservesOuterRendererAndExplicitPixelScale() throws {
        let size = CGSize(width: 16, height: 8)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let painting = renderer.image { drawing in
            drawing.cgContext.setFillColor(UIColor.red.cgColor)
            drawing.cgContext.fill(CGRect(origin: .zero, size: size))
        }
        _ = renderer.image { outer in
            let result = TGPhotoEditorPaintingCrop(painting, .up, 0, CGRect(origin: .zero, size: size), false, CGSize(width: 8, height: 4), size, true, false, false)
            XCTAssertEqual(result?.scale, 1)
            XCTAssertEqual(result?.cgImage?.width, 8)
            XCTAssertEqual(result?.cgImage?.height, 4)
            XCTAssertTrue(UIGraphicsGetCurrentContext() === outer.cgContext)
        }
    }

    func testInvalidResizeDoesNotProduceABlankOutput() {
        let size = CGSize(width: 8, height: 8)
        let source = UIGraphicsImageRenderer(size: size).image { _ in }
        XCTAssertNil(TGPhotoEditorFitImage(source, .zero))
        XCTAssertNil(TGPhotoEditorCrop(source, nil, .up, 0, CGRect(origin: .zero, size: size), false, size, .zero, true))
    }

    func testSidewaysCropExchangesWidthAndHeight() throws {
        let size = CGSize(width: 12, height: 8)
        let source = UIGraphicsImageRenderer(size: size).image { _ in }
        let image = try XCTUnwrap(TGPhotoEditorCrop(source, nil, .right, 0, CGRect(origin: .zero, size: size), false, size, size, false))
        XCTAssertEqual(image.cgImage?.width, 8)
        XCTAssertEqual(image.cgImage?.height, 12)
    }
}
