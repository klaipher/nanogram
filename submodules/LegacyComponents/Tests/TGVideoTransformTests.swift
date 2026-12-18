import LegacyComponents
import UIKit
import XCTest

final class TGVideoTransformTests: XCTestCase {
    func testVideoOrientationUsesTheSelectedTrackTransform() {
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat, UIImage.Orientation, Bool)] = [
            (1, 0, 0, 1, .right, false),
            (-1, 0, 0, -1, .left, false),
            (0, -1, 1, 0, .down, false),
            (0, 1, -1, 0, .up, false),
            (-1, 0, 0, 1, .left, true),
            (1, 0, 0, -1, .right, true),
            (0, 1, 1, 0, .up, true)
        ]
        for (a, b, c, d, expected, reflected) in cases {
            let transform = CGAffineTransform(a: a, b: b, c: c, d: d, tx: 720, ty: 1280)
            var mirrored = !reflected
            XCTAssertEqual(TGVideoOrientationForTransform(transform, &mirrored), expected)
            XCTAssertEqual(mirrored, reflected)
            XCTAssertEqual(TGVideoOrientationForTransform(transform, nil), expected)
        }
    }
}
