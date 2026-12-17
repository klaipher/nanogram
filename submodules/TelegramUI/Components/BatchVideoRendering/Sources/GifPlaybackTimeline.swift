import Foundation

/// Decides which decoded frame of a GIF tile to show at a display link callback, so that the content plays at its
/// own speed at any link rate. The ideal time of every frame follows from the frames' pts (not from when the
/// callbacks happened to come), a frame that is late is shown at the next callback and the frames that are also due by
/// then are dropped.
struct GifPlaybackTimeline {
    struct Frame: Equatable {
        var pts: Double
        var duration: Double
    }
    
    /// A callback a little earlier than a frame's ideal time still shows it: a 30 fps GIF on a 30 Hz link is due every
    /// 33.3 ms and the callbacks come 33.3 ms +- a fraction of a millisecond apart.
    static let tolerance: Double = 0.002
    /// Part of the link's interval a frame may be early at a callback: a frame is shown at the callback nearest to its
    /// ideal time, so a clip whose frames land between two callbacks is off by at most this much either way, and a
    /// callback that comes a few milliseconds off (a late wake) does not hold the frame for a whole refresh.
    static let toleranceOfLinkInterval: Double = 0.4
    
    /// The tolerance for a link that fires every `linkInterval` seconds.
    static func tolerance(linkInterval: Double) -> Double {
        guard linkInterval.isFinite, linkInterval > 0.0 else {
            return GifPlaybackTimeline.tolerance
        }
        return max(GifPlaybackTimeline.tolerance, GifPlaybackTimeline.toleranceOfLinkInterval * linkInterval)
    }
    /// Behind by more than this (the tile was not drawn, the app was suspended): the timeline restarts at `now`
    /// instead of playing fast to catch up.
    static let resyncThreshold: Double = 0.5
    
    struct Selection: Equatable {
        /// Frames before `index` are dropped, the frame at `index` is shown.
        var index: Int
    }
    
    private(set) var last: (due: Double, frame: Frame)?
    /// The durations of the last shown frames: the content's rate is their median, so one odd frame (or a clip whose frames
    /// alternate around a threshold) does not change it.
    private var recentDurations: [Double] = []
    private static let durationWindow = 32
    
    /// The frames per second of the content: the median duration of the frames shown lately (a loop's worth, at most 32).
    var contentFramesPerSecond: Double? {
        if self.recentDurations.isEmpty {
            return nil
        }
        let sorted = self.recentDurations.sorted()
        let median = sorted[sorted.count / 2]
        guard median > 0.0 else {
            return nil
        }
        return 1.0 / median
    }
    
    private mutating func recordShown(_ frame: Frame) {
        self.recentDurations.append(frame.duration)
        if self.recentDurations.count > GifPlaybackTimeline.durationWindow {
            self.recentDurations.removeFirst(self.recentDurations.count - GifPlaybackTimeline.durationWindow)
        }
    }
    
    /// A frame's timing with values that cannot break the timeline (NaN, infinity, a zero duration).
    static func sanitizedFrame(pts: Double, duration: Double) -> Frame {
        return Frame(pts: pts.isFinite ? pts : 0.0, duration: duration.isFinite && duration > 0.0 ? duration : 1.0 / 30.0)
    }
    
    private static func step(from previous: Frame, to next: Frame) -> Double {
        let difference = next.pts - previous.pts
        if difference < 0.0 {
            // The clip looped.
            return previous.duration
        }
        return difference
    }
    
    /// - Parameter canDrop: whether late frames may be dropped. Compressed samples (a passthrough reader: the display
    ///   layer decodes them) must all be shown in order, as each depends on the ones before it: when frames are late the
    ///   next one is shown and the timeline starts again from `now`, so the content slows for a moment instead.
    /// - Parameter tolerance: how early a callback may be and still show a frame (`tolerance(linkInterval:)`).
    mutating func select(frames: [Frame], at now: Double, canDrop: Bool = true, tolerance: Double = GifPlaybackTimeline.tolerance) -> Selection? {
        guard let first = frames.first else {
            return nil
        }
        guard let last = self.last else {
            self.last = (now, first)
            self.recordShown(first)
            return Selection(index: 0)
        }
        var due = last.due + GifPlaybackTimeline.step(from: last.frame, to: first)
        if now + tolerance < due {
            return nil
        }
        var index = 0
        while index + 1 < frames.count {
            let nextDue = due + GifPlaybackTimeline.step(from: frames[index], to: frames[index + 1])
            if nextDue <= now + tolerance {
                due = nextDue
                index += 1
            } else {
                break
            }
        }
        if !canDrop && index > 0 {
            index = 0
            due = now
        }
        if now - due > GifPlaybackTimeline.resyncThreshold {
            due = now
        }
        self.last = (due, frames[index])
        self.recordShown(frames[index])
        return Selection(index: index)
    }
}

/// The rate of the shared display link of the GIF tiles: 30 Hz while every tile's content is 30 fps or less, 60 Hz
/// otherwise. A link is made again for a new rate, so the rate changes only when the content has asked for the other one
/// for a whole second (clips whose frame times sit around 1/30.5 s must not make a new link every frame); the first
/// content rate decides at once.
struct GifLinkRatePolicy {
    static let threshold: Double = 30.5
    static let holdTime: Double = 1.0
    
    private(set) var rate: Int = 30
    private var isDecided = false
    private var pending: (rate: Int, since: Double)?
    
    /// The rate to run at, given the highest content rate of the tiles (nil: none known yet) at `now` (seconds).
    mutating func update(contentFramesPerSecond: Double?, now: Double) -> Int {
        guard let contentFramesPerSecond else {
            return self.rate
        }
        let wanted = contentFramesPerSecond > GifLinkRatePolicy.threshold ? 60 : 30
        if !self.isDecided {
            self.isDecided = true
            self.rate = wanted
            self.pending = nil
        } else if wanted == self.rate {
            self.pending = nil
        } else if let pending = self.pending, pending.rate == wanted {
            if now - pending.since >= GifLinkRatePolicy.holdTime {
                self.rate = wanted
                self.pending = nil
            }
        } else {
            self.pending = (wanted, now)
        }
        return self.rate
    }
}
