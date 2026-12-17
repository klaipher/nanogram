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
    /// Behind by more than this (the tile was not drawn, the app was suspended): the timeline restarts at `now`
    /// instead of playing fast to catch up.
    static let resyncThreshold: Double = 0.5
    
    struct Selection: Equatable {
        /// Frames before `index` are dropped, the frame at `index` is shown.
        var index: Int
    }
    
    private(set) var last: (due: Double, frame: Frame)?
    
    /// The frames per second of the content, from the last shown frame.
    var contentFramesPerSecond: Double? {
        guard let last = self.last, last.frame.duration > 0.0 else {
            return nil
        }
        return 1.0 / last.frame.duration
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
    
    mutating func select(frames: [Frame], at now: Double) -> Selection? {
        guard let first = frames.first else {
            return nil
        }
        guard let last = self.last else {
            self.last = (now, first)
            return Selection(index: 0)
        }
        var due = last.due + GifPlaybackTimeline.step(from: last.frame, to: first)
        if now + GifPlaybackTimeline.tolerance < due {
            return nil
        }
        var index = 0
        while index + 1 < frames.count {
            let nextDue = due + GifPlaybackTimeline.step(from: frames[index], to: frames[index + 1])
            if nextDue <= now + GifPlaybackTimeline.tolerance {
                due = nextDue
                index += 1
            } else {
                break
            }
        }
        if now - due > GifPlaybackTimeline.resyncThreshold {
            due = now
        }
        self.last = (due, frames[index])
        return Selection(index: index)
    }
}
