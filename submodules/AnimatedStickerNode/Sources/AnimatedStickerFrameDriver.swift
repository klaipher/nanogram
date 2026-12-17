import Foundation
import SwiftSignalKit
import Display

/// The one clock that ticks every playing `DefaultAnimatedStickerNodeImpl` (owner decision 2026-12-02).
///
/// Since 2026-12-17 the clock is the app's shared display link by default (`AnimatedStickerClock.displayLink`): one tick
/// per display refresh, on which each due sticker advances when its own next frame time (its rate's grid, as below) is
/// at or before the link's target timestamp. Stickers keep their own rates and phases, a late refresh fires a sticker
/// once, and every due sticker of a tick goes to the main thread in one block, as with the timer. The link asks the
/// system for 30 Hz while no sticker runs above 30 fps and 60 Hz otherwise (never 15 Hz: the link does not run below 30 Hz), is
/// added while a sticker plays and removed when none does (no idle wake-ups), and in Low Power Mode or at a serious
/// thermal state each sticker shows every second frame of its own clock (the animation keeps its speed). The GCD timer
/// below is the previous clock, kept behind `AnimatedStickerClock.timer` (Debug Settings ▸ "Stickers: clock").
///
/// The timer clock, as it was written:
///
/// Each sticker used to run its own repeating timer on the decode queue, and every fire sent its frame to the main thread
/// on its own: N stickers on screen cost N decode-queue wake-ups and N main-thread wake-ups per frame period. Here one
/// GCD timer on the decode queue wakes at the next frame time of any sticker (`AnimatedStickerFrameSchedule`), takes the
/// due stickers' frames (decoded ahead, off the main thread, as before), sends them to the main thread in one block and
/// then decodes each sticker's next frame. On the main thread their renderers' off-main work goes out and comes back in
/// one hop each too (`AnimationRenderHopBatch`).
///
/// It runs only while at least one sticker plays: a paused, stopped or off-screen sticker has no playback here, and with
/// none the timer is not armed. In the background (audio can keep the app running) nothing ticks; on return each
/// sticker goes on from the frame it showed, one interval later, as the old timers did when they were parked.
final class AnimatedStickerFrameDriver {
    /// A sticker's registration: what the node holds while it plays. `invalidate` (any thread) stops its frames, and so
    /// does its release: the node's holder is its only owner, the driver keeps it weakly. A node can go while its play()
    /// block still waits on the decode queue; the playback that block registers then dies with the block's reference to
    /// the holder, where a strong reference here kept it ticking and decoding for the life of the app (review W1).
    final class Playback {
        fileprivate let id: Int
        private weak var driver: AnimatedStickerFrameDriver?
        private let isValidValue = Atomic<Bool>(value: true)

        fileprivate var isValid: Bool {
            return self.isValidValue.with { $0 }
        }

        fileprivate init(id: Int, driver: AnimatedStickerFrameDriver?) {
            self.id = id
            self.driver = driver
        }

        deinit {
            self.invalidate()
        }

        func invalidate() {
            if !self.isValidValue.swap(false) {
                return
            }
            self.driver?.remove(id: self.id)
        }
    }

    /// A due sticker's part of a tick, on the decode queue: its frame (nil when there is none), as the work to do on the
    /// main thread with the tick's render batch.
    typealias TakeFrame = () -> ((AnimationRenderHopBatch?) -> Void)?

    private struct Registration {
        /// Weak: see `Playback`.
        weak var playback: Playback?
        let takeFrame: TakeFrame
        /// After the frames went to the main thread: decodes the sticker's next frame.
        let prepareNextFrame: () -> Void
        /// Display-link clock: drops this many frames of the sticker's sequence (without decoding them where the source
        /// can), so it keeps its speed at half the rate under Low Power Mode or thermal pressure, and after a late tick or
        /// on a slow link. Nil for none.
        let skipFrames: ((Int) -> Void)?
        /// Asked on the decode queue before each tick: whether the source passes frames without decoding them now (a video
        /// sticker's cache can become complete while it plays). Nil: the answer given when it was added stays.
        let canCatchUp: (() -> Bool)?
    }

    /// A display link the driver asked for, as the driver sees it. `invalidate` stops it, on the main thread.
    protocol ClockLink: AnyObject {
        func invalidate()
    }

    /// Makes a display link at `framesPerSecond` (30 or 60) whose handler runs on the main thread once per tick with the
    /// target timestamp of the refresh, in nanoseconds of uptime. Tests replace it.
    typealias LinkFactory = (_ framesPerSecond: Int, _ handler: @escaping (UInt64) -> Void) -> ClockLink

    private final class SharedLink: ClockLink {
        private let link: SharedDisplayLinkDriver.Link

        init(framesPerSecond: Int, handler: @escaping (UInt64) -> Void) {
            self.link = SharedDisplayLinkDriver.shared.add(framesPerSecond: .fps(framesPerSecond), { _ in
                let target: UInt64
                if let timestamp = SharedDisplayLinkDriver.shared.lastTargetTimestamp, timestamp.isFinite, timestamp > 0.0 {
                    target = UInt64(timestamp * 1_000_000_000.0)
                } else {
                    target = DispatchTime.now().uptimeNanoseconds
                }
                handler(target)
            })
            self.link.isPaused = false
        }

        func invalidate() {
            self.link.isPaused = true
            self.link.invalidate()
        }
    }

    /// The default link factory: the app's shared display link.
    static let sharedLinkFactory: LinkFactory = { framesPerSecond, handler in
        return SharedLink(framesPerSecond: framesPerSecond, handler: handler)
    }

    /// The display link of the driver, main thread only: at most one, at the rate the driver last asked for.
    private final class LinkHost {
        private var link: ClockLink?
        private var framesPerSecond: Int?

        func apply(framesPerSecond: Int?, factory: LinkFactory, handler: @escaping (UInt64) -> Void) {
            assert(Thread.isMainThread)
            if framesPerSecond == self.framesPerSecond {
                return
            }
            self.framesPerSecond = framesPerSecond
            self.link?.invalidate()
            self.link = nil
            if let framesPerSecond {
                self.link = factory(framesPerSecond, handler)
            }
        }

        deinit {
            let link = self.link
            if Thread.isMainThread {
                link?.invalidate()
            } else {
                Queue.mainQueue().async {
                    link?.invalidate()
                }
            }
        }
    }

    private let queue: Queue
    private var schedule = AnimatedStickerFrameSchedule()
    private var registrations: [Int: Registration] = [:]
    private var nextId: Int = 0
    private var timer: DispatchSourceTimer?
    private var armedDeadline: UInt64?
    private var isInBackground = false
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []

    private let clockProvider: () -> AnimatedStickerClock
    private let rateDivisorProvider: () -> Int
    private let linkFactory: LinkFactory
    /// The clock the stickers that play now were started on; read again when the first sticker starts after none played.
    private var activeClock: AnimatedStickerClock
    private let linkHost = LinkHost()
    /// The newest link target not yet handled, nanoseconds of uptime: link events that arrive while the queue is busy
    /// join into one tick.
    private let pendingTarget = Atomic<UInt64?>(value: nil)
    private var linkFramesPerSecond: Int?
    /// When the next frame of any sticker is due, nanoseconds of uptime, as the decode queue last knew it (nil: nothing
    /// plays). The main thread reads it to leave a refresh alone when nothing is due, instead of waking the decode queue.
    private let nextDue = Atomic<UInt64?>(value: nil)

    /// - Parameters:
    ///   - didEnterBackground: posted when the app leaves (`UIApplication.didEnterBackgroundNotification`): nothing ticks.
    ///   - willEnterForeground: posted when it comes back: the stickers go on, each one interval from then.
    ///   - clock: which clock new playback starts on; default the process-wide choice.
    ///   - rateDivisor: 2 to halve the display-link rates (Low Power Mode, thermal pressure), else 1; default from `ProcessInfo`.
    ///     Re-read when the system posts a power-state or thermal-state notification on `notificationCenter`.
    init(queue: Queue, didEnterBackground: Notification.Name, willEnterForeground: Notification.Name, notificationCenter: NotificationCenter = .default, clock: @escaping () -> AnimatedStickerClock = { AnimatedStickerClock.processWide }, rateDivisor: @escaping () -> Int = { AnimatedStickerClockPolicy.currentRateDivisor }, linkFactory: @escaping LinkFactory = AnimatedStickerFrameDriver.sharedLinkFactory) {
        self.queue = queue
        self.notificationCenter = notificationCenter
        self.clockProvider = clock
        self.rateDivisorProvider = rateDivisor
        self.linkFactory = linkFactory
        self.activeClock = clock()
        self.schedule.catchesUp = self.activeClock == .displayLink
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification, AnimationFrameHalvingPolicy.didChangeNotification] {
            self.observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: nil, using: { [weak self] _ in
                guard let self else {
                    return
                }
                self.queue.async {
                    self.updateRateDivisor()
                    self.rearm()
                }
            }))
        }
        self.observers.append(notificationCenter.addObserver(forName: didEnterBackground, object: nil, queue: nil, using: { [weak self] _ in
            guard let self else {
                return
            }
            self.queue.async {
                self.isInBackground = true
                self.rearm()
            }
        }))
        self.observers.append(notificationCenter.addObserver(forName: willEnterForeground, object: nil, queue: nil, using: { [weak self] _ in
            guard let self else {
                return
            }
            self.queue.async {
                self.isInBackground = false
                self.schedule.restart(now: DispatchTime.now().uptimeNanoseconds)
                self.rearm()
            }
        }))
    }

    deinit {
        for observer in self.observers {
            self.notificationCenter.removeObserver(observer)
        }
        self.timer?.cancel()
    }

    /// Starts a sticker's frames, on the decode queue: the first one interval after now (`repeats` false: that one only).
    /// `canCatchUp`: a late tick may advance the sticker by the frames it missed (its source passes frames without decoding).
    /// `canCatchUpNow`: asked before each tick, for a source whose answer changes (see `Registration.canCatchUp`).
    func add(framesPerSecond: Int, repeats: Bool, canCatchUp: Bool = true, canCatchUpNow: (() -> Bool)? = nil, takeFrame: @escaping TakeFrame, prepareNextFrame: @escaping () -> Void, skipFrames: ((Int) -> Void)? = nil) -> Playback {
        assert(self.queue.isCurrent())
        if self.schedule.isEmpty {
            // Nothing played: the clock choice and the power state are read again.
            self.activeClock = self.clockProvider()
            self.schedule.catchesUp = self.activeClock == .displayLink
            self.updateRateDivisor()
        }
        self.nextId += 1
        let id = self.nextId
        let playback = Playback(id: id, driver: self)
        self.registrations[id] = Registration(playback: playback, takeFrame: takeFrame, prepareNextFrame: prepareNextFrame, skipFrames: skipFrames, canCatchUp: canCatchUpNow)
        self.schedule.add(id: id, framesPerSecond: framesPerSecond, repeats: repeats, canCatchUp: canCatchUp, now: DispatchTime.now().uptimeNanoseconds)
        self.rearm()
        return playback
    }

    /// Tests, on the queue: whether the clock waits for a frame time (false: parked): the timer is armed, or the display
    /// link is wanted.
    var isArmedForTesting: Bool {
        assert(self.queue.isCurrent())
        return self.armedDeadline != nil || self.linkFramesPerSecond != nil
    }

    /// The divisor of the stickers' rates now (1, or 2 under power saving). The timer clock never halves.
    private func updateRateDivisor() {
        let divisor = self.activeClock == .displayLink ? self.rateDivisorProvider() : 1
        self.schedule.setRateDivisor(divisor, now: DispatchTime.now().uptimeNanoseconds)
    }

    private func remove(id: Int) {
        self.queue.async {
            self.registrations.removeValue(forKey: id)
            self.schedule.remove(id: id)
            self.rearm()
        }
    }

    /// Points the timer at the next frame time, or parks it when nothing plays or the app is in the background.
    private func rearm() {
        switch self.activeClock {
        case .timer:
            self.setLink(framesPerSecond: nil)
            self.rearmTimer()
        case .displayLink:
            self.parkTimer()
            let _ = self.nextDue.swap(self.schedule.nextDeadline())
            let wanted = self.isInBackground ? nil : self.schedule.highestRate.map { AnimatedStickerClockPolicy.linkFramesPerSecond(highestRate: $0) }
            self.setLink(framesPerSecond: wanted)
        }
    }

    private func parkTimer() {
        if self.armedDeadline != nil || self.timer != nil {
            self.armedDeadline = nil
            self.timer?.schedule(deadline: .distantFuture, leeway: .nanoseconds(0))
        }
    }

    /// Display-link clock: asks the main thread for the link at `framesPerSecond`, or for none.
    private func setLink(framesPerSecond: Int?) {
        if framesPerSecond == self.linkFramesPerSecond {
            return
        }
        self.linkFramesPerSecond = framesPerSecond
        let host = self.linkHost
        let factory = self.linkFactory
        Queue.mainQueue().async { [weak self] in
            host.apply(framesPerSecond: framesPerSecond, factory: factory, handler: { target in
                self?.linkFired(target: target)
            })
        }
    }

    /// Main thread: one refresh. Events that pile up while the decode queue is busy become one tick, at the newest target.
    private func linkFired(target: UInt64) {
        if !AnimatedStickerFrameDriver.isAnythingDue(nextDue: self.nextDue.with { $0 }, target: target) {
            return
        }
        if self.pendingTarget.swap(target) != nil {
            return
        }
        self.queue.async { [weak self] in
            guard let self, let target = self.pendingTarget.swap(nil) else {
                return
            }
            if self.activeClock != .displayLink {
                return
            }
            self.tick(now: target)
        }
    }

    /// Whether a refresh at `target` can find a sticker due, given the next frame time the decode queue published (nil:
    /// nothing plays). A halved 30 fps sticker or a 24 fps one on a 30 Hz link leaves most refreshes with nothing to do.
    static func isAnythingDue(nextDue: UInt64?, target: UInt64) -> Bool {
        guard let nextDue else {
            return false
        }
        return nextDue <= target &+ AnimatedStickerFrameSchedule.tolerance
    }

    private func rearmTimer() {
        let deadline = self.isInBackground ? nil : self.schedule.nextDeadline()
        if deadline == self.armedDeadline {
            return
        }
        self.armedDeadline = deadline
        let timer: DispatchSourceTimer
        if let current = self.timer {
            timer = current
        } else {
            timer = DispatchSource.makeTimerSource(queue: self.queue.queue)
            timer.setEventHandler(handler: { [weak self] in
                self?.tick()
            })
            self.timer = timer
            timer.schedule(deadline: .distantFuture, leeway: .nanoseconds(0))
            timer.resume()
        }
        if let deadline {
            // Frames are visible: no leeway, as the per-sticker timers had none.
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline), leeway: .nanoseconds(0))
        } else {
            timer.schedule(deadline: .distantFuture, leeway: .nanoseconds(0))
        }
    }

    /// The clock choice changed while stickers play (Debug Settings): switches at the next tick. Every sticker's next frame
    /// then comes one interval from now, as after the background.
    private func applyClockChange() {
        let wanted = self.clockProvider()
        if wanted == self.activeClock {
            return
        }
        self.activeClock = wanted
        self.schedule.catchesUp = wanted == .displayLink
        self.updateRateDivisor()
        self.schedule.restart(now: DispatchTime.now().uptimeNanoseconds)
    }

    private func tick(now: UInt64? = nil) {
        if now == nil {
            self.armedDeadline = nil
        }
        if self.isInBackground {
            return
        }
        self.applyClockChange()
        if (self.activeClock == .displayLink && now == nil) || (self.activeClock == .timer && now != nil) {
            // The clock changed under the event that brought us here: the new clock's own event ticks next.
            self.rearm()
            return
        }
        let divisor = self.schedule.rateDivisor
        if self.activeClock == .displayLink {
            for (id, registration) in self.registrations {
                if let canCatchUp = registration.canCatchUp {
                    self.schedule.setCanCatchUp(id: id, canCatchUp())
                }
            }
        }
        let due = self.schedule.takeDueFrames(now: now ?? DispatchTime.now().uptimeNanoseconds)
        var mainWork: [(AnimationRenderHopBatch?) -> Void] = []
        var fired: [(registration: Registration, skipAfter: Int)] = []
        for item in due {
            guard let registration = self.registrations[item.id] else {
                self.schedule.remove(id: item.id)
                continue
            }
            // Stopped on the main thread after this tick began, or released: its removal is on the way.
            guard let playback = registration.playback, playback.isValid else {
                continue
            }
            // Only a repeating sticker skips: a one-shot (a first frame, a still) shows exactly the frame it was asked for.
            // Frames beyond the divisor's are the ones a late tick or a slow link left behind; the divisor's own are
            // passed right after the frame is taken, before the next one is decoded.
            if item.repeats && item.advance > divisor {
                registration.skipFrames?(item.advance - divisor)
            }
            if let work = registration.takeFrame() {
                mainWork.append(work)
            }
            fired.append((registration, item.repeats && divisor > 1 ? divisor - 1 : 0))
        }
        // A one-shot's registration goes with its only frame (its playback stays with the node, as the old timer did).
        for item in due where !self.schedule.contains(id: item.id) {
            self.registrations.removeValue(forKey: item.id)
        }
        if !mainWork.isEmpty {
            Queue.mainQueue().async {
                let batch = AnimationRenderHopBatch()
                for work in mainWork {
                    work(batch)
                }
                batch.flush()
            }
        }
        for item in fired {
            if item.skipAfter > 0 {
                item.registration.skipFrames?(item.skipAfter)
            }
            item.registration.prepareNextFrame()
        }
        self.rearm()
    }
}

/// The renderers' off-main work for the frames of one driver tick, and their main-thread completions, sent as one hop to
/// each render queue and one back, instead of one of each per sticker. Main thread only; `flush` once the tick's frames
/// were handed to their renderers.
final class AnimationRenderHopBatch {
    private var groups: [(queue: Queue, works: [() -> () -> Void])] = []

    /// `work` runs on `queue` and returns what to do on the main thread.
    func add(queue: Queue, _ work: @escaping () -> () -> Void) {
        assert(Thread.isMainThread)
        if let index = self.groups.firstIndex(where: { $0.queue === queue }) {
            self.groups[index].works.append(work)
        } else {
            self.groups.append((queue, [work]))
        }
    }

    func flush() {
        assert(Thread.isMainThread)
        let groups = self.groups
        self.groups = []
        for group in groups {
            let works = group.works
            group.queue.async {
                let completions = works.map { $0() }
                Queue.mainQueue().async {
                    for completion in completions {
                        completion()
                    }
                }
            }
        }
    }
}
