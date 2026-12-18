import AVFoundation
import UIKit
import XCTest
@testable import ICloudResources

final class ICloudAudioMetadataTests: XCTestCase {
    func testDurationRejectsUnrepresentableNumbers() {
        XCTAssertEqual(iCloudAudioDuration(3.75), 3)
        for seconds in [Double.nan, .infinity, -1, 0, .greatestFiniteMagnitude] {
            XCTAssertNil(iCloudAudioDuration(seconds))
        }
    }

    func testInvalidArtworkDoesNotHideTheFollowingCover() async throws {
        func artwork(_ data: Data) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierArtwork
            item.value = data as NSData
            return item
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let cover = try XCTUnwrap(image.pngData())
        let asset = AVURLAsset(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let selected = await audioArtworkData(from: asset, common: [artwork(Data([1, 2])), artwork(cover)])
        XCTAssertEqual(selected, cover)
    }
}
