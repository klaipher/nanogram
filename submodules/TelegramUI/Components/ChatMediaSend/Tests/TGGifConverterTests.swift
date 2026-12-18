import AVFoundation
import ImageIO
import LegacyComponents
import SSignalKit
import UIKit
import UniformTypeIdentifiers
import XCTest

final class TGGifConverterTests: XCTestCase {
    private func gif(width: Int = 64, height: Int = 48, durations: [Double] = [0.08, 0.37]) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, durations.count, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, duration) in durations.enumerated() {
            context.setFillColor(red: index.isMultiple(of: 2) ? 1 : 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: duration]]
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testRejectedInputsTerminateWithError() throws {
        let truncated = try self.gif().prefix(16)
        let oversized = try self.gif(width: 1601)
        let tooLong = try self.gif(durations: Array(repeating: 620, count: 6))
        for data in [Data(), Data("GIF89a".utf8), Data(truncated), oversized, tooLong, try self.gif(durations: [0.1])] {
            let failed = self.expectation(description: "Invalid GIF fails once")
            failed.assertForOverFulfill = true
            let disposable = TGGifConverter.convertGif(toMp4: data).start(next: { result in
                XCTFail("Invalid GIF returned an MP4")
                if let path = (result as? NSDictionary)?["path"] as? String {
                    try? FileManager.default.removeItem(atPath: path)
                }
            }, error: { _ in
                failed.fulfill()
            }, completed: {
                XCTFail("Unexpected completion")
            })
            self.wait(for: [failed], timeout: 10)
            disposable?.dispose()
        }
    }

    func testTheLastFrameHasItsOwnDurationAndTheFileMatchesMetadata() async throws {
        let data = try self.gif()
        let completed = self.expectation(description: "Conversion completed")
        completed.assertForOverFulfill = true
        var result: NSDictionary?
        let disposable = TGGifConverter.convertGif(toMp4: data).start(next: { value in
            XCTAssertNil(result)
            result = value as? NSDictionary
        }, error: { _ in
            XCTFail("Valid GIF failed")
            completed.fulfill()
        }, completed: {
            completed.fulfill()
        })
        defer { disposable?.dispose() }
        await self.fulfillment(of: [completed], timeout: 15)
        let path = try XCTUnwrap(result?["path"] as? String)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 64, height: 48))
        XCTAssertEqual((result?["dimensions"] as? NSValue)?.cgSizeValue, size)
        XCTAssertEqual(try XCTUnwrap(result?["duration"] as? Double), 0.45, accuracy: 1.0 / 600)
        XCTAssertEqual(duration.seconds, 0.45, accuracy: 1.0 / 600)
        XCTAssertEqual((result?["previewImage"] as? UIImage)?.size, size)
    }

    func testSmallAndOversizedOutputUsesEvenNonzeroDimensions() throws {
        for data in [try self.gif(width: 2, height: 2), try self.gif(width: 1201, height: 931)] {
            let done = self.expectation(description: "Converted GIF")
            let disposable = TGGifConverter.convertGif(toMp4: data).start(next: { result in
                guard let values = result as? NSDictionary, let path = values["path"] as? String else {
                    XCTFail("Missing MP4")
                    return
                }
                defer { try? FileManager.default.removeItem(atPath: path) }
                guard let size = (values["dimensions"] as? NSValue)?.cgSizeValue else {
                    XCTFail("Missing dimensions")
                    return
                }
                XCTAssertEqual((values["previewImage"] as? UIImage)?.size, size)
                for dimension in [size.width, size.height] {
                    XCTAssertGreaterThanOrEqual(dimension, 16)
                    XCTAssertLessThanOrEqual(dimension, 720)
                    XCTAssertEqual(dimension.truncatingRemainder(dividingBy: 2), 0)
                }
            }, error: { _ in
                XCTFail("Valid GIF failed")
                done.fulfill()
            }, completed: {
                done.fulfill()
            })
            self.wait(for: [done], timeout: 15)
            disposable?.dispose()
        }
    }

    func testImmediateCancellationDoesNotPublishAnOutputOrError() throws {
        let callback = self.expectation(description: "Disposed conversion called its subscriber")
        callback.isInverted = true
        let data = try self.gif(width: 128, height: 128, durations: Array(repeating: 0.08, count: 64))
        let disposable = TGGifConverter.convertGif(toMp4: data).start(next: { _ in
            callback.fulfill()
        }, error: { _ in
            callback.fulfill()
        }, completed: {
            callback.fulfill()
        })
        disposable?.dispose()
        self.wait(for: [callback], timeout: 0.1)
    }
}
