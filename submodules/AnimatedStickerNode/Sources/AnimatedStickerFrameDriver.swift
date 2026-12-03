import Foundation
import SwiftSignalKit

/// The one timer that ticks every playing `DefaultAnimatedStickerNodeImpl` (owner decision 2026-12-02).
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

    /// - Parameters:
    ///   - didEnterBackground: posted when the app leaves (`UIApplication.didEnterBackgroundNotification`): nothing ticks.
    ///   - willEnterForeground: posted when it comes back: the stickers go on, each one interval from then.
    init(queue: Queue, didEnterBackground: Notification.Name, willEnterForeground: Notification.Name, notificationCenter: NotificationCenter = .default) {
        self.queue = queue
        self.notificationCenter = notificationCenter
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
    func add(framesPerSecond: Int, repeats: Bool, takeFrame: @escaping TakeFrame, prepareNextFrame: @escaping () -> Void) -> Playback {
        assert(self.queue.isCurrent())
        self.nextId += 1
        let id = self.nextId
        let playback = Playback(id: id, driver: self)
        self.registrations[id] = Registration(playback: playback, takeFrame: takeFrame, prepareNextFrame: prepareNextFrame)
        self.schedule.add(id: id, framesPerSecond: framesPerSecond, repeats: repeats, now: DispatchTime.now().uptimeNanoseconds)
        self.rearm()
        return playback
    }

    /// Tests, on the queue: whether the timer waits for a frame time (false: parked).
    var isArmedForTesting: Bool {
        assert(self.queue.isCurrent())
        return self.armedDeadline != nil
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

    private func tick() {
        self.armedDeadline = nil
        if self.isInBackground {
            return
        }
        let due = self.schedule.takeDue(now: DispatchTime.now().uptimeNanoseconds)
        var mainWork: [(AnimationRenderHopBatch?) -> Void] = []
        var fired: [Registration] = []
        for id in due {
            guard let registration = self.registrations[id] else {
                self.schedule.remove(id: id)
                continue
            }
            // Stopped on the main thread after this tick began, or released: its removal is on the way.
            guard let playback = registration.playback, playback.isValid else {
                continue
            }
            if let work = registration.takeFrame() {
                mainWork.append(work)
            }
            fired.append(registration)
        }
        // A one-shot's registration goes with its only frame (its playback stays with the node, as the old timer did).
        for id in due where !self.schedule.contains(id: id) {
            self.registrations.removeValue(forKey: id)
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
        for registration in fired {
            registration.prepareNextFrame()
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
