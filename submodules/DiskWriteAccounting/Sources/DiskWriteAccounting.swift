import Foundation

/// Bytes the app writes to disk, counted by who writes them, so a MetricKit disk-write report can be matched to
/// its writers. MetricKit only says how much the process wrote in a day; its call trees count write events, not
/// bytes. Every large writer adds what it wrote here (MediaBox resource files per media type, SQLite WAL pages per
/// database, animation caches, temporary files, logs), and `DiskWriteAccountingReporter` logs the totals once an hour
/// and on entering the background and keeps a per-day ledger next to the logs.
///
/// Counting is a lock and a dictionary update per write call, so it is on in every build. Categories are short
/// dotted names (`mediaBox.video`, `sqlite.postbox/db`, `animationCache`, `tempBox.hls`, `logs`).
public final class DiskWriteAccounting: @unchecked Sendable {
    public static let shared = DiskWriteAccounting()

    private let lock = NSLock()
    private var bytes: [String: Int64] = [:]
    private var writes: [String: Int64] = [:]
    private var siteBytes: [String: Int64] = [:]
    private var siteWrites: [String: Int64] = [:]
    private var counters: [String: Int64] = [:]

    public init() {
    }

    /// Adds `value` to a named counter that is not a disk write (launch and resume durations, `LaunchHistogram`). It is
    /// kept per day in the ledger beside the writes, so a report that carries the ledger carries these too.
    public func addCounter(_ name: String, value: Int64 = 1) {
        self.lock.lock()
        self.counters[name, default: 0] += value
        self.lock.unlock()
    }

    /// Records `bytes` bytes a Postbox transaction call site (`file.swift:123`) made SQLite append to the WAL. These are
    /// a breakdown of the `sqlite.wal.postbox/db` category, kept apart so they are never added to the totals twice.
    public func addSite(_ site: String, bytes: Int) {
        let value = Int64(max(0, bytes))
        self.lock.lock()
        self.siteBytes[site, default: 0] += value
        self.siteWrites[site, default: 0] += 1
        self.lock.unlock()
    }

    /// Records one write of `bytes` bytes. Zero-byte calls still count as a write event (a file created empty
    /// costs a metadata write).
    public func add(_ category: String, bytes: Int) {
        let value = Int64(max(0, bytes))
        self.lock.lock()
        self.bytes[category, default: 0] += value
        self.writes[category, default: 0] += 1
        self.lock.unlock()
    }

    public func snapshot() -> DiskWriteSnapshot {
        self.lock.lock()
        let result = DiskWriteSnapshot(bytes: self.bytes, writes: self.writes, siteBytes: self.siteBytes, siteWrites: self.siteWrites, counters: self.counters)
        self.lock.unlock()
        return result
    }

    /// Bytes written for one category since launch (tests and assertions).
    public func bytesWritten(_ category: String) -> Int64 {
        self.lock.lock()
        let result = self.bytes[category] ?? 0
        self.lock.unlock()
        return result
    }

    /// Bytes written for every category starting with `prefix` since launch.
    public func bytesWritten(prefix: String) -> Int64 {
        self.lock.lock()
        var result: Int64 = 0
        for (key, value) in self.bytes where key.hasPrefix(prefix) {
            result += value
        }
        self.lock.unlock()
        return result
    }
}

/// MediaBox resource categories by `MediaResourceUserContentType` (TelegramCore; its raw values are stored in the
/// StorageBox database, so they do not change).
public enum DiskWriteCategory {
    public static func mediaBox(contentType: UInt8?) -> String {
        guard let contentType else {
            return "mediaBox.untyped"
        }
        switch contentType {
        case 0:
            return "mediaBox.other"
        case 1:
            return "mediaBox.image"
        case 2:
            return "mediaBox.video"
        case 3:
            return "mediaBox.audio"
        case 4:
            return "mediaBox.file"
        case 6:
            return "mediaBox.sticker"
        case 7:
            return "mediaBox.avatar"
        case 8:
            return "mediaBox.audioVideoMessage"
        case 9:
            return "mediaBox.story"
        default:
            return "mediaBox.type\(contentType)"
        }
    }

    public static let mediaBoxCachedRepresentation = "mediaBox.cachedRepresentation"
    public static let mediaBoxMap = "mediaBox.map"
    public static let animationCache = "animationCache"
    /// `.stickerframecachev*` files of `AnimatedStickerNode` (LZ4/DCT frames of animated and video stickers, reactions, emoji).
    public static let stickerFrameCache = "stickerFrameCache"
    public static let directMediaImageCache = "directMediaImageCache"
    public static let tempBoxHLS = "tempBox.hls"
    public static let logs = "logs"
    public static let spotlightIndex = "spotlightIndex"
    /// Small files the core rewrites whole (a page of the kernel's count each): the network telemetry's failure log and
    /// state, the News feed's event outbox.
    public static let networkTelemetry = "networkTelemetry"
    public static let feedEventOutbox = "feedEventOutbox"

    /// SQLite pages a database wrote to its WAL on commit, then copied into the database file on a checkpoint.
    public static func sqliteWal(database: String) -> String {
        return "sqlite.wal." + database
    }

    public static func sqliteCheckpoint(database: String) -> String {
        return "sqlite.checkpoint." + database
    }

    /// A short, stable name for a database from its directory: the last two path components, so the account
    /// database (`…/account-<id>/postbox/db`) reads as `postbox/db` and the media index as `storage/…`.
    public static func databaseName(path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        return components.suffix(2).joined(separator: "/")
    }
}

public struct DiskWriteSnapshot: Sendable, Equatable {
    public var bytes: [String: Int64]
    public var writes: [String: Int64]
    /// WAL bytes and commits per Postbox transaction call site; not part of `totalBytes`.
    public var siteBytes: [String: Int64]
    public var siteWrites: [String: Int64]
    /// Named counters that are not disk writes (`DiskWriteAccounting.addCounter`).
    public var counters: [String: Int64]

    public init(bytes: [String: Int64] = [:], writes: [String: Int64] = [:], siteBytes: [String: Int64] = [:], siteWrites: [String: Int64] = [:], counters: [String: Int64] = [:]) {
        self.bytes = bytes
        self.writes = writes
        self.siteBytes = siteBytes
        self.siteWrites = siteWrites
        self.counters = counters
    }

    public var isEmpty: Bool {
        return self.bytes.isEmpty && self.writes.isEmpty && self.siteBytes.isEmpty && self.siteWrites.isEmpty && self.counters.isEmpty
    }

    public var totalBytes: Int64 {
        return self.bytes.values.reduce(0, +)
    }

    /// What was written after `earlier`. Counters only grow, so a negative difference cannot happen; it is
    /// clamped anyway.
    public func subtracting(_ earlier: DiskWriteSnapshot) -> DiskWriteSnapshot {
        var bytes: [String: Int64] = [:]
        var writes: [String: Int64] = [:]
        for (key, value) in self.bytes {
            let delta = value - (earlier.bytes[key] ?? 0)
            if delta > 0 {
                bytes[key] = delta
            }
        }
        for (key, value) in self.writes {
            let delta = value - (earlier.writes[key] ?? 0)
            if delta > 0 {
                writes[key] = delta
            }
        }
        var siteBytes: [String: Int64] = [:]
        var siteWrites: [String: Int64] = [:]
        for (key, value) in self.siteBytes {
            let delta = value - (earlier.siteBytes[key] ?? 0)
            if delta > 0 {
                siteBytes[key] = delta
            }
        }
        for (key, value) in self.siteWrites {
            let delta = value - (earlier.siteWrites[key] ?? 0)
            if delta > 0 {
                siteWrites[key] = delta
            }
        }
        var counters: [String: Int64] = [:]
        for (key, value) in self.counters {
            let delta = value - (earlier.counters[key] ?? 0)
            if delta > 0 {
                counters[key] = delta
            }
        }
        return DiskWriteSnapshot(bytes: bytes, writes: writes, siteBytes: siteBytes, siteWrites: siteWrites, counters: counters)
    }

    public func adding(_ other: DiskWriteSnapshot) -> DiskWriteSnapshot {
        var result = self
        for (key, value) in other.bytes {
            result.bytes[key, default: 0] += value
        }
        for (key, value) in other.writes {
            result.writes[key, default: 0] += value
        }
        for (key, value) in other.siteBytes {
            result.siteBytes[key, default: 0] += value
        }
        for (key, value) in other.siteWrites {
            result.siteWrites[key, default: 0] += value
        }
        for (key, value) in other.counters {
            result.counters[key, default: 0] += value
        }
        return result
    }

    /// The call sites that appended the most WAL, largest first; ties by name.
    public func topSites(limit: Int) -> [(site: String, bytes: Int64, commits: Int64)] {
        let ranked = self.siteBytes.sorted { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            return lhs.key < rhs.key
        }
        return ranked.prefix(limit).map { (site: $0.key, bytes: $0.value, commits: self.siteWrites[$0.key] ?? 0) }
    }

    /// `PeerStateManager.swift:210 4.2 MB (310 commits), …`
    public func formattedSites(limit: Int = 10) -> String {
        return self.topSites(limit: limit).map { "\($0.site) \(DiskWriteSnapshot.formatBytes($0.bytes)) (\($0.commits) commits)" }.joined(separator: ", ")
    }

    /// How much of the Postbox WAL bytes the call sites account for, so a gap (frames no transaction reported) shows.
    public func walAttributionLine() -> String {
        var walBytes: Int64 = 0
        for (key, value) in self.bytes where key.hasPrefix("sqlite.wal.postbox") {
            walBytes += value
        }
        let siteTotal = self.siteBytes.values.reduce(0, +)
        let missing = max(0, walBytes - siteTotal)
        return "Postbox WAL attributed to call sites: \(DiskWriteSnapshot.formatBytes(siteTotal)) of \(DiskWriteSnapshot.formatBytes(walBytes)), not attributed \(DiskWriteSnapshot.formatBytes(missing))"
    }

    /// Categories by bytes written, largest first; ties by name.
    public var sortedCategories: [String] {
        let keys = Set(self.bytes.keys).union(self.writes.keys)
        return keys.sorted { lhs, rhs in
            let lhsBytes = self.bytes[lhs] ?? 0
            let rhsBytes = self.bytes[rhs] ?? 0
            if lhsBytes != rhsBytes {
                return lhsBytes > rhsBytes
            }
            return lhs < rhs
        }
    }

    /// `mediaBox.video 812.3 MB (1,204 writes), sqlite.wal.postbox/db 20.1 MB (3,310 writes), …`, at most `limit`
    /// categories, the rest summed as `others`.
    public func formattedCategories(limit: Int = 12) -> String {
        let sorted = self.sortedCategories
        var parts: [String] = []
        for key in sorted.prefix(limit) {
            parts.append("\(key) \(DiskWriteSnapshot.formatBytes(self.bytes[key] ?? 0)) (\(self.writes[key] ?? 0) writes)")
        }
        if sorted.count > limit {
            var otherBytes: Int64 = 0
            var otherWrites: Int64 = 0
            for key in sorted.dropFirst(limit) {
                otherBytes += self.bytes[key] ?? 0
                otherWrites += self.writes[key] ?? 0
            }
            parts.append("others \(DiskWriteSnapshot.formatBytes(otherBytes)) (\(otherWrites) writes)")
        }
        return parts.joined(separator: ", ")
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes >= 1024 * 1024 {
            return oneDecimal(Double(bytes) / (1024.0 * 1024.0)) + " MB"
        } else if bytes >= 1024 {
            return oneDecimal(Double(bytes) / 1024.0) + " KB"
        } else {
            return "\(bytes) B"
        }
    }

    /// This launch's writes by writer, set against the kernel's count of the process's logical writes
    /// (`ri_logical_writes`, what the energy report's "Disk writes" line and MetricKit's `logicalDiskWrites` count).
    /// Call it on `DiskWriteAccounting.shared.snapshot()`: those counters start at zero when the process starts and the
    /// reports never reset them, so they are the launch's writes, without a snapshot taken at launch. One header line,
    /// then the writers largest first (at most `limit`, the rest summed as `others`) with `unattributed`, what no
    /// writer reported, at its rank; then this launch's Postbox WAL call sites, when there are any.
    public func launchBreakdownLines(logicalWriteBytes: UInt64?, limit: Int = 20) -> [String] {
        let attributed = self.totalBytes
        var unattributed: Int64?
        var header = "Disk writes by writer, this launch, largest first: writers \(DiskWriteSnapshot.formatBytes(attributed))"
        if let logicalWriteBytes {
            let logical = Int64(clamping: logicalWriteBytes)
            let rest = logical - attributed
            header += " of the kernel's \(DiskWriteSnapshot.formatBytes(logical)), unattributed \(DiskWriteSnapshot.formatBytes(max(0, rest)))"
            if rest < 0 {
                header += " (the writers reported \(DiskWriteSnapshot.formatBytes(-rest)) more than the kernel counted)"
            } else if rest > 0 {
                unattributed = rest
            }
        } else {
            header += " (the kernel's count is not available on this device)"
        }

        let sorted = self.sortedCategories
        let shown = sorted.prefix(max(0, limit))
        var entries: [String] = []
        var unattributedLine: String?
        if let unattributed {
            unattributedLine = "    unattributed \(DiskWriteSnapshot.formatBytes(unattributed)) (no writer reported it)"
        }
        for key in shown {
            let bytes = self.bytes[key] ?? 0
            if let line = unattributedLine, let unattributed, unattributed > bytes {
                entries.append(line)
                unattributedLine = nil
            }
            entries.append("    \(key) \(DiskWriteSnapshot.formatBytes(bytes)) (\(self.writes[key] ?? 0) writes)")
        }
        if let line = unattributedLine {
            entries.append(line)
        }
        if sorted.count > shown.count {
            var otherBytes: Int64 = 0
            var otherWrites: Int64 = 0
            for key in sorted.dropFirst(shown.count) {
                otherBytes += self.bytes[key] ?? 0
                otherWrites += self.writes[key] ?? 0
            }
            entries.append("    others \(DiskWriteSnapshot.formatBytes(otherBytes)) (\(otherWrites) writes)")
        }

        var lines = [header] + entries
        if !self.siteBytes.isEmpty {
            lines.append("Postbox WAL by call site, this launch: \(self.formattedSites(limit: 10))")
            lines.append(self.walAttributionLine())
        }
        return lines
    }
}

private func oneDecimal(_ value: Double) -> String {
    let tenths = Int64((value * 10.0).rounded())
    return "\(tenths / 10).\(tenths % 10)"
}

/// Launch and resume durations as a day histogram in the ledger, for when MetricKit delivers none (its launch
/// histograms were empty from 2026-11-07 on). Counters `launch.firstFrame.le250ms` … `.gt5000ms`, plus `.count` and
/// `.sumMs`. The app's reporter files them under its build (`DiskWriteLedger.Day.countersByBuild`), so a day with an
/// update keeps the two builds apart.
public enum LaunchHistogram {
    public static let bucketLimitsMs: [Int] = [100, 250, 500, 1000, 2000, 5000]

    public static func bucketName(milliseconds: Int) -> String {
        for limit in LaunchHistogram.bucketLimitsMs where milliseconds <= limit {
            return "le\(limit)ms"
        }
        return "gt\(LaunchHistogram.bucketLimitsMs.last ?? 0)ms"
    }

    /// Counts one measurement of `kind` (`launch.firstFrame`, `resume.firstFrame`) that took `seconds`.
    public static func record(_ kind: String, seconds: Double, accounting: DiskWriteAccounting = .shared) {
        if !seconds.isFinite || seconds < 0.0 {
            return
        }
        let milliseconds = Int((seconds * 1000.0).rounded())
        accounting.addCounter("\(kind).\(LaunchHistogram.bucketName(milliseconds: milliseconds))")
        accounting.addCounter("\(kind).count")
        accounting.addCounter("\(kind).sumMs", value: Int64(milliseconds))
    }

    /// The bucket names in order, `le100ms` … `gt5000ms`.
    public static var bucketNames: [String] {
        return LaunchHistogram.bucketLimitsMs.map { "le\($0)ms" } + ["gt\(LaunchHistogram.bucketLimitsMs.last ?? 0)ms"]
    }

    /// Every kind's histogram in the ledger, per day (newest first) and build (newest first; counters written before
    /// builds were kept apart last, with a nil build), kinds by name.
    public static func entries(in ledger: DiskWriteLedger) -> [LaunchHistogramEntry] {
        var result: [LaunchHistogramEntry] = []
        for day in ledger.days.keys.sorted(by: >) {
            guard let stored = ledger.days[day] else {
                continue
            }
            var groups: [(build: String?, counters: [String: Int64])] = stored.countersByBuild.keys.sorted(by: >).map { (build: $0, counters: stored.countersByBuild[$0] ?? [:]) }
            groups.append((build: nil, counters: stored.counters))
            var dayEntries: [LaunchHistogramEntry] = []
            for group in groups {
                dayEntries.append(contentsOf: LaunchHistogram.entries(day: day, build: group.build, counters: group.counters))
            }
            // Kinds by name; within a kind the builds keep their order (a stable sort).
            let kinds = Set(dayEntries.map(\.kind)).sorted()
            for kind in kinds {
                result.append(contentsOf: dayEntries.filter { $0.kind == kind })
            }
        }
        return result
    }

    private static func entries(day: String, build: String?, counters: [String: Int64]) -> [LaunchHistogramEntry] {
        var byKind: [String: LaunchHistogramEntry] = [:]
        let buckets = Set(LaunchHistogram.bucketNames)
        for (name, value) in counters {
            guard let dot = name.lastIndex(of: ".") else {
                continue
            }
            let kind = String(name[name.startIndex ..< dot])
            let suffix = String(name[name.index(after: dot)...])
            var entry = byKind[kind] ?? LaunchHistogramEntry(day: day, build: build, kind: kind)
            if suffix == "count" {
                entry.count = value
            } else if suffix == "sumMs" {
                entry.sumMs = value
            } else if buckets.contains(suffix) {
                entry.buckets[suffix] = value
            } else {
                continue
            }
            byKind[kind] = entry
        }
        return byKind.keys.sorted().compactMap { byKind[$0] }.filter { $0.count > 0 }
    }

    /// `2026-12-03 resume.firstFrame, build 202612031543: 33 times, mean 134.0 ms, 24% within 100 ms, 3 over 250 ms
    /// (le100ms 8, le250ms 22, le500ms 3)`.
    public static func entryLine(_ entry: LaunchHistogramEntry) -> String {
        let build = entry.build.map { "build \($0)" } ?? "build not recorded"
        var line = "\(entry.day) \(entry.kind), \(build): \(entry.count) times"
        if let mean = entry.meanMs {
            line += ", mean \(oneDecimal(mean)) ms"
        }
        if let share = entry.share(atMostMs: 100) {
            line += ", \(Int((share * 100.0).rounded()))% within 100 ms"
        }
        line += ", \(entry.count(overMs: 250)) over 250 ms"
        let buckets = LaunchHistogram.bucketNames.compactMap { name -> String? in
            guard let value = entry.buckets[name], value > 0 else {
                return nil
            }
            return "\(name) \(value)"
        }
        if !buckets.isEmpty {
            line += " (" + buckets.joined(separator: ", ") + ")"
        }
        return line
    }

    /// The report's `first-frame.txt`: every day's launch and resume histograms, split by app build.
    public static func reportText(_ ledger: DiskWriteLedger) -> String {
        var lines = [
            "Time to first frame, per day and app build (the counters of metrickit/disk-writes.json, days and builds newest first).",
            "launch.firstFrame: process start to the first committed frame of a launch the user waited for (under 60 s). resume.firstFrame: willEnterForeground to the next committed frame.",
            "\"build not recorded\": counted before the ledger kept builds apart; such a day can mix builds.",
            ""
        ]
        let entries = LaunchHistogram.entries(in: ledger)
        if entries.isEmpty {
            lines.append("No launch or resume was measured yet.")
        } else {
            lines.append(contentsOf: entries.map(LaunchHistogram.entryLine))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

/// One kind's histogram (`launch.firstFrame`, `resume.firstFrame`) for one day and app build, read back from the ledger.
public struct LaunchHistogramEntry: Equatable, Sendable {
    public var day: String
    /// Nil for counters written before the ledger kept builds apart (or by a reporter that does not know its build).
    public var build: String?
    public var kind: String
    public var count: Int64
    public var sumMs: Int64
    /// `le100ms` … `gt5000ms` -> count.
    public var buckets: [String: Int64]

    public init(day: String, build: String?, kind: String, count: Int64 = 0, sumMs: Int64 = 0, buckets: [String: Int64] = [:]) {
        self.day = day
        self.build = build
        self.kind = kind
        self.count = count
        self.sumMs = sumMs
        self.buckets = buckets
    }

    public var meanMs: Double? {
        return self.count > 0 ? Double(self.sumMs) / Double(self.count) : nil
    }

    /// Share of the measurements at most `limit` ms; `limit` must be a bucket limit (100, 250, …).
    public func share(atMostMs limit: Int) -> Double? {
        guard self.count > 0 else {
            return nil
        }
        var within: Int64 = 0
        for bucketLimit in LaunchHistogram.bucketLimitsMs where bucketLimit <= limit {
            within += self.buckets["le\(bucketLimit)ms"] ?? 0
        }
        return Double(within) / Double(self.count)
    }

    /// Measurements over `limit` ms; `limit` must be a bucket limit (100, 250, …).
    public func count(overMs limit: Int) -> Int64 {
        var result: Int64 = 0
        for bucketLimit in LaunchHistogram.bucketLimitsMs where bucketLimit > limit {
            result += self.buckets["le\(bucketLimit)ms"] ?? 0
        }
        result += self.buckets["gt\(LaunchHistogram.bucketLimitsMs.last ?? 0)ms"] ?? 0
        return result
    }
}
