import AVFoundation
import XCTest
import SwiftSignalKit
@testable import MediaEditor

final class MediaSourceLoadingTests: XCTestCase {
    private var missing: AVURLAsset {
        return AVURLAsset(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4"))
    }

    func testExportMetadataRejectsMissingFiles() {
        let failed = expectation(description: "no video metadata")
        let request = MediaEditorVideoExport.SourceMetadata.load(self.missing).start(next: { _ in
            XCTFail("An unreadable input cannot start the writer")
        }, error: { _ in failed.fulfill() }, completed: {
            XCTFail("The caller needs an explicit failure")
        })
        wait(for: [failed], timeout: 5)
        request.dispose()
    }

    func testExportOrientationPreservesMirroringAndQuarterTurns() {
        XCTAssertEqual(mediaTextureRotation(for: .identity), .rotate0Degrees)
        XCTAssertEqual(mediaTextureRotation(for: CGAffineTransform(scaleX: -1, y: -1)), .rotate180Degrees)
        let portrait = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        XCTAssertEqual(mediaTextureRotation(for: portrait), .rotate90Degrees)
        XCTAssertEqual(mediaTextureRotation(for: portrait, mirror: true), .rotate90DegreesMirrored)
        XCTAssertEqual(mediaTextureRotation(for: portrait.inverted()), .rotate270Degrees)
    }

    func testMissingAvatarVideoFailsExactlyOnce() {
        let failed = expectation(description: "invalid avatar")
        let request = MediaEditorVideoExport.avatarVideo(asset: self.missing, isStory: false).start(next: { _ in
            XCTFail("A missing file cannot be exported")
        }, error: { _ in
            failed.fulfill()
        }, completed: {
            XCTFail("A missing file must fail")
        })
        wait(for: [failed], timeout: 5)
        request.dispose()
    }

    func testMissingCollageVideoCompletesWithFalse() {
        let ended = expectation(description: "collage probe finished")
        let values = Atomic<[Bool]>(value: [])
        let request = MediaEditorCollage.playableVideo(self.missing).start(next: { result in
            let _ = values.modify { $0 + [result] }
        }, completed: { ended.fulfill() })
        wait(for: [ended], timeout: 5)
        request.dispose()
        XCTAssertEqual(values.with { $0 }, [false])
    }

    func testMissingTimelineSourceDeliversPlaceholderAndTerminates() {
        let ended = expectation(description: "timeline ended")
        let values = Atomic<[Int]>(value: [])
        let request = videoFrames(asset: self.missing, count: 3).start(next: { frames, _ in
            let _ = values.modify { $0 + [frames.count] }
        }, completed: { ended.fulfill() })
        wait(for: [ended], timeout: 5)
        request.dispose()
        XCTAssertEqual(values.with { $0 }, [3])
    }

    func testTimelineRetainsEachRequestedSlotForVeryShortClips() {
        let times = mediaEditorFrameTimes(duration: 0.001, count: 5)
        XCTAssertEqual(times.count, 5)
        XCTAssertEqual(Set(times.map { $0.value }).count, 5)
        XCTAssertTrue(mediaEditorFrameTimes(duration: .nan, count: 5).isEmpty)
        XCTAssertTrue(mediaEditorFrameTimes(duration: .infinity, count: 5).isEmpty)
        XCTAssertTrue(mediaEditorFrameTimes(duration: 2, count: 0).isEmpty)
    }
}
