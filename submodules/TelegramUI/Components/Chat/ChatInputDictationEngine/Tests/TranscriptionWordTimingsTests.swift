import Foundation
import XCTest
import ChatInputDictationEngine

/// Which word is being said at a playback time, and where each word is in the shown text.
final class TranscriptionWordTimingsTests: XCTestCase {
    private let timings = TranscriptionWordTimings(words: [
        TinyASRWord(text: "a,", start: 0.0, end: 0.4),
        TinyASRWord(text: "b", start: 0.5, end: 0.9),
        TinyASRWord(text: "c", start: 1.0, end: 1.3)
    ])

    func testPositionFollowsTheWords() {
        XCTAssertTrue(self.timings.position(at: -0.1) == (nil, 0))
        XCTAssertTrue(self.timings.position(at: 0.2) == (0, 0))
        // Between words the last one stays.
        XCTAssertTrue(self.timings.position(at: 0.45) == (0, 0))
        XCTAssertTrue(self.timings.position(at: 0.6) == (1, 1))
        XCTAssertTrue(self.timings.position(at: 1.25) == (2, 2))
        // Past the last word's end (+ 0.3 s): everything spoken, nothing current.
        XCTAssertTrue(self.timings.position(at: 1.7) == (nil, 3))
    }

    func testRangesInTheShownText() {
        XCTAssertEqual(self.timings.ranges(in: "a, b c"), [NSRange(location: 0, length: 2), NSRange(location: 3, length: 1), NSRange(location: 5, length: 1)])
        // Not this text (a translation, say): no highlighting.
        XCTAssertNil(self.timings.ranges(in: "x y z"))
    }

    func testRangesCountUTF16() {
        let timings = TranscriptionWordTimings(words: [TinyASRWord(text: "Привет,", start: 0.0, end: 0.4), TinyASRWord(text: "😀мир", start: 0.5, end: 0.9)])
        XCTAssertEqual(timings.ranges(in: "Привет, 😀мир"), [NSRange(location: 0, length: 7), NSRange(location: 8, length: 5)])
    }

    /// Khmer: each syllable is a word of its own, written without a space; the highlight follows the syllables.
    func testJoinedSyllablesGetTheirOwnRanges() {
        let timings = TranscriptionWordTimings(words: [TinyASRWord(text: "ក", start: 0.0, end: 0.1), TinyASRWord(text: "ខ", start: 0.1, end: 0.2, joinsPrevious: true)])
        XCTAssertEqual(timings.ranges(in: "កខ"), [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1)])
    }

    func testCodableRoundTrip() throws {
        let data = try JSONEncoder().encode(self.timings)
        XCTAssertEqual(try JSONDecoder().decode(TranscriptionWordTimings.self, from: data), self.timings)
        XCTAssertEqual(self.timings.startMilliseconds, [0, 500, 1000])
        XCTAssertEqual(self.timings.endMilliseconds, [400, 900, 1300])
    }
}

/// Playback used to poll the position 30 times a second while a transcript was highlighted (in the background too,
/// with the screen off). It now sleeps until the next word.
final class TranscriptionWordTimingsNextChangeTests: XCTestCase {
    private let timings = TranscriptionWordTimings(words: [
        TinyASRWord(text: "a", start: 0.0, end: 0.4),
        TinyASRWord(text: "b", start: 0.5, end: 0.9),
        TinyASRWord(text: "b2", start: 0.5, end: 0.95),
        TinyASRWord(text: "c", start: 1.0, end: 1.3)
    ])

    func testNextChangeIsTheNextWordStart() {
        XCTAssertEqual(self.timings.nextChange(after: -0.5), 0.0)
        XCTAssertEqual(self.timings.nextChange(after: 0.2), 0.5)
        // Two words starting together count as one change.
        XCTAssertEqual(self.timings.nextChange(after: 0.5), 1.0)
        XCTAssertEqual(self.timings.nextChange(after: 0.7), 1.0)
    }

    func testAfterTheLastWordTheTailEndsItAndThenNothingChanges() {
        guard let tailEnd = self.timings.nextChange(after: 1.1) else {
            return XCTFail("the highlight still has to go")
        }
        XCTAssertEqual(tailEnd, 1.6, accuracy: 0.01)
        XCTAssertNil(self.timings.nextChange(after: 1.7))
        XCTAssertNil(TranscriptionWordTimings(words: []).nextChange(after: 0.0))
    }

    func testThePositionHoldsUntilTheNextChangeAndChangesThere() {
        for step in 0 ..< 41 {
            // A grid of whole milliseconds, so the probes below are not rounding artefacts.
            let time = Double(step * 50 - 250) / 1000.0
            let current = self.timings.position(at: time)
            if let next = self.timings.nextChange(after: time) {
                XCTAssertGreaterThan(next, time)
                // The tail ends at an open bound: the wake comes 1 ms after it, never before.
                let probe = max(time, min((time + next) / 2.0, next - 0.002))
                let before = self.timings.position(at: probe)
                XCTAssertTrue(before == current, "no change before \(next) (from \(time))")
                let after = self.timings.position(at: next)
                XCTAssertFalse(after == current, "a change at \(next) (from \(time))")
            } else {
                XCTAssertTrue(current == (nil, 4))
            }
        }
    }
}
