import AVFoundation
import XCTest

final class CollageVideoMetadataTests: XCTestCase {
    func testPortraitPreviewAndExportUseTransformedDimensions() {
        let metadata = CollageVideoMetadata(size: CGSize(width: 1920, height: 1080), transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0), duration: 2)
        XCTAssertEqual(metadata.previewSize, CGSize(width: 1080, height: 1920))
        XCTAssertEqual(metadata.exportSize, metadata.previewSize)
    }

    func testMissingTrackRetainsRecordedDurationAndNoInventedDimensions() async {
        let metadata = await CollageVideoMetadata.load(AVMutableComposition(), recordedDuration: 3)
        XCTAssertEqual(metadata?.duration, 3)
        XCTAssertNil(metadata?.previewSize)
        XCTAssertNil(metadata?.exportSize)
    }

    func testCancelledLoadDoesNotCommitTheSlot() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await CollageVideoMetadata.load(AVMutableComposition(), recordedDuration: 1)
        }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }
}
