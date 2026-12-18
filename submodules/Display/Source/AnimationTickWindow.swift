import Foundation
import UIKit

struct AnimationTickWindow {
    private(set) var frameCount = 0
    private(set) var hitchSeconds = 0.0
    private(set) var slowBatches = 0
    private(set) var peakCallbacks = 0
    private var activeSeconds = 0.0
    private var worstGap = 0.0
    private var peakWork = 0.0
    private var intervalsOverBudget = 0
    private var previous: Double?
    private var previousDuration = 0.0
    private var nextReport = 0.0

    var millisecondsPerSecond: Double {
        activeSeconds > 0 ? 1000 * hitchSeconds / activeSeconds : 0
    }

    mutating func pause() {
        previous = nil
    }

    mutating func record(timestamp: Double, expected: Double, work: Double, callbacks: Int) {
        guard timestamp.isFinite, expected.isFinite, expected > 0 else {
            pause()
            return
        }
        if let previous {
            let gap = timestamp - previous
            if gap > 0, gap < 1 {
                activeSeconds += gap
                frameCount += 1
                worstGap = max(worstGap, gap)
                if gap > previousDuration * 1.5 {
                    hitchSeconds += gap - previousDuration
                    intervalsOverBudget += 1
                }
            }
        }
        previous = timestamp
        previousDuration = expected
        peakCallbacks = max(peakCallbacks, callbacks)
        if work.isFinite {
            peakWork = max(peakWork, work)
            if work >= 0.005 {
                slowBatches += 1
            }
        }
    }

    mutating func takeReport(at timestamp: Double) -> AnimationTickWindow? {
        guard activeSeconds >= 5, timestamp >= nextReport else {
            return nil
        }
        let result = self
        self = AnimationTickWindow()
        nextReport = timestamp + 60
        previous = result.previous
        previousDuration = result.previousDuration
        return result
    }

    func summary(power: SystemEnergyConditions) -> String {
        return String(format: "UIClock shared intervals=%ld activeS=%.2f late=%ld gapMsPerS=%.2f maxGapMs=%.2f batches5ms=%ld maxBatchMs=%.2f peakClients=%ld lowPower=%d thermal=%ld", frameCount, activeSeconds, intervalsOverBudget, millisecondsPerSecond, worstGap * 1000, slowBatches, peakWork * 1000, peakCallbacks, power.isLowPowerModeEnabled ? 1 : 0, power.thermalState.rawValue)
    }
}

func makeAnimationDisplayLink(scene: UIWindowScene?, target: AnyObject, selector: Selector) -> CADisplayLink {
    if #available(iOS 27.0, *) {
        if let link = scene?.displayLink(target: target, selector: selector) {
            return link
        }
    } else if let link = scene?.screen.displayLink(withTarget: target, selector: selector) {
        return link
    }
    return CADisplayLink(target: target, selector: selector)
}

func listDecelerationRate(maximum: Int, reduced: Bool) -> CAFrameRateRange? {
    guard !reduced, maximum > 60 else {
        return nil
    }
    let rate = Float(min(120, maximum))
    return CAFrameRateRange(minimum: 30, maximum: rate, preferred: rate)
}
