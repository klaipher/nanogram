import XCTest
@testable import BatchVideoRendering

/// A fake clock: callbacks every 1/rate s (with jitter), a decoder that keeps two frames ready and can stall.
private struct Simulation {
    var linkRate: Double
    var contentFps: Double
    var seconds: Double = 10.0
    var jitter: Double = 0.0004
    /// Callbacks in [start, end) cannot refill the buffer (decode hitch).
    var hitches: [(start: Double, end: Double)] = []
    var clipFrames: Int = 1_000_000
    
    /// Returns the shown frames' content times (index / fps) and the callback times.
    func run() -> (shown: [(callback: Double, frameIndex: Int)], dropped: Int) {
        var timeline = GifPlaybackTimeline()
        var buffer: [(Int, GifPlaybackTimeline.Frame)] = []
        var nextDecode = 0
        let duration = 1.0 / contentFps
        var shown: [(Double, Int)] = []
        var dropped = 0
        var seed: UInt64 = 7
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let callbackCount = Int(seconds * linkRate)
        for n in 0 ..< callbackCount {
            let now = 100.0 + Double(n) / linkRate + (random() * 2.0 - 1.0) * jitter
            let relative = now - 100.0
            let isHitch = hitches.contains(where: { relative >= $0.start && relative < $0.end })
            if !isHitch {
                while buffer.count < 2 {
                    let index = nextDecode
                    nextDecode += 1
                    buffer.append((index, GifPlaybackTimeline.Frame(pts: Double(index % clipFrames) * duration, duration: duration)))
                }
            }
            if let selection = timeline.select(frames: buffer.map { $0.1 }, at: now) {
                dropped += selection.index
                shown.append((relative, buffer[selection.index].0))
                buffer.removeFirst(selection.index + 1)
            }
        }
        return (shown, dropped)
    }
}

final class GifPlaybackTimelineTests: XCTestCase {
    func testContentSpeedIsExactAtAnyLinkRate() {
        for linkRate in [30.0, 60.0, 120.0] {
            for fps in [12.0, 20.0, 24.0, 25.0, 30.0, 60.0] {
                if fps > linkRate {
                    continue
                }
                var simulation = Simulation(linkRate: linkRate, contentFps: fps)
                simulation.seconds = 10.0
                let result = simulation.run()
                guard let last = result.shown.last else {
                    XCTFail("nothing shown at \(linkRate) Hz, \(fps) fps")
                    continue
                }
                // The frame the content is at after `last.callback` seconds is callback * fps; within one frame
                // (plus the link's own refresh for a frame that is not yet due).
                let expected = last.callback * fps
                XCTAssertEqual(Double(last.frameIndex), expected, accuracy: 1.0 + fps / linkRate, "\(linkRate) Hz, \(fps) fps")
            }
        }
    }
    
    func testSurvivesDecodeHitches() {
        for (linkRate, fps) in [(30.0, 24.0), (30.0, 25.0), (60.0, 30.0), (30.0, 60.0 / 2.0), (120.0, 20.0)] {
            var simulation = Simulation(linkRate: linkRate, contentFps: fps)
            simulation.hitches = [(2.0, 2.1), (5.0, 5.1), (7.5, 7.6)]
            let result = simulation.run()
            guard let last = result.shown.last else {
                XCTFail("nothing shown")
                continue
            }
            XCTAssertEqual(Double(last.frameIndex), last.callback * fps, accuracy: 1.0 + fps / linkRate + 0.0, "\(linkRate) Hz, \(fps) fps with hitches")
        }
    }
    
    func testSixtyFpsContentOnAThirtyHertzLinkDropsFramesButKeepsSpeed() {
        var simulation = Simulation(linkRate: 30.0, contentFps: 60.0)
        let result = simulation.run()
        XCTAssertGreaterThan(result.dropped, 100)
        if let last = result.shown.last {
            XCTAssertEqual(Double(last.frameIndex), last.callback * 60.0, accuracy: 3.0)
        }
    }
    
    func testLoopKeepsTheTimeline() {
        var simulation = Simulation(linkRate: 30.0, contentFps: 24.0)
        simulation.clipFrames = 48
        let result = simulation.run()
        guard let last = result.shown.last else {
            XCTFail("nothing shown")
            return
        }
        XCTAssertEqual(Double(last.frameIndex), last.callback * 24.0, accuracy: 2.0)
    }
    
    func testLongStallRestartsInsteadOfPlayingFast() {
        var timeline = GifPlaybackTimeline()
        let frames = (0 ..< 2).map { GifPlaybackTimeline.Frame(pts: Double($0) / 24.0, duration: 1.0 / 24.0) }
        XCTAssertEqual(timeline.select(frames: frames, at: 0.0), .init(index: 0))
        XCTAssertEqual(timeline.select(frames: [frames[1]], at: 30.0), .init(index: 0))
        // The timeline restarted at 30 s: the next frame is due 1/24 s later, not already.
        XCTAssertNil(timeline.select(frames: [GifPlaybackTimeline.Frame(pts: 2.0 / 24.0, duration: 1.0 / 24.0)], at: 30.01))
    }
    
    func testNothingBufferedShowsNothing() {
        var timeline = GifPlaybackTimeline()
        XCTAssertNil(timeline.select(frames: [], at: 1.0))
    }
    
    func testLinkRateFollowsTheFastestContent() {
        XCTAssertEqual(BatchVideoRenderingContext.linkFramesPerSecond(contentFramesPerSecond: nil), 30)
        XCTAssertEqual(BatchVideoRenderingContext.linkFramesPerSecond(contentFramesPerSecond: 24.0), 30)
        XCTAssertEqual(BatchVideoRenderingContext.linkFramesPerSecond(contentFramesPerSecond: 30.0), 30)
        XCTAssertEqual(BatchVideoRenderingContext.linkFramesPerSecond(contentFramesPerSecond: 60.0), 60)
    }
    
    func testSanitizedFrame() {
        let frame = GifPlaybackTimeline.sanitizedFrame(pts: .nan, duration: .nan)
        XCTAssertEqual(frame.pts, 0.0)
        XCTAssertEqual(frame.duration, 1.0 / 30.0, accuracy: 1e-9)
    }
}
