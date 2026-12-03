import Foundation
import XCTest
import SwiftSignalKit
import Postbox
@testable import TelegramCore

/// The short log (`critlog-*.txt`) is written in every build, whatever "Log to File" says: it is
/// the small always-on log of MTProto and Postbox events. On device it cost ~0.3 s of write()
/// per session because every entry was its own write. Entries are now batched; these tests pin
/// that nothing is lost or reordered and that sync() and collection see everything.
final class LoggerShortLogTests: XCTestCase {
    private var basePath: String!

    override func setUp() {
        super.setUp()
        self.basePath = NSTemporaryDirectory() + "LoggerShortLogTests-" + UUID().uuidString
    }

    override func tearDown() {
        let _ = try? FileManager.default.removeItem(atPath: self.basePath)
        super.tearDown()
    }

    // The app's Logger lives forever; its files must be released on its queue, so test
    // loggers are never released either.
    private static var loggers: [Logger] = []

    private func makeLogger() -> Logger {
        let logger = Logger(rootPath: self.basePath, basePath: self.basePath + "/logs")
        logger.logToFile = false
        logger.logToConsole = false
        LoggerShortLogTests.loggers.append(logger)
        return logger
    }

    private func collectShortLog(_ logger: Logger) -> [(Double, String)] {
        let semaphore = DispatchSemaphore(value: 0)
        var result: [(Double, String)] = []
        let disposable = logger.collectShortLog().start(next: { value in
            result = value
            semaphore.signal()
        })
        XCTAssertEqual(semaphore.wait(timeout: .now() + 10.0), .success)
        disposable.dispose()
        return result
    }

    private func shortLogFileBytes() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: self.basePath + "/logs")) ?? []
        var total = 0
        for name in files where name.hasPrefix("critlog-") {
            var value = stat()
            if stat(self.basePath + "/logs/" + name, &value) == 0 {
                total += Int(value.st_size)
            }
        }
        return total
    }

    func testEveryShortLogEntryIsCollectedInOrder() {
        let logger = self.makeLogger()
        for i in 0 ..< 500 {
            logger.shortLog("Test", "entry \(i)")
        }
        let events = self.collectShortLog(logger)
        // collectShortLog returns the newest 1000 events, newest first.
        XCTAssertEqual(events.count, 500)
        XCTAssertEqual(events.first?.1, "entry 499")
        XCTAssertEqual(events.last?.1, "entry 0")
        for (index, event) in events.reversed().enumerated() {
            XCTAssertEqual(event.1, "entry \(index)")
        }
    }

    func testSyncPutsEveryEntryOnDisk() {
        let logger = self.makeLogger()
        var expectedBytes = 0
        for i in 0 ..< 200 {
            let text = "sync entry \(i)"
            expectedBytes += 8 + 4 + 8 + text.utf8.count
            logger.shortLog("Test", text)
        }
        logger.sync()
        XCTAssertEqual(self.shortLogFileBytes(), expectedBytes)
    }

    func testEntriesReachTheDiskWithoutAnExplicitSync() {
        let logger = self.makeLogger()
        logger.shortLog("Test", "lonely entry")
        let expectedBytes = 8 + 4 + 8 + "lonely entry".utf8.count
        let deadline = Date().addingTimeInterval(5.0)
        while self.shortLogFileBytes() < expectedBytes, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(self.shortLogFileBytes(), expectedBytes)
    }

    func testTheShortLogRotatesIntoANewFileWithoutLosingEntries() {
        let logger = self.makeLogger()
        // 1 MB per file: ~1.3 MB of entries needs a second file.
        let payload = String(repeating: "x", count: 1000)
        for i in 0 ..< 1300 {
            logger.shortLog("Test", "\(i) \(payload)")
        }
        logger.sync()
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: self.basePath + "/logs")) ?? []).filter { $0.hasPrefix("critlog-") }
        XCTAssertGreaterThanOrEqual(files.count, 2)
        XCTAssertEqual(self.shortLogFileBytes(), 1300 * (8 + 4 + 8 + payload.utf8.count) + (0 ..< 1300).reduce(0, { $0 + "\($1) ".utf8.count }))
    }

    /// The Notification Service installs its logger with `shortLogLeavesOutDatabaseOpens` and flushes its logs at the
    /// end of every push (`flushPendingLogsAndWait`, before its process activity ends and the process may be suspended
    /// or killed). The routine lines of its database opens never reach the short log, the rest do in order, and the
    /// flush writes the line that counts what was left out. The shared filter is process-wide: the test drains it first
    /// and puts the previous logger back.
    func testANotificationServicePushWritesItsCountsWhenItsLogsAreFlushed() {
        let previous = Logger.sharedIfInstalled
        let logger = self.makeLogger()
        Logger.setSharedLogger(logger, shortLogLeavesOutDatabaseOpens: true)
        defer {
            if let previous {
                Logger.setSharedLogger(previous)
            } else {
                Logger.setSharedLogger(logger)
            }
        }
        XCTAssertTrue(ShortLogFilter.shared.leavesOutDatabaseOpens)
        // What earlier tests left out goes out now, before the marker.
        logger.flushPendingLogsAndWait()
        logger.shortLog("Test", "push begins")

        let routine = [
            "Instance Postbox.SqliteValueBox opening sqlite at /x/accounts-metadata/db/db_sqlite",
            "Did open DB at /x/accounts-metadata/db/db_sqlite",
            "DB size at db_sqlite: 1.7 MB, WAL 0.9 MB",
            "Did set up cipher",
            "probeEncryption prepare...",
            "probeEncryption prepare done",
            "probeEncryption step done",
            "Did set up encryption",
            "Did set up pragmas",
            "Did set up checkpoint_fullfsync",
            "Did begin transaction",
            "Did load tables",
            "Did commit final",
            "AccountManager: currentAccountId = Optional(TelegramCore.AccountRecordId(rawValue: 1))",
            "AccountManager initialization took 4.5 ms",
        ]
        let kept = [
            "AccountManager: access challenge not resolved at open (open-time resolve without migration): keychain(-25308)",
            "Postbox load took 812.5 ms",
            "setCanBeginTransactions false at 1796294648, queued=0",
        ]
        for line in routine.prefix(13) {
            postboxLog(line)
        }
        postboxLog(kept[0])
        for line in routine.suffix(2) {
            postboxLog(line)
        }
        postboxLog(kept[1])
        logger.shortLog("NotificationService", "NotificationService a1b2c3 outcome: silent after 0.02 s")
        postboxLog(kept[2])
        logger.flushPendingLogsAndWait()

        // collectShortLog is newest first.
        let texts = self.collectShortLog(logger).map { $0.1 }.reversed().map { $0 }
        guard let marker = texts.lastIndex(of: "push begins") else {
            XCTFail("the marker line is missing")
            return
        }
        let push = Array(texts[(marker + 1)...])
        for line in routine {
            XCTAssertFalse(push.contains(line), line)
        }
        let summaries = push.filter { $0.hasPrefix("Short log left out in the last ") }
        XCTAssertEqual(summaries.count, 1, "\(summaries)")
        // Database opens are the last kind the line names.
        XCTAssertTrue(summaries.first?.hasSuffix(" database open lines 15") == true, "\(summaries)")
        // The kept lines in order (another test's leftover work may log in between), then the summary.
        let expected = [kept[0], kept[1], "NotificationService a1b2c3 outcome: silent after 0.02 s", kept[2]]
        var found = 0
        var lastFoundIndex = -1
        for (index, line) in push.enumerated() where found < expected.count && line == expected[found] {
            found += 1
            lastFoundIndex = index
        }
        XCTAssertEqual(found, expected.count, "\(push)")
        if let summaryIndex = push.firstIndex(where: { $0.hasPrefix("Short log left out in the last ") }) {
            XCTAssertGreaterThan(summaryIndex, lastFoundIndex)
        }
    }

    func testBenchmarkShortLogThroughput() {
        let count = 20_000
        var results: [String] = []
        for (label, flushSize) in [("one write per entry (old)", 1), ("batched", 32 * 1024)] {
            let logger = self.makeLogger()
            logger.shortLogFlushSize = flushSize
            logger.shortLog("Test", "warm up")
            logger.sync()
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0 ..< count {
                logger.shortLog("Api", "[MTProto#0x1@0x2 preparing request \(i) (12345678)]")
            }
            logger.sync()
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            results.append("\(label) \(String(format: "%.1f", elapsed * 1000)) ms")
            let _ = try? FileManager.default.removeItem(atPath: self.basePath + "/logs")
        }
        print("BENCH shortLog x\(count) incl. writing to disk: " + results.joined(separator: ", "))
    }
}
