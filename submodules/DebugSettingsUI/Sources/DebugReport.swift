import Foundation
import ZipArchive

// The tester's one "Send Report": every diagnostic the app keeps, in one zip with a README that lists each part.
// This file holds the parts of that report that do not touch the app (the order the files are kept in, the README, the
// masking, the streaming zip writer); `DebugReportSources.swift` collects the files.
//
// Nothing is cut and nothing is copied first: every file goes into the zip from where it lives (text logs through the
// masking, in memory, one file at a time), newest and most useful first. Only the COMPRESSED archive is limited
// (`debugReportDefaultMaxArchiveBytes`): once it is full the remaining files are left out and the README lists them.
// Logs compress 7-16 times, so a 40 MB report is a 5 MB zip.

/// The parts of a report, in the order they are kept when the archive cap is reached (also the order of the README).
enum DebugReportSection: CaseIterable, Equatable {
    case info
    case settings
    case storage
    case energy
    case watch
    case crashes
    case criticalLogs
    case metricKitDiagnostics
    case metricKit
    case callLogs
    case groupCallLogs
    case appLogs
    case notificationLogs
    case shareLogs
    case otherExtensionLogs
    case cpuProfiles

    var folder: String {
        switch self {
        case .info: return "info"
        case .settings: return "settings"
        case .storage: return "storage"
        case .energy: return "energy"
        case .watch: return "watch"
        case .crashes: return "crashes"
        case .criticalLogs: return "critical-logs"
        case .metricKitDiagnostics: return "metrickit/diagnostics"
        case .metricKit: return "metrickit/metrics"
        case .callLogs: return "calls"
        case .groupCallLogs: return "group-calls"
        case .appLogs: return "logs/app"
        case .notificationLogs: return "logs/notification-extension"
        case .shareLogs: return "logs/share-extension"
        case .otherExtensionLogs: return "logs/other-extensions"
        case .cpuProfiles: return "cpu-profiles"
        }
    }

    var title: String {
        switch self {
        case .info: return "Device and app details, media decode capabilities"
        case .settings: return "Settings that change behaviour (Debug Settings switches, network engine, Nanogram features, logging)"
        case .storage: return "Storage overview (free space, top-level sizes; no file names of chats or media)"
        case .energy: return "CPU, energy, battery, thermal, memory and disk-write numbers of this launch; launch and resume times per day and app build"
        case .watch: return "Apple Watch part (its own manifest, energy numbers and log), when a watch is paired"
        case .crashes: return "Crash reports"
        case .criticalLogs: return "Critical logs (always-on short logs of the app and the extensions)"
        case .metricKitDiagnostics: return "MetricKit diagnostics (crashes, hangs, CPU and disk-write exceptions)"
        case .metricKit: return "MetricKit daily metrics and the disk-write ledger"
        case .callLogs: return "Call logs (all accounts)"
        case .groupCallLogs: return "Group call logs (all accounts)"
        case .appLogs: return "Main app logs"
        case .notificationLogs: return "Notification extension logs"
        case .shareLogs: return "Share extension logs"
        case .otherExtensionLogs: return "Other extension logs (widgets, Siri, broadcast, notification content)"
        case .cpuProfiles: return "CPU profiles"
        }
    }

    /// The full text logs, which stay on disk for weeks after Log to File is turned off. A file of these older than
    /// `debugReportStaleAge` is planned after every newer file.
    var holdsStaleText: Bool {
        switch self {
        case .appLogs, .notificationLogs, .shareLogs, .otherExtensionLogs:
            return true
        case .info, .settings, .storage, .energy, .watch, .crashes, .criticalLogs, .metricKitDiagnostics, .metricKit, .callLogs, .groupCallLogs, .cpuProfiles:
            return false
        }
    }
}

/// How a file is written into the report.
enum DebugReportTreatment: Equatable {
    /// A text log: phone numbers, emails and push tokens are masked line by line.
    case redactedText
    /// Written as it is: crash reports hold no user data and their offsets look like phone numbers.
    case plainText
    /// Streamed from its file as it is (JSON reports, binary short logs, stats).
    case unchanged
}

/// One file or text that can go into the report.
struct DebugReportSource: Equatable {
    var section: DebugReportSection
    var name: String
    /// The file to read; nil when `text` holds the content.
    var path: String?
    var text: String?
    var treatment: DebugReportTreatment
    var modified: Date
    /// The bytes on disk (or of the text), before masking and compression.
    var size: Int64

    init(section: DebugReportSection, name: String, path: String, treatment: DebugReportTreatment, modified: Date, size: Int64) {
        self.section = section
        self.name = name
        self.path = path
        self.text = nil
        self.treatment = treatment
        self.modified = modified
        self.size = size
    }

    init(section: DebugReportSection, name: String, text: String, treatment: DebugReportTreatment = .redactedText, modified: Date) {
        self.section = section
        self.name = name
        self.path = nil
        self.text = text
        self.treatment = treatment
        self.modified = modified
        self.size = Int64(text.utf8.count)
    }
}

/// A text log (or a CPU profile) older than this is kept only after every newer file.
let debugReportStaleAge: TimeInterval = 7 * 24 * 60 * 60

/// The compressed archive's cap: far below what a chat takes (2 GB, 4 GB with Premium), so it is only a safety net.
let debugReportDefaultMaxArchiveBytes: Int64 = 200 * 1024 * 1024

struct DebugReportEntry: Equatable {
    var source: DebugReportSource
    /// The path inside the zip, under the archive's root folder.
    var entryName: String
}

/// The files of the report in the order they are written (and kept when the archive cap is reached).
struct DebugReportPlan: Equatable {
    var entries: [DebugReportEntry]
}

/// Orders the report: sections in their order, the newest file of each first. Three rounds: everything current; then
/// text logs older than `staleAge` before `now` (a log left on disk for weeks must never push out a recent file; the
/// always-on critical logs are never stale, so they rank above stale text logs); then CPU profiles older than that,
/// last of all. Nothing is dropped here.
func debugReportPlan(sources: [DebugReportSource], staleAge: TimeInterval = debugReportStaleAge, now: Date = Date()) -> DebugReportPlan {
    let staleBefore = now.addingTimeInterval(-staleAge)
    func rank(of source: DebugReportSource) -> Int {
        if source.modified >= staleBefore {
            return 0
        }
        if source.section.holdsStaleText {
            return 1
        }
        if source.section == .cpuProfiles {
            return 2
        }
        return 0
    }
    var ordered: [DebugReportSource] = []
    for section in DebugReportSection.allCases {
        ordered.append(contentsOf: sources.filter { $0.section == section }.sorted { lhs, rhs in
            if lhs.modified != rhs.modified {
                return lhs.modified > rhs.modified
            }
            return lhs.name < rhs.name
        })
    }
    var entries: [DebugReportEntry] = []
    var usedNames = Set<String>()
    for currentRound in 0 ..< 3 {
        for source in ordered where rank(of: source) == currentRound {
            entries.append(DebugReportEntry(source: source, entryName: debugReportEntryName(source, used: &usedNames)))
        }
    }
    return DebugReportPlan(entries: entries)
}

private func debugReportEntryName(_ source: DebugReportSource, used: inout Set<String>) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    var leaf = (source.name as NSString).lastPathComponent.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    if leaf.isEmpty || leaf == "." || leaf == ".." {
        leaf = "file"
    }
    var name = source.section.folder + "/" + leaf
    var counter = 2
    while used.contains(name) {
        name = source.section.folder + "/\(counter)-" + leaf
        counter += 1
    }
    used.insert(name)
    return name
}

/// The line shown before sending: what the report holds and what it never does.
let debugReportPrivacyNote = "Includes device and app details, settings switches, CPU and energy numbers, the paired Apple Watch's report, app and extension logs, call logs, and crash and MetricKit reports. No contacts or contact lists. Message text is left out of the logs while Remove Sensitive Data is on; phone numbers, emails and push tokens are masked in the text logs."

/// What writing the archive did, per file.
struct DebugReportWrittenEntry: Equatable {
    var entry: DebugReportEntry
    /// The bytes this file added to the archive.
    var compressedBytes: Int64
}

struct DebugReportWriteResult: Equatable {
    var written: [DebugReportWrittenEntry] = []
    /// Not written because the compressed archive reached its cap.
    var leftOut: [DebugReportEntry] = []
    /// Could not be read (rotated or removed while the report was made).
    var unreadable: [DebugReportEntry] = []
    var isCancelled: Bool = false
    var archiveBytes: Int64 = 0
}

/// How far writing the archive is, by uncompressed bytes (a file counts at least one byte).
struct DebugReportProgressUpdate: Equatable {
    var filesDone: Int
    var filesTotal: Int
    var fraction: Double
}

private func debugReportFileSize(_ path: String) -> Int64 {
    return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
}

private func debugReportDateText(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    return formatter.string(from: date)
}

func debugReportSizeText(_ bytes: Int64) -> String {
    if bytes >= 1024 * 1024 {
        return String(format: "%.1f MB", Double(bytes) / 1048576.0)
    }
    if bytes >= 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    }
    return "\(bytes) B"
}

/// "Log to File: off, newest text log is 2026-11-21": a text log left from weeks ago is not about the failure.
func debugReportLogLine(logToFile: Bool, sources: [DebugReportSource]) -> String {
    let state = logToFile ? "on" : "off"
    guard let newest = sources.filter({ $0.section == .appLogs }).map(\.modified).max() else {
        return "Log to File: \(state), no text log on this device"
    }
    return "Log to File: \(state), newest text log is \(debugReportDateText(newest))"
}

/// The README at the end of the zip: what each part holds, how much (raw and compressed), the dates it covers, and
/// what could not be included.
func debugReportManifest(infoLines: [String], logLine: String? = nil, watchLine: String? = nil, plan: DebugReportPlan, result: DebugReportWriteResult, created: Date, maxArchiveBytes: Int64 = debugReportDefaultMaxArchiveBytes) -> String {
    var lines = ["Nanogram report", ""]
    let formatter = ISO8601DateFormatter()
    lines.append("Created: \(formatter.string(from: created))")
    lines.append(contentsOf: infoLines)
    if let logLine {
        lines.append(logLine)
    }
    if let watchLine {
        lines.append(watchLine)
    }
    lines.append("")
    lines.append(debugReportPrivacyNote)
    lines.append("Phone numbers (+...), email addresses and push tokens in the text logs (not the critical logs, JSON reports and crash reports) are replaced by [phone], [email] and [token]. Every file is complete; nothing is cut. Only the compressed archive is limited, to \(debugReportSizeText(maxArchiveBytes)): files are kept newest first and anything left out is listed below.")
    lines.append("")
    lines.append("Parts")
    var totalRaw: Int64 = 0
    var totalCompressed: Int64 = 0
    var totalFiles = 0
    for section in DebugReportSection.allCases {
        let written = result.written.filter { $0.entry.source.section == section }
        let leftOut = result.leftOut.filter { $0.source.section == section }
        let unreadable = result.unreadable.filter { $0.source.section == section }
        var summary = "\(section.title) [\(section.folder)/]: "
        if written.isEmpty && leftOut.isEmpty && unreadable.isEmpty {
            summary += "none on this device"
        } else {
            let raw = written.reduce(Int64(0)) { $0 + $1.entry.source.size }
            let compressed = written.reduce(Int64(0)) { $0 + $1.compressedBytes }
            totalRaw += raw
            totalCompressed += compressed
            totalFiles += written.count
            summary += "\(written.count) file\(written.count == 1 ? "" : "s"), \(debugReportSizeText(raw)) raw, \(debugReportSizeText(compressed)) zipped"
            let dates = written.map { $0.entry.source.modified }
            if let oldest = dates.min(), let newest = dates.max() {
                let first = debugReportDateText(oldest)
                let last = debugReportDateText(newest)
                summary += first == last ? ", \(first)" : ", \(first) to \(last)"
            }
            if !leftOut.isEmpty {
                summary += ", \(leftOut.count) left out (archive full)"
            }
            if !unreadable.isEmpty {
                summary += ", \(unreadable.count) could not be read"
            }
        }
        lines.append("- " + summary)
        for item in written {
            lines.append("    \(item.entry.entryName) (\(debugReportSizeText(item.entry.source.size)), \(debugReportDateText(item.entry.source.modified)))")
        }
        for entry in leftOut {
            lines.append("    left out: \(entry.source.name) (\(debugReportSizeText(entry.source.size)), \(debugReportDateText(entry.source.modified)))")
        }
        for entry in unreadable {
            lines.append("    could not be read (rotated or removed while the report was made): \(entry.source.name)")
        }
    }
    lines.append("")
    lines.append("Total: \(totalFiles) files, \(debugReportSizeText(totalRaw)) raw, \(debugReportSizeText(totalCompressed)) zipped, approximate (without this README)")
    lines.append("")
    return lines.joined(separator: "\n")
}

// MARK: - Masking

private func isDigitByte(_ byte: UInt8) -> Bool {
    return byte >= 0x30 && byte <= 0x39
}

private func isLetterByte(_ byte: UInt8) -> Bool {
    return (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
}

private func isHexByte(_ byte: UInt8) -> Bool {
    return isDigitByte(byte) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
}

/// `[A-Z0-9._%+-]`
private func isEmailLocalByte(_ byte: UInt8) -> Bool {
    return isLetterByte(byte) || isDigitByte(byte) || byte == 0x2E || byte == 0x5F || byte == 0x25 || byte == 0x2B || byte == 0x2D
}

/// `[A-Z0-9.-]`
private func isEmailDomainByte(_ byte: UInt8) -> Bool {
    return isLetterByte(byte) || isDigitByte(byte) || byte == 0x2E || byte == 0x2D
}

/// `[\d \-().]`
private func isPhoneBodyByte(_ byte: UInt8) -> Bool {
    return isDigitByte(byte) || byte == 0x20 || byte == 0x2D || byte == 0x28 || byte == 0x29 || byte == 0x2E
}

private let debugReportEmailMask = Array("[email]".utf8)
private let debugReportPhoneMask = Array("[phone]".utf8)
private let debugReportTokenMask = Array("[token]".utf8)

/// `[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}` replaced by "[email]".
private func debugReportMaskEmails(_ input: [UInt8]) -> [UInt8] {
    let count = input.count
    guard input.contains(0x40) else {
        return input
    }
    var output: [UInt8] = []
    output.reserveCapacity(count)
    var copied = 0
    var index = 0
    while index < count {
        guard input[index] == 0x40 else {
            index += 1
            continue
        }
        var start = index
        while start > copied && isEmailLocalByte(input[start - 1]) {
            start -= 1
        }
        if start == index {
            index += 1
            continue
        }
        var end = index + 1
        while end < count && isEmailDomainByte(input[end]) {
            end += 1
        }
        var matchEnd = -1
        var dot = end - 1
        while dot > index + 1 {
            if input[dot] == 0x2E {
                var letters = dot + 1
                while letters < end && isLetterByte(input[letters]) {
                    letters += 1
                }
                if letters - (dot + 1) >= 2 {
                    matchEnd = letters
                    break
                }
            }
            dot -= 1
        }
        if matchEnd < 0 {
            index += 1
            continue
        }
        output.append(contentsOf: input[copied ..< start])
        output.append(contentsOf: debugReportEmailMask)
        copied = matchEnd
        index = matchEnd
    }
    if copied == 0 {
        return input
    }
    output.append(contentsOf: input[copied ..< count])
    return output
}

/// `\+\d[\d \-().]{6,}\d` replaced by "[phone]".
private func debugReportMaskPhones(_ input: [UInt8]) -> [UInt8] {
    let count = input.count
    guard input.contains(0x2B) else {
        return input
    }
    var output: [UInt8] = []
    output.reserveCapacity(count)
    var copied = 0
    var index = 0
    var didMask = false
    while index < count {
        guard input[index] == 0x2B, index + 1 < count, isDigitByte(input[index + 1]) else {
            index += 1
            continue
        }
        var end = index + 2
        while end < count && isPhoneBodyByte(input[end]) {
            end += 1
        }
        var last = end - 1
        while last > index + 1 && !isDigitByte(input[last]) {
            last -= 1
        }
        if last - index >= 8 {
            output.append(contentsOf: input[copied ..< index])
            output.append(contentsOf: debugReportPhoneMask)
            copied = last + 1
            index = last + 1
            didMask = true
        } else {
            index += 1
        }
    }
    if !didMask {
        return input
    }
    output.append(contentsOf: input[copied ..< count])
    return output
}

/// A run of exactly 64 hex digits (an APNs or VoIP device token) replaced by "[token]". The current build logs only the
/// token's length and first bytes (`Logger.pushTokenSummary`); older logs on the device hold whole tokens.
private func debugReportMaskTokens(_ input: [UInt8]) -> [UInt8] {
    let count = input.count
    var output: [UInt8] = []
    var copied = 0
    var runStart = -1
    var didMask = false
    var index = 0
    while index <= count {
        let isHex = index < count && isHexByte(input[index])
        if isHex {
            if runStart < 0 {
                runStart = index
            }
        } else if runStart >= 0 {
            if index - runStart == 64 {
                let before = runStart > 0 ? input[runStart - 1] : 0x20
                let after = index < count ? input[index] : 0x20
                let isWord: (UInt8) -> Bool = { isLetterByte($0) || isDigitByte($0) || $0 == 0x5F }
                if !isWord(before) && !isWord(after) {
                    if !didMask {
                        output.reserveCapacity(count)
                    }
                    output.append(contentsOf: input[copied ..< runStart])
                    output.append(contentsOf: debugReportTokenMask)
                    copied = index
                    didMask = true
                }
            }
            runStart = -1
        }
        index += 1
    }
    if !didMask {
        return input
    }
    output.append(contentsOf: input[copied ..< count])
    return output
}

/// Masks phone numbers written with a leading "+", email addresses and 64-digit hex tokens in text bytes. The logs
/// already leave out message text and contacts (Remove Sensitive Data); this is the second net for what a log line
/// might still carry. Three byte scans with no regular expressions: about the speed of a memory copy.
func debugReportRedactedBytes(_ input: [UInt8]) -> [UInt8] {
    return debugReportMaskTokens(debugReportMaskPhones(debugReportMaskEmails(input)))
}

func debugReportRedacted(_ text: String) -> String {
    return String(decoding: debugReportRedactedBytes(Array(text.utf8)), as: UTF8.self)
}

/// A text file read in 256 KB blocks cut at line ends, each block masked, joined. Text logs rotate at 2 MB, so the
/// result is at most a file; the whole file is never held twice.
func debugReportRedactedFileData(at url: URL) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else {
        return nil
    }
    defer {
        try? handle.close()
    }
    var output = Data()
    var carry = Data()
    while true {
        let block: Data
        do {
            block = try handle.read(upToCount: 256 * 1024) ?? Data()
        } catch {
            return nil
        }
        if block.isEmpty {
            break
        }
        carry.append(block)
        guard let lastLineFeed = carry.lastIndex(of: 0x0A) else {
            continue
        }
        let cut = carry.index(after: lastLineFeed)
        let lines = Data(carry[carry.startIndex ..< cut])
        carry = Data(carry[cut ..< carry.endIndex])
        output.append(contentsOf: debugReportRedactedBytes(Array(lines)))
    }
    if !carry.isEmpty {
        output.append(contentsOf: debugReportRedactedBytes(Array(carry)))
    }
    return output
}

// MARK: - Archive

/// Writes the plan's files and then the README into one zip, as a stream: each file goes from where it lives into the
/// archive (no staging directory, no second copy). After each file the archive's size is read; once it reaches
/// `maxArchiveBytes` the remaining files are left out. `isCancelled` is asked between files; a cancelled or failed
/// archive is deleted and nil (failed) or a result with `isCancelled` is returned.
func debugReportWriteArchive(plan: DebugReportPlan, archivePath: String, rootName: String, maxArchiveBytes: Int64 = debugReportDefaultMaxArchiveBytes, makeManifest: (DebugReportWriteResult) -> String, progress: (DebugReportProgressUpdate) -> Void = { _ in }, isCancelled: () -> Bool = { false }) -> DebugReportWriteResult? {
    let archive = SSZipArchive(path: archivePath)
    guard archive.open() else {
        return nil
    }
    var result = DebugReportWriteResult()
    let totalBytes = plan.entries.reduce(Int64(0)) { $0 + max($1.source.size, 1) }
    var doneBytes: Int64 = 0
    var archiveBytes: Int64 = 0
    for (index, entry) in plan.entries.enumerated() {
        if isCancelled() {
            result.isCancelled = true
            break
        }
        if archiveBytes >= maxArchiveBytes {
            result.leftOut.append(contentsOf: plan.entries[index ..< plan.entries.count])
            break
        }
        let name = rootName + "/" + entry.entryName
        if debugReportWriteEntry(archive, entry: entry, name: name) {
            let size = debugReportFileSize(archivePath)
            result.written.append(DebugReportWrittenEntry(entry: entry, compressedBytes: max(0, size - archiveBytes)))
            archiveBytes = max(archiveBytes, size)
        } else {
            result.unreadable.append(entry)
        }
        doneBytes += max(entry.source.size, 1)
        progress(DebugReportProgressUpdate(filesDone: index + 1, filesTotal: plan.entries.count, fraction: Double(doneBytes) / Double(max(totalBytes, 1))))
    }
    if result.isCancelled {
        let _ = archive.close()
        let _ = try? FileManager.default.removeItem(atPath: archivePath)
        return result
    }
    let manifest = makeManifest(result)
    let wroteManifest = archive.write(Data(manifest.utf8), filename: rootName + "/README.txt", withPassword: nil)
    let closed = archive.close()
    guard wroteManifest, closed else {
        let _ = try? FileManager.default.removeItem(atPath: archivePath)
        return nil
    }
    result.archiveBytes = debugReportFileSize(archivePath)
    progress(DebugReportProgressUpdate(filesDone: plan.entries.count, filesTotal: plan.entries.count, fraction: 1.0))
    return result
}

private func debugReportWriteEntry(_ archive: SSZipArchive, entry: DebugReportEntry, name: String) -> Bool {
    let source = entry.source
    if let text = source.text {
        let bytes: Data
        if source.treatment == .plainText {
            bytes = Data(text.utf8)
        } else {
            bytes = Data(debugReportRedactedBytes(Array(text.utf8)))
        }
        return archive.write(bytes, filename: name, withPassword: nil)
    }
    guard let path = source.path else {
        return false
    }
    switch source.treatment {
    case .redactedText:
        guard let data = debugReportRedactedFileData(at: URL(fileURLWithPath: path)) else {
            return false
        }
        return archive.write(data, filename: name, withPassword: nil)
    case .plainText, .unchanged:
        return archive.writeFile(atPath: path, withFileName: name, withPassword: nil)
    }
}
