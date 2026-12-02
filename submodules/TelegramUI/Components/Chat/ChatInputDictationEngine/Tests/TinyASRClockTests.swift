import Foundation
import XCTest
@testable import ChatInputDictationEngine

/// A live stream's clock (`TinyASRClock`): tinyasr re-decodes the open sentence again after twice the time its last
/// re-decode took on it, so `.paced` (twice the wall clock's rate) halves how often it re-decodes, for Low Power Mode
/// and a hot phone (`DictationDeviceCapability.streamClock`).
final class TinyASRClockTests: XCTestCase {
    /// The paced clock is the clock tinyasr times itself by (`Instant`: CLOCK_UPTIME_RAW on Darwin) doubled: read between
    /// two readings of that clock it lies between their doubles, exactly (doubling is exact in floating point). No
    /// sleep and no ratio of two intervals the machine timed, so nothing here depends on how busy it is.
    func testThePacedClockIsTwiceTinyASRsOwnClock() throws {
        let paced = try XCTUnwrap(TinyASRClock.paced.function)
        let frozen = try XCTUnwrap(TinyASRClock.frozen.function)
        XCTAssertNil(TinyASRClock.wall.function)
        let seconds = { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) * 1.0e-9 }
        var previous = -Double.infinity
        for _ in 0 ..< 1000 {
            let before = seconds()
            let value = paced()
            let after = seconds()
            XCTAssertGreaterThanOrEqual(value, 2.0 * before)
            XCTAssertLessThanOrEqual(value, 2.0 * after)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
        XCTAssertEqual(frozen(), 0.0)
    }

    /// Paced only when the person asked the phone to save power or it is hot; a dictation otherwise keeps the wall
    /// clock's latency.
    func testTheStreamIsPacedInLowPowerModeOrWhenHot() {
        XCTAssertEqual(DictationDeviceCapability.streamClock(lowPowerMode: false, thermalState: .nominal), .wall)
        XCTAssertEqual(DictationDeviceCapability.streamClock(lowPowerMode: false, thermalState: .fair), .wall)
        XCTAssertEqual(DictationDeviceCapability.streamClock(lowPowerMode: true, thermalState: .nominal), .paced)
        XCTAssertEqual(DictationDeviceCapability.streamClock(lowPowerMode: false, thermalState: .serious), .paced)
        XCTAssertEqual(DictationDeviceCapability.streamClock(lowPowerMode: false, thermalState: .critical), .paced)
    }

    /// A paced stream writes the clip (ru-long, one language). Only what holds however fast the machine is, is checked:
    /// a stream on the wall clock or the paced one times its re-decodes by how long the last took, so its partials and
    /// where it commits depend on the machine (streams are compared only on `.frozen`, `third-party/tinyasr/CLAUDE.md`).
    /// That the paced stream committed the wall clock's very text on this clip is a measurement of 2026-12-02 (the
    /// engine's `CLAUDE.md`), not something a test can hold.
    func testAPacedStreamWritesTheClip() throws {
        let models = try TinyASRModels(asr: try Data(contentsOf: TestResources.modelURL("en-ru-uk.tzf")), vad: try Data(contentsOf: TestResources.voiceActivityModelURL))
        let samples = TestResources.clip("ru-long.wav")
        let write: (TinyASRClock) throws -> String = { clock in
            let stream = try XCTUnwrap(TinyASRStream(models: models, languages: ["ru"], startLanguage: "ru", beam: 4, clock: clock))
            var events: [TinyASREvent] = []
            var offset = 0
            while offset < samples.count {
                let end = min(offset + 1600, samples.count)
                events += TinyASREvent.parse(stream.push(Array(samples[offset ..< end])))
                offset = end
            }
            events += TinyASREvent.parse(stream.finish())
            var words: [TinyASRWord] = []
            for case let .commit(committed) in events {
                words += committed
            }
            return TinyASRWord.joinedText(words)
        }
        let paced = try write(.paced)
        XCTAssertTrue(paced.contains("Москве"), paced)
    }
}
