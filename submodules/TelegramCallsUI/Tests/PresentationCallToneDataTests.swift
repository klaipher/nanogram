import AVFoundation
import SwiftSignalKit
import XCTest
@testable import TelegramCallsUI

final class PresentationCallToneDataTests: XCTestCase {
    func testMissingFileDoesNotProduceSilence() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        let result = await bundledTonePCM(url: missing, sampleRate: 48000, mono: true)
        XCTAssertNil(result)
    }

    func testStereoToneBecomesMonoWithTrailingSilence() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try self.writeTone(url: url)
        let decoded = await bundledTonePCM(url: url, sampleRate: 48000, mono: true)
        let tone = try XCTUnwrap(decoded)
        XCTAssertEqual(tone.count, 8192 * 2)
        XCTAssertTrue(tone.contains(where: { $0 != 0 }))
        let extended = PresentationCallTone.groupConnecting.playbackData(tone)
        XCTAssertEqual(extended.count, tone.count + 192000)
        XCTAssertEqual(extended.prefix(tone.count), tone)
        XCTAssertEqual(extended.suffix(192000), Data(count: 192000))
        XCTAssertEqual(PresentationCallTone.busy.playbackData(tone), tone)
    }

    private func writeTone(url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192))
        samples.frameLength = 8192
        let channels = try XCTUnwrap(samples.floatChannelData)
        channels[0].update(repeating: 0.25, count: 8192)
        channels[1].update(repeating: 0.25, count: 8192)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: samples)
    }

    @MainActor
    func testReplacingOrClearingAToneDropsPendingResults() {
        let old = ValuePipe<Data?>()
        let request = CallToneRequest()
        var received: [Data?] = []
        request.replace(with: old.signal()) { received.append($0) }
        request.replace(with: nil) { received.append($0) }
        old.putNext(Data([10]))
        request.replace(with: .single(Data([20]))) { received.append($0) }
        XCTAssertEqual(received, [nil, Data([20])])
    }
}
