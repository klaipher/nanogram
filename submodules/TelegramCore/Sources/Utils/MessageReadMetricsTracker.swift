import Foundation
import SwiftSignalKit
import Postbox

/// One read (a phase) per post in view. It ends 300 ms after the post left the view (back within them, it goes on), at
/// the 5-minute cap or when the screen stops being active (the app leaves, another screen covers it); becoming active
/// again starts new ones. Under 300 ms in view is not sent. At the cap a post still in view starts its next read only
/// if the user is active (input in the last 15 s, the window after which active time stops); otherwise it is parked:
/// an idle screen sends one row per post, and the user's next input starts a new read.
public final class MessageReadMetricsTracker {
    public struct VisibleMessageEntry {
        public let messageId: EngineMessage.Id
        public let visibleTopPx: CGFloat
        public let visibleBottomPx: CGFloat
        public let postHeightPx: CGFloat
        public let viewportHeightPx: CGFloat
        public let attribution: EngineFeedAttribution?
        /// The shown parts, when they are not the one span from `visibleTopPx` to `visibleBottomPx` (nil).
        public let visibleRanges: [Range<CGFloat>]?

        public init(messageId: EngineMessage.Id, visibleTopPx: CGFloat, visibleBottomPx: CGFloat, postHeightPx: CGFloat, viewportHeightPx: CGFloat, attribution: EngineFeedAttribution? = nil, visibleRanges: [Range<CGFloat>]? = nil) {
            self.messageId = messageId
            self.visibleTopPx = visibleTopPx
            self.visibleBottomPx = visibleBottomPx
            self.postHeightPx = postHeightPx
            self.viewportHeightPx = viewportHeightPx
            self.attribution = attribution
            self.visibleRanges = visibleRanges
        }
    }

    private enum PhaseState {
        case tracking
        /// Out of view for under 300 ms: its time stopped, a return continues it.
        case graceEnd
    }

    private static let kGracePeriod: Double = 0.3
    private static let kMinViewTimeMs: Int = 300
    static let kUserActivityTimeout: Double = 15.0
    static let kMaxPhaseDuration: Double = 300.0
    // Nanogram: time is split exactly at the activity cutoff (see `activeTime`) and ticked on every activity report and
    // phase end, so only the 5-minute cap needs a timer: one, armed for the earliest cap of a read in view
    // (`capDeadline`; owner decision 2026-12-02). It was a 0.1 s heartbeat upstream (10 main-thread wake-ups a second
    // while a channel is open), then 1 s.

    /// Monotonic: a step of the wall clock is no time in view.
    private static func now() -> Double {
        return ProcessInfo.processInfo.systemUptime
    }

    private struct TrackingPhase {
        let viewId: Int64
        let messageId: EngineMessage.Id
        let attribution: EngineFeedAttribution?
        let phaseStartTime: Double
        var state: PhaseState = .tracking

        /// Seconds, summed unrounded.
        var totalViewTime: Double = 0.0
        var activeViewTime: Double = 0.0
        /// The union of the post's pixels in view during the phase, as disjoint sorted spans.
        var seenRanges: [Range<CGFloat>] = []
        var postHeightPx: CGFloat = 0.0
        var viewportHeightPx: CGFloat = 0.0

        var lastTickTime: Double?
        var graceTimer: SwiftSignalKit.Timer?

        init(entry: VisibleMessageEntry, now: Double) {
            self.viewId = Int64.random(in: Int64.min ... Int64.max)
            self.messageId = entry.messageId
            self.attribution = entry.attribution
            self.phaseStartTime = now
            self.lastTickTime = now
            self.updateSeenRange(entry)
        }

        mutating func updateSeenRange(_ entry: VisibleMessageEntry) {
            var merged: [Range<CGFloat>] = []
            let shown = entry.visibleRanges ?? [entry.visibleTopPx ..< max(entry.visibleTopPx, entry.visibleBottomPx)]
            for range in (self.seenRanges + shown).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = merged.last, last.upperBound >= range.lowerBound {
                    merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else {
                    merged.append(range)
                }
            }
            self.seenRanges = merged
            self.postHeightPx = entry.postHeightPx
            self.viewportHeightPx = entry.viewportHeightPx
        }

        /// The part of `lastTick ..< now` before the user went inactive (`activeUntil`: the activity timeout after the
        /// last activity).
        private static func activeTime(lastTick: Double, now: Double, activeUntil: Double) -> Double {
            return max(0.0, min(now, activeUntil) - lastTick)
        }

        /// Adds the time since the last tick; `stop` stops counting until the phase is tracked again.
        mutating func tick(now: Double, activeUntil: Double, stop: Bool = false) {
            if let lastTick = self.lastTickTime {
                self.totalViewTime += now - lastTick
                self.activeViewTime += TrackingPhase.activeTime(lastTick: lastTick, now: now, activeUntil: activeUntil)
            }
            self.lastTickTime = stop ? nil : now
        }

        func buildMetric(surface: EngineFeedSurface?) -> TelegramMessageReadMetric? {
            let timeInViewMs = Int((self.totalViewTime * 1000.0).rounded())
            guard timeInViewMs >= kMinViewTimeMs, self.postHeightPx > 0.0, self.viewportHeightPx > 0.0 else {
                return nil
            }
            let heightToViewportRatio = Double(self.postHeightPx / self.viewportHeightPx)
            let seenHeight = self.seenRanges.reduce(CGFloat.zero) { total, range in
                total + max(0, min(self.postHeightPx, range.upperBound) - max(0, range.lowerBound))
            }
            let seenRangeRatio = min(1, Double(seenHeight / self.postHeightPx))
            return TelegramMessageReadMetric(
                id: self.viewId,
                messageId: self.messageId,
                timeInViewMs: timeInViewMs,
                activeTimeInViewMs: Int((self.activeViewTime * 1000.0).rounded()),
                heightToViewportRatio: heightToViewportRatio,
                seenRangeRatio: seenRangeRatio,
                attribution: self.attribution,
                surface: surface
            )
        }
    }

    private let pipe = ValuePipe<TelegramMessageReadMetric>()
    public var completedMetrics: Signal<TelegramMessageReadMetric, NoError> {
        return self.pipe.signal()
    }

    private var phases: [EngineMessage.Id: TrackingPhase] = [:]
    /// The last update's entries: the posts in view, whose new phases a return to the screen or the cap starts.
    private var visibleEntries: [VisibleMessageEntry] = []
    /// In view, read to the cap while the user was idle: no read until the next input, the post leaving the view or the
    /// screen.
    private var parked = Set<EngineMessage.Id>()
    private var isActive: Bool = true
    private var lastActivityTime: Double = MessageReadMetricsTracker.now()
    /// Fires once, at `heartbeatDeadline`: the earliest cap of a read in view.
    private var heartbeatTimer: SwiftSignalKit.Timer?
    private var heartbeatDeadline: Double?

    private let surface: EngineFeedSurface?
    private let maxPhaseDuration: Double
    private let userActivityTimeout: Double

    public convenience init(surface: EngineFeedSurface? = nil) {
        self.init(surface: surface, maxPhaseDuration: MessageReadMetricsTracker.kMaxPhaseDuration, userActivityTimeout: MessageReadMetricsTracker.kUserActivityTimeout)
    }

    /// Tests shorten the cap and the activity window.
    init(surface: EngineFeedSurface?, maxPhaseDuration: Double, userActivityTimeout: Double = MessageReadMetricsTracker.kUserActivityTimeout) {
        self.surface = surface
        self.maxPhaseDuration = maxPhaseDuration
        self.userActivityTimeout = userActivityTimeout
    }

    /// When time stops counting as active: the activity timeout after the user's last input.
    private var activeUntil: Double {
        return self.lastActivityTime + self.userActivityTimeout
    }

    /// When the first of the reads started at `phaseStartTimes` reaches the cap; nil without reads.
    static func capDeadline(phaseStartTimes: [Double], maxPhaseDuration: Double) -> Double? {
        return phaseStartTimes.min().map { $0 + maxPhaseDuration }
    }

    /// The armed cap timer's deadline (tests).
    var heartbeatDeadlineForTesting: Double? {
        return self.heartbeatTimer == nil ? nil : self.heartbeatDeadline
    }

    deinit {
        self.finalizeAll()
    }

    public func finalizeAll() {
        for metric in self.endAllPhases() {
            self.pipe.putNext(metric)
        }
    }

    /// Ends every phase now, as the screen going away does, and returns their metrics instead of sending them through
    /// `completedMetrics`: an owner that is going away (a deinit) can no longer receive them there.
    public func endAllPhases() -> [TelegramMessageReadMetric] {
        let now = MessageReadMetricsTracker.now()
        let metrics = Array(self.phases.keys).compactMap { self.endPhase(messageId: $0, now: now) }
        // Nothing is tracked now: this only stops the timer (it never arms one, which a deinit could not do).
        self.updateHeartbeat()
        return metrics
    }

    public func updateVisibleMessages(_ entries: [VisibleMessageEntry]) {
        assert(Queue.mainQueue().isCurrent())
        self.visibleEntries = entries
        guard self.isActive else { return }

        let now = MessageReadMetricsTracker.now()
        let visibleIds = Set(entries.map { $0.messageId })
        self.parked.formIntersection(visibleIds)
        for (messageId, phase) in self.phases where phase.state == .tracking && !visibleIds.contains(messageId) {
            self.beginGraceEnd(messageId: messageId, now: now)
        }
        for entry in entries where !self.parked.contains(entry.messageId) {
            if let phase = self.phases[entry.messageId], phase.attribution != entry.attribution {
                self.finalizePhase(messageId: entry.messageId, now: now)
            }
            if var phase = self.phases[entry.messageId] {
                if phase.state == .graceEnd {
                    phase.graceTimer?.invalidate()
                    phase.graceTimer = nil
                    phase.state = .tracking
                    phase.lastTickTime = now
                }
                phase.updateSeenRange(entry)
                self.phases[entry.messageId] = phase
            } else {
                self.phases[entry.messageId] = TrackingPhase(entry: entry, now: now)
            }
        }
        self.updateHeartbeat()
    }

    public func reportUserActivity() {
        assert(Queue.mainQueue().isCurrent())
        let now = MessageReadMetricsTracker.now()
        // Account the time up to now against the previous activity before moving it (Nanogram).
        for (messageId, phase) in self.phases where phase.state == .tracking {
            var phase = phase
            phase.tick(now: now, activeUntil: self.activeUntil)
            self.phases[messageId] = phase
        }
        self.lastActivityTime = now
        if !self.parked.isEmpty {
            self.parked.removeAll()
            self.updateVisibleMessages(self.visibleEntries)
        }
    }

    /// Inactive (the app left, the screen is hidden or covered): the reads under way end and are sent now. Active
    /// again: the posts of the last update start new ones at once, and the screen opening counts as the user's input.
    public func setIsActive(_ isActive: Bool) {
        assert(Queue.mainQueue().isCurrent())
        guard self.isActive != isActive else { return }
        self.isActive = isActive
        self.parked.removeAll()
        if isActive {
            self.lastActivityTime = MessageReadMetricsTracker.now()
            self.updateVisibleMessages(self.visibleEntries)
        } else {
            self.finalizeAll()
        }
    }

    /// Arms the one timer for the earliest cap of a read in view, or stops it when nothing is tracked. An unchanged
    /// deadline keeps the armed timer. Called once at the end of each entry point (an update, a tick, a grace end,
    /// ending all reads), after the phases changed.
    private func updateHeartbeat() {
        let startTimes = self.phases.values.compactMap { $0.state == .tracking ? $0.phaseStartTime : nil }
        let deadline = MessageReadMetricsTracker.capDeadline(phaseStartTimes: startTimes, maxPhaseDuration: self.maxPhaseDuration)
        if self.heartbeatTimer != nil, deadline == self.heartbeatDeadline {
            return
        }
        self.heartbeatTimer?.invalidate()
        self.heartbeatTimer = nil
        self.heartbeatDeadline = deadline
        guard let deadline else {
            return
        }
        // Automatic leeway: up to 1 s at the 5-minute cap, the precision the 1 s heartbeat had.
        let timer = SwiftSignalKit.Timer(timeout: max(0.0, deadline - MessageReadMetricsTracker.now()), repeat: false, completion: { [weak self] in
            self?.heartbeatTick()
        }, queue: Queue.mainQueue())
        self.heartbeatTimer = timer
        timer.start()
    }

    private func heartbeatTick() {
        self.heartbeatTimer = nil
        self.heartbeatDeadline = nil
        let now = MessageReadMetricsTracker.now()
        for (messageId, phase) in self.phases where phase.state == .tracking {
            var phase = phase
            phase.tick(now: now, activeUntil: self.activeUntil)
            self.phases[messageId] = phase
            if (now - phase.phaseStartTime) >= self.maxPhaseDuration {
                self.finalizePhase(messageId: messageId, now: now)
                // Still in view: its next phase starts now if the user is active, else it is parked until the next input.
                if now - self.lastActivityTime >= self.userActivityTimeout {
                    self.parked.insert(messageId)
                } else if let entry = self.visibleEntries.first(where: { $0.messageId == messageId }) {
                    self.phases[messageId] = TrackingPhase(entry: entry, now: now)
                }
            }
        }
        self.updateHeartbeat()
    }

    private func beginGraceEnd(messageId: EngineMessage.Id, now: Double) {
        guard var phase = self.phases[messageId] else { return }
        phase.tick(now: now, activeUntil: self.activeUntil, stop: true)
        phase.state = .graceEnd
        let timer = SwiftSignalKit.Timer(timeout: MessageReadMetricsTracker.kGracePeriod, repeat: false, completion: { [weak self] in
            guard let self, self.phases[messageId]?.state == .graceEnd else { return }
            self.finalizePhase(messageId: messageId, now: MessageReadMetricsTracker.now())
            self.updateHeartbeat()
        }, queue: Queue.mainQueue())
        phase.graceTimer = timer
        self.phases[messageId] = phase
        timer.start()
    }

    private func endPhase(messageId: EngineMessage.Id, now: Double) -> TelegramMessageReadMetric? {
        guard var phase = self.phases.removeValue(forKey: messageId) else { return nil }
        phase.graceTimer?.invalidate()
        phase.tick(now: now, activeUntil: self.activeUntil, stop: true)
        return phase.buildMetric(surface: self.surface)
    }

    private func finalizePhase(messageId: EngineMessage.Id, now: Double) {
        if let metric = self.endPhase(messageId: messageId, now: now) {
            self.pipe.putNext(metric)
        }
    }
}
