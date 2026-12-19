import XCTest
import ZipArchive
import WatchReport
import TelegramCore
import TelegramUIPreferences
@testable import DebugSettingsUI

/// The tester's one "Send Report": what the zip holds, the order files are kept in, the README that lists it, the
/// masking, and the streaming writer with its compressed-size cap.
final class DebugReportTests: XCTestCase {
    private let day: Double = 24 * 3600
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func source(_ section: DebugReportSection, _ name: String, size: Int64 = 10, age: Double, treatment: DebugReportTreatment = .redactedText) -> DebugReportSource {
        return DebugReportSource(section: section, name: name, path: "/nonexistent/\(name)", treatment: treatment, modified: Date(timeIntervalSince1970: 1_000_000 - age), size: size)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("report-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: Order

    func testSectionsAreInTheirPriorityOrder() {
        let sections = DebugReportSection.allCases
        XCTAssertEqual(Array(sections.prefix(4)), [.info, .settings, .storage, .energy])
        XCTAssertEqual(sections.last, .cpuProfiles)
        // Critical logs and MetricKit diagnostics come before the daily metrics and every text log.
        let index: (DebugReportSection) -> Int = { sections.firstIndex(of: $0) ?? -1 }
        XCTAssertLessThan(index(.crashes), index(.criticalLogs))
        XCTAssertLessThan(index(.criticalLogs), index(.appLogs))
        XCTAssertLessThan(index(.metricKitDiagnostics), index(.metricKit))
        XCTAssertLessThan(index(.metricKit), index(.appLogs))
        XCTAssertEqual(DebugReportSection.metricKitDiagnostics.folder, "metrickit/diagnostics")
        XCTAssertEqual(DebugReportSection.watch.folder, "watch")
    }

    func testNewestFilesComeFirstInASection() {
        let plan = debugReportPlan(sources: [
            source(.appLogs, "old", age: 100),
            source(.appLogs, "new", age: 1),
            source(.crashes, "crash", age: 500)
        ], now: self.now)
        XCTAssertEqual(plan.entries.map { $0.source.name }, ["crash", "new", "old"])
    }

    /// The shape of the 2026-11-25 report: always-on critical logs of the last days and of last week, two-week-old text
    /// logs (Log to File was off), and a CPU profile from weeks ago. The critical logs rank above every stale text log,
    /// and the old profile is last of all.
    func testCriticalLogsRankAboveStaleTextLogsAndOldProfilesAreLast() {
        let plan = debugReportPlan(sources: [
            source(.cpuProfiles, "old-profile", age: 40 * self.day, treatment: .unchanged),
            source(.appLogs, "stale-app-log", age: 14 * self.day),
            source(.notificationLogs, "stale-nse-log", age: 15 * self.day),
            source(.criticalLogs, "week-old-critlog", age: 9 * self.day, treatment: .unchanged),
            source(.criticalLogs, "critlog", age: 3600, treatment: .unchanged),
            source(.shareLogs, "fresh-share-log", age: 3600),
            source(.cpuProfiles, "fresh-profile", age: 3600, treatment: .unchanged),
            source(.metricKit, "metric.json", age: 20 * self.day, treatment: .unchanged)
        ], now: self.now)
        XCTAssertEqual(plan.entries.map { $0.source.name }, [
            "critlog", "week-old-critlog", "metric.json", "fresh-share-log", "fresh-profile",
            "stale-app-log", "stale-nse-log",
            "old-profile"
        ])
    }

    func testCrashesCallsAndMetricKitAreNotHeldBackByAge() {
        let plan = debugReportPlan(sources: [
            source(.crashes, "old-crash", age: 30 * self.day, treatment: .plainText),
            source(.callLogs, "old-call.log", age: 30 * self.day),
            source(.metricKitDiagnostics, "diagnostics-1.json", age: 30 * self.day, treatment: .unchanged),
            source(.appLogs, "new-app", age: 3600)
        ], now: self.now)
        XCTAssertEqual(plan.entries.map { $0.source.name }, ["old-crash", "diagnostics-1.json", "old-call.log", "new-app"])
    }

    func testNothingIsDroppedByThePlan() {
        var sources: [DebugReportSource] = []
        for index in 0 ..< 200 {
            sources.append(source(.appLogs, "log-\(index)", size: 50 * 1024 * 1024, age: Double(index) * 3600))
        }
        XCTAssertEqual(debugReportPlan(sources: sources, now: self.now).entries.count, 200)
    }

    func testEntryNamesAreSafeAndUnique() {
        let plan = debugReportPlan(sources: [
            source(.appLogs, "log-a.txt", age: 1),
            source(.appLogs, "../log-a.txt", age: 2),
            source(.callLogs, "a b?.log", age: 1)
        ], now: self.now)
        XCTAssertEqual(Set(plan.entries.map(\.entryName)).count, 3)
        for entry in plan.entries {
            XCTAssertFalse(entry.entryName.contains(".."))
            XCTAssertFalse(entry.entryName.contains(" "))
        }
        XCTAssertTrue(plan.entries.contains { $0.entryName == "calls/a_b_.log" })
    }

    // MARK: Texts

    func testInfoTextHasVersionDeviceCapabilitiesAndNoAccountDetails() {
        let info = DebugReportInfo(appVersion: "13.2", buildNumber: "202611140100", bundleId: "org.klaipher.Nanogram", osVersion: "iOS 26.1", deviceModelIdentifier: "iPhone15,2", deviceChip: "iPhone 14 Pro (A16), iPhone15,2", isMainApp: true, hasAccount: true, logToFile: true, redactSensitiveData: true, lowPowerMode: false, thermalState: "nominal", localeIdentifier: "en_US", capabilitiesReport: "Hardware decode: hevc=yes")
        let text = debugReportInfoText(info)
        for part in ["13.2 (202611140100)", "iOS 26.1", "iPhone15,2", "Log to File: on", "Store build: yes", "Hardware decode: hevc=yes"] {
            XCTAssertTrue(text.contains(part), part)
        }
    }

    func testLogLineSaysWhenTheNewestTextLogIsStale() {
        let sources = [
            source(.appLogs, "log-1", age: 3 * self.day),
            source(.appLogs, "log-2", age: 2 * self.day),
            source(.criticalLogs, "critlog", age: 60, treatment: .unchanged)
        ]
        XCTAssertEqual(debugReportLogLine(logToFile: false, sources: sources), "Log to File: off, newest text log is 1970-01-10")
        XCTAssertEqual(debugReportLogLine(logToFile: true, sources: []), "Log to File: on, no text log on this device")
    }

    func testSettingsTextHasEverySwitchGroup() {
        let text = debugReportSettingsText(logToFile: false, logToConsole: false, redactSensitiveData: true, logNetworkDumps: false, experimental: ExperimentalUISettings.defaultSettings, networkEngine: NetworkEngineSettings.defaultSettings, nanogram: NanogramFeaturesSettings.defaultSettings)
        for part in ["[LoggingSettings]", "redactSensitiveData = true", "[ExperimentalUISettings]", "[NetworkEngineSettings]", "engine = ", "[NanogramFeaturesSettings]", "searchOperators = true"] {
            XCTAssertTrue(text.contains(part), part)
        }
    }

    func testStorageTextListsTopLevelEntriesWithoutReadingDeep() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("telegram-data", isDirectory: true)
        let database = base.appendingPathComponent("account-123/postbox/db", isDirectory: true)
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        try Data(count: 2048).write(to: database.appendingPathComponent("db_sqlite"))
        try Data(count: 5).write(to: base.appendingPathComponent("top.bin"))
        let text = debugReportStorageText(basePath: base.path, containerPath: directory.path, sandboxPaths: [("Documents", directory.path)])
        XCTAssertTrue(text.contains("top.bin: 5"))
        XCTAssertTrue(text.contains("account-123/"))
        XCTAssertTrue(text.contains("postbox/: "), "the second level is listed with a size")
        XCTAssertFalse(text.contains("db/: "), "the third level is not listed")
        XCTAssertTrue(text.contains("Documents: "))
        XCTAssertTrue(text.contains("acct1 database files:"))
        XCTAssertTrue(text.contains("db_sqlite: 2048"))
    }

    // MARK: Folders

    func testCallAndGroupCallLogsOfEveryAccountAreFound() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for account in ["account-2", "account-1", "other"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(account + "/calls", isDirectory: true), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("account-2/group-calls", isDirectory: true), withIntermediateDirectories: true)
        for name in ["1_100.log", "1_100.log.1", "1_100.log.json", "notes.txt"] {
            try Data("x".utf8).write(to: directory.appendingPathComponent("account-1/calls/" + name))
        }
        for name in ["log-1.log", "log-1.log.json", "readme"] {
            try Data("x".utf8).write(to: directory.appendingPathComponent("account-2/group-calls/" + name))
        }
        let accounts = debugReportAccountDirectories(basePath: directory.path)
        XCTAssertEqual(accounts.map(\.label), ["acct1", "acct2"])
        XCTAssertTrue(accounts[0].path.hasSuffix("/account-1"))

        let calls = debugReportDirectorySources(section: .callLogs, directory: accounts[0].path + "/calls", namePrefix: "acct1-", treatmentFor: debugReportCallLogTreatment)
        XCTAssertEqual(Set(calls.map(\.name)), ["acct1-1_100.log", "acct1-1_100.log.1", "acct1-1_100.log.json"])
        XCTAssertEqual(calls.first { $0.name.hasSuffix(".json") }?.treatment, .unchanged)
        XCTAssertEqual(calls.first { $0.name.hasSuffix(".log.1") }?.treatment, .redactedText)
        XCTAssertTrue(calls.allSatisfy { $0.size == 1 })

        let groups = debugReportDirectorySources(section: .groupCallLogs, directory: accounts[1].path + "/group-calls", treatmentFor: debugReportGroupCallLogTreatment)
        XCTAssertEqual(Set(groups.map(\.name)), ["log-1.log", "log-1.log.json"])
        XCTAssertTrue(debugReportDirectorySources(section: .callLogs, directory: directory.path + "/missing", treatmentFor: debugReportCallLogTreatment).isEmpty)
    }

    // MARK: Manifest

    func testManifestListsEveryPartWithCountsSizesAndDates() {
        let sources = [
            source(.appLogs, "log-1.txt", size: 2048, age: 1),
            source(.appLogs, "log-2.txt", size: 2 * 1024 * 1024, age: 3 * self.day),
            source(.criticalLogs, "app-critlog-1", size: 1024 * 1024, age: 60, treatment: .unchanged),
            source(.cpuProfiles, "log-profile.txt", size: 100, age: 60)
        ]
        let plan = debugReportPlan(sources: sources, now: self.now)
        XCTAssertEqual(plan.entries.map { $0.source.name }, ["app-critlog-1", "log-1.txt", "log-2.txt", "log-profile.txt"])
        var result = DebugReportWriteResult()
        result.written = [
            DebugReportWrittenEntry(entry: plan.entries[0], compressedBytes: 900),
            DebugReportWrittenEntry(entry: plan.entries[1], compressedBytes: 200_000),
            DebugReportWrittenEntry(entry: plan.entries[2], compressedBytes: 300)
        ]
        result.leftOut = [plan.entries[3]]
        let manifest = debugReportManifest(infoLines: ["App: Nanogram iOS 13.2 (1)"], logLine: "Log to File: off, newest text log is 1970-01-12", plan: plan, result: result, created: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(manifest.hasPrefix("Nanogram report\n"))
        XCTAssertTrue(manifest.contains("App: Nanogram iOS 13.2 (1)"))
        XCTAssertTrue(manifest.contains("Log to File: off, newest text log is 1970-01-12"))
        XCTAssertTrue(manifest.contains(debugReportPrivacyNote))
        for section in DebugReportSection.allCases {
            XCTAssertTrue(manifest.contains(section.title), "\(section)")
        }
        XCTAssertTrue(manifest.contains("[critical-logs/]: 1 file, 1.0 MB raw, 900 B zipped"), manifest)
        XCTAssertTrue(manifest.contains("[logs/app/]: 2 files, 2.0 MB raw, 195.6 KB zipped"), manifest)
        XCTAssertTrue(manifest.contains("1970-01-"), "the date range of a part")
        XCTAssertTrue(manifest.contains("[cpu-profiles/]: 0 files"))
        XCTAssertTrue(manifest.contains("1 left out (archive full)"))
        XCTAssertTrue(manifest.contains("left out: log-profile.txt"))
        XCTAssertTrue(manifest.contains("Crash reports [crashes/]: none on this device"))
        XCTAssertTrue(manifest.contains("Total: 3 files"))
    }

    func testManifestCarriesTheWatchLineAndUnreadableFiles() {
        let plan = debugReportPlan(sources: [source(.appLogs, "log-1", age: 1)], now: self.now)
        var result = DebugReportWriteResult()
        result.unreadable = plan.entries
        let manifest = debugReportManifest(infoLines: ["App: x"], watchLine: "Apple Watch: no paired Apple Watch, so the report has no watch part.", plan: plan, result: result, created: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(manifest.contains("Apple Watch: no paired Apple Watch"))
        XCTAssertTrue(manifest.contains("watch/]: none on this device"))
        XCTAssertTrue(manifest.contains("could not be read (rotated or removed while the report was made): log-1"))
    }

    func testWatchFilesLandUnderWatchWithTheirOwnManifest() {
        let created = Date(timeIntervalSince1970: 5)
        let sources = debugReportWatchSources(files: [WatchReportFile(name: "manifest.txt", text: "m"), WatchReportFile(name: "log.txt", text: "l")], created: created)
        let plan = debugReportPlan(sources: sources, now: created)
        XCTAssertEqual(Set(plan.entries.map { $0.entryName }), ["watch/manifest.txt", "watch/log.txt"])
    }

    func testNoteMentionsTheWatchTheSettingsAndTheEnergyNumbers() {
        XCTAssertTrue(debugReportPrivacyNote.contains("CPU and energy numbers"))
        XCTAssertTrue(debugReportPrivacyNote.contains("Apple Watch"))
        XCTAssertTrue(debugReportPrivacyNote.contains("settings"))
        XCTAssertFalse(debugReportPrivacyNote.contains("\n"))
    }

    // MARK: Masking

    func testRedactionMasksPhonesEmailsAndTokens() {
        let token = String(repeating: "ab12", count: 16)
        let text = "user +380 67 123 45 67 mail Jane.Doe@example.com id 1234567890123 build 202611031553 peer=-1001234567 deviceToken: \(token) end"
        XCTAssertEqual(debugReportRedacted(text), "user [phone] mail [email] id 1234567890123 build 202611031553 peer=-1001234567 deviceToken: [token] end")
    }

    func testRedactionLeavesWhatIsNotPersonalAlone() {
        for text in [
            "time 2026-12-15 10:00:00.123+0100 offset +0100",
            "sum +1 (2",
            "at me@ host x@y.c and a@b",
            "hash \(String(repeating: "a", count: 63)) and \(String(repeating: "b", count: 65))",
            "wxyz\(String(repeating: "c", count: 64))q",
            "",
            "plain line"
        ] {
            XCTAssertEqual(debugReportRedacted(text), text)
        }
    }

    func testRedactionHandlesNeighbouringMatchesAndTheEnds() {
        XCTAssertEqual(debugReportRedacted("a@b.co,c@d.org"), "[email],[email]")
        XCTAssertEqual(debugReportRedacted("+380671234567"), "[phone]")
        XCTAssertEqual(debugReportRedacted("x+49 151 2345678"), "x[phone]")
        XCTAssertEqual(debugReportRedacted("first.last+tag@mail.example.com."), "[email].")
        XCTAssertEqual(debugReportRedacted("é +380 67 123 45 67 ü"), "é [phone] ü")
    }

    func testRedactedFileDataCutsBlocksAtLineEnds() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Over two 256 KB blocks.
        var text = ""
        var index = 0
        while text.utf8.count < 700 * 1024 {
            text += "line \(index) call from +49 151 2345678 mail user\(index)@example.com ok\n"
            index += 1
        }
        text += "last line without a line feed +380 67 123 45 67"
        let url = directory.appendingPathComponent("log-1.txt")
        try Data(text.utf8).write(to: url)
        let redacted = String(decoding: try XCTUnwrap(debugReportRedactedFileData(at: url)), as: UTF8.self)
        XCTAssertFalse(redacted.contains("+49"))
        XCTAssertFalse(redacted.contains("@example.com"))
        XCTAssertTrue(redacted.hasSuffix("last line without a line feed [phone]"))
        XCTAssertEqual(redacted.split(separator: "\n").count, text.split(separator: "\n").count)
        XCTAssertEqual(redacted, debugReportRedacted(text))
        XCTAssertNil(debugReportRedactedFileData(at: directory.appendingPathComponent("missing")))
    }

    // MARK: Archive

    func testArchiveHoldsReadmeRedactedTextAndStreamedFiles() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("log-1.txt")
        try Data("call from +49 151 2345678 ok\n".utf8).write(to: log)
        let json = directory.appendingPathComponent("metric-1.json")
        let jsonData = Data("{\"mail\":\"a@b.co\"}".utf8)
        try jsonData.write(to: json)
        let crash = "TelegramUIFramework 0x10a3b2c10 +45678901 [UUID]"
        let sources = [
            DebugReportSource(section: .info, name: "device.txt", text: "Device: iPhone15,2 owner a@b.co", modified: Date()),
            DebugReportSource(section: .crashes, name: "crash.txt", text: crash, treatment: .plainText, modified: Date()),
            DebugReportSource(section: .appLogs, name: "log-1.txt", path: log.path, treatment: .redactedText, modified: Date(), size: 30),
            DebugReportSource(section: .metricKit, name: "metric-1.json", path: json.path, treatment: .unchanged, modified: Date(), size: Int64(jsonData.count))
        ]
        let plan = debugReportPlan(sources: sources)
        let archive = directory.appendingPathComponent("out.zip")
        var updates: [DebugReportProgressUpdate] = []
        let result = try XCTUnwrap(debugReportWriteArchive(plan: plan, archivePath: archive.path, rootName: "nanogram-report", makeManifest: { written in
            return debugReportManifest(infoLines: [], plan: plan, result: written, created: Date())
        }, progress: { updates.append($0) }))
        XCTAssertEqual(result.written.count, 4)
        XCTAssertTrue(result.leftOut.isEmpty)
        XCTAssertTrue(result.unreadable.isEmpty)
        XCTAssertGreaterThan(result.archiveBytes, 0)
        XCTAssertEqual(updates.last?.fraction, 1.0)
        XCTAssertEqual(updates.last?.filesTotal, 4)
        // Nothing but the archive is written: no staging copy.
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["log-1.txt", "metric-1.json", "out.zip"])

        let unzipped = directory.appendingPathComponent("unzipped", isDirectory: true)
        XCTAssertTrue(SSZipArchive.unzipFile(atPath: archive.path, toDestination: unzipped.path))
        let root = unzipped.appendingPathComponent("nanogram-report")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("README.txt").path))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("info/device.txt"), encoding: .utf8), "Device: iPhone15,2 owner [email]")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("logs/app/log-1.txt"), encoding: .utf8), "call from [phone] ok\n")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("metrickit/metrics/metric-1.json")), jsonData)
        // Crash frames keep their offsets.
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("crashes/crash.txt"), encoding: .utf8), crash)
        XCTAssertEqual(try Data(contentsOf: json), jsonData, "the source is untouched")
    }

    /// Only the compressed size is limited: random bytes do not compress, so a small cap stops after the first files and
    /// the rest are listed in the README.
    func testArchiveCapIsOnTheCompressedSizeAndLeavesOutTheRest() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var sources: [DebugReportSource] = []
        for index in 0 ..< 6 {
            let url = directory.appendingPathComponent("critlog-\(index)")
            var bytes = [UInt8](repeating: 0, count: 200 * 1024)
            for position in 0 ..< bytes.count {
                bytes[position] = UInt8.random(in: 0 ... 255)
            }
            try Data(bytes).write(to: url)
            sources.append(DebugReportSource(section: .criticalLogs, name: "critlog-\(index)", path: url.path, treatment: .unchanged, modified: Date(timeIntervalSinceNow: -Double(index)), size: Int64(bytes.count)))
        }
        let plan = debugReportPlan(sources: sources)
        let archive = directory.appendingPathComponent("out.zip")
        let result = try XCTUnwrap(debugReportWriteArchive(plan: plan, archivePath: archive.path, rootName: "r", maxArchiveBytes: 300 * 1024, makeManifest: { written in
            return debugReportManifest(infoLines: [], plan: plan, result: written, created: Date(), maxArchiveBytes: 300 * 1024)
        }))
        XCTAssertEqual(result.written.count + result.leftOut.count, 6)
        XCTAssertFalse(result.leftOut.isEmpty)
        XCTAssertGreaterThanOrEqual(result.written.count, 2)
        // The newest files are the ones kept.
        XCTAssertEqual(result.written.first?.entry.source.name, "critlog-0")
        XCTAssertEqual(result.leftOut.last?.source.name, "critlog-5")
        let unzipped = directory.appendingPathComponent("unzipped", isDirectory: true)
        XCTAssertTrue(SSZipArchive.unzipFile(atPath: archive.path, toDestination: unzipped.path))
        let readme = try String(contentsOf: unzipped.appendingPathComponent("r/README.txt"), encoding: .utf8)
        XCTAssertTrue(readme.contains("left out: critlog-5"))
        XCTAssertTrue(readme.contains("left out (archive full)"))
    }

    func testAnUnreadableFileIsListedAndTheRestIsKept() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = debugReportPlan(sources: [
            source(.criticalLogs, "gone", age: 5, treatment: .unchanged),
            source(.appLogs, "log-gone", age: 5),
            DebugReportSource(section: .info, name: "a.txt", text: "a", modified: Date())
        ], now: Date())
        let archive = directory.appendingPathComponent("out.zip")
        let result = try XCTUnwrap(debugReportWriteArchive(plan: plan, archivePath: archive.path, rootName: "r", makeManifest: { written in
            return debugReportManifest(infoLines: [], plan: plan, result: written, created: Date())
        }))
        XCTAssertEqual(result.written.count, 1)
        XCTAssertEqual(Set(result.unreadable.map { $0.source.name }), ["gone", "log-gone"])
    }

    func testCancellingDeletesThePartialArchive() throws {
        let directory = try self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = debugReportPlan(sources: [
            DebugReportSource(section: .info, name: "a.txt", text: "a", modified: Date()),
            DebugReportSource(section: .info, name: "b.txt", text: "b", modified: Date())
        ])
        let archive = directory.appendingPathComponent("out.zip")
        var asked = 0
        let result = try XCTUnwrap(debugReportWriteArchive(plan: plan, archivePath: archive.path, rootName: "r", makeManifest: { _ in "m" }, isCancelled: {
            asked += 1
            return asked > 1
        }))
        XCTAssertTrue(result.isCancelled)
        XCTAssertEqual(result.written.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    }

    func testAnArchiveThatCannotBeCreatedIsNil() {
        let plan = debugReportPlan(sources: [])
        XCTAssertNil(debugReportWriteArchive(plan: plan, archivePath: "/nonexistent-directory/out.zip", rootName: "r", makeManifest: { _ in "m" }))
    }
}
