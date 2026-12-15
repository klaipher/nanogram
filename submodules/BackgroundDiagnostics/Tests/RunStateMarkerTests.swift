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
        XCTAssertFalse(line.contains("without"))
    }

    func testRestartOfTheDeviceIsNamed() {
        let line = PreviousRunVerdict.line(previous: self.marker(), now: 2000.0, bootTime: 1900.0)
        XCTAssertTrue(line.contains("device restarted"))
    }

    func testEndInACallIsNamedAndNotCalledASuspension() {
        let line = PreviousRunVerdict.line(previous: self.marker(phase: "inactive", inCall: true, updatedAt: 1995.0), now: 2000.0, bootTime: 500.0)
        XCTAssertTrue(line.contains("without willTerminate"))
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
