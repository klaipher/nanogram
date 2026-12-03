import Foundation

/// The speech in a recording, by energy (the integration guide, §5): the audio in 30 ms frames, each frame's energy in
/// dB, kept when above the 10th-percentile frame energy + 12 dB (at least −55 dB), with 200 ms (7 frames) of margin on
/// each side; the kept frames joined are the speech tinylid hears, and their length is the "speech seconds" every rule
/// counts in. Incremental over one recording (16 kHz mono): the threshold is recomputed over all frames so far at
/// every query, and a partial trailing frame waits for its rest. The frames' energies are also kept in order as they
/// come, so a query reads the percentile instead of sorting them all again: the dictation asks after every buffer, on
/// the main queue, and sorting made a 5-minute dictation's asking quadratic (1.4 s of CPU in all on the host M4, against
/// 0.1 s now; `testEveryAnswerAfterEachAppendIsTheWholeRecordingsSoFar` holds the answers the same). Each query still
/// scans every frame so far, so the dictation asks once a buffer, for all it needs (`kept()`). Values only.
public struct SpeechTrim {
    public static let frameSamples = 480
    public static let marginFrames = 7
    public static let percentile = 0.10
    public static let aboveQuiet = 12.0
    public static let floorDecibels = -55.0

    /// Each full frame's energy, dB.
    public private(set) var energies: [Double] = []
    /// `energies` in ascending order.
    private var sortedEnergies: [Double] = []
    private var pending: [Float] = []

    public init() {
    }

    public mutating func append(_ samples: [Float]) {
        guard !samples.isEmpty else {
            return
        }
        self.pending += samples
        let frame = SpeechTrim.frameSamples
        var offset = 0
        while self.pending.count - offset >= frame {
            let energy = SpeechTrim.energy(self.pending[offset ..< offset + frame])
            self.energies.append(energy)
            self.sortedEnergies.insert(energy, at: SpeechTrim.insertionIndex(of: energy, in: self.sortedEnergies))
            offset += frame
        }
        if offset > 0 {
            self.pending.removeFirst(offset)
        }
    }

    /// The kept audio as sample ranges in order, cut at `limitSamples` of kept audio.
    public func keptRanges(limitSamples: Int? = nil) -> [Range<Int>] {
        guard let quiet = SpeechTrim.quiet(sorted: self.sortedEnergies) else {
            return []
        }
        return SpeechTrim.ranges(self.energies, quiet: quiet, limitSamples: limitSamples)
    }

    /// The last `limitSamples` of the kept audio as sample ranges in order: the latest ranges, the earliest of them cut
    /// at its start. What the dictation's verdicts hear (`DictationCoordinator`, the owner's rule of 2026-12-03).
    public func latestKeptRanges(limitSamples: Int) -> [Range<Int>] {
        return SpeechTrim.latest(self.keptRanges(), limitSamples: limitSamples)
    }

    /// The kept audio's length.
    public var speechSeconds: Double {
        return SpeechTrim.seconds(of: self.keptRanges())
    }

    /// The time since the last kept frame ended (its margin included); nil before any speech.
    public var silenceAfterSpeechSeconds: Double? {
        return self.silence(after: self.keptRanges())
    }

    /// `keptRanges()`, `speechSeconds` and `silenceAfterSpeechSeconds` from one scan of the frames (each of them scans
    /// them all): what the dictation asks after every buffer (`DictationCoordinator.scheduleVerdict`; the review of
    /// 5b2a585cd, which found three scans a buffer).
    public struct Kept: Equatable {
        public var ranges: [Range<Int>]
        public var speechSeconds: Double
        public var silenceAfterSpeechSeconds: Double?
    }

    public func kept() -> Kept {
        let ranges = self.keptRanges()
        return Kept(ranges: ranges, speechSeconds: SpeechTrim.seconds(of: ranges), silenceAfterSpeechSeconds: self.silence(after: ranges))
    }

    private static func seconds(of ranges: [Range<Int>]) -> Double {
        let samples = ranges.reduce(0) { $0 + $1.count }
        return Double(samples) / Double(DictationAudioStore.sampleRate)
    }

    private func silence(after ranges: [Range<Int>]) -> Double? {
        guard let last = ranges.last else {
            return nil
        }
        let end = self.energies.count * SpeechTrim.frameSamples
        return Double(end - last.upperBound) / Double(DictationAudioStore.sampleRate)
    }

    /// The kept ranges of a whole recording (its full frames).
    public static func keptRanges(of samples: [Float], limitSamples: Int? = nil) -> [Range<Int>] {
        let frame = SpeechTrim.frameSamples
        var energies: [Double] = []
        energies.reserveCapacity(samples.count / frame)
        var offset = 0
        while samples.count - offset >= frame {
            energies.append(SpeechTrim.energy(samples[offset ..< offset + frame]))
            offset += frame
        }
        guard let quiet = SpeechTrim.quiet(sorted: energies.sorted()) else {
            return []
        }
        return SpeechTrim.ranges(energies, quiet: quiet, limitSamples: limitSamples)
    }

    /// The last `limitSamples` of `ranges` (in order), the earliest kept one cut at its start.
    static func latest(_ ranges: [Range<Int>], limitSamples: Int) -> [Range<Int>] {
        var remaining = limitSamples
        var result: [Range<Int>] = []
        for range in ranges.reversed() {
            guard remaining > 0 else {
                break
            }
            if range.count <= remaining {
                result.append(range)
                remaining -= range.count
            } else {
                result.append(range.upperBound - remaining ..< range.upperBound)
                remaining = 0
            }
        }
        return result.reversed()
    }

    private static func energy(_ frame: ArraySlice<Float>) -> Double {
        var sum: Double = 0.0
        for sample in frame {
            sum += Double(sample) * Double(sample)
        }
        return 10.0 * log10(sum / Double(frame.count) + 1e-12)
    }

    /// Where `value` goes in `sorted` to keep it ascending: after any equal ones.
    private static func insertionIndex(of value: Double, in sorted: [Double]) -> Int {
        var lower = 0
        var upper = sorted.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sorted[middle] <= value {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    /// The 10th-percentile energy of `sorted` (ascending); nil when there are none.
    private static func quiet(sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else {
            return nil
        }
        return sorted[Int(Double(sorted.count - 1) * SpeechTrim.percentile)]
    }

    private static func ranges(_ energies: [Double], quiet: Double, limitSamples: Int?) -> [Range<Int>] {
        guard !energies.isEmpty else {
            return []
        }
        let threshold = max(quiet + SpeechTrim.aboveQuiet, SpeechTrim.floorDecibels)
        var kept = [Bool](repeating: false, count: energies.count)
        for index in energies.indices where energies[index] > threshold {
            let from = max(0, index - SpeechTrim.marginFrames)
            let to = min(energies.count - 1, index + SpeechTrim.marginFrames)
            for marked in from ... to {
                kept[marked] = true
            }
        }
        var result: [Range<Int>] = []
        // Nil: no limit.
        var remaining = limitSamples
        var start: Int?
        for index in 0 ... energies.count {
            let isKept = index < energies.count && kept[index]
            if isKept, start == nil {
                start = index
            } else if !isKept, let first = start {
                start = nil
                let lower = first * SpeechTrim.frameSamples
                var upper = index * SpeechTrim.frameSamples
                if let left = remaining {
                    upper = min(upper, lower + left)
                }
                if upper > lower {
                    result.append(lower ..< upper)
                    remaining = remaining.map { $0 - (upper - lower) }
                }
                if let left = remaining, left <= 0 {
                    break
                }
            }
        }
        return result
    }
}
