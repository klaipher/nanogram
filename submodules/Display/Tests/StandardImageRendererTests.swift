import UIKit
import XCTest
@testable import Display

final class StandardImageRendererTests: XCTestCase {
    func testAvatarMasksShareTheSixtyPointPlateAndRejectInvalidSizes() throws {
        let shared = try XCTUnwrap(avatarCornerMask(diameter: 60))
        XCTAssertTrue(shared === avatarCornerMask(diameter: 60))
        let large = try XCTUnwrap(avatarCornerMask(diameter: 110))
        XCTAssertEqual(large.width, large.height)
        XCTAssertGreaterThan(large.width, shared.width)
        XCTAssertNil(avatarCornerMask(diameter: .nan))
        XCTAssertNil(avatarCornerMask(diameter: 0))
    }

    func testSnapshotUsesRequestedScaleAndCanRejectAnEmptyBackdrop() {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 16))
        XCTAssertNil(renderViewSnapshot(view, scale: 2) { _ in false })
        let image = renderViewSnapshot(view, scale: 3) { context in
            context.fill(view.bounds)
            return true
        }
        XCTAssertEqual(image?.cgImage?.width, 120)
        XCTAssertEqual(image?.cgImage?.height, 48)
        XCTAssertEqual(renderViewSnapshot(view) { _ in true }?.scale, view.nanogramDisplayScale)
        view.bounds = .zero
        XCTAssertNil(renderViewSnapshot(view) { _ in
            XCTFail()
            return true
        })
    }

    func testUIKitDrawingRetainsTemplateAndClearCutout() throws {
        let image = try XCTUnwrap(renderStandardImage(size: CGSize(width: 12, height: 12), scale: 2) { context in
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 12, height: 12))
            context.clear(CGRect(x: 3, y: 3, width: 6, height: 6))
        })
        XCTAssertEqual(image.withRenderingMode(.alwaysTemplate).renderingMode, .alwaysTemplate)
        let bitmap = try XCTUnwrap(image.cgImage)
        XCTAssertTrue([CGImageAlphaInfo.premultipliedFirst, .premultipliedLast].contains(bitmap.alphaInfo))
        XCTAssertEqual(bitmap.width, 24)
    }

    func testPixelScaleAndNestedDrawing() throws {
        for scale in [CGFloat(1), 2, 3] {
            let image = try XCTUnwrap(renderStandardImage(size: CGSize(width: 11, height: 9), scale: scale) { context in
                XCTAssertTrue(UIGraphicsGetCurrentContext() === context)
                let inner = renderStandardImage(size: CGSize(width: 1, height: 2), scale: 1, opaque: true) { inner in
                    inner.setFillColor(UIColor.blue.cgColor)
                    inner.fill(CGRect(x: 0, y: 0, width: 1, height: 2))
                }
                inner?.draw(at: .zero)
                XCTAssertTrue(UIGraphicsGetCurrentContext() === context)
            })
            let bitmap = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(image.scale, scale)
            XCTAssertEqual(bitmap.width, Int(11 * scale))
            XCTAssertEqual(bitmap.height, Int(9 * scale))
            XCTAssertEqual(bitmap.bitsPerComponent, 8)
            XCTAssertNotEqual(bitmap.alphaInfo, .noneSkipFirst)
            XCTAssertEqual(generateTintedImage(image: image, color: .red)?.scale, scale)
        }
    }

    func testPrecomposedPreservesInsetsAndOrientationFixPreservesScale() throws {
        let size = CGSize(width: 12, height: 8)
        let plain = try XCTUnwrap(renderStandardImage(size: size, scale: 2) { context in
            context.setFillColor(UIColor.red.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
        })
        let insets = UIEdgeInsets(top: 1, left: 2, bottom: 2, right: 1)
        let tiled = plain.resizableImage(withCapInsets: insets, resizingMode: .tile).precomposed()
        XCTAssertEqual(tiled.capInsets, insets)
        XCTAssertEqual(tiled.resizingMode, .tile)
        XCTAssertTrue(plain.fixedOrientation() === plain)
        let rotated = UIImage(cgImage: try XCTUnwrap(plain.cgImage), scale: 2, orientation: .right)
        let fixed = rotated.fixedOrientation()
        XCTAssertEqual(fixed.imageOrientation, .up)
        XCTAssertEqual(fixed.size, rotated.size)
        XCTAssertEqual(fixed.scale, rotated.scale)
    }

    func testInvalidGeometryAndEmptyMask() {
        for size in [CGSize.zero, CGSize(width: CGFloat.nan, height: 10), CGSize(width: 5, height: CGFloat.infinity), CGSize(width: -1, height: 3)] {
            XCTAssertNil(renderStandardImage(size: size) { _ in XCTFail() })
        }
        XCTAssertNil(renderStandardImage(size: CGSize(width: 1, height: 1), scale: -1) { _ in XCTFail() })
        XCTAssertNil(generateTintedImage(image: UIImage(), color: .red))
        XCTAssertNil(generateGradientImage(size: CGSize(width: 4, height: 4), colors: [], locations: []))
    }
}
