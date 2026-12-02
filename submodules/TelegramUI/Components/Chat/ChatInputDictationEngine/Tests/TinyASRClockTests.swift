import Foundation
import XCTest
@testable import ChatInputDictationEngine

/// A live stream's clock (`TinyASRClock`): tinyasr re-decodes the open sentence again after twice the time its last
/// re-decode took on it, so `.paced` (twice the wall clock's rate) halves how often it re-decodes, for Low Power Mode
/// and a hot phone (`DictationDeviceCapability.streamClock`).
final class TinyASRClockTests: XCTestCase {
    func testThePacedClockRunsAtTwiceTheWallClock() throws {
        let paced = try XCTUnwrap(TinyASRClock.paced.function)
        let frozen = try XCTUnwrap(TinyASRClock.frozen.function)
        XCTAssertNil(TinyASRClock.wall.function)
        let start = paced()
        let wallStart = ProcessInfo.processInfo.systemUptime
        usleep(100_000)
        let elapsed = paced() - start
        let wallElapsed = ProcessInfo.processInfo.systemUptime - wallStart
        XCTAssertEqual(elapsed / wallElapsed, 2.0, accuracy: 0.05)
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

    /// A paced stream writes the words a wall-clock one does (ru-long, one language); only how often the open sentence
    /// is re-decoded, so how its partials change and when words turn final, differs.
    func testAPacedStreamWritesTheSameWords() throws {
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
        let wall = try write(.wall)
        XCTAssertTrue(wall.contains("Москве"), wall)
        XCTAssertEqual(try write(.paced), wall)
    }
}
