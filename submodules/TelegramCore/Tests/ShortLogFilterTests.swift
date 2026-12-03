import Foundation
import XCTest
@testable import TelegramCore

/// The short log (`critlog-*.txt`, 1 MB per file, 20 files) filled a file in as little as 55 minutes on a tester's
/// device, much of it routine: msgsAck and ping sends, every Postbox transaction over 10 ms, one hole-removal line per
/// tag space and the cleanup's in-memory size reports. `ShortLogFilter` keeps those out of the short log (the full log
/// still has them; replaying that device's short logs, ~37% of the bytes go), counts them, and writes the counts in one
/// summary line every few minutes and when the logs are flushed. In the Notification Service it also counts the routine
/// lines of its database opens, 48 of the 51 lines a push wrote (owner's report 2026-12-03).
final class ShortLogFilterTests: XCTestCase {
    func testAcksAndPingsAreLeftOutAndCounted() {
        let filter = ShortLogFilter()
        XCTAssertFalse(filter.admitMTProto("[MTProto#0xe000001139e6140@0x200000113a56400 preparing msgsAck (7712233845514578944/0)]"))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0xe000001139e6140@0x200000113a56400 preparing ping (7712233845514480640/0)]"))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(msgsAck: 1, ping: 1))
    }

    func testOtherMTProtoLinesStay() {
        let filter = ShortLogFilter()
        // Containers map request ids to the container id that acks and bad_msg_notification refer to; file parts are
        // the evidence for a stalled download; a time-fix ping is rare.
        let kept = [
            "[MTProto#0x20000012a4156c0@0x200000113a56400 preparing upload.getFile (7712233915176162304/0)]",
            "    container (7712233845538077696) of (7712233845538008064), in 2972624493331132588",
            "[MTProto#0x1@0x2 sending time fix ping (7712233845514480640/0, 12)]",
            "[MTProto#0x1@0x2 preparing messages.setTyping (7712233845514480640/3)]",
            "[MTProto#0x1@0x2 preparing ping_delay_disconnect (7712233845514480640/0)]",
            "preparing msgsAck (1/0)",
        ]
        for line in kept {
            XCTAssertTrue(filter.admitMTProto(line), line)
        }
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
    }

    func testTransactionMillisecondsAreParsed() {
        XCTAssertEqual(ShortLogFilter.transactionMilliseconds("Postbox transaction took 34.26694869995117 ms, from: submodules/TelegramCore/Sources/State/AccountViewTracker.swift:2384 keys: orderedItemList"), 34.26694869995117)
        XCTAssertEqual(ShortLogFilter.transactionMilliseconds("Postbox transaction took 120.5 ms, from: a.swift:1"), 120.5)
        // With the thread's CPU time (Postbox since 2026-12-02): the wall time is still the one read.
        XCTAssertEqual(ShortLogFilter.transactionMilliseconds("Postbox transaction took 4322.636961936951 ms (cpu 81.2 ms), from: a.swift:97"), 4322.636961936951)
        XCTAssertNil(ShortLogFilter.transactionMilliseconds("Postbox transaction took abc ms, from: a.swift:1"))
        XCTAssertNil(ShortLogFilter.transactionMilliseconds("Postbox transaction took 12.0"))
        XCTAssertNil(ShortLogFilter.transactionMilliseconds("Postbox slow transaction (60.0 ms) live views: chatList=1"))
    }

    func testOnlySlowTransactionsReachTheShortLog() {
        let filter = ShortLogFilter()
        XCTAssertFalse(filter.admitPostbox("Postbox transaction took 12.13 ms, from: a.swift:8", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("Postbox transaction took 49.99 ms, from: a.swift:8", now: 1000.0))
        // 50 ms is where Postbox also logs the live views of a slow transaction: the two lines stay together.
        XCTAssertTrue(filter.admitPostbox("Postbox transaction took 50.0 ms, from: a.swift:8", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("Postbox transaction took 812.4 ms, from: a.swift:8", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("Postbox slow transaction (812.4 ms) live views: chatList=1", now: 1000.0))
        // A line that does not parse is kept.
        XCTAssertTrue(filter.admitPostbox("Postbox transaction took ? ms, from: a.swift:8", now: 1000.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(fastTransactions: 2))
    }

    func testAHoleRemovalIsLoggedOnceForAllItsSpaces() {
        let filter = ShortLogFilter()
        let prefix = "MessageHistoryHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 1099505434) namespace: 0 space: "
        XCTAssertTrue(filter.admitPostbox(prefix + ".everywhere range: 236257...236259", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox(prefix + ".tag32 range: 236257...236259", now: 1000.001))
        XCTAssertFalse(filter.admitPostbox(prefix + ".tag2 range: 236257...236259", now: 1000.002))
        // Another range, another namespace or another peer is a new removal.
        XCTAssertTrue(filter.admitPostbox(prefix + ".tag2 range: 236260...236261", now: 1000.003))
        XCTAssertTrue(filter.admitPostbox("MessageHistoryHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 1099505434) namespace: 1 space: .tag2 range: 236260...236261", now: 1000.004))
        XCTAssertTrue(filter.admitPostbox("MessageHistoryHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 7) namespace: 1 space: .tag2 range: 236260...236261", now: 1000.005))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(holeSpaces: 2))
    }

    func testTheSameHoleRemovedAgainLaterIsLoggedAgain() {
        let filter = ShortLogFilter()
        let line = "MessageHistoryHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 5) namespace: 0 space: .everywhere range: 1...9"
        XCTAssertTrue(filter.admitPostbox(line, now: 1000.0))
        XCTAssertTrue(filter.admitPostbox(line, now: 1000.0 + ShortLogFilter.holeRepeatWindow + 0.1))
        // Any other line kept in between ends the run as well.
        XCTAssertTrue(filter.admitPostbox("Postbox transaction took 70.0 ms, from: a.swift:8", now: 1002.0))
        XCTAssertTrue(filter.admitPostbox(line, now: 1002.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
    }

    func testCleanupSizeReportsAreLeftOutButItsOtherLinesStay() {
        let filter = ShortLogFilter()
        XCTAssertFalse(filter.admitPostbox("TimeBasedCleanup in-memory size: 0 MB", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("TimeBasedCleanup: scan id: 42 finished", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("[TimeBasedCleanup] 1.5 s removed 3 short-lived files, 4 general files, 0 limit files", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("Did open DB at /tmp/db_sqlite", now: 1000.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(cleanupSizeReports: 1))
    }

    /// 13.5 (TestFlight 202612021030, the owner's report of 2026-12-02): a thread's hole index logs once when it is
    /// first used, and channels' comment threads made that 4850 lines in one short-log file, 46% of its bytes.
    func testThreadHoleIndexInitializationsAreLeftOutAndCounted() {
        let filter = ShortLogFilter()
        XCTAssertFalse(filter.admitPostbox("MessageHistoryThreadHoleIndexTable: Initializing 2:Id(rawValue: 1617210709) 1", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("MessageHistoryThreadHoleIndexTable: Initializing 2:Id(rawValue: 4454351978) 3138", now: 1000.0))
        // The thread table's other lines and the history hole table's stay.
        XCTAssertTrue(filter.admitPostbox("MessageHistoryThreadHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 5) threadId: 7", now: 1000.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(threadHoleInits: 2))
    }

    /// The MTProto Rust engine's media, worker, transfer and CDN sessions pause and resume as transfers come and go:
    /// 860 lines in that file (6.5%). The main session's pause and resume follow the app's foreground and stay.
    func testOnlyTheMainRustSessionsPauseAndResumeStay() {
        let filter = ShortLogFilter()
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#1537 dc2 media] pause"))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#1537 dc2 media] resume"))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#12 dc4 worker] resume"))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#12 dc4 transfer] pause"))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#12 dc5 cdn] pause"))
        let kept = [
            "[MTProtoRust#3 dc2 main] pause",
            "[MTProtoRust#3 dc2 main] resume",
            "[MTProtoRust#1537 dc2 media] connection failed: timeout",
            "[MTProtoRust#1537 dc2 media] resume after 3 s",
            "pause",
        ]
        for line in kept {
            XCTAssertTrue(filter.admitRustEngine(line), line)
        }
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(workerSessionPauses: 5))
    }

    func testTheSummaryCountsTheNewKinds() {
        let filter = ShortLogFilter()
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("MessageHistoryThreadHoleIndexTable: Initializing 2:Id(rawValue: 1) 1", now: 1000.0))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#1 dc2 media] pause"))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#1 dc2 media] resume"))
        XCTAssertEqual(filter.takeSummary(now: 1060.0, force: true), "Short log left out in the last 60 s: thread hole inits 1, worker session pauses 2")
    }

    /// The summary names only the kinds it left out: the Notification Service writes one at the end of every push, and
    /// the seven zero counts made that line 170 bytes where 60 say the same.
    func testTheSummaryNamesOnlyTheKindsLeftOut() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing msgsAck (1/0)]"))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (2/0)]"))
        XCTAssertFalse(filter.admitPostbox("Postbox transaction took 11.0 ms, from: a.swift:8", now: 1000.0))
        let prefix = "MessageHistoryHoleIndexTable: removeInternal peerId: 2:Id(rawValue: 5) namespace: 0 space: "
        XCTAssertTrue(filter.admitPostbox(prefix + ".everywhere range: 1...9", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox(prefix + ".tag2 range: 1...9", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("TimeBasedCleanup in-memory size: 0 MB", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("MessageHistoryThreadHoleIndexTable: Initializing 2:Id(rawValue: 1) 1", now: 1000.0))
        XCTAssertFalse(filter.admitRustEngine("[MTProtoRust#1 dc2 media] pause"))
        XCTAssertFalse(filter.admitPostbox("Did load tables", now: 1000.0))
        XCTAssertEqual(filter.takeSummary(now: 1300.0), "Short log left out in the last 300 s: msgsAck 1, ping 1, transactions under 50 ms 1, extra hole spaces 1, cleanup size reports 1, thread hole inits 1, worker session pauses 1, database open lines 1")
    }

    /// What one push wrote to the Notification Service's short log through Postbox on 2026-12-03 (the owner's report,
    /// NSE-03; container, account and record ids made up): the guard and accounts-metadata databases for AccountManager,
    /// then the account's Postbox. With the outcome line (written by the extension itself) that was 51 lines and 3.7 KB a
    /// push, so a 1 MB file held about 285 pushes, two days.
    private static let onePushPostboxLines: [String] = {
        let group = "/private/var/mobile/Containers/Shared/AppGroup/00000000-0000-0000-0000-000000000000/telegram-data"
        let openSequence: (String, String) -> [String] = { path, size in
            return [
                "Instance Postbox.SqliteValueBox opening sqlite at \(path)/db_sqlite",
                "Did open DB at \(path)/db_sqlite",
                "DB size at db_sqlite: \(size)",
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
            ]
        }
        var lines: [String] = []
        lines += openSequence(group + "/accounts-metadata/guard_db", "0.0 MB, WAL 0.0 MB")
        lines += openSequence(group + "/accounts-metadata/db", "1.7 MB, WAL 0.9 MB")
        lines += [
            "AccountManager: access challenge not resolved at open (open-time resolve without migration): keychain(-25308)",
            "AccountManager: currentAccountId = Optional(TelegramCore.AccountRecordId(rawValue: -1234567890123456789))",
            "AccountManager initialization took 4.572033882141113 ms",
            "openPostbox, basePath: \(group)/account-1234567890/postbox, useCopy: false",
            "openPostbox, initialize SqliteValueBox",
        ]
        lines += openSequence(group + "/account-1234567890/postbox/db", "397.1 MB, WAL 16.0 MB")
        lines += [
            "openPostbox, current userVersion: Optional(25)",
            "Postbox load took 2.411007881164551 ms",
            "MediaBox path: \(group)/account-1234567890/postbox/media",
            "(Postbox initialization took 0.09500980377197266 ms",
            "openPostbox, putCompletion",
            "setCanBeginTransactions false at 1796294648, queued=0",
        ]
        return lines
    }()

    func testTheAppKeepsTheLinesOfItsDatabaseOpens() {
        // The app opens its databases once per launch, and the steps show where a launch stalled.
        let filter = ShortLogFilter()
        for line in ShortLogFilterTests.onePushPostboxLines {
            XCTAssertTrue(filter.admitPostbox(line, now: 1000.0), line)
        }
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
    }

    func testANotificationServicePushKeepsOnlyWhatItsOpensDidNotDoAsUsual() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        let kept = ShortLogFilterTests.onePushPostboxLines.filter { filter.admitPostbox($0, now: 1000.0) }
        XCTAssertEqual(kept, [
            "AccountManager: access challenge not resolved at open (open-time resolve without migration): keychain(-25308)",
            "setCanBeginTransactions false at 1796294648, queued=0",
        ])
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(databaseOpenLines: 48))
        // The request flushes its logs when it ends: one line says what its opens left out.
        XCTAssertEqual(filter.takeSummary(now: 1000.02, force: true), "Short log left out in the last 0 s: database open lines 48")
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
    }

    func testAnOpenThatDidNotGoAsUsualKeepsItsLines() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        let kept = [
            // SqliteValueBox
            "Opening without the owner lock",
            "Couldn't open DB: sqlite 14, errno 1",
            "Not the owner, exiting",
            "probeEncryption: still waiting after 15 s [/x/db_sqlite]",
            "probeEncryption: sqlite3_prepare_v2 status = 5 [/x/db_sqlite]",
            "probeEncryption: tryStep result is 26 [/x/db_sqlite]",
            "probeEncryption: database locked by another connection (5), retrying once [/x/db_sqlite]",
            "Database unavailable (sqlite result 5), files left untouched [/x/db_sqlite]",
            "Encryption key is invalid",
            "Database opens with the previous encryption key, reencrypting it to the current key",
            "Read-only connection could not switch the database to WAL, reading it in its current journal mode",
            "Could not begin the opening transaction, retrying once",
            "Disposable database setup failed at begin, reporting none [/x/db_sqlite]",
            "SqliteValueBox: could not prepare (5) SELECT 1: database is locked",
            // Postbox and AccountManager
            "openPostbox, error1",
            "openPostbox, SqliteValueBox open error",
            "openPostbox, SqliteValueBox upgrading progress 0.5",
            "openPostbox, isTemporary = true, not upgrading",
            "openPostbox, current userVersion: nil",
            "AccountManager: currentAccountId = nil",
            "AccountManager: access challenge not resolved at open (open-time resolve without migration): keychain(-25308)",
            "Access challenge installation initialization deferred: keychain(-25308)",
            // Slow opens, and a timing that does not parse
            "Postbox load took 50.0 ms",
            "Postbox load took 812.5 ms",
            "(Postbox initialization took 120.25 ms",
            "AccountManager initialization took 75.1 ms",
            "AccountManager initialization took ? ms",
            // The request's pause and slow transactions
            "setCanBeginTransactions false at 1796294648, queued=2",
            "Postbox transaction took 129.7 ms (cpu 3.1 ms), from: Telegram/NotificationService/Sources/NotificationService.swift:2690",
            "Postbox slow transaction (129.7 ms) live views (listed in 0.1 ms): ",
        ]
        for line in kept {
            XCTAssertTrue(filter.admitPostbox(line, now: 1000.0), line)
        }
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
    }

    func testFastOpenTimingsAreCountedAndSlowOnesStay() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        XCTAssertFalse(filter.admitPostbox("Postbox load took 2.411007881164551 ms", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("(Postbox initialization took 0.09500980377197266 ms", now: 1000.0))
        XCTAssertFalse(filter.admitPostbox("AccountManager initialization took 49.99 ms", now: 1000.0))
        XCTAssertTrue(filter.admitPostbox("AccountManager initialization took 50.0 ms", now: 1000.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(databaseOpenLines: 3))
        XCTAssertEqual(ShortLogFilter.milliseconds(in: "Postbox load took 2.5 ms", after: "Postbox load took "), 2.5)
        XCTAssertNil(ShortLogFilter.milliseconds(in: "Postbox load took 2.5", after: "Postbox load took "))
        XCTAssertNil(ShortLogFilter.milliseconds(in: "MediaBox path: /x", after: "Postbox load took "))
    }

    func testTheModeCanBeSwitchedOff() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        XCTAssertTrue(filter.leavesOutDatabaseOpens)
        XCTAssertFalse(filter.admitPostbox("Did load tables", now: 1000.0))
        filter.leavesOutDatabaseOpens = false
        XCTAssertTrue(filter.admitPostbox("Did load tables", now: 1000.0))
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(databaseOpenLines: 1))
    }

    /// The logger asks for the periodic summary before it admits a line (`Logger.setSharedLogger`), so a push that comes
    /// long after the previous one writes one summary, when its logs are flushed, and not a second one for the first of
    /// its lines.
    func testAPushLongAfterTheLastOneWritesOneSummary() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        var summaries: [String] = []
        var now = 1000.0
        for _ in 0 ..< 2 {
            for line in ShortLogFilterTests.onePushPostboxLines {
                if let summary = filter.takeSummary(now: now) {
                    summaries.append(summary)
                }
                let _ = filter.admitPostbox(line, now: now)
            }
            if let summary = filter.takeSummary(now: now, force: true) {
                summaries.append(summary)
            }
            // The next push an hour later, in the same process.
            now += 3600.0
        }
        XCTAssertEqual(summaries, [
            "Short log left out in the last 0 s: database open lines 48",
            "Short log left out in the last 0 s: database open lines 48",
        ])
    }

    func testTheSummaryComesEveryIntervalOnlyWhenSomethingWasLeftOut() {
        let filter = ShortLogFilter()
        // The first call starts the interval.
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing msgsAck (1/0)]"))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing msgsAck (2/0)]"))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (3/0)]"))
        XCTAssertFalse(filter.admitPostbox("Postbox transaction took 11.0 ms, from: a.swift:8", now: 1001.0))
        XCTAssertFalse(filter.admitPostbox("TimeBasedCleanup in-memory size: 0 MB", now: 1001.0))
        XCTAssertNil(filter.takeSummary(now: 1000.0 + ShortLogFilter.summaryInterval - 1.0))
        XCTAssertEqual(filter.takeSummary(now: 1000.0 + ShortLogFilter.summaryInterval), "Short log left out in the last 300 s: msgsAck 2, ping 1, transactions under 50 ms 1, cleanup size reports 1")
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
        // Nothing left out since: no line, but the interval starts again.
        XCTAssertNil(filter.takeSummary(now: 1000.0 + 2.0 * ShortLogFilter.summaryInterval))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (4/0)]"))
        XCTAssertNil(filter.takeSummary(now: 1000.0 + 2.5 * ShortLogFilter.summaryInterval))
        XCTAssertEqual(filter.takeSummary(now: 1000.0 + 3.0 * ShortLogFilter.summaryInterval), "Short log left out in the last 300 s: ping 1")
    }

    func testTheSummaryCoversTheWholeTimeSinceTheLastOne() {
        let filter = ShortLogFilter()
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (4/0)]"))
        // The app was suspended: the next line comes long after the interval.
        XCTAssertEqual(filter.takeSummary(now: 1000.0 + 3600.0), "Short log left out in the last 3600 s: ping 1")
    }

    func testAFlushWritesTheCountsSoFar() {
        let filter = ShortLogFilter()
        XCTAssertNil(filter.takeSummary(now: 1000.0))
        // Nothing left out: a flush writes nothing.
        XCTAssertNil(filter.takeSummary(now: 1010.0, force: true))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (4/0)]"))
        // The app is about to be suspended, long before the interval ends: the counts go out now.
        XCTAssertEqual(filter.takeSummary(now: 1060.0, force: true), "Short log left out in the last 60 s: ping 1")
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts())
        // The next interval starts at the flush.
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (5/0)]"))
        XCTAssertNil(filter.takeSummary(now: 1060.0 + ShortLogFilter.summaryInterval - 1.0))
        XCTAssertEqual(filter.takeSummary(now: 1060.0 + ShortLogFilter.summaryInterval), "Short log left out in the last 300 s: ping 1")
    }

    func testAClockThatGoesBackStartsTheIntervalAgain() {
        let filter = ShortLogFilter()
        XCTAssertNil(filter.takeSummary(now: 5000.0))
        XCTAssertFalse(filter.admitMTProto("[MTProto#0x1@0x2 preparing ping (4/0)]"))
        // An hour back: no wait for the clock to catch up, and the counts are kept.
        XCTAssertNil(filter.takeSummary(now: 1400.0))
        XCTAssertEqual(filter.takeSummary(now: 1400.0 + ShortLogFilter.summaryInterval), "Short log left out in the last 300 s: ping 1")
    }

    func testTheClockDoesNotGoBack() {
        let first = ShortLogFilter.now()
        let second = ShortLogFilter.now()
        XCTAssertGreaterThan(first, 0.0)
        XCTAssertGreaterThanOrEqual(second, first)
    }

    func testTheFilterIsSafeToUseFromSeveralThreads() {
        let filter = ShortLogFilter()
        filter.leavesOutDatabaseOpens = true
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            for i in 0 ..< 1000 {
                let _ = filter.admitMTProto("[MTProto#0x1@0x2 preparing msgsAck (\(index * 1000 + i)/0)]")
                let _ = filter.admitPostbox("Postbox transaction took 11.0 ms, from: a.swift:8", now: 1000.0)
                let _ = filter.admitPostbox("Did load tables", now: 1000.0)
            }
        }
        XCTAssertEqual(filter.counts, ShortLogFilter.Counts(msgsAck: 8000, fastTransactions: 8000, databaseOpenLines: 8000))
    }
}
