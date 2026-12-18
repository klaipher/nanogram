import XCTest
@testable import DCTMultiAnimationRendererImpl

final class DCTFrameCountsTests: XCTestCase {
    func testYuvaIsSeparateFromRgbaSurfacesAndImageOnlyFrames() {
        var counts = DCTFrameCounts()
        counts.add(.yuva)
        counts.add(.rgbaSurface)
        counts.add(.imageOnly)
        counts.add(.yuva)
        counts.remove()
        XCTAssertEqual(counts.made, 4)
        XCTAssertEqual(counts.live, 3)
        XCTAssertEqual(counts.rgbaSurfaces, 1)
        XCTAssertEqual(counts.yuva, 2)
        XCTAssertEqual(counts.imageOnly, 1)
        XCTAssertEqual(counts.rgbaSurfaces + counts.yuva + counts.imageOnly, counts.made)
    }

    func testEarlySiteLogDoesNotEnableLayerWalk() {
        XCTAssertFalse(DCTBitmapSampleThreshold.shouldInspectHolders(sampledLive: 345 / 8))
        XCTAssertLessThanOrEqual(DCTBitmapSampleThreshold.log, 345 / 8)
        XCTAssertTrue(DCTBitmapSampleThreshold.shouldInspectHolders(sampledLive: 64))
    }
}
