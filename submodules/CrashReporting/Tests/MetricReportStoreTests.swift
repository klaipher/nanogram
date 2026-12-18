import XCTest
import CrashReporting

final class MetricReportStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("MetricReportStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: self.directory)
        super.tearDown()
    }

    private func json(_ value: Int) -> Data {
        return Data("{\"value\":\(value)}".utf8)
    }

    func testAnimationTimingSkipsMissingOrInvalidDurations() {
        XCTAssertNil(AnimationTimingSummary.line(hitch: 0, animation: 0))
        XCTAssertNil(AnimationTimingSummary.line(hitch: .nan, animation: 8))
        XCTAssertNil(AnimationTimingSummary.line(hitch: -1, animation: 10))
        XCTAssertNil(AnimationTimingSummary.line(hitch: 0, animation: .infinity))
        XCTAssertEqual(AnimationTimingSummary.line(hitch: 0.025, animation: 5), "UIHitch MetricKit trackedS=5.00 hitchMs=25.00 msPerS=5.00")
    }

    func testSameReportIsStoredOnce() throws {
        let store = MetricReportStore(directory: self.directory)
        XCTAssertTrue(try store.store(self.json(1), kind: .diagnostics, intervalEnd: Date(timeIntervalSince1970: 100)))
        // MetricKit delivers past diagnostics again at every launch.
        XCTAssertFalse(try store.store(self.json(1), kind: .diagnostics, intervalEnd: Date(timeIntervalSince1970: 100)))
        XCTAssertTrue(try store.store(self.json(2), kind: .metrics, intervalEnd: Date(timeIntervalSince1970: 200)))
        let reports = store.reports()
        XCTAssertEqual(reports.count, 2)
        XCTAssertTrue(reports[0].name.hasPrefix("metrics-200-"))
        XCTAssertTrue(reports[1].name.hasPrefix("diagnostics-100-"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: reports[1].path)), self.json(1))
    }

    func testKeepsTheNewestWithinLimits() throws {
        let store = MetricReportStore(directory: self.directory, maxFiles: 3, maxBytes: 1_000_000)
        for value in 0 ..< 6 {
            try store.store(self.json(value), kind: .metrics, intervalEnd: Date(timeIntervalSince1970: Double(1000 + value)))
        }
        XCTAssertEqual(store.reports().map { $0.name.split(separator: "-")[1] }, ["1005", "1004", "1003"])

        let small = MetricReportStore(directory: self.directory.appendingPathComponent("small"), maxFiles: 10, maxBytes: 30)
        for value in 0 ..< 4 {
            try small.store(self.json(10 + value), kind: .metrics, intervalEnd: Date(timeIntervalSince1970: Double(value)))
        }
        // Each report is 12 bytes: two fit in 30 bytes; the newest is always kept.
        XCTAssertEqual(small.reports().count, 2)
    }

    func testDiagnosticsHaveTheirOwnQuota() throws {
        let store = MetricReportStore(directory: self.directory, maxFiles: 3, maxBytes: 1_000_000)
        try store.store(self.json(1), kind: .diagnostics, intervalEnd: Date(timeIntervalSince1970: 10))
        for value in 0 ..< 8 {
            try store.store(self.json(100 + value), kind: .metrics, intervalEnd: Date(timeIntervalSince1970: Double(1000 + value)))
        }
        let names = store.reports().map(\.name)
        XCTAssertEqual(names.filter { $0.hasPrefix("metrics-") }.count, 3)
        // The old diagnostic stays although eight newer daily metrics arrived.
        XCTAssertEqual(names.filter { $0.hasPrefix("diagnostics-") }.count, 1)
    }

    func testLargeDiagnosticIsKeptAmongManyMetrics() throws {
        let store = MetricReportStore(directory: self.directory)
        for value in 0 ..< 30 {
            try store.store(self.json(value), kind: .metrics, intervalEnd: Date(timeIntervalSince1970: Double(1000 + value)))
        }
        let large = Data("{\"callStack\":\"".utf8) + Data(repeating: 0x61, count: 3 * 1024 * 1024) + Data("\"}".utf8)
        try store.store(large, kind: .diagnostics, intervalEnd: Date(timeIntervalSince1970: 500))
        let names = store.reports().map(\.name)
        XCTAssertEqual(names.filter { $0.hasPrefix("metrics-") }.count, 30)
        XCTAssertEqual(names.filter { $0.hasPrefix("diagnostics-") }.count, 1)
    }

    func testEmptyStore() {
        XCTAssertTrue(MetricReportStore(directory: self.directory).reports().isEmpty)
    }
}
