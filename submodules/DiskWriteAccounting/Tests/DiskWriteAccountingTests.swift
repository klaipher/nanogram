import Foundation
import XCTest
@testable import DiskWriteAccounting

final class DiskWriteAccountingTests: XCTestCase {
    func testCountsBytesAndWritesPerCategory() {
        let accounting = DiskWriteAccounting()
        accounting.add("mediaBox.video", bytes: 1000)
        accounting.add("mediaBox.video", bytes: 24)
        accounting.add("logs", bytes: 0)
        let snapshot = accounting.snapshot()
        XCTAssertEqual(snapshot.bytes["mediaBox.video"], 1024)
        XCTAssertEqual(snapshot.writes["mediaBox.video"], 2)
        XCTAssertEqual(snapshot.writes["logs"], 1)
        XCTAssertEqual(accounting.bytesWritten(prefix: "mediaBox."), 1024)
        XCTAssertEqual(snapshot.totalBytes, 1024)
    }

    func testCountsFromManyThreads() {
        let accounting = DiskWriteAccounting()
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in
            accounting.add("x", bytes: 3)
        }
        XCTAssertEqual(accounting.bytesWritten("x"), 3000)
    }

    func testMediaBoxCategoriesFollowTheStoredContentTypes() {
        XCTAssertEqual(DiskWriteCategory.mediaBox(contentType: 2), "mediaBox.video")
        XCTAssertEqual(DiskWriteCategory.mediaBox(contentType: 6), "mediaBox.sticker")
        XCTAssertEqual(DiskWriteCategory.mediaBox(contentType: 9), "mediaBox.story")
        XCTAssertEqual(DiskWriteCategory.mediaBox(contentType: nil), "mediaBox.untyped")
        XCTAssertEqual(DiskWriteCategory.mediaBox(contentType: 42), "mediaBox.type42")
        XCTAssertEqual(DiskWriteCategory.databaseName(path: "/a/b/account-1/postbox/db"), "postbox/db")
    }

    func testSnapshotDifferenceHasOnlyWhatWasWrittenAfter() {
        let earlier = DiskWriteSnapshot(bytes: ["a": 10, "b": 5], writes: ["a": 1, "b": 1])
        let later = DiskWriteSnapshot(bytes: ["a": 30, "b": 5, "c": 7], writes: ["a": 3, "b": 1, "c": 1])
        let delta = later.subtracting(earlier)
        XCTAssertEqual(delta.bytes, ["a": 20, "c": 7])
        XCTAssertEqual(delta.writes, ["a": 2, "c": 1])
        XCTAssertEqual(delta.sortedCategories, ["a", "c"])
    }

    func testFormatsTheLargestCategoriesAndSumsTheRest() {
        let snapshot = DiskWriteSnapshot(bytes: ["a": 3 * 1024 * 1024, "b": 2048, "c": 10], writes: ["a": 3, "b": 2, "c": 1])
        XCTAssertEqual(snapshot.formattedCategories(limit: 2), "a 3.0 MB (3 writes), b 2.0 KB (2 writes), others 10 B (1 writes)")
    }

    // The r1215 report: 244 MB of writes no writer reported, and no line said when. Each line now sets the interval's
    // writers against the kernel's count of the same interval.
    func testAReportSaysWhatTheKernelCountedThatNoWriterReported() {
        let accounting = DiskWriteAccounting()
        let kernel = Atomic(value: UInt64(10 * 1024 * 1024))
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: nil, kernelLogicalWrites: { kernel.value })
        accounting.add(DiskWriteCategory.stickerFrameCache, bytes: 1024 * 1024)
        kernel.value += 3 * 1024 * 1024
        let line = reporter.report(reason: "hourly", savesLedger: false)
        XCTAssertTrue(line.contains("stickerFrameCache 1.0 MB"), line)
        XCTAssertTrue(line.contains("; kernel 3.0 MB, unattributed 2.0 MB"), line)
        let quiet = DiskWriteAccountingReporter(accounting: DiskWriteAccounting(), ledgerPath: nil)
        XCTAssertFalse(quiet.report(reason: "hourly", savesLedger: false).contains("kernel"), "no kernel count, no note")
    }

    func testReporterAccountsEachWriteOnceAndKeepsADailyLedger() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteAccountingTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"

        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)
        accounting.add("mediaBox.video", bytes: 2 * 1024 * 1024)
        let first = reporter.report(reason: "hourly")
        XCTAssertTrue(first.hasPrefix("Disk writes (hourly): 2.0 MB in 0 min; mediaBox.video 2.0 MB (1 writes)"), first)

        accounting.add("logs", bytes: 1024)
        let second = reporter.report(reason: "background")
        XCTAssertTrue(second.hasPrefix("Disk writes (background): 1.0 KB in 0 min; logs 1.0 KB (1 writes)"), second)

        // A new launch reads the same ledger and adds to the same day.
        let day = DiskWriteAccountingReporter.dayKey(Date())
        let stored = DiskWriteLedger.load(path: ledgerPath)
        XCTAssertEqual(stored.days[day]?.bytes, ["mediaBox.video": 2 * 1024 * 1024, "logs": 1024])

        let nextLaunch = DiskWriteAccounting()
        let nextReporter = DiskWriteAccountingReporter(accounting: nextLaunch, ledgerPath: ledgerPath)
        nextLaunch.add("logs", bytes: 1024)
        nextReporter.report(reason: "hourly")
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes["logs"], 2048)
        XCTAssertTrue(nextReporter.summary().contains("\(day): 2.0 MB"))
    }

    /// Before iOS may suspend the app (and kill it while suspended, without a later report), what was written since
    /// the last report reaches the ledger: a background-launched process (a push) never sees an hourly or a
    /// foreground report, so its writes were lost. Small amounts wait for the next report, so the ledger file is not
    /// rewritten on every wakeup.
    func testAReportBeforeSuspensionReachesTheLedgerOnlyPastItsMinimum() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteAccountingTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)

        accounting.add("logs", bytes: 1000)
        XCTAssertNil(reporter.reportIfPending(atLeast: 1024 * 1024, reason: "suspend"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerPath), "a small amount does not rewrite the ledger")

        accounting.add("sqlite.wal.postbox/db", bytes: 2 * 1024 * 1024)
        let line = reporter.reportIfPending(atLeast: 1024 * 1024, reason: "suspend")
        XCTAssertNotNil(line)
        XCTAssertTrue(line?.hasPrefix("Disk writes (suspend): 2.0 MB") == true, line ?? "")

        // The process is killed while suspended: the next launch finds both amounts in the ledger.
        let day = DiskWriteAccountingReporter.dayKey(Date())
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1000, "sqlite.wal.postbox/db": 2 * 1024 * 1024])
    }

    /// The whole ledger (about 40 KB for two weeks) was rewritten on every foreground and background entry, about 250
    /// times a day (MetricKit 2026-11-25: 2 of 23 disk-write samples). A report that does not save keeps the day's
    /// totals in memory, and the next report that saves writes them, even when nothing was written in between.
    func testAReportThatDoesNotSaveKeepsTheLedgerForTheNextSave() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteAccountingTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)
        let day = DiskWriteAccountingReporter.dayKey(Date())

        accounting.add("logs", bytes: 1000)
        let line = reporter.report(reason: "foreground", savesLedger: false)
        XCTAssertTrue(line.hasPrefix("Disk writes (foreground): 1000 B"), line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerPath), "a report that does not save leaves the file alone")
        XCTAssertTrue(reporter.summary().contains("\(day): 1000 B"), "the in-memory ledger has it")

        // Nothing was written since: the next saving report still writes what the previous one kept.
        let background = reporter.report(reason: "background")
        XCTAssertTrue(background.hasPrefix("Disk writes (background): 0 B"), background)
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1000])

        // A file already on disk is not rewritten by a report that does not save.
        accounting.add("logs", bytes: 24)
        reporter.report(reason: "foreground", savesLedger: false)
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1000])
        reporter.report(reason: "hourly")
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1024])

        // Once saved, a report with nothing new does not rewrite the file.
        try FileManager.default.removeItem(atPath: ledgerPath)
        reporter.report(reason: "background")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerPath))
    }

    /// iOS may kill the app while it is suspended. What a report kept only in memory reaches the file before the app
    /// is suspended, however little was written since.
    func testAReportBeforeSuspensionSavesWhatAReportKeptInMemory() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteAccountingTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)
        let day = DiskWriteAccountingReporter.dayKey(Date())

        accounting.add("logs", bytes: 1000)
        reporter.report(reason: "foreground", savesLedger: false)
        accounting.add("logs", bytes: 24)
        let line = reporter.reportIfPending(atLeast: 1024 * 1024, reason: "suspend")
        XCTAssertNotNil(line)
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1024])

        // With everything saved, a small amount waits again.
        accounting.add("logs", bytes: 1)
        XCTAssertNil(reporter.reportIfPending(atLeast: 1024 * 1024, reason: "suspend"))
        XCTAssertEqual(DiskWriteLedger.load(path: ledgerPath).days[day]?.bytes, ["logs": 1024])
    }

    func testAReportWithNothingWrittenDoesNotRewriteTheLedger() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteAccountingTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let reporter = DiskWriteAccountingReporter(accounting: DiskWriteAccounting(), ledgerPath: ledgerPath)
        reporter.report(reason: "hourly")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerPath))
    }

    func testTheLedgerKeepsTwoWeeks() {
        var ledger = DiskWriteLedger()
        for day in 1 ... 20 {
            ledger.add(DiskWriteSnapshot(bytes: ["a": 1], writes: ["a": 1]), day: day < 10 ? "2026-10-0\(day)" : "2026-10-\(day)")
        }
        XCTAssertEqual(ledger.days.count, DiskWriteLedger.keptDays)
        XCTAssertNil(ledger.days["2026-10-06"])
        XCTAssertNotNil(ledger.days["2026-10-07"])
    }

    func testCallSitesAreKeptApartFromTheTotalsAndReachTheLedger() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteLedgerSites-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)
        accounting.add(DiskWriteCategory.sqliteWal(database: "postbox/db"), bytes: 8192)
        accounting.addSite("A.swift:1", bytes: 4096)
        accounting.addSite("A.swift:1", bytes: 4096)
        accounting.addSite("B.swift:2", bytes: 100)
        reporter.report(reason: "hourly")
        accounting.addSite("B.swift:2", bytes: 50)
        reporter.report(reason: "hourly")

        let day = try XCTUnwrap(DiskWriteLedger.load(path: ledgerPath).days.values.first)
        XCTAssertEqual(day.snapshot.totalBytes, 8192, "call sites are a breakdown, not extra bytes")
        XCTAssertEqual(day.siteBytes, ["A.swift:1": 8192, "B.swift:2": 150])
        XCTAssertEqual(day.siteWrites, ["A.swift:1": 2, "B.swift:2": 2])
        XCTAssertEqual(day.snapshot.topSites(limit: 1).first?.site, "A.swift:1")
        XCTAssertTrue(DiskWriteLedger.load(path: ledgerPath).formattedDays().contains("A.swift:1 8.0 KB (2 commits)"))
    }

    func testTheLedgerKeepsTheBiggestCallSitesOfADay() {
        var ledger = DiskWriteLedger()
        var siteBytes: [String: Int64] = [:]
        var siteWrites: [String: Int64] = [:]
        for index in 1 ... 30 {
            siteBytes["S.swift:\(index)"] = Int64(index)
            siteWrites["S.swift:\(index)"] = 1
        }
        ledger.add(DiskWriteSnapshot(siteBytes: siteBytes, siteWrites: siteWrites), day: "2026-11-13")
        let day = ledger.days["2026-11-13"]
        XCTAssertEqual(day?.siteBytes.count, DiskWriteLedger.keptSites)
        XCTAssertNotNil(day?.siteBytes["S.swift:30"])
        XCTAssertNil(day?.siteBytes["S.swift:1"])
    }

    func testLaunchAndResumeDurationsFormADayHistogramInTheLedger() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteLedgerLaunch-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath)
        LaunchHistogram.record("launch.firstFrame", seconds: 0.18, accounting: accounting)
        LaunchHistogram.record("launch.firstFrame", seconds: 0.2, accounting: accounting)
        LaunchHistogram.record("launch.firstFrame", seconds: 7.5, accounting: accounting)
        LaunchHistogram.record("resume.firstFrame", seconds: 0.012, accounting: accounting)
        LaunchHistogram.record("resume.firstFrame", seconds: -1.0, accounting: accounting)
        reporter.report(reason: "hourly")

        let day = try XCTUnwrap(DiskWriteLedger.load(path: ledgerPath).days.values.first)
        XCTAssertEqual(day.counters["launch.firstFrame.le250ms"], 2)
        XCTAssertEqual(day.counters["launch.firstFrame.gt5000ms"], 1)
        XCTAssertEqual(day.counters["launch.firstFrame.count"], 3)
        XCTAssertEqual(day.counters["launch.firstFrame.sumMs"], 180 + 200 + 7500)
        XCTAssertEqual(day.counters["resume.firstFrame.le100ms"], 1)
        XCTAssertEqual(day.counters["resume.firstFrame.count"], 1)
        XCTAssertEqual(day.snapshot.totalBytes, 0, "counters are not disk writes")
        XCTAssertTrue(DiskWriteLedger.load(path: ledgerPath).formattedDays().contains("launch.firstFrame.count=3"))
        XCTAssertEqual(LaunchHistogram.bucketName(milliseconds: 100), "le100ms")
        XCTAssertEqual(LaunchHistogram.bucketName(milliseconds: 101), "le250ms")
    }

    func testALedgerWrittenBeforeCallSitesStillLoads() throws {
        let json = #"{"days":{"2026-11-12":{"bytes":{"logs":5},"writes":{"logs":1}}}}"#
        let ledger = try JSONDecoder().decode(DiskWriteLedger.self, from: Data(json.utf8))
        XCTAssertEqual(ledger.days["2026-11-12"]?.bytes["logs"], 5)
        XCTAssertEqual(ledger.days["2026-11-12"]?.siteBytes, [:])
    }

    // MARK: This launch's writes by writer (owner's report 2026-12-03: 226.5 MB in one launch, ~60 MB explained)

    func testTheLaunchBreakdownRanksTheWritersAndWhatNoWriterReported() {
        let snapshot = DiskWriteSnapshot(bytes: ["sqlite.wal.postbox/db": 39_006_208, "mediaBox.other": 10_485_760, "logs": 524_288], writes: ["sqlite.wal.postbox/db": 9035, "mediaBox.other": 120, "logs": 40])
        let lines = snapshot.launchBreakdownLines(logicalWriteBytes: 237_502_464)
        XCTAssertEqual(lines, [
            "Disk writes by writer, this launch, largest first: writers 47.7 MB of the kernel's 226.5 MB, unattributed 178.8 MB",
            "    unattributed 178.8 MB (no writer reported it)",
            "    sqlite.wal.postbox/db 37.2 MB (9035 writes)",
            "    mediaBox.other 10.0 MB (120 writes)",
            "    logs 512.0 KB (40 writes)"
        ])
    }

    func testTheLaunchBreakdownSumsTheTailButAlwaysShowsTheUnattributedPart() {
        let snapshot = DiskWriteSnapshot(bytes: ["a": 3 * 1_048_576, "b": 2 * 1_048_576, "c": 1_048_576, "d": 10], writes: ["a": 1, "b": 1, "c": 1, "d": 1])
        let lines = snapshot.launchBreakdownLines(logicalWriteBytes: 6 * 1_048_576 + 10 + 1_572_864, limit: 2)
        XCTAssertEqual(lines, [
            "Disk writes by writer, this launch, largest first: writers 6.0 MB of the kernel's 7.5 MB, unattributed 1.5 MB",
            "    a 3.0 MB (1 writes)",
            "    b 2.0 MB (1 writes)",
            "    unattributed 1.5 MB (no writer reported it)",
            "    others 1.0 MB (2 writes)"
        ])
    }

    func testTheLaunchBreakdownSaysWhenTheWritersReportMoreThanTheKernelCounted() {
        let snapshot = DiskWriteSnapshot(bytes: ["a": 5 * 1_048_576], writes: ["a": 2])
        let lines = snapshot.launchBreakdownLines(logicalWriteBytes: 4 * 1_048_576)
        XCTAssertEqual(lines, [
            "Disk writes by writer, this launch, largest first: writers 5.0 MB of the kernel's 4.0 MB, unattributed 0 B (the writers reported 1.0 MB more than the kernel counted)",
            "    a 5.0 MB (2 writes)"
        ])
    }

    func testTheLaunchBreakdownWithoutTheKernelCount() {
        let snapshot = DiskWriteSnapshot(bytes: ["a": 2048], writes: ["a": 1])
        XCTAssertEqual(snapshot.launchBreakdownLines(logicalWriteBytes: nil), [
            "Disk writes by writer, this launch, largest first: writers 2.0 KB (the kernel's count is not available on this device)",
            "    a 2.0 KB (1 writes)"
        ])
    }

    func testTheLaunchBreakdownOfALaunchNoWriterReported() {
        XCTAssertEqual(DiskWriteSnapshot().launchBreakdownLines(logicalWriteBytes: 2048), [
            "Disk writes by writer, this launch, largest first: writers 0 B of the kernel's 2.0 KB, unattributed 2.0 KB",
            "    unattributed 2.0 KB (no writer reported it)"
        ])
    }

    func testTheLaunchBreakdownListsThisLaunchsPostboxCallSites() {
        let snapshot = DiskWriteSnapshot(bytes: ["sqlite.wal.postbox/db": 8192], writes: ["sqlite.wal.postbox/db": 2], siteBytes: ["A.swift:1": 8192], siteWrites: ["A.swift:1": 2])
        let lines = snapshot.launchBreakdownLines(logicalWriteBytes: 8192)
        XCTAssertTrue(lines.contains("Postbox WAL by call site, this launch: A.swift:1 8.0 KB (2 commits)"))
        XCTAssertEqual(lines.last, "Postbox WAL attributed to call sites: 8.0 KB of 8.0 KB, not attributed 0 B")
        XCTAssertEqual(lines.first, "Disk writes by writer, this launch, largest first: writers 8.0 KB of the kernel's 8.0 KB, unattributed 0 B")
        XCTAssertFalse(lines.dropFirst().contains { $0.contains("unattributed") }, "an unattributed part of 0 B gets no entry")
    }

    func testTheBreakdownSaysHowMuchPostboxWalNoCallSiteReported() {
        let snapshot = DiskWriteSnapshot(bytes: ["sqlite.wal.postbox/db": 10 * 1048576, "sqlite.wal.other/db": 999], writes: [:], siteBytes: ["A.swift:1": 7 * 1048576], siteWrites: ["A.swift:1": 3])
        XCTAssertEqual(snapshot.walAttributionLine(), "Postbox WAL attributed to call sites: 7.0 MB of 10.0 MB, not attributed 3.0 MB")
    }

    /// The in-memory counters are this process's since it started; the hourly, background and foreground reports
    /// take deltas for the ledger and do not reset them, so the launch breakdown has every write since launch.
    func testReportsDoNotResetWhatTheLaunchBreakdownReads() {
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: nil)
        accounting.add("logs", bytes: 1000)
        reporter.report(reason: "hourly")
        accounting.add("logs", bytes: 24)
        reporter.report(reason: "foreground", savesLedger: false)
        XCTAssertEqual(accounting.snapshot().bytes["logs"], 1024)
        XCTAssertTrue(accounting.snapshot().launchBreakdownLines(logicalWriteBytes: 1024).contains("    logs 1.0 KB (2 writes)"))
    }

    // MARK: Launch and resume histograms per day and app build (EN-02: a day with an update mixed two builds)

    func testLaunchAndResumeCountersAreKeptPerBuild() throws {
        let directory = NSTemporaryDirectory() + "DiskWriteLedgerBuilds-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer {
            let _ = try? FileManager.default.removeItem(atPath: directory)
        }
        let ledgerPath = directory + "/disk-writes.json"
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: ledgerPath, build: "202612022013")
        XCTAssertEqual(reporter.build, "202612022013")
        LaunchHistogram.record("resume.firstFrame", seconds: 0.08, accounting: accounting)
        reporter.report(reason: "hourly")
        LaunchHistogram.record("resume.firstFrame", seconds: 0.3, accounting: accounting)
        reporter.report(reason: "background")

        // The update: the next process runs another build on the same day.
        let next = DiskWriteAccounting()
        let nextReporter = DiskWriteAccountingReporter(accounting: next, ledgerPath: ledgerPath, build: "202612031543")
        LaunchHistogram.record("resume.firstFrame", seconds: 0.05, accounting: next)
        next.add("logs", bytes: 10)
        nextReporter.report(reason: "hourly")

        let day = try XCTUnwrap(DiskWriteLedger.load(path: ledgerPath).days[DiskWriteAccountingReporter.dayKey(Date())])
        XCTAssertEqual(day.countersByBuild["202612022013"]?["resume.firstFrame.count"], 2)
        XCTAssertEqual(day.countersByBuild["202612022013"]?["resume.firstFrame.sumMs"], 380)
        XCTAssertEqual(day.countersByBuild["202612031543"]?["resume.firstFrame.count"], 1)
        XCTAssertEqual(day.counters, [:], "a known build's counters stay out of the day's unkeyed ones")
        XCTAssertEqual(day.bytes["logs"], 10, "disk writes stay per day")
        XCTAssertTrue(DiskWriteLedger.load(path: ledgerPath).formattedDays().contains("Counters, build 202612031543: resume.firstFrame.count=1"))
    }

    func testALaterAddKeepsEveryBuildsCountersAndTheLedgerSurvivesEncoding() throws {
        var ledger = DiskWriteLedger()
        ledger.add(DiskWriteSnapshot(bytes: ["a": 1], writes: ["a": 1]), day: "2026-12-04", build: "B")
        XCTAssertEqual(ledger.days["2026-12-04"]?.countersByBuild, [:], "no counters, no build entry")
        ledger.add(DiskWriteSnapshot(counters: ["resume.firstFrame.count": 1]), day: "2026-12-04", build: "B")
        ledger.add(DiskWriteSnapshot(counters: ["resume.firstFrame.count": 2]), day: "2026-12-04", build: "C")
        ledger.add(DiskWriteSnapshot(bytes: ["a": 1], writes: ["a": 1]), day: "2026-12-04", build: "B")
        ledger.add(DiskWriteSnapshot(counters: ["launch.firstFrame.count": 1]), day: "2026-12-04")
        let day = try XCTUnwrap(ledger.days["2026-12-04"])
        XCTAssertEqual(day.countersByBuild, ["B": ["resume.firstFrame.count": 1], "C": ["resume.firstFrame.count": 2]])
        XCTAssertEqual(day.counters, ["launch.firstFrame.count": 1], "a reporter without a build keeps the unkeyed counters")
        XCTAssertEqual(day.bytes, ["a": 2])
        let decoded = try JSONDecoder().decode(DiskWriteLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(decoded, ledger)
    }

    func testADayWithoutBuildCountersKeepsItsShapeOnDisk() throws {
        var ledger = DiskWriteLedger()
        ledger.add(DiskWriteSnapshot(bytes: ["a": 1], writes: ["a": 1], counters: ["launch.firstFrame.count": 1]), day: "2026-12-04")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode(ledger), as: UTF8.self)
        XCTAssertEqual(text, #"{"days":{"2026-12-04":{"bytes":{"a":1},"counters":{"launch.firstFrame.count":1},"siteBytes":{},"siteWrites":{},"writes":{"a":1}}}}"#)
    }

    func testTheCurrentLedgerHasWhatWasCountedSinceTheLastReport() {
        let accounting = DiskWriteAccounting()
        let reporter = DiskWriteAccountingReporter(accounting: accounting, ledgerPath: nil, build: "B")
        LaunchHistogram.record("launch.firstFrame", seconds: 0.3, accounting: accounting)
        let today = DiskWriteAccountingReporter.dayKey(Date())
        XCTAssertEqual(reporter.currentLedger().days[today]?.countersByBuild["B"]?["launch.firstFrame.count"], 1)
    }

    /// 2026-12-03 from the owner's ledger, written before builds were kept apart: still read, as "build not recorded".
    func testCountersWrittenBeforeBuildsWereKeptApartStillRead() throws {
        let json = #"{"days":{"2026-12-03":{"bytes":{},"writes":{},"counters":{"resume.firstFrame.count":164,"resume.firstFrame.sumMs":21992,"resume.firstFrame.le100ms":40,"resume.firstFrame.le250ms":115,"resume.firstFrame.le500ms":7,"resume.firstFrame.le1000ms":2}}}}"#
        let ledger = try JSONDecoder().decode(DiskWriteLedger.self, from: Data(json.utf8))
        XCTAssertEqual(ledger.days["2026-12-03"]?.countersByBuild, [:])
        let entries = LaunchHistogram.entries(in: ledger)
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertNil(entry.build)
        XCTAssertEqual(entry.kind, "resume.firstFrame")
        XCTAssertEqual(entry.count, 164)
        XCTAssertEqual(entry.meanMs ?? 0, 134.1, accuracy: 0.05)
        XCTAssertEqual(entry.share(atMostMs: 100) ?? 0, 0.2439, accuracy: 0.0001)
        XCTAssertEqual(entry.count(overMs: 250), 9)
        XCTAssertEqual(LaunchHistogram.entryLine(entry), "2026-12-03 resume.firstFrame, build not recorded: 164 times, mean 134.1 ms, 24% within 100 ms, 9 over 250 ms (le100ms 40, le250ms 115, le500ms 7, le1000ms 2)")
    }

    func testTheFirstFrameReportSplitsADayByBuildNewestFirst() {
        var ledger = DiskWriteLedger()
        ledger.add(DiskWriteSnapshot(counters: ["resume.firstFrame.count": 131, "resume.firstFrame.sumMs": 17570, "resume.firstFrame.le100ms": 32, "resume.firstFrame.le250ms": 93, "resume.firstFrame.le500ms": 4, "resume.firstFrame.le1000ms": 2]), day: "2026-12-03", build: "202612022013")
        ledger.add(DiskWriteSnapshot(counters: ["resume.firstFrame.count": 33, "resume.firstFrame.sumMs": 4422, "resume.firstFrame.le100ms": 8, "resume.firstFrame.le250ms": 22, "resume.firstFrame.le500ms": 3, "launch.firstFrame.count": 1, "launch.firstFrame.sumMs": 350, "launch.firstFrame.le500ms": 1]), day: "2026-12-03", build: "202612031543")
        ledger.add(DiskWriteSnapshot(counters: ["resume.firstFrame.count": 2, "resume.firstFrame.sumMs": 180, "resume.firstFrame.le100ms": 2]), day: "2026-12-02")
        let lines = LaunchHistogram.reportText(ledger).components(separatedBy: "\n")
        XCTAssertTrue(lines[0].hasPrefix("Time to first frame, per day and app build"), lines[0])
        let entries = lines.filter { $0.hasPrefix("2026-") }
        XCTAssertEqual(entries, [
            "2026-12-03 launch.firstFrame, build 202612031543: 1 times, mean 350.0 ms, 0% within 100 ms, 1 over 250 ms (le500ms 1)",
            "2026-12-03 resume.firstFrame, build 202612031543: 33 times, mean 134.0 ms, 24% within 100 ms, 3 over 250 ms (le100ms 8, le250ms 22, le500ms 3)",
            "2026-12-03 resume.firstFrame, build 202612022013: 131 times, mean 134.1 ms, 24% within 100 ms, 6 over 250 ms (le100ms 32, le250ms 93, le500ms 4, le1000ms 2)",
            "2026-12-02 resume.firstFrame, build not recorded: 2 times, mean 90.0 ms, 100% within 100 ms, 0 over 250 ms (le100ms 2)"
        ])
    }

    func testTheFirstFrameReportOfAnEmptyLedgerSaysSo() {
        XCTAssertTrue(LaunchHistogram.reportText(DiskWriteLedger()).contains("No launch or resume was measured yet."))
    }
}

final class DiskWriteAccountingReportingTests: XCTestCase {
    func testTheAppReporterIsInstalledOnce() {
        let first = DiskWriteAccountingReporting.install(ledgerPath: NSTemporaryDirectory() + "a.json", build: "202612031543")
        let second = DiskWriteAccountingReporting.install(ledgerPath: NSTemporaryDirectory() + "b.json")
        XCTAssertTrue(first === second)
        XCTAssertEqual(first.build, "202612031543", "the app's reporter keys the launch and resume counters by its build")
        XCTAssertTrue(DiskWriteAccountingReporting.current === first)
        XCTAssertEqual(DiskWriteAccountingReporting.ledgerPath, NSTemporaryDirectory() + "a.json")
    }
}

private final class Atomic<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(value: T) {
        self.stored = value
    }

    var value: T {
        get {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.stored
        }
        set {
            self.lock.lock()
            self.stored = newValue
            self.lock.unlock()
        }
    }
}
