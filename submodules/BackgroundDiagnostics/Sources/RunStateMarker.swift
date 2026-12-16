import Foundation

/// The last known state of the process, written on every phase change or call change and, in a call, every 30 s. The next launch
/// reads it to say why the previous run ended: iOS gives no exit reason for a kill that is not a crash, so without this
/// a process that vanishes mid-call (r1215 CALL-04) leaves no trace. No user data: build, phase, flags and memory only.
public struct RunStateMarker: Codable, Equatable, Sendable {
    public var launchId: String
    public var build: String
    /// "launching" (until the first scene callback), "active", "inactive" or "background".
    public var phase: String
    public var inCall: Bool
    /// Set by `applicationWillTerminate`: the system's polite exit. A kill (jetsam, runningboard, force-quit) skips it.
    public var terminated: Bool
    /// Unix time of the last write.
    public var updatedAt: Double
    /// Unix time of the device's boot (a different value at the next launch means the device restarted).
    public var bootTime: Double
    public var footprintMB: Int?
    public var headroomMB: Int?
    public var lowPowerMode: Bool
    public var thermalState: Int

    public init(launchId: String, build: String, phase: String, inCall: Bool, terminated: Bool, updatedAt: Double, bootTime: Double, footprintMB: Int?, headroomMB: Int?, lowPowerMode: Bool, thermalState: Int) {
        self.launchId = launchId
        self.build = build
        self.phase = phase
        self.inCall = inCall
        self.terminated = terminated
        self.updatedAt = updatedAt
        self.bootTime = bootTime
        self.footprintMB = footprintMB
        self.headroomMB = headroomMB
        self.lowPowerMode = lowPowerMode
        self.thermalState = thermalState
    }
}

extension RunStateMarker {
    /// Unix time the device booted (`kern.boottime`), 0 when unreadable.
    public static func deviceBootTime() -> Double {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard unsafe sysctl(&mib, 2, &value, &size, nil, 0) == 0 else {
            return 0.0
        }
        return Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000.0
    }
}

/// When the in-call heartbeat write is due: every 30 s (720 atomic writes an hour at 5 s was too many for a diagnostic).
public enum RunStateHeartbeat {
    public static let interval: Double = 30.0

    /// `lastWrite` and `now` are on the same monotonic clock. Never written, or a clock that went backwards, is due.
    public static func isDue(lastWrite: Double?, now: Double) -> Bool {
        guard let lastWrite, lastWrite.isFinite, now.isFinite else {
            return true
        }
        let elapsed = now - lastWrite
        return elapsed < 0.0 || elapsed >= self.interval
    }
}

/// The one log line a launch writes about the run before it. The marker comes from a file, so every field is treated as
/// untrusted: nothing here traps on a corrupted value (non-finite or huge times, huge or negative counts, long strings).
public enum PreviousRunVerdict {
    /// How far kern.boottime may differ between two reads before the device counts as restarted. It moves when the wall
    /// clock is changed (network time, the user), so 5 s gave false "restarted" verdicts.
    public static let bootTimeTolerance: Double = 60.0

    /// Whole seconds between two times, clamped to 0...a year, nil when either time is not finite.
    static func ageSeconds(now: Double, updatedAt: Double) -> Int? {
        guard now.isFinite, updatedAt.isFinite else {
            return nil
        }
        let difference = (now - updatedAt).rounded()
        guard difference.isFinite else {
            return nil
        }
        let limit = 365.0 * 24.0 * 3600.0
        return Int(min(max(difference, 0.0), limit))
    }

    static func sanitized(_ value: String) -> String {
        let cleaned = value.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        return String(String.UnicodeScalarView(cleaned.prefix(64)))
    }

    public static func line(previous: RunStateMarker?, now: Double, bootTime: Double) -> String {
        guard let previous else {
            return "Previous run: no previous run state (first launch after install, or the file was lost)"
        }
        let build = self.sanitized(previous.build)
        let phase = self.sanitized(previous.phase)
        if previous.terminated {
            return "Previous run: exited through willTerminate (build \(build))"
        }
        if previous.bootTime.isFinite, bootTime.isFinite, abs(previous.bootTime - bootTime) > self.bootTimeTolerance {
            return "Previous run: device restarted since (last phase=\(phase), inCall=\(previous.inCall))"
        }
        let ageText = self.ageSeconds(now: now, updatedAt: previous.updatedAt).map { "\($0) s before this launch" } ?? "at an unreadable time"
        var text = "Previous run: no willTerminate, phase=\(phase) inCall=\(previous.inCall), last state \(ageText), build \(build)"
        if let footprint = previous.footprintMB {
            text += ", fp \(footprint) MB"
        }
        if let headroom = previous.headroomMB {
            text += ", headroom \(headroom) MB"
        }
        text += ", lowPower=\(previous.lowPowerMode) thermal=\(previous.thermalState)"
        if previous.inCall {
            text += ". Killed or force-quit during a call: not a normal suspension, check MetricKit exit counts and the call log"
        } else if previous.phase == "background" {
            text += ". Most likely suspended, then killed by the system (jetsam, memory pressure) or force-quit from the app switcher; a crash is possible too, check the crash reports"
        } else if previous.phase == "launching" {
            text += ". Ended before the first scene callback (killed during launch, or a crash)"
        } else {
            text += ". Killed or force-quit while in the foreground, or a crash: check the crash reports"
        }
        return text
    }
}

/// A small JSON file, written atomically. A missing or unreadable file reads as "no marker". Reads and writes go through
/// one serial utility queue, so the main thread never waits on the disk; only `saveAndWait` (willTerminate) blocks.
public final class RunStateMarkerStore: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "nanogram.run-state-marker", qos: .utility)

    public init(path: String) {
        self.path = path
    }

    private func read() -> RunStateMarker? {
        guard let data = FileManager.default.contents(atPath: self.path) else {
            return nil
        }
        return try? JSONDecoder().decode(RunStateMarker.self, from: data)
    }

    private func write(_ marker: RunStateMarker) {
        guard let data = try? JSONEncoder().encode(marker) else {
            return
        }
        try? data.write(to: URL(fileURLWithPath: self.path), options: .atomic)
    }

    /// Blocking read (tests, tools). The app uses `loadAsync`.
    public func load() -> RunStateMarker? {
        return self.queue.sync { self.read() }
    }

    /// Reads on the queue and calls `completion` there. Queued before any save, so it sees the previous run's file.
    public func loadAsync(_ completion: @escaping @Sendable (RunStateMarker?) -> Void) {
        self.queue.async {
            completion(self.read())
        }
    }

    /// The marker is built by the caller (on the main thread); the write happens on the queue.
    public func saveAsync(_ marker: RunStateMarker) {
        self.queue.async {
            self.write(marker)
        }
    }

    /// Returns after the write, and after every write queued before it. For `applicationWillTerminate` only.
    public func saveAndWait(_ marker: RunStateMarker) {
        self.queue.sync {
            self.write(marker)
        }
    }

    public func save(_ marker: RunStateMarker) {
        self.saveAndWait(marker)
    }
}
