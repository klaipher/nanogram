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

final class EditorWaveformTests: XCTestCase {
    private func audioFile() throws -> AVURLAsset {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
        buffer.frameLength = buffer.frameCapacity
        let channels = try XCTUnwrap(buffer.floatChannelData)
        channels[0].update(repeating: -0.5, count: 16000)
        try file.write(from: buffer)
        return AVURLAsset(url: url)
    }

    func testPeaksUseUnsigned16BitWordsIncludingNegativeFullScale() {
        var waveform = EditorWaveform()
        waveform.append([])
        waveform.append([0, 0])
        waveform.append([-1500, 100, 250])
        waveform.append([.max, .min])
        let result = waveform.samples
        XCTAssertEqual(result.samples, Data([0, 0, 0xdc, 0x05, 0, 0x80]))
        XCTAssertEqual(result.peak, 32768)
    }

    func testNegativePCMProducesAVisibleWaveform() async throws {
        let asset = try self.audioFile()
        let result = try await EditorWaveform.read(asset: asset)
        let samples = try XCTUnwrap(result).samples
        XCTAssertFalse(samples.samples.isEmpty)
        XCTAssertEqual(samples.samples.count % 2, 0)
        XCTAssertEqual(Double(samples.peak), 16384, accuracy: 2)
    }

    func testEmptyAssetReturnsNoWaveform() async throws {
        let result = try await EditorWaveform.read(asset: AVMutableComposition())
        XCTAssertNil(result)
    }

    @MainActor
    func testReplacingARequestDiscardsThePreviousResult() throws {
        let asset = try self.audioFile()
        let loaded = expectation(description: "current track")
        let previous = expectation(description: "discarded track")
        previous.isInverted = true
        let request = EditorWaveform.Request()
        request.start(asset: asset) { _ in previous.fulfill() }
        request.start(asset: asset) { _ in loaded.fulfill() }
        wait(for: [loaded], timeout: 5)
        wait(for: [previous], timeout: 0.1)
        request.cancel()
    }
}

final class EditorPlaybackMixTests: XCTestCase {
    @MainActor
    func testPendingMixKeepsZeroVolumeSilentWithoutOverridingUserMute() {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        let mix = EditorPlaybackMix(player: player, volume: 0)
        XCTAssertTrue(player.isMuted)
        mix.isMuted = true
        mix.volume = nil
        XCTAssertTrue(player.isMuted)
        mix.isMuted = false
        XCTAssertFalse(player.isMuted)
        mix.volume = 0
        XCTAssertTrue(player.isMuted)
    }

    func testAdditionalPlayerIndexRejectsMainAndOutOfBoundsTracks() {
        XCTAssertNil(editorAdditionalPlayerIndex(.min, count: 3))
        XCTAssertNil(editorAdditionalPlayerIndex(0, count: 3))
        XCTAssertNil(editorAdditionalPlayerIndex(4, count: 3))
        XCTAssertEqual(editorAdditionalPlayerIndex(3, count: 3), 2)
    }
}

extension EditorWaveformTests {
    @MainActor
    func testAudioMixUsesLatestValueWhenMetadataArrives() async throws {
        let asset = try self.audioFile()
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let mix = EditorPlaybackMix(player: player, volume: 0)
        XCTAssertTrue(player.isMuted)
        mix.volume = 0.25
        mix.isMuted = true
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        for _ in 0 ..< 200 where item.audioMix == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let parameters = try XCTUnwrap(item.audioMix?.inputParameters.first)
        XCTAssertEqual(parameters.trackID, tracks.first?.trackID)
        XCTAssertNotEqual(parameters.trackID, kCMPersistentTrackID_Invalid)
        XCTAssertTrue(player.isMuted)
        mix.isMuted = false
        XCTAssertFalse(player.isMuted)
        var start: Float = 0
        XCTAssertTrue(parameters.getVolumeRamp(for: .zero, startVolume: &start, endVolume: nil, timeRange: nil))
        XCTAssertEqual(start, 0.25)
        mix.volume = nil
        for _ in 0 ..< 200 where item.audioMix != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(item.audioMix)
    }

    @MainActor
    func testReleasingARequestCancelsItsPendingDelivery() throws {
        let cancelled = expectation(description: "released waveform")
        cancelled.isInverted = true
        weak var released: EditorWaveform.Request?
        do {
            let request = EditorWaveform.Request()
            released = request
            request.start(asset: try self.audioFile()) { _ in cancelled.fulfill() }
        }
        XCTAssertNil(released)
        wait(for: [cancelled], timeout: 0.1)
    }
}

extension MediaSourceLoadingTests {
    func testPreviewUsesFirstVideoTransformAfterAudio() async throws {
        let composition = AVMutableComposition()
        _ = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        track.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let rotation = await mediaEditorPreviewRotation(composition)
        XCTAssertEqual(rotation, .rotate90Degrees)
    }

    func testPreviewWithoutVideoUsesIdentity() async {
        let empty = await mediaEditorPreviewRotation(AVMutableComposition())
        let missing = await mediaEditorPreviewRotation(self.missing)
        XCTAssertEqual(empty, .rotate0Degrees)
        XCTAssertEqual(missing, .rotate0Degrees)
    }

    func testUnreadableVideoStickerRepliesToEveryFrame() {
        let frames = StickerVideoFrames(url: self.missing.url)
        let replied = expectation(description: "all frames completed")
        replied.expectedFulfillmentCount = 3
        for index in 0 ..< 3 {
            frames.frame(at: Double(index)) { frame in
                XCTAssertNil(frame)
                replied.fulfill()
            }
        }
        withExtendedLifetime(frames) {
            wait(for: [replied], timeout: 5)
        }
    }

    func testReleasingVideoStickerCompletesPendingFrames() {
        let replied = expectation(description: "drain pending frames")
        replied.expectedFulfillmentCount = 3
        weak var released: StickerVideoFrames?
        do {
            let frames = StickerVideoFrames(url: self.missing.url)
            released = frames
            for index in 0 ..< 3 {
                frames.frame(at: Double(index)) { frame in
                    XCTAssertNil(frame)
                    replied.fulfill()
                }
            }
        }
        XCTAssertNil(released)
        wait(for: [replied], timeout: 5)
    }
}

final class SuggestedAvatarClipTests: XCTestCase {
    func testMissingAndUnreadableSourceLeaveNoTemporaryFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("video")
        let missing = await SuggestedAvatarClip.prepare(source: source, directory: root)
        XCTAssertNil(missing)
        try Data("not a movie".utf8).write(to: source)
        let broken = await SuggestedAvatarClip.prepare(source: source, directory: root)
        XCTAssertNil(broken)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["video"])
    }

    func testPrecancelledRequestDoesNotOpenOrRemoveTheOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.copyItem(at: self.fixture(), to: source)
        let result = await withTaskGroup(of: SuggestedAvatarClip?.self) { group in
            group.cancelAll()
            group.addTask {
                await SuggestedAvatarClip.prepare(source: source, directory: root)
            }
            return await group.next() ?? nil
        }
        XCTAssertNil(result)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["source"])
    }

    private func fixture() throws -> URL {
        let bundle = Bundle(for: Self.self)
        return try XCTUnwrap(bundle.url(forResource: "video-square", withExtension: "mp4", subdirectory: "Tests/Resources")
            ?? bundle.url(forResource: "video-square", withExtension: "mp4"))
    }

    func testStagedCopySurvivesUntilTheLastOwnerAndOriginalIsPreserved() async throws {
        let original = try self.fixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("asset")
        try FileManager.default.copyItem(at: original, to: source)
        var clip = await SuggestedAvatarClip.prepare(source: source, directory: root)
        let url = try XCTUnwrap(clip?.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertGreaterThan(clip?.duration ?? 0, 0)
        XCTAssertNotEqual(url, source)
        clip = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        var existing = await SuggestedAvatarClip.prepare(source: original, directory: root)
        XCTAssertEqual(existing?.url, original)
        existing = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }
}

extension MediaSourceLoadingTests {
    func testUnavailableTrackDurationStillCompletesTheTimeline() {
        let finished = expectation(description: "duration")
        let result = Atomic<[Double]>(value: [])
        let request = mediaEditorTrackDuration(self.missing).start(next: { value in
            let _ = result.modify { $0 + [value] }
        }, completed: { finished.fulfill() })
        wait(for: [finished], timeout: 5)
        request.dispose()
        XCTAssertEqual(result.with { $0 }, [0])
    }
}

extension EditorWaveformTests {
    func testLoadedDurationDoesNotDependOnPlayerItemReadiness() throws {
        let asset = try self.audioFile()
        let finished = expectation(description: "duration")
        let request = mediaEditorTrackDuration(asset).start(next: { duration in
            XCTAssertEqual(duration, 1.0, accuracy: 0.001)
            finished.fulfill()
        })
        wait(for: [finished], timeout: 5)
        request.dispose()
    }
}

extension MediaSourceLoadingTests {
    @MainActor
    func testDisposingTrackDurationDropsPendingDelivery() {
        let stale = expectation(description: "discarded timeline")
        stale.isInverted = true
        let request = (mediaEditorTrackDuration(self.missing)
        |> deliverOnMainQueue).start(next: { _ in stale.fulfill() })
        request.dispose()
        wait(for: [stale], timeout: 0.1)
    }
}
