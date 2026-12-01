import XCTest
import CoreLocation
@testable import DeviceLocationManager

/// Stationary-aware live updates serve live location alone; a screen that needs the compass keeps the
/// CLLocationManager path. On by default since 2026-12-01; in debug builds `NanogramStationaryLocation` set to false opts
/// out, release builds read no defaults key.
final class LiveLocationBackendTests: XCTestCase {
    private func configuration(_ modes: [DeviceLocationMode]) throws -> DeviceLocationConfiguration {
        return try XCTUnwrap(deviceLocationConfiguration(modes: modes))
    }

    func testLiveLocationAloneUsesLiveUpdatesWhenEnabled() throws {
        XCTAssertEqual(deviceLocationBackend(configuration: try configuration([.preciseAlways]), stationaryUpdatesEnabled: true, alwaysAuthorized: true), .liveUpdates)
    }

    func testFlagOffKeepsTheLocationManager() throws {
        XCTAssertEqual(deviceLocationBackend(configuration: try configuration([.preciseAlways]), stationaryUpdatesEnabled: false, alwaysAuthorized: true), .locationManager)
    }

    func testWhileUsingGrantKeepsTheLocationManager() throws {
        // Live location asks for Always; a user who allowed only While Using keeps upstream's CLLocationManager path.
        XCTAssertEqual(deviceLocationBackend(configuration: try configuration([.preciseAlways]), stationaryUpdatesEnabled: true, alwaysAuthorized: false), .locationManager)
    }

    func testAScreenNeedingTheCompassKeepsTheLocationManager() throws {
        XCTAssertEqual(deviceLocationBackend(configuration: try configuration([.preciseForeground]), stationaryUpdatesEnabled: true, alwaysAuthorized: true), .locationManager)
        XCTAssertEqual(deviceLocationBackend(configuration: try configuration([.preciseAlways, .preciseForeground]), stationaryUpdatesEnabled: true, alwaysAuthorized: true), .locationManager)
    }

    func testSmallMovesAreSkippedLikeTheDistanceFilter() {
        let origin = CLLocation(latitude: 50.0, longitude: 30.0)
        let near = CLLocation(latitude: 50.00003, longitude: 30.0)
        let far = CLLocation(latitude: 50.0002, longitude: 30.0)
        XCTAssertTrue(shouldDeliverLiveUpdate(previous: nil, next: origin, distanceFilter: 10.0))
        XCTAssertFalse(shouldDeliverLiveUpdate(previous: origin, next: origin, distanceFilter: 10.0))
        XCTAssertFalse(shouldDeliverLiveUpdate(previous: origin, next: near, distanceFilter: 10.0))
        XCTAssertTrue(shouldDeliverLiveUpdate(previous: origin, next: far, distanceFilter: 10.0))
        XCTAssertTrue(shouldDeliverLiveUpdate(previous: origin, next: origin, distanceFilter: kCLDistanceFilterNone))
    }

    /// Baked in: every distributed build runs live location on `liveUpdates`.
    func testShippedDefaultIsOn() {
        XCTAssertTrue(deviceLocationStationaryUpdatesShippedDefault)
    }

    func testTheOverrideReadsTheStoredValue() {
        let suiteName = "DeviceLocationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("no defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertNil(deviceLocationStationaryUpdatesOverride(defaults: defaults), "nothing stored")
        defaults.set(false, forKey: deviceLocationStationaryUpdatesDefaultsKey)
        XCTAssertEqual(deviceLocationStationaryUpdatesOverride(defaults: defaults), false)
        defaults.set(true, forKey: deviceLocationStationaryUpdatesDefaultsKey)
        XCTAssertEqual(deviceLocationStationaryUpdatesOverride(defaults: defaults), true)
        // A launch argument (`-NanogramStationaryLocation NO`) arrives as a string.
        defaults.set("NO", forKey: deviceLocationStationaryUpdatesDefaultsKey)
        XCTAssertEqual(deviceLocationStationaryUpdatesOverride(defaults: defaults), false)
        defaults.set("YES", forKey: deviceLocationStationaryUpdatesDefaultsKey)
        XCTAssertEqual(deviceLocationStationaryUpdatesOverride(defaults: defaults), true)
    }

    /// Debug builds honour the stored opt-out; release builds ignore it and use the shipped default.
    func testOnlyDebugBuildsHonourTheStoredOptOut() {
        let suiteName = "DeviceLocationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("no defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertTrue(deviceLocationStationaryUpdatesEnabled(defaults: defaults), "nothing stored: on")
        defaults.set(false, forKey: deviceLocationStationaryUpdatesDefaultsKey)
        #if DEBUG
        XCTAssertFalse(deviceLocationStationaryUpdatesEnabled(defaults: defaults), "debug, stored false: the CLLocationManager path")
        #else
        XCTAssertTrue(deviceLocationStationaryUpdatesEnabled(defaults: defaults), "release ignores the key")
        #endif
    }

    /// Live location asked `CLLocationManager` for 10 m accuracy with `activityType = .other`; the live updates
    /// counterpart is `.default`, not a navigation configuration.
    func testLiveUpdatesUseTheDefaultConfiguration() {
        XCTAssertEqual(deviceLiveLocationConfiguration(), .default)
    }

    func testAMapOpeningAndClosingSwitchesTheBackendBothWays() throws {
        let live = try configuration([.preciseAlways])
        let withMap = try configuration([.preciseAlways, .preciseForeground])
        let backends = [live, withMap, live].map {
            deviceLocationBackend(configuration: $0, stationaryUpdatesEnabled: true, alwaysAuthorized: true)
        }
        XCTAssertEqual(backends, [.liveUpdates, .locationManager, .liveUpdates])
    }

    func testARepeatedStationaryFixPublishesNothing() {
        let origin = CLLocation(latitude: 50.0, longitude: 30.0)
        let far = CLLocation(latitude: 50.0002, longitude: 30.0)
        var last: CLLocation?
        var published: [CLLocation] = []
        for fix in [origin, origin, origin, far, far] {
            if shouldDeliverLiveUpdate(previous: last, next: fix, distanceFilter: 10.0) {
                last = fix
                published.append(fix)
            }
        }
        XCTAssertEqual(published, [origin, far])
    }

    func testInjectedFixesReachTheCallbackInOrder() {
        let fixes = (0 ..< 3).map { CLLocation(latitude: 50.0 + Double($0) * 0.001, longitude: 30.0) }
        let received = LockedFixes()
        let done = expectation(description: "all fixes delivered")
        let updates = LiveLocationUpdates(source: {
            return AsyncStream { continuation in
                for fix in fixes {
                    continuation.yield(fix)
                }
                continuation.finish()
            }
        }, startsSessions: false, onUpdate: { location in
            if received.append(location) == 3 {
                done.fulfill()
            }
        })
        wait(for: [done], timeout: 5.0)
        XCTAssertEqual(received.values, fixes)
        updates.stop()
    }

    func testASourceThatEndsByItselfReportsTheEnd() {
        let ended = expectation(description: "the end is reported")
        let updates = LiveLocationUpdates(source: {
            return AsyncStream { continuation in
                continuation.finish()
            }
        }, startsSessions: false, onUpdate: { _ in }, onEnd: {
            ended.fulfill()
        })
        wait(for: [ended], timeout: 5.0)
        updates.stop()
    }

    func testStoppingDoesNotReportAnEnd() {
        let stopped = expectation(description: "stop cancels the source")
        let ended = expectation(description: "no end after stop")
        ended.isInverted = true
        let updates = LiveLocationUpdates(source: {
            return AsyncStream { continuation in
                continuation.onTermination = { _ in
                    stopped.fulfill()
                }
            }
        }, startsSessions: false, onUpdate: { _ in }, onEnd: {
            ended.fulfill()
        })
        updates.stop()
        wait(for: [stopped, ended], timeout: 1.0)
    }

    func testStoppingOrReleasingCancelsTheSource() {
        let stoppedByStop = expectation(description: "stop cancels the source")
        let stoppedByRelease = expectation(description: "release cancels the source")
        func make(_ expectation: XCTestExpectation) -> LiveLocationUpdates {
            return LiveLocationUpdates(source: {
                return AsyncStream { continuation in
                    continuation.onTermination = { _ in
                        expectation.fulfill()
                    }
                }
            }, startsSessions: false, onUpdate: { _ in })
        }
        let first = make(stoppedByStop)
        first.stop()
        var second: LiveLocationUpdates? = make(stoppedByRelease)
        second = nil
        XCTAssertNil(second)
        wait(for: [stoppedByStop, stoppedByRelease], timeout: 5.0)
    }
}

private final class LockedFixes: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CLLocation] = []

    var values: [CLLocation] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.storage
    }

    func append(_ location: CLLocation) -> Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.storage.append(location)
        return self.storage.count
    }
}
