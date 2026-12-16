public import Foundation

/// Per-day totals of `DiskWriteAccounting`, kept across launches so a day's totals can be set beside that day's
/// MetricKit `cumulativeLogicalWrites`. Stored as a JSON file of about 3 KB per day (about 40 KB for `keptDays`),
/// rewritten whole by a report that saves (`DiskWriteAccountingReporter.report(reason:savesLedger:)`).
public struct DiskWriteLedger: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var bytes: [String: Int64]
        public var writes: [String: Int64]
        /// The Postbox transaction call sites that appended the most WAL that day (`DiskWriteLedger.keptSites`).
        public var siteBytes: [String: Int64]
        public var siteWrites: [String: Int64]
        /// `DiskWriteAccounting.addCounter` totals of that day (launch and resume histograms) from a reporter that does
        /// not know its build, and from every build before the counters were kept per build.
        public var counters: [String: Int64]
        /// The same counters per app build (`CFBundleVersion`), from the app's reporter: a day with an update keeps the
        /// builds apart.
        public var countersByBuild: [String: [String: Int64]]

        public init(bytes: [String: Int64] = [:], writes: [String: Int64] = [:], siteBytes: [String: Int64] = [:], siteWrites: [String: Int64] = [:], counters: [String: Int64] = [:], countersByBuild: [String: [String: Int64]] = [:]) {
            self.bytes = bytes
            self.writes = writes
            self.siteBytes = siteBytes
            self.siteWrites = siteWrites
            self.counters = counters
            self.countersByBuild = countersByBuild
        }

        private enum CodingKeys: String, CodingKey {
            case bytes
            case writes
            case siteBytes
            case siteWrites
            case counters
            case countersByBuild
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.bytes = try container.decode([String: Int64].self, forKey: .bytes)
            self.writes = try container.decode([String: Int64].self, forKey: .writes)
            self.siteBytes = try container.decodeIfPresent([String: Int64].self, forKey: .siteBytes) ?? [:]
            self.siteWrites = try container.decodeIfPresent([String: Int64].self, forKey: .siteWrites) ?? [:]
            self.counters = try container.decodeIfPresent([String: Int64].self, forKey: .counters) ?? [:]
            self.countersByBuild = try container.decodeIfPresent([String: [String: Int64]].self, forKey: .countersByBuild) ?? [:]
        }

        /// Leaves `countersByBuild` out when it is empty, so a ledger without build-keyed counters (the Mac's, older
        /// days) keeps its shape.
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(self.bytes, forKey: .bytes)
            try container.encode(self.writes, forKey: .writes)
            try container.encode(self.siteBytes, forKey: .siteBytes)
            try container.encode(self.siteWrites, forKey: .siteWrites)
            try container.encode(self.counters, forKey: .counters)
            if !self.countersByBuild.isEmpty {
                try container.encode(self.countersByBuild, forKey: .countersByBuild)
            }
        }

        /// The day's writes and its unkeyed counters; the per-build counters are in `countersByBuild`.
        public var snapshot: DiskWriteSnapshot {
            return DiskWriteSnapshot(bytes: self.bytes, writes: self.writes, siteBytes: self.siteBytes, siteWrites: self.siteWrites, counters: self.counters)
        }
    }

    public static let keptDays = 14
    /// Call sites kept per day. More than the ten shown, so a site that is mid-rank in each report is not dropped
    /// before its total adds up.
    public static let keptSites = 20

    /// Keyed by local calendar day, `yyyy-MM-dd`.
    public var days: [String: Day]

    public init(days: [String: Day] = [:]) {
        self.days = days
    }

    /// Adds what was written since the last report to `day`. With a `build`, the delta's counters go to that build's
    /// entry of `countersByBuild`; without one, to the day's unkeyed `counters`.
    public mutating func add(_ delta: DiskWriteSnapshot, day: String, build: String? = nil) {
        if delta.isEmpty {
            return
        }
        var countersByBuild = self.days[day]?.countersByBuild ?? [:]
        var unkeyedDelta = delta
        if let build, !build.isEmpty, !delta.counters.isEmpty {
            var counters = countersByBuild[build] ?? [:]
            for (key, value) in delta.counters {
                counters[key, default: 0] += value
            }
            countersByBuild[build] = counters
            unkeyedDelta.counters = [:]
        }
        let updated = (self.days[day]?.snapshot ?? DiskWriteSnapshot()).adding(unkeyedDelta)
        var siteBytes: [String: Int64] = [:]
        var siteWrites: [String: Int64] = [:]
        for entry in updated.topSites(limit: DiskWriteLedger.keptSites) {
            siteBytes[entry.site] = entry.bytes
            siteWrites[entry.site] = entry.commits
        }
        self.days[day] = Day(bytes: updated.bytes, writes: updated.writes, siteBytes: siteBytes, siteWrites: siteWrites, counters: updated.counters, countersByBuild: countersByBuild)
        if self.days.count > DiskWriteLedger.keptDays {
            for key in self.days.keys.sorted().prefix(self.days.count - DiskWriteLedger.keptDays) {
                self.days.removeValue(forKey: key)
            }
        }
    }

    public static func load(path: String) -> DiskWriteLedger {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let ledger = try? JSONDecoder().decode(DiskWriteLedger.self, from: data) else {
            return DiskWriteLedger()
        }
        return ledger
    }

    public func save(path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else {
            return
        }
        let _ = try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// One line per day, newest first: `2026-11-03: 1,204.3 MB; mediaBox.video 812.3 MB (…), …`.
    public func formattedDays(limit: Int = 12) -> String {
        var lines: [String] = []
        for key in self.days.keys.sorted(by: >) {
            guard let day = self.days[key] else {
                continue
            }
            let snapshot = day.snapshot
            var line = "\(key): \(DiskWriteSnapshot.formatBytes(snapshot.totalBytes)); \(snapshot.formattedCategories(limit: limit))"
            if !snapshot.siteBytes.isEmpty {
                line += "\n  Postbox WAL by call site: \(snapshot.formattedSites(limit: 10))"
            }
            if !snapshot.counters.isEmpty {
                line += "\n  Counters: " + snapshot.counters.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            }
            for build in day.countersByBuild.keys.sorted(by: >) {
                guard let counters = day.countersByBuild[build], !counters.isEmpty else {
                    continue
                }
                line += "\n  Counters, build \(build): " + counters.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/// Turns the running counters into a log line and the per-day ledger. The app calls `report(reason:)` once an hour
/// and when it enters the background (both save the ledger file), and `report(reason:savesLedger: false)` when it
/// returns to the foreground; each call accounts only what was written since the previous one.
public final class DiskWriteAccountingReporter: @unchecked Sendable {
    private let accounting: DiskWriteAccounting
    private let ledgerPath: String?
    /// The app build (`CFBundleVersion`) the launch and resume counters are filed under; nil keeps them per day only.
    public let build: String?
    private let now: @Sendable () -> Date
    private let launchDate: Date
    private let lock = NSLock()
    private var lastSnapshot = DiskWriteSnapshot()
    private var lastReportDate: Date
    /// The kernel's own count of what the process wrote (`ri_logical_writes`), so a report line can say how much of it
    /// no writer reported. Nil in tests and where it cannot be read.
    private let kernelLogicalWrites: (@Sendable () -> UInt64?)?
    private var lastKernelLogicalWrites: UInt64?
    private var ledger: DiskWriteLedger?
    /// The in-memory ledger has totals the file does not (a report that did not save).
    private var hasUnsavedChanges = false

    public init(accounting: DiskWriteAccounting = .shared, ledgerPath: String?, now: @escaping @Sendable () -> Date = { Date() }, build: String? = nil, kernelLogicalWrites: (@Sendable () -> UInt64?)? = nil) {
        self.accounting = accounting
        self.ledgerPath = ledgerPath
        self.build = build
        self.now = now
        self.launchDate = now()
        self.lastReportDate = self.launchDate
        self.kernelLogicalWrites = kernelLogicalWrites
        self.lastKernelLogicalWrites = kernelLogicalWrites?()
    }

    public static func dayKey(_ date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: date)
        return "\(components.year ?? 0)-\(twoDigits(components.month ?? 0))-\(twoDigits(components.day ?? 0))"
    }

    /// Accounts what was written since the last report, adds it to today's ledger entry and returns the log line.
    /// With `savesLedger` the ledger file is rewritten when it lacks anything (also what an earlier report kept in
    /// memory); without it only the in-memory ledger changes, and the next report that saves writes it. The file is
    /// about 40 KB, so a report that a saving one follows soon (the foreground one: the next background entry saves)
    /// passes false.
    @discardableResult
    public func report(reason: String, savesLedger: Bool = true) -> String {
        let current = self.accounting.snapshot()
        let date = self.now()
        self.lock.lock()
        // Read under the lock: two reports at once (the hourly one and a background one) must not move the baseline back.
        let kernelNow = self.kernelLogicalWrites?()
        let delta = current.subtracting(self.lastSnapshot)
        // What the kernel counted in this interval against what the writers reported: the rest is unattributed, and
        // the line says in which interval (foreground, background, launch) it grew.
        var kernelNote = ""
        if let kernelNow {
            if let previous = self.lastKernelLogicalWrites, kernelNow >= previous {
                let kernelDelta = Int64(clamping: kernelNow - previous)
                kernelNote = "; kernel \(DiskWriteSnapshot.formatBytes(kernelDelta)), unattributed \(DiskWriteSnapshot.formatBytes(max(0, kernelDelta - delta.totalBytes)))"
            }
            self.lastKernelLogicalWrites = kernelNow
        }
        let interval = date.timeIntervalSince(self.lastReportDate)
        self.lastSnapshot = current
        self.lastReportDate = date

        var ledger = self.ledger ?? self.ledgerPath.map(DiskWriteLedger.load(path:)) ?? DiskWriteLedger()
        let dayKey = DiskWriteAccountingReporter.dayKey(date)
        ledger.add(delta, day: dayKey, build: self.build)
        self.ledger = ledger
        if let ledgerPath = self.ledgerPath {
            if !delta.isEmpty {
                self.hasUnsavedChanges = true
            }
            if savesLedger && self.hasUnsavedChanges {
                ledger.save(path: ledgerPath)
                self.hasUnsavedChanges = false
            }
        }
        let today = ledger.days[dayKey]?.snapshot ?? DiskWriteSnapshot()
        self.lock.unlock()

        let sinceLaunch = date.timeIntervalSince(self.launchDate)
        return "Disk writes (\(reason)): \(DiskWriteSnapshot.formatBytes(delta.totalBytes)) in \(Int(interval / 60.0)) min; \(delta.formattedCategories())\(kernelNote). Since launch \(DiskWriteSnapshot.formatBytes(current.totalBytes)) in \(Int(sinceLaunch / 60.0)) min; today \(DiskWriteSnapshot.formatBytes(today.totalBytes))"
    }

    /// `report(reason:)` before iOS may suspend the app, which can then kill it without any later report (a process
    /// launched in the background by a push never gets an hourly or foreground one). Reports only when at least
    /// `minimumBytes` were written since the last report, so the ledger is not rewritten on every short wakeup; a
    /// smaller amount stays for the next report. Also reports when an earlier report kept totals only in memory, so
    /// they reach the file before a kill. Nil when nothing was reported.
    @discardableResult
    public func reportIfPending(atLeast minimumBytes: Int64, reason: String) -> String? {
        let current = self.accounting.snapshot()
        self.lock.lock()
        let pendingBytes = current.subtracting(self.lastSnapshot).totalBytes
        let hasUnsavedChanges = self.hasUnsavedChanges
        self.lock.unlock()
        if pendingBytes < minimumBytes && !hasUnsavedChanges {
            return nil
        }
        return self.report(reason: reason)
    }

    /// The ledger as of the last report, plus what was counted since; nothing is saved.
    public func currentLedger() -> DiskWriteLedger {
        return self.currentLedgerAndSnapshot().ledger
    }

    private func currentLedgerAndSnapshot() -> (ledger: DiskWriteLedger, current: DiskWriteSnapshot) {
        let current = self.accounting.snapshot()
        self.lock.lock()
        var ledger = self.ledger ?? self.ledgerPath.map(DiskWriteLedger.load(path:)) ?? DiskWriteLedger()
        ledger.add(current.subtracting(self.lastSnapshot), day: DiskWriteAccountingReporter.dayKey(self.now()), build: self.build)
        self.lock.unlock()
        return (ledger, current)
    }

    /// The ledger as of the last report, plus what was written since (for Debug Settings and log exports).
    public func summary() -> String {
        let (ledger, current) = self.currentLedgerAndSnapshot()
        return "Since launch: \(DiskWriteSnapshot.formatBytes(current.totalBytes)); \(current.formattedCategories(limit: 20))\n\nBy day:\n\(ledger.formattedDays(limit: 20))"
    }
}

private func twoDigits(_ value: Int) -> String {
    return value < 10 ? "0\(value)" : "\(value)"
}

/// The app's reporter, installed once at launch (AppDelegate) and read by Debug Settings and the log exports.
public enum DiskWriteAccountingReporting {
    private final class Holder: @unchecked Sendable {
        let lock = NSLock()
        var reporter: DiskWriteAccountingReporter?
        var ledgerPath: String?
    }

    private static let holder = Holder()

    /// `build` (the app's `CFBundleVersion`) files the launch and resume counters per build; the first call wins.
    @discardableResult
    public static func install(ledgerPath: String, build: String? = nil, kernelLogicalWrites: (@Sendable () -> UInt64?)? = nil) -> DiskWriteAccountingReporter {
        let holder = DiskWriteAccountingReporting.holder
        holder.lock.lock()
        defer {
            holder.lock.unlock()
        }
        if let reporter = holder.reporter {
            return reporter
        }
        let reporter = DiskWriteAccountingReporter(ledgerPath: ledgerPath, build: build, kernelLogicalWrites: kernelLogicalWrites)
        holder.reporter = reporter
        holder.ledgerPath = ledgerPath
        return reporter
    }

    public static var current: DiskWriteAccountingReporter? {
        let holder = DiskWriteAccountingReporting.holder
        holder.lock.lock()
        defer {
            holder.lock.unlock()
        }
        return holder.reporter
    }

    /// Where the per-day ledger is kept (a JSON file), for the MetricKit export.
    public static var ledgerPath: String? {
        let holder = DiskWriteAccountingReporting.holder
        holder.lock.lock()
        defer {
            holder.lock.unlock()
        }
        return holder.ledgerPath
    }
}
