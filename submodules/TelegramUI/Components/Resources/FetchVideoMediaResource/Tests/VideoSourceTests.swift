import AVFoundation
import XCTest

final class VideoSourceTests: XCTestCase {
    private func audio(frames: UInt32) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(frames))
        try file.write(from: buffer)
        return url.path
    }

    func testCompositionKeepsOrderAndSkipsUnreadableFilesWithoutAGap() async throws {
        let first = try self.audio(frames: 4800)
        let last = try self.audio(frames: 9600)
        let source = try await VideoSource.local(paths: [first, first + ".missing", last])
        let composition = try XCTUnwrap(source.asset as? AVComposition)
        let track = try XCTUnwrap(composition.tracks(withMediaType: .audio).first)
        let segments = track.segments.filter { !$0.isEmpty }
        XCTAssertEqual(segments.map { $0.sourceURL?.lastPathComponent }, [first, last].map { URL(fileURLWithPath: $0).lastPathComponent })
        XCTAssertEqual(segments.last?.timeMapping.target.start.seconds ?? 0, 0.1, accuracy: 0.001)
        XCTAssertEqual(source.duration, 0.3, accuracy: 0.001)
    }

    func testMissingSourcesFailInsteadOfStartingAnEmptyExport() async {
        for paths in [[], ["missing"], ["missing", "missing"]] {
            do {
                _ = try await VideoSource.local(paths: paths)
                XCTFail("Empty export")
            } catch {}
        }
    }

    func testCancelledPreparationDoesNotReturnAnAsset() async throws {
        let path = try self.audio(frames: 4800)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await VideoSource.local(paths: [path, path])
        }
        do {
            task.cancel()
            try await task.value
            XCTFail("Cancelled")
        } catch is CancellationError {}
    }
}
