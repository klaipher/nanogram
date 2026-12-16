import Foundation
import XCTest
import BackgroundDiagnostics

final class RunStateMarkerTests: XCTestCase {
    private func marker(phase: String = "background", inCall: Bool = false, terminated: Bool = false, updatedAt: Double = 1000.0, bootTime: Double = 500.0) -> RunStateMarker {
        return RunStateMarker(launchId: "abc", build: "13.5 (1)", phase: phase, inCall: inCall, terminated: terminated, updatedAt: updatedAt, bootTime: bootTime, footprintMB: 640, headroomMB: 1200, lowPowerMode: false, thermalState: 1)
    }

    func testNoPreviousMarkerSaysSo() {
        XCTAssertTrue(PreviousRunVerdict.line(previous: nil, now: 2000.0, bootTime: 500.0).contains("no previous run state"))
    }

    func testCleanExitIsReportedAsCleanExit() {
        let line = PreviousRunVerdict.line(previous: self.marker(terminated: true), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(line.contains("willTerminate"))
        XCTAssertFalse(line.contains("no willTerminate"))
    }

    func testRestartOfTheDeviceIsNamed() {
        let line = PreviousRunVerdict.line(previous: self.marker(), now: 2000.0, bootTime: 1900.0)
        XCTAssertTrue(line.contains("device restarted"))
    }

    func testAClockChangeOfUnderAMinuteIsNotARestart() {
        XCTAssertFalse(PreviousRunVerdict.line(previous: self.marker(bootTime: 500.0), now: 2000.0, bootTime: 550.0).contains("device restarted"))
        XCTAssertTrue(PreviousRunVerdict.line(previous: self.marker(bootTime: 500.0), now: 2000.0, bootTime: 561.0).contains("device restarted"))
    }

    func testWordingMakesNoCrashFreeOrFirstLaunchOfThisBuildClaim() {
        XCTAssertFalse(PreviousRunVerdict.line(previous: nil, now: 2000.0, bootTime: 500.0).contains("this build"))
        for phase in ["launching", "active", "inactive", "background"] {
            let line = PreviousRunVerdict.line(previous: self.marker(phase: phase), now: 2000.0, bootTime: 500.0)
            XCTAssertFalse(line.contains("without a crash"), line)
        }
    }

    func testCorruptedTimesNeverTrap() {
        let bad: [Double] = [.nan, .infinity, -.infinity, 1e300, -1e300, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, 0.0, -5.0]
        for updatedAt in bad {
            for bootTime in bad {
                for now in [2000.0, .nan, 1e300, -1e300] {
                    _ = PreviousRunVerdict.line(previous: self.marker(updatedAt: updatedAt, bootTime: bootTime), now: now, bootTime: bootTime)
                    _ = PreviousRunVerdict.line(previous: self.marker(updatedAt: updatedAt, bootTime: 500.0), now: now, bootTime: 500.0)
                }
            }
        }
        let line = PreviousRunVerdict.line(previous: self.marker(updatedAt: 1e300), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(line.contains("0 s before"))
        let negative = PreviousRunVerdict.line(previous: self.marker(updatedAt: -1e300), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(negative.contains("s before this launch"))
        XCTAssertTrue(PreviousRunVerdict.line(previous: self.marker(updatedAt: .nan), now: 2000.0, bootTime: 500.0).contains("unreadable time"))
    }

    func testCorruptedFilesOnDiskNeverTrap() throws {
        let dir = NSTemporaryDirectory() + "RunStateMarkerTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/marker.json"
        let store = RunStateMarkerStore(path: path)
        let template = "{\"launchId\":\"a\",\"build\":\"b\",\"phase\":\"background\",\"inCall\":false,\"terminated\":false,\"updatedAt\":%@,\"bootTime\":%@,\"footprintMB\":%@,\"headroomMB\":-9223372036854775808,\"lowPowerMode\":false,\"thermalState\":99999999999}"
        for (updatedAt, bootTime, footprint) in [("1e308", "-1e308", "9223372036854775807"), ("-1e308", "1e308", "-1"), ("1e999", "0", "0"), ("\"NaN\"", "0", "0"), ("-0.0", "-0.0", "1e30")] {
            try fill(template, [updatedAt, bootTime, footprint]).write(toFile: path, atomically: true, encoding: .utf8)
            let loaded = store.load()
            _ = PreviousRunVerdict.line(previous: loaded, now: Date().timeIntervalSince1970, bootTime: RunStateMarker.deviceBootTime())
        }
        let long = String(repeating: "x\n", count: 5000)
        let line = PreviousRunVerdict.line(previous: RunStateMarker(launchId: long, build: long, phase: long, inCall: false, terminated: false, updatedAt: 1.0, bootTime: 500.0, footprintMB: Int.max, headroomMB: Int.min, lowPowerMode: false, thermalState: Int.max), now: 2.0, bootTime: 500.0)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertLessThan(line.count, 600)
    }

    func testHeartbeatIsDueEvery30Seconds() {
        XCTAssertTrue(RunStateHeartbeat.isDue(lastWrite: nil, now: 100.0))
        XCTAssertFalse(RunStateHeartbeat.isDue(lastWrite: 100.0, now: 129.0))
        XCTAssertTrue(RunStateHeartbeat.isDue(lastWrite: 100.0, now: 130.0))
        XCTAssertTrue(RunStateHeartbeat.isDue(lastWrite: 100.0, now: 50.0))
        XCTAssertTrue(RunStateHeartbeat.isDue(lastWrite: .nan, now: 50.0))
    }

    func testAsyncWritesAreOrderedAndTheBlockingSaveFlushesThem() throws {
        let dir = NSTemporaryDirectory() + "RunStateMarkerTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = RunStateMarkerStore(path: dir + "/marker.json")
        let loaded = expectation(description: "load")
        store.loadAsync { previous in
            XCTAssertNil(previous)
            loaded.fulfill()
        }
        for index in 0 ..< 20 {
            store.saveAsync(self.marker(updatedAt: Double(index)))
        }
        store.saveAndWait(self.marker(terminated: true, updatedAt: 99.0))
        wait(for: [loaded], timeout: 5.0)
        XCTAssertEqual(store.load()?.updatedAt, 99.0)
        XCTAssertEqual(store.load()?.terminated, true)
    }

    func testEndInACallIsNamedAndNotCalledASuspension() {
        let line = PreviousRunVerdict.line(previous: self.marker(phase: "inactive", inCall: true, updatedAt: 1995.0), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(line.contains("no willTerminate"))
        XCTAssertTrue(line.contains("inCall=true"))
        XCTAssertTrue(line.contains("phase=inactive"))
        XCTAssertTrue(line.contains("5 s before"))
        XCTAssertTrue(line.contains("during a call"))
        XCTAssertTrue(line.contains("fp 640 MB"))
    }

    func testEndInTheBackgroundWithoutACallIsASystemKillCandidate() {
        let line = PreviousRunVerdict.line(previous: self.marker(), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(line.contains("phase=background"))
        XCTAssertTrue(line.contains("suspended"))
    }

    func testStoreRoundTripsAndSurvivesGarbage() throws {
        let dir = NSTemporaryDirectory() + "RunStateMarkerTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/marker.json"
        let store = RunStateMarkerStore(path: path)
        XCTAssertNil(store.load())
        store.save(self.marker(inCall: true))
        XCTAssertEqual(store.load(), self.marker(inCall: true))
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertNil(store.load())
    }
}

/// `%@` placeholders filled in order, without `String(format:)` (a C variadic, unsafe under strict memory safety).
private func fill(_ template: String, _ values: [String]) -> String {
    var result = ""
    var rest = Substring(template)
    for value in values {
        guard let range = rest.range(of: "%@") else {
            break
        }
        result += rest[rest.startIndex..<range.lowerBound]
        result += value
        rest = rest[range.upperBound...]
    }
    return result + rest
}
