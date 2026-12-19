import Foundation
import AVFoundation
import SwiftSignalKit
import XCTest
@testable import MediaEditorScreen

final class EditorAudioImportTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeAudio(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
        samples.frameLength = samples.frameCapacity
        let channels = try XCTUnwrap(samples.floatChannelData)
        channels[0].update(repeating: 0, count: 16000)
        try file.write(from: samples)
    }

    func testAbandonedCandidateCannotReplaceTheCurrentDraft() throws {
        let directory = try self.directory()
        let source = directory.appendingPathComponent("source.wav")
        try self.writeAudio(to: source)
        let destination = directory.appendingPathComponent("draft.wav")
        let previous = Data([42])
        try previous.write(to: destination)
        let ready = expectation(description: "candidate loaded")
        let candidate = Atomic<EditorAudioImport?>(value: nil)
        let request = EditorAudioImport.prepare(source: source, destination: destination, coordinate: false).start(next: { item in
            let _ = candidate.swap(item)
            ready.fulfill()
        })
        wait(for: [ready], timeout: 5)
        request.dispose()
        XCTAssertEqual(candidate.with { $0?.duration ?? 0 }, 1.0, accuracy: 0.01)
        let temporary = try XCTUnwrap(candidate.with { $0?.url })
        XCTAssertNotEqual(temporary, destination)
        let _ = candidate.swap(nil)
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        let released = expectation(for: NSPredicate { _, _ in
            return !FileManager.default.fileExists(atPath: temporary.path)
        }, evaluatedWith: nil)
        wait(for: [released], timeout: 5)
    }

    func testCaptionReaderStopsAtWindowBoundary() throws {
        let source = try self.directory().appendingPathComponent("captions.wav")
        try self.writeAudio(to: source)
        let received = expectation(description: "caption window received")
        let completed = expectation(description: "caption window complete")
        let request = storyCaptionsReadAudio(asset: AVURLAsset(url: source), duration: 1, start: 0, maxDuration: 0.25)
            .start(next: { samples in
                XCTAssertEqual(samples?.count, 4000)
                XCTAssertTrue(samples?.allSatisfy { $0 == 0 } == true)
                received.fulfill()
            }, completed: { completed.fulfill() })
        wait(for: [received, completed], timeout: 5, enforceOrder: true)
        request.dispose()
    }

    func testCaptionsWithoutATrackReturnNoSamplesAndComplete() throws {
        let asset = AVURLAsset(url: try self.directory().appendingPathComponent("unknown.mp4"))
        let failed = expectation(description: "missing audio")
        let ended = expectation(description: "caption reader closed")
        let request = storyCaptionsReadAudio(asset: asset, duration: .nan, start: 0, maxDuration: 300).start(next: { samples in
            XCTAssertNil(samples)
            failed.fulfill()
        }, completed: { ended.fulfill() })
        wait(for: [failed, ended], timeout: 5)
        request.dispose()
    }

    func testMalformedProviderFileCompletesAndLeavesNoDraft() throws {
        let directory = try self.directory()
        let source = directory.appendingPathComponent("missing-audio.mp3")
        try Data([0, 1, 2]).write(to: source)
        let finished = expectation(description: "failed candidate ended")
        let destination = directory.appendingPathComponent("draft.mp3")
        let request = EditorAudioImport.prepare(source: source, destination: destination, coordinate: true).start(next: { item in
            XCTAssertNil(item)
        }, completed: { finished.fulfill() })
        wait(for: [finished], timeout: 5)
        request.dispose()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [source.lastPathComponent])
    }
}
