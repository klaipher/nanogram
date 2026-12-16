public import Foundation
import Darwin

// CPU and energy numbers from the kernel's own counters, for the iPhone app and the watch app (one source: the
// phone's EnergyNumbers module and the watch target both compile this file). Pure parts first, the sampler last.

/// Process-lifetime counters at one moment. Optional where a device or OS does not report the counter.
public struct EnergyCounters: Equatable, Sendable {
    public var cpuUserSeconds: Double
    public var cpuSystemSeconds: Double
    /// TASK_POWER_INFO_V2 task_energy (Apple silicon only).
    public var taskEnergyNanojoules: UInt64?
    /// proc_pid_rusage RUSAGE_INFO_V4 ri_billed_energy.
    public var billedEnergyNanojoules: UInt64?
    public var instructions: UInt64?
    public var cycles: UInt64?
    public var diskWriteBytes: UInt64?
    /// Package idle wake-ups plus interrupt wake-ups.
    public var wakeups: UInt64?
    /// Memory footprint now (`ri_phys_footprint`). A gauge, not a counter: never summed into totals.
    public var footprintBytes: UInt64?
    /// The largest footprint of the process's life (`ri_lifetime_max_phys_footprint`, the same kernel ledger as
    /// `task_vm_info.ledger_phys_footprint_peak`, the critical log's `Memory …: peak`). Never summed into totals.
    public var peakFootprintBytes: UInt64?

    public init(cpuUserSeconds: Double = 0, cpuSystemSeconds: Double = 0, taskEnergyNanojoules: UInt64? = nil, billedEnergyNanojoules: UInt64? = nil, instructions: UInt64? = nil, cycles: UInt64? = nil, diskWriteBytes: UInt64? = nil, wakeups: UInt64? = nil, footprintBytes: UInt64? = nil, peakFootprintBytes: UInt64? = nil) {
        self.cpuUserSeconds = cpuUserSeconds
        self.cpuSystemSeconds = cpuSystemSeconds
        self.taskEnergyNanojoules = taskEnergyNanojoules
        self.billedEnergyNanojoules = billedEnergyNanojoules
        self.instructions = instructions
        self.cycles = cycles
        self.diskWriteBytes = diskWriteBytes
        self.wakeups = wakeups
        self.footprintBytes = footprintBytes
        self.peakFootprintBytes = peakFootprintBytes
    }

    /// The counters of a process at exec: every counter exists and is 0.
    public static let zero = EnergyCounters(taskEnergyNanojoules: 0, billedEnergyNanojoules: 0, instructions: 0, cycles: 0, diskWriteBytes: 0, wakeups: 0)
}

/// One reading of the two clocks a window is measured with.
public struct EnergyClockReading: Equatable, Sendable {
    /// Seconds on a clock that keeps running while the device sleeps (`CLOCK_MONOTONIC_RAW`, `mach_continuous_time`):
    /// a window's wall-clock length. It does not step with the time of day.
    public var wall: Double
    /// Seconds on a clock that stops while the device sleeps (`CLOCK_UPTIME_RAW`, the clock of
    /// `ProcessInfo.systemUptime`; a window measured on it alone leaves device sleep out).
    public var awake: Double

    public init(wall: Double, awake: Double) {
        self.wall = wall
        self.awake = awake
    }

    public static func now() -> EnergyClockReading {
        return EnergyClockReading(
            wall: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000.0,
            awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
        )
    }
}

/// What the app was doing, to split a window's wall-clock time.
public enum EnergyActivity: String, Codable, Sendable, CaseIterable {
    /// On screen.
    case foreground
    /// In the background with something keeping it running: a background task, audio, location, a push's window
    /// (the phone app: its database writes are enabled).
    case backgroundAwake
    /// In the background with nothing keeping it running: iOS suspends it, and the device may sleep. A short wakeup
    /// that takes no background time also counts here.
    case suspended

    /// The phone app's activity from its wakeup state (`SharedWakeupManager`): on screen, else in the background with
    /// or without something that keeps writes enabled.
    public static func app(inForeground: Bool, holdsBackgroundTime: Bool) -> EnergyActivity {
        if inForeground {
            return .foreground
        }
        return holdsBackgroundTime ? .backgroundAwake : .suspended
    }
}

/// What the process used while it was in each activity: CPU seconds, wake-ups and logical disk writes. The totals alone
/// cannot say whether 1638 wake-ups a minute are the screen being on or a background task; this can.
public struct EnergyActivityCounters: Codable, Equatable, Sendable {
    public var cpuSeconds: Double = 0
    public var wakeups: UInt64 = 0
    public var diskWriteBytes: UInt64 = 0

    public init(cpuSeconds: Double = 0, wakeups: UInt64 = 0, diskWriteBytes: UInt64 = 0) {
        self.cpuSeconds = cpuSeconds
        self.wakeups = wakeups
        self.diskWriteBytes = diskWriteBytes
    }
}

/// Splits the growth of the process counters between readings by the activity the app was in until the later reading.
public struct EnergyActivityCounterSplit: Sendable {
    public private(set) var byActivity: [EnergyActivity: EnergyActivityCounters] = [:]
    private var last: EnergyCounters?

    public init() {
    }

    /// `now` was read when `activity` (the one that ended, or the current one on a report) had lasted since the
    /// previous call. A counter that went down (never within one process) adds nothing.
    public mutating func attribute(_ now: EnergyCounters, to activity: EnergyActivity?) {
        defer {
            self.last = now
        }
        guard let last = self.last, let activity else {
            return
        }
        func grew(_ a: UInt64?, _ b: UInt64?) -> UInt64 {
            guard let a, let b, a >= b else {
                return 0
            }
            return a - b
        }
        var entry = self.byActivity[activity] ?? EnergyActivityCounters()
        entry.cpuSeconds += max(0, (now.cpuUserSeconds + now.cpuSystemSeconds) - (last.cpuUserSeconds + last.cpuSystemSeconds))
        entry.wakeups &+= grew(now.wakeups, last.wakeups)
        entry.diskWriteBytes &+= grew(now.diskWriteBytes, last.diskWriteBytes)
        self.byActivity[activity] = entry
    }

    public func lines() -> [String] {
        return EnergyActivity.allCases.compactMap { activity in
            guard let entry = self.byActivity[activity] else {
                return nil
            }
            return "\(activity.rawValue): CPU \(energyDecimal(entry.cpuSeconds)) s, wake-ups \(entry.wakeups), disk writes \(entry.diskWriteBytes / 1024) KB"
        }
    }
}

/// Wall-clock seconds per activity.
public struct EnergyActivitySeconds: Codable, Equatable, Sendable {
    public var foreground: Double
    public var backgroundAwake: Double
    public var suspended: Double

    public init(foreground: Double = 0, backgroundAwake: Double = 0, suspended: Double = 0) {
        self.foreground = foreground
        self.backgroundAwake = backgroundAwake
        self.suspended = suspended
    }

    public var total: Double {
        return self.foreground + self.backgroundAwake + self.suspended
    }

    public mutating func add(_ seconds: Double, to activity: EnergyActivity) {
        switch activity {
        case .foreground:
            self.foreground += seconds
        case .backgroundAwake:
            self.backgroundAwake += seconds
        case .suspended:
            self.suspended += seconds
        }
    }

    public static func + (lhs: EnergyActivitySeconds, rhs: EnergyActivitySeconds) -> EnergyActivitySeconds {
        return EnergyActivitySeconds(foreground: lhs.foreground + rhs.foreground, backgroundAwake: lhs.backgroundAwake + rhs.backgroundAwake, suspended: lhs.suspended + rhs.suspended)
    }
}

public enum EnergyPowerState: String, Codable, Sendable {
    case unplugged
    case charging
    case full
    case unknown

    /// Unknown counts as on battery: a device that cannot tell (a simulator) still gets its numbers compared.
    public var countsAsOnBattery: Bool {
        return self != .charging && self != .full
    }
}

/// Battery, Low Power Mode and thermal state at one moment.
public struct EnergyContext: Equatable, Codable, Sendable {
    public var batteryPercent: Int?
    public var power: EnergyPowerState
    public var lowPowerMode: Bool
    public var thermal: String

    public init(batteryPercent: Int?, power: EnergyPowerState, lowPowerMode: Bool, thermal: String) {
        self.batteryPercent = batteryPercent
        self.power = power
        self.lowPowerMode = lowPowerMode
        self.thermal = thermal
    }

    public static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    public var text: String {
        let battery = self.batteryPercent.map { "\($0)%" } ?? "unknown"
        return "battery \(battery) (\(self.power.rawValue)), Low Power Mode \(self.lowPowerMode ? "on" : "off"), thermal \(self.thermal)"
    }
}

/// Sums of the counters over a window. Adds up across launches, so a window that started with a switch change can
/// span app restarts.
public struct EnergyTotals: Codable, Equatable, Sendable {
    /// Wall-clock length of the window, device sleep included (awake time only in windows saved without
    /// `awakeSeconds`, by builds that measured on `systemUptime`).
    public var wallSeconds: Double = 0
    /// The part of `wallSeconds` the device was awake; nil in windows saved by older builds.
    public var awakeSeconds: Double?
    /// Where `wallSeconds` went; nil when nobody told the monitor (the watch) or in windows saved by older builds.
    public var activitySeconds: EnergyActivitySeconds?
    public var onBatterySeconds: Double = 0
    public var cpuUserSeconds: Double = 0
    public var cpuSystemSeconds: Double = 0
    public var taskEnergyNanojoules: UInt64?
    public var billedEnergyNanojoules: UInt64?
    public var instructions: UInt64?
    public var cycles: UInt64?
    public var diskWriteBytes: UInt64?
    public var wakeups: UInt64?

    public init() {
    }

    public var cpuSeconds: Double {
        return self.cpuUserSeconds + self.cpuSystemSeconds
    }

    /// Share of the window the device was not charging, 1 when the window is empty.
    public var onBatteryShare: Double {
        return self.wallSeconds > 0 ? min(1.0, self.onBatterySeconds / self.wallSeconds) : 1.0
    }

    /// The part of the window the device slept.
    public var asleepSeconds: Double? {
        return self.awakeSeconds.map { max(0, self.wallSeconds - $0) }
    }

    private static func sum(_ lhs: UInt64?, _ rhs: UInt64?) -> UInt64? {
        switch (lhs, rhs) {
        case (nil, nil): return nil
        default: return (lhs ?? 0) &+ (rhs ?? 0)
        }
    }

    /// A breakdown of the window's time sums only when both sides have it; an empty side does not count. Otherwise it
    /// would cover part of the window and read as the whole.
    private static func sum<T>(_ lhs: T?, _ lhsWall: Double, _ rhs: T?, _ rhsWall: Double, _ add: (T, T) -> T) -> T? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): return add(lhs, rhs)
        case let (lhs?, nil): return rhsWall > 0 ? nil : lhs
        case let (nil, rhs?): return lhsWall > 0 ? nil : rhs
        case (nil, nil): return nil
        }
    }

    public static func + (lhs: EnergyTotals, rhs: EnergyTotals) -> EnergyTotals {
        var result = EnergyTotals()
        result.wallSeconds = lhs.wallSeconds + rhs.wallSeconds
        result.awakeSeconds = sum(lhs.awakeSeconds, lhs.wallSeconds, rhs.awakeSeconds, rhs.wallSeconds, +)
        result.activitySeconds = sum(lhs.activitySeconds, lhs.wallSeconds, rhs.activitySeconds, rhs.wallSeconds, +)
        result.onBatterySeconds = lhs.onBatterySeconds + rhs.onBatterySeconds
        result.cpuUserSeconds = lhs.cpuUserSeconds + rhs.cpuUserSeconds
        result.cpuSystemSeconds = lhs.cpuSystemSeconds + rhs.cpuSystemSeconds
        result.taskEnergyNanojoules = sum(lhs.taskEnergyNanojoules, rhs.taskEnergyNanojoules)
        result.billedEnergyNanojoules = sum(lhs.billedEnergyNanojoules, rhs.billedEnergyNanojoules)
        result.instructions = sum(lhs.instructions, rhs.instructions)
        result.cycles = sum(lhs.cycles, rhs.cycles)
        result.diskWriteBytes = sum(lhs.diskWriteBytes, rhs.diskWriteBytes)
        result.wakeups = sum(lhs.wakeups, rhs.wakeups)
        return result
    }
}

private func energyGrowth(_ now: UInt64?, _ base: UInt64?) -> UInt64? {
    guard let now, let base, now >= base else {
        return nil
    }
    return now - base
}

extension EnergyCounters {
    /// What grew since `base`. A counter that went down (the process restarted) or is missing on one side is left out.
    public func totals(since base: EnergyCounters, wallSeconds: Double, onBatterySeconds: Double) -> EnergyTotals {
        var result = EnergyTotals()
        result.wallSeconds = max(0, wallSeconds)
        result.onBatterySeconds = max(0, min(onBatterySeconds, result.wallSeconds))
        result.cpuUserSeconds = max(0, self.cpuUserSeconds - base.cpuUserSeconds)
        result.cpuSystemSeconds = max(0, self.cpuSystemSeconds - base.cpuSystemSeconds)
        result.taskEnergyNanojoules = energyGrowth(self.taskEnergyNanojoules, base.taskEnergyNanojoules)
        result.billedEnergyNanojoules = energyGrowth(self.billedEnergyNanojoules, base.billedEnergyNanojoules)
        result.instructions = energyGrowth(self.instructions, base.instructions)
        result.cycles = energyGrowth(self.cycles, base.cycles)
        result.diskWriteBytes = energyGrowth(self.diskWriteBytes, base.diskWriteBytes)
        result.wakeups = energyGrowth(self.wakeups, base.wakeups)
        return result
    }
}

/// One launch of the app: how long it ran on the wall clock and with the device awake, for how long it was off the
/// charger (from the moments the owner reports the battery state) and, once told, how much of it the app spent in the
/// foreground, in the background running, and suspended or asleep.
public final class EnergyRunTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var last: EnergyClockReading
    private var lastContext: EnergyContext
    private var wallSeconds: Double = 0
    private var awakeSeconds: Double = 0
    private var onBatterySeconds: Double = 0
    private var currentActivity: EnergyActivity?
    private var activitySeconds: EnergyActivitySeconds?
    public let startContext: EnergyContext
    public let startCounters: EnergyCounters

    /// `activity` nil: no split until `setActivity` is called (the time before it is then reported as untracked).
    public init(clock: EnergyClockReading, context: EnergyContext, counters: EnergyCounters = EnergyCounters(), activity: EnergyActivity? = nil) {
        self.last = clock
        self.lastContext = context
        self.startContext = context
        self.startCounters = counters
        self.currentActivity = activity
        self.activitySeconds = activity.map { _ in EnergyActivitySeconds() }
    }

    /// One clock for both: no device sleep.
    public convenience init(uptime: Double, context: EnergyContext, counters: EnergyCounters = EnergyCounters()) {
        self.init(clock: EnergyClockReading(wall: uptime, awake: uptime), context: context, counters: counters)
    }

    /// Call when the battery state may have changed and before reading the numbers.
    public func update(clock: EnergyClockReading, context: EnergyContext) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        self.advanceLocked(to: clock)
        self.lastContext = context
    }

    public func update(uptime: Double, context: EnergyContext) {
        self.update(clock: EnergyClockReading(wall: uptime, awake: uptime), context: context)
    }

    /// The app's activity changed at `clock`: the time until then goes to the previous one.
    public func setActivity(_ activity: EnergyActivity, clock: EnergyClockReading) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        self.advanceLocked(to: clock)
        self.currentActivity = activity
        if self.activitySeconds == nil {
            self.activitySeconds = EnergyActivitySeconds()
        }
    }

    public var activity: EnergyActivity? {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.currentActivity
    }

    private func advanceLocked(to clock: EnergyClockReading) {
        let wall = max(0, clock.wall - self.last.wall)
        // The two clocks are read one after the other; awake time can never be more than wall time.
        let awake = min(wall, max(0, clock.awake - self.last.awake))
        self.wallSeconds += wall
        self.awakeSeconds += awake
        if self.lastContext.power.countsAsOnBattery {
            self.onBatterySeconds += wall
        }
        if let activity = self.currentActivity {
            self.activitySeconds?.add(wall, to: activity)
        }
        self.last = clock
    }

    public var elapsed: (wall: Double, onBattery: Double) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return (self.wallSeconds, self.onBatterySeconds)
    }

    public func totals(counters: EnergyCounters) -> EnergyTotals {
        self.lock.lock()
        let wall = self.wallSeconds
        let awake = self.awakeSeconds
        let onBattery = self.onBatterySeconds
        let activity = self.activitySeconds
        self.lock.unlock()
        var result = counters.totals(since: self.startCounters, wallSeconds: wall, onBatterySeconds: onBattery)
        result.awakeSeconds = min(awake, result.wallSeconds)
        result.activitySeconds = activity
        return result
    }
}

/// Per experiment: the numbers of the window that started when its switch last changed. The two states of a switch are
/// kept apart so A and B compare directly; changing a switch starts the new state's window from zero.
public struct EnergyLedger: Codable, Equatable, Sendable {
    /// Experiment -> state at the last launch ("on" or "off").
    public var lastStates: [String: String] = [:]
    /// Experiment -> state -> numbers up to the last save.
    public var totals: [String: [String: EnergyTotals]] = [:]

    public init() {
    }

    public static func stateName(_ on: Bool) -> String {
        return on ? "on" : "off"
    }

    /// Starts a launch. An experiment whose state is unchanged continues its window; a changed one starts from zero.
    /// Returns what each experiment's window already holds.
    public mutating func beginRun(states: [String: Bool]) -> [String: EnergyTotals] {
        var base: [String: EnergyTotals] = [:]
        for (experiment, on) in states {
            let name = EnergyLedger.stateName(on)
            if self.lastStates[experiment] == name {
                base[experiment] = self.totals[experiment]?[name] ?? EnergyTotals()
            } else {
                base[experiment] = EnergyTotals()
                self.totals[experiment, default: [:]][name] = EnergyTotals()
            }
            self.lastStates[experiment] = name
        }
        return base
    }

    public mutating func record(experiment: String, on: Bool, totals: EnergyTotals) {
        self.totals[experiment, default: [:]][EnergyLedger.stateName(on)] = totals
    }
}

// MARK: Text

public func energyDurationText(_ seconds: Double) -> String {
    if seconds >= 3600 {
        return energyDecimal(seconds / 3600) + " h"
    }
    if seconds >= 60 {
        return energyDecimal(seconds / 60) + " min"
    }
    return "\(Int(seconds.rounded())) s"
}

/// Shortest window the rates are shown for; below it a rate says nothing.
public let energyMinimumRateSeconds: Double = 30
/// Below this share of time off the charger, A and B are not comparable.
public let energyOnBatteryComparableShare: Double = 0.9

public func energyDecimal(_ value: Double) -> String {
    guard value.isFinite else {
        return "0.0"
    }
    return String((value * 10).rounded() / 10)
}

/// Where a window's time went: wall clock against awake time, and the activity split when the monitor was told.
public func energyTimeLines(_ totals: EnergyTotals) -> [String] {
    var lines: [String] = []
    if let awake = totals.awakeSeconds {
        lines.append("Wall clock \(energyDurationText(totals.wallSeconds)) (device sleep included), device awake \(energyDurationText(awake)), asleep \(energyDurationText(totals.asleepSeconds ?? 0))")
    }
    if let split = totals.activitySeconds {
        func part(_ name: String, _ seconds: Double) -> String {
            let share = totals.wallSeconds > 0 ? Int((seconds / totals.wallSeconds * 100).rounded()) : 0
            return "\(name) \(energyDurationText(seconds)) (\(share)%)"
        }
        var parts = [part("Foreground", split.foreground), part("background-awake", split.backgroundAwake), part("suspended/asleep", split.suspended)]
        let untracked = totals.wallSeconds - split.total
        if untracked >= 1 {
            parts.append(part("before tracking began", untracked))
        }
        lines.append(parts.joined(separator: ", "))
    }
    return lines
}

/// `Memory footprint now 459.2 MB, lifetime peak 845.4 MB`, nil when neither is known.
public func energyMemoryLine(footprintBytes: UInt64?, peakFootprintBytes: UInt64?) -> String? {
    var parts: [String] = []
    if let footprintBytes {
        parts.append("now \(energyDecimal(Double(footprintBytes) / 1048576)) MB")
    }
    if let peakFootprintBytes {
        parts.append("lifetime peak \(energyDecimal(Double(peakFootprintBytes) / 1048576)) MB")
    }
    return parts.isEmpty ? nil : "Memory footprint " + parts.joined(separator: ", ")
}

/// The numbers of one window in one line each, with rates per minute once the window is long enough.
public func energyTotalsLines(_ totals: EnergyTotals) -> [String] {
    var lines = energyTimeLines(totals)
    let minutes = totals.wallSeconds / 60
    let rates = totals.wallSeconds >= energyMinimumRateSeconds
    var cpu = "CPU time \(energyDecimal(totals.cpuSeconds)) s (user \(energyDecimal(totals.cpuUserSeconds)), system \(energyDecimal(totals.cpuSystemSeconds)))"
    if rates {
        cpu += ", \(energyDecimal(totals.cpuSeconds / totals.wallSeconds * 100))% of one core on average"
    }
    lines.append(cpu)
    if let energy = totals.taskEnergyNanojoules {
        var line = "Task energy \(energyDecimal(Double(energy) / 1e9)) J"
        if rates {
            line += ", \(energyDecimal(Double(energy) / 1e6 / minutes)) mJ per minute"
        }
        lines.append(line)
    } else {
        lines.append("Task energy: not reported on this device")
    }
    if let billed = totals.billedEnergyNanojoules {
        var line = "Billed energy \(energyDecimal(Double(billed) / 1e9)) J"
        if rates {
            line += ", \(energyDecimal(Double(billed) / 1e6 / minutes)) mJ per minute"
        }
        lines.append(line)
    }
    if let instructions = totals.instructions, let cycles = totals.cycles, cycles > 0 {
        lines.append("Instructions \(energyDecimal(Double(instructions) / 1e9)) billion, cycles \(energyDecimal(Double(cycles) / 1e9)) billion (\(energyDecimal(Double(instructions) / Double(cycles))) per cycle)")
    }
    if let writes = totals.diskWriteBytes {
        lines.append("Disk writes \(energyDecimal(Double(writes) / 1048576)) MB")
    }
    if let wakeups = totals.wakeups, rates {
        lines.append("Wake-ups \(energyDecimal(Double(wakeups) / minutes)) per minute")
    }
    return lines
}

/// One short phrase: duration, CPU share and energy rate, with "not comparable" or "too short" when they say little.
public func energyCompactText(_ totals: EnergyTotals) -> String {
    var parts = [energyDurationText(totals.wallSeconds)]
    if totals.wallSeconds >= energyMinimumRateSeconds {
        parts.append("CPU \(energyDecimal(totals.cpuSeconds / totals.wallSeconds * 100))%")
        if let energy = totals.taskEnergyNanojoules {
            parts.append("\(energyDecimal(Double(energy) / 1e6 / (totals.wallSeconds / 60))) mJ/min")
        }
        if totals.onBatteryShare < energyOnBatteryComparableShare {
            parts.append("not comparable (charging \(Int(((1 - totals.onBatteryShare) * 100).rounded()))%)")
        }
    } else {
        parts.append("too short for rates")
    }
    return parts.joined(separator: ", ")
}

/// "Not comparable" note when the window spent much of its time on the charger.
public func energyComparabilityNote(_ totals: EnergyTotals) -> String? {
    if totals.wallSeconds < energyMinimumRateSeconds {
        return "Window too short for rates: keep using the app for at least \(Int(energyMinimumRateSeconds)) seconds."
    }
    if totals.onBatteryShare < energyOnBatteryComparableShare {
        return "Not comparable: the device was charging for \(Int(((1 - totals.onBatteryShare) * 100).rounded()))% of this window."
    }
    return nil
}

/// The lines for one experiment: its state, the window since the switch last changed, and the other state's
/// last numbers for comparison.
public func energyExperimentLines(experiment: String, on: Bool, own: EnergyTotals, other: EnergyTotals?) -> [String] {
    var lines = ["\(experiment) = \(EnergyLedger.stateName(on)): since the switch changed, \(energyDurationText(own.wallSeconds)), \(Int((own.onBatteryShare * 100).rounded()))% of it off the charger"]
    lines.append(contentsOf: energyTotalsLines(own).map { "    " + $0 })
    if let note = energyComparabilityNote(own) {
        lines.append("    " + note)
    }
    if let other, other.wallSeconds > 0 {
        lines.append("  with it \(EnergyLedger.stateName(!on)) (last window): \(energyDurationText(other.wallSeconds)), \(Int((other.onBatteryShare * 100).rounded()))% of it off the charger")
        lines.append(contentsOf: energyTotalsLines(other).map { "    " + $0 })
        if let note = energyComparabilityNote(other) {
            lines.append("    " + note)
        }
    }
    return lines
}

// MARK: Sampler

public enum EnergySampler {
    private typealias ProcPidRusage = @convention(c) (Int32, Int32, UnsafeMutablePointer<rusage_info_v4>) -> Int32

    /// proc_pid_rusage is in libSystem on every Apple platform but its header is only in the macOS SDK, so it is
    /// looked up by name; nil when the system does not have it.
    private static func procPidRusage() -> ProcPidRusage? {
        guard let symbol = unsafe dlsym(unsafe UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else {
            return nil
        }
        return unsafe unsafeBitCast(symbol, to: ProcPidRusage.self)
    }

    /// The counters of this process now; nil only when even the CPU time cannot be read.
    public static func read() -> EnergyCounters? {
        var usage = rusage()
        guard unsafe getrusage(RUSAGE_SELF, &usage) == 0 else {
            return nil
        }
        var counters = EnergyCounters()
        counters.cpuUserSeconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        counters.cpuSystemSeconds = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6

#if arch(arm64) || arch(arm64_32)
        var power = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &power) { pointer in
            unsafe pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                unsafe task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), rebound, &count)
            }
        }
        if result == KERN_SUCCESS {
            counters.taskEnergyNanojoules = power.task_energy
        }
#endif

        if let function = unsafe procPidRusage() {
            var info = rusage_info_v4()
            let status = unsafe function(getpid(), RUSAGE_INFO_V4, &info)
            if status == 0 {
                counters.billedEnergyNanojoules = info.ri_billed_energy
                counters.instructions = info.ri_instructions
                counters.cycles = info.ri_cycles
                counters.diskWriteBytes = info.ri_logical_writes
                counters.wakeups = info.ri_pkg_idle_wkups &+ info.ri_interrupt_wkups
                counters.footprintBytes = info.ri_phys_footprint
                counters.peakFootprintBytes = info.ri_lifetime_max_phys_footprint
            }
        }
        return counters
    }
}

// MARK: Monitor

/// One app's numbers: this launch, and per switch since it last changed, saved between launches so a switch change
/// shows A against B. The watch keeps one for its feature flags; the phone's tracks no switches (launch numbers only).
public final class EnergyMonitor: @unchecked Sendable {
    private let title: String
    private let defaults: UserDefaults
    private let ledgerKey: String
    private let defaultStates: [String: Bool]
    private let readCounters: @Sendable () -> EnergyCounters?
    private let clock: @Sendable () -> EnergyClockReading
    private let states: @Sendable () -> [String: Bool]
    private let lock = NSLock()
    private var tracker: EnergyRunTracker?
    /// An activity noted before `start`.
    private var pendingActivity: EnergyActivity?
    private var activityCounters = EnergyActivityCounterSplit()
    private var ledger = EnergyLedger()
    private var bases: [String: EnergyTotals] = [:]

    public init(
        title: String,
        ledgerKey: String,
        defaultStates: [String: Bool],
        defaults: UserDefaults = .standard,
        readCounters: @escaping @Sendable () -> EnergyCounters? = { EnergySampler.read() },
        clock: @escaping @Sendable () -> EnergyClockReading = { EnergyClockReading.now() },
        states: @escaping @Sendable () -> [String: Bool]
    ) {
        self.title = title
        self.ledgerKey = ledgerKey
        self.defaultStates = defaultStates
        self.defaults = defaults
        self.readCounters = readCounters
        self.clock = clock
        self.states = states
    }

    /// Once per launch, early: the process counters are zero at launch, so the launch window starts here. `activity`
    /// is what the app is doing now, as far as the caller can tell; one already noted with `noteActivity` wins. Without
    /// either, the window has no split until `noteActivity` is called.
    public func start(context: EnergyContext, activity: EnergyActivity? = nil) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        guard self.tracker == nil else {
            return
        }
        if let data = self.defaults.data(forKey: self.ledgerKey), let stored = try? JSONDecoder().decode(EnergyLedger.self, from: data) {
            self.ledger = stored
        }
        self.bases = self.ledger.beginRun(states: self.states())
        // The run counts from the process start (`.zero`), so does the split: the time before `start` goes to the
        // activity the run starts in.
        self.activityCounters.attribute(.zero, to: nil)
        self.tracker = EnergyRunTracker(clock: self.clock(), context: context, counters: .zero, activity: self.pendingActivity ?? activity)
        self.pendingActivity = nil
        self.saveLocked()
    }

    /// The app's activity changed (foreground, background running, suspended). Cheap when it did not: a lock and a
    /// comparison, so it can be called on every wakeup-state update. Nothing is saved.
    public func noteActivity(_ activity: EnergyActivity) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        guard let tracker = self.tracker else {
            self.pendingActivity = activity
            return
        }
        if tracker.activity != activity {
            // The counters of the time until now belong to the activity that ends.
            if let counters = self.readCounters() {
                self.activityCounters.attribute(counters, to: tracker.activity)
            }
            tracker.setActivity(activity, clock: self.clock())
        }
    }

    /// Brings the windows up to date and saves them; returns this launch's totals.
    @discardableResult
    public func refresh(context: EnergyContext) -> EnergyTotals {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.refreshLocked(context: context)?.run ?? EnergyTotals()
    }

    private func refreshLocked(context: EnergyContext) -> (run: EnergyTotals, counters: EnergyCounters)? {
        guard let tracker = self.tracker, let counters = self.readCounters() else {
            return nil
        }
        tracker.update(clock: self.clock(), context: context)
        let run = tracker.totals(counters: counters)
        for (name, on) in self.states() {
            self.ledger.record(experiment: name, on: on, totals: (self.bases[name] ?? EnergyTotals()) + run)
        }
        self.saveLocked()
        return (run, counters)
    }

    /// The text of the energy file of a report. `launchLines` adds the caller's own lines about this launch (the
    /// phone: disk writes by writer), given the launch totals; they are indented into the launch block.
    public func report(context: EnergyContext, launchLines: (EnergyTotals) -> [String] = { _ in [] }) -> String {
        self.lock.lock()
        guard let refreshed = self.refreshLocked(context: context) else {
            self.lock.unlock()
            return self.title + "\nNo numbers: the counters could not be read, or the monitor was not started.\n"
        }
        let startContext = self.tracker?.startContext
        let states = self.states()
        let ledger = self.ledger
        // The time since the last activity change belongs to the current activity.
        self.activityCounters.attribute(refreshed.counters, to: self.tracker?.activity)
        let byActivity = self.activityCounters.lines()
        self.lock.unlock()
        var extraLines = launchLines(refreshed.run)
        if !byActivity.isEmpty {
            extraLines.append("By activity:")
            extraLines.append(contentsOf: byActivity.map { "  " + $0 })
        }
        return EnergyMonitor.reportText(title: self.title, run: refreshed.run, context: context, startContext: startContext, states: states, ledger: ledger, defaultStates: self.defaultStates, footprintBytes: refreshed.counters.footprintBytes, peakFootprintBytes: refreshed.counters.peakFootprintBytes, launchLines: extraLines)
    }

    /// Short lines for a settings screen: the launch, then each switch's window next to the other state's last one.
    public func summaryLines(context: EnergyContext) -> [String] {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        guard let run = self.refreshLocked(context: context)?.run else {
            return []
        }
        var lines = ["This launch: " + energyCompactText(run)]
        let states = self.states()
        for name in states.keys.sorted() {
            guard let on = states[name] else {
                continue
            }
            var line = "\(name)=\(EnergyLedger.stateName(on)): " + energyCompactText(self.ledger.totals[name]?[EnergyLedger.stateName(on)] ?? EnergyTotals())
            if let other = self.ledger.totals[name]?[EnergyLedger.stateName(!on)], other.wallSeconds > 0 {
                line += "; \(EnergyLedger.stateName(!on)) before: " + energyCompactText(other)
            }
            lines.append(line)
        }
        return lines
    }

    private func saveLocked() {
        if let data = try? JSONEncoder().encode(self.ledger) {
            self.defaults.set(data, forKey: self.ledgerKey)
        }
    }

    /// Pure. Switches still at their default with no window of the other state are listed in one line: their
    /// window is this launch's, or a longer run of the same setting.
    public static func reportText(title: String, run: EnergyTotals, context: EnergyContext, startContext: EnergyContext?, states: [String: Bool], ledger: EnergyLedger, defaultStates: [String: Bool], footprintBytes: UInt64? = nil, peakFootprintBytes: UInt64? = nil, launchLines: [String] = []) -> String {
        var lines = [title]
        lines.append("Rates are per minute of wall-clock time in the window, device sleep, background and suspended time included.")
        lines.append("Now: " + context.text)
        if let startContext {
            lines.append("At launch: " + startContext.text)
        }
        lines.append("")
        lines.append("This launch: \(energyDurationText(run.wallSeconds)), \(Int((run.onBatteryShare * 100).rounded()))% of it off the charger")
        lines.append(contentsOf: energyTotalsLines(run).map { "    " + $0 })
        if let memory = energyMemoryLine(footprintBytes: footprintBytes, peakFootprintBytes: peakFootprintBytes) {
            lines.append("    " + memory)
        }
        if let note = energyComparabilityNote(run) {
            lines.append("    " + note)
        }
        lines.append(contentsOf: launchLines.map { "    " + $0 })
        lines.append("")
        if states.isEmpty {
            // A monitor without switches (the phone's, since its performance experiments were decided) ends here.
            return lines.joined(separator: "\n")
        }
        lines.append("Switches, each since it last changed:")
        var unchanged: [String] = []
        for name in states.keys.sorted() {
            guard let on = states[name] else {
                continue
            }
            let other = ledger.totals[name]?[EnergyLedger.stateName(!on)]
            let hasOther = (other?.wallSeconds ?? 0) > 0
            if on == defaultStates[name] && !hasOther {
                unchanged.append("\(name)=\(EnergyLedger.stateName(on))")
                continue
            }
            let own = ledger.totals[name]?[EnergyLedger.stateName(on)] ?? EnergyTotals()
            lines.append(contentsOf: energyExperimentLines(experiment: name, on: on, own: own, other: other))
        }
        if !unchanged.isEmpty {
            lines.append("Never changed from the default (their window is the launch numbers above, plus earlier launches with the same setting): " + unchanged.joined(separator: ", "))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }
}
