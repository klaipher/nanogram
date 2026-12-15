import Foundation

/// The last known state of the process, written on every phase change and, in a call, every few seconds. The next launch
/// reads it to say why the previous run ended: iOS gives no exit reason for a kill that is not a crash, so without this
/// a process that vanishes mid-call (r1215 CALL-04) leaves no trace. No user data: build, phase, flags and memory only.
public struct RunStateMarker: Codable, Equatable, Sendable {
    public var launchId: String
    public var build: String
    /// "launching", "active", "inactive" or "background".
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
        guard sysctl(&mib, 2, &value, &size, nil, 0) == 0 else {
            return 0.0
        }
        return Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000.0
    }
}

/// The one log line a launch writes about the run before it.
public enum PreviousRunVerdict {
    public static func line(previous: RunStateMarker?, now: Double, bootTime: Double) -> String {
        guard let previous else {
            return "Previous run: no previous run state (first launch of this build, or the file was lost)"
        }
        if previous.terminated {
            return "Previous run: exited through willTerminate (build \(previous.build))"
        }
        if abs(previous.bootTime - bootTime) > 5.0 {
            return "Previous run: device restarted since (last phase=\(previous.phase), inCall=\(previous.inCall))"
        }
        let age = max(0, Int((now - previous.updatedAt).rounded()))
        var text = "Previous run: ended without willTerminate, phase=\(previous.phase) inCall=\(previous.inCall), last state \(age) s before this launch, build \(previous.build)"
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
            text += ". Most likely suspended, then killed by the system (jetsam, memory pressure) or force-quit from the app switcher"
        } else {
            text += ". Killed or force-quit while in the foreground without a crash report"
        }
        return text
    }
}

/// A small JSON file, written atomically. A missing or unreadable file reads as "no marker".
public final class RunStateMarkerStore: @unchecked Sendable {
    private let path: String
    private let lock = NSLock()

    public init(path: String) {
        self.path = path
    }

    public func load() -> RunStateMarker? {
        guard let data = FileManager.default.contents(atPath: self.path) else {
            return nil
        }
        return try? JSONDecoder().decode(RunStateMarker.self, from: data)
    }

    public func save(_ marker: RunStateMarker) {
        guard let data = try? JSONEncoder().encode(marker) else {
            return
        }
        self.lock.lock()
        defer { self.lock.unlock() }
        try? data.write(to: URL(fileURLWithPath: self.path), options: .atomic)
    }
}
