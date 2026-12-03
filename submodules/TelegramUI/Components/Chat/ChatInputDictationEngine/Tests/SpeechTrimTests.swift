import Foundation
import XCTest
import ChatInputDictationEngine

/// The guide's speech trim (§5): 30 ms frames, the 10th-percentile energy + 12 dB (at least −55 dB), 7 frames of margin.
final class SpeechTrimTests: XCTestCase {
    private static let frame = SpeechTrim.frameSamples

    private static func sine(frames: Int, amplitude: Float = 0.1) -> [Float] {
        return (0 ..< frames * SpeechTrimTests.frame).map { amplitude * sin(2.0 * Float.pi * 440.0 * Float($0) / 16000.0) }
    }

    private static func silence(frames: Int) -> [Float] {
        return [Float](repeating: 0.0, count: frames * SpeechTrimTests.frame)
    }

    /// Uniform noise at `decibels` dBFS RMS, the same every run.
    private static func noise(frames: Int, decibels: Float) -> [Float] {
        let amplitude = powf(10.0, decibels / 20.0) * sqrtf(3.0)
        var state: UInt32 = 12345
        return (0 ..< frames * SpeechTrimTests.frame).map { _ in
            state = state &* 1664525 &+ 1013904223
            return (Float(state) / Float(UInt32.max) * 2.0 - 1.0) * amplitude
        }
    }

    /// Silence sits at −120 dB, so the threshold is the −55 dB floor: the sine frames are kept with 7 frames before them,
    /// none after (the audio ends).
    func testFrameEnergyAndThreshold() {
        let audio = SpeechTrimTests.silence(frames: 20) + SpeechTrimTests.sine(frames: 10)
        XCTAssertEqual(SpeechTrim.keptRanges(of: audio), [13 * SpeechTrimTests.frame ..< 30 * SpeechTrimTests.frame])
        var trim = SpeechTrim()
        trim.append(audio)
        XCTAssertEqual(trim.speechSeconds, Double(17 * SpeechTrimTests.frame) / 16000.0, accuracy: 0.0001)
    }

    /// A quiet room for 8 s, then speech: the 10th percentile is the room, so the room is cut and the speech kept.
    func testQuietRoomThenSpeechKeepsTheSpeech() {
        let speechFrames = 50
        let audio = SpeechTrimTests.noise(frames: 267, decibels: -50.0) + SpeechTrimTests.sine(frames: speechFrames)
        var trim = SpeechTrim()
        trim.append(audio)
        XCTAssertEqual(trim.speechSeconds, 1.5 + 0.21, accuracy: 0.03)
        let ranges = trim.keptRanges()
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(ranges.first?.upperBound, audio.count)
    }

    func testIncrementalMatchesWhole() {
        let audio = SpeechTrimTests.silence(frames: 17) + SpeechTrimTests.sine(frames: 33) + SpeechTrimTests.silence(frames: 23) + SpeechTrimTests.sine(frames: 13) + [Float](repeating: 0.0, count: 200)
        var trim = SpeechTrim()
        var offset = 0
        for size in [100, 4000, 7, 12000, 999, 5000, audio.count] {
            let end = min(offset + size, audio.count)
            trim.append(Array(audio[offset ..< end]))
            offset = end
        }
        XCTAssertEqual(trim.keptRanges(), SpeechTrim.keptRanges(of: audio))
        XCTAssertEqual(trim.keptRanges().count, 2)
        // The speech cut at 1 s of kept audio.
        let limited = trim.keptRanges(limitSamples: 16000)
        XCTAssertEqual(limited.reduce(0) { $0 + $1.count }, 16000)
    }

    /// The dictation's verdicts hear the LATEST `languageWindow` of the speech (the owner, 2026-12-03): the kept ranges
    /// taken from the end, the earliest of them cut at its start.
    func testTheLatestKeptAudioIsTakenFromTheEnd() {
        let audio = SpeechTrimTests.silence(frames: 17) + SpeechTrimTests.sine(frames: 33) + SpeechTrimTests.silence(frames: 23) + SpeechTrimTests.sine(frames: 13) + SpeechTrimTests.silence(frames: 30)
        var trim = SpeechTrim()
        trim.append(audio)
        let all = trim.keptRanges()
        XCTAssertEqual(all.count, 2)
        let first = all[0]
        let last = all[1]
        // More than there is: all of it.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: 10_000_000), all)
        // Less than the last range: its end.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: 1000), [last.upperBound - 1000 ..< last.upperBound])
        // Exactly the last range.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: last.count), [last])
        // The last range and the end of the one before.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: last.count + 2000), [first.upperBound - 2000 ..< first.upperBound, last])
        // Nothing asked for, nothing kept.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: 0), [])
        XCTAssertEqual(SpeechTrim().latestKeptRanges(limitSamples: 16000), [])
        // The same as the first ones while all of it fits.
        XCTAssertEqual(trim.latestKeptRanges(limitSamples: first.count + last.count), trim.keptRanges(limitSamples: first.count + last.count))
    }

    /// The dictation asks after every buffer (`DictationCoordinator.scheduleVerdict`): each answer is the whole
    /// recording's so far, as if trimmed at once. Mixed levels with runs of digital silence (many equal energies at the
    /// 10th percentile) and pieces that split frames; the same every run.
    func testEveryAnswerAfterEachAppendIsTheWholeRecordingsSoFar() {
        var state: UInt32 = 2026
        func next() -> UInt32 {
            state = state &* 1664525 &+ 1013904223
            return state >> 8
        }
        var audio: [Float] = []
        for _ in 0 ..< 60 {
            let frames = Int(next() % 40) + 1
            switch next() % 4 {
            case 0:
                audio += SpeechTrimTests.silence(frames: frames)
            case 1:
                audio += SpeechTrimTests.noise(frames: frames, decibels: -60.0 + Float(next() % 20))
            default:
                audio += SpeechTrimTests.sine(frames: frames, amplitude: Float(next() % 100 + 1) / 400.0)
            }
        }
        var trim = SpeechTrim()
        var offset = 0
        var checks = 0
        while offset < audio.count {
            let end = min(audio.count, offset + Int(next() % 3000) + 1)
            trim.append(Array(audio[offset ..< end]))
            offset = end
            let heard = Array(audio[0 ..< end - end % SpeechTrim.frameSamples])
            let whole = SpeechTrim.keptRanges(of: heard)
            XCTAssertEqual(trim.keptRanges(), whole)
            XCTAssertEqual(trim.keptRanges(limitSamples: 16000), SpeechTrim.keptRanges(of: heard, limitSamples: 16000))
            XCTAssertEqual(trim.speechSeconds, Double(whole.reduce(0) { $0 + $1.count }) / 16000.0)
            XCTAssertEqual(trim.silenceAfterSpeechSeconds, whole.last.map { Double(heard.count - $0.upperBound) / 16000.0 })
            // One scan answers all three (the dictation asks after every buffer: the review of 5b2a585cd).
            let kept = trim.kept()
            XCTAssertEqual(kept.ranges, whole)
            XCTAssertEqual(kept.speechSeconds, trim.speechSeconds)
            XCTAssertEqual(kept.silenceAfterSpeechSeconds, trim.silenceAfterSpeechSeconds)
            checks += 1
        }
        XCTAssertGreaterThan(checks, 100)
    }

    func testSilenceAfterSpeech() {
        var trim = SpeechTrim()
        trim.append(SpeechTrimTests.silence(frames: 40))
        XCTAssertNil(trim.silenceAfterSpeechSeconds)
        XCTAssertEqual(trim.speechSeconds, 0.0)

        var speaking = SpeechTrim()
        speaking.append(SpeechTrimTests.sine(frames: 33) + SpeechTrimTests.silence(frames: 40))
        // 7 frames of margin after the speech count as kept.
        XCTAssertEqual(speaking.silenceAfterSpeechSeconds ?? -1.0, Double(33 * SpeechTrimTests.frame) / 16000.0, accuracy: 0.0001)
    }
}
