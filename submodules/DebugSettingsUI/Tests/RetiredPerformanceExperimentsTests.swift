import XCTest
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
@testable import DebugSettingsUI

/// The PERFORMANCE EXPERIMENTS section (ids 160 to 164) was retired on 2026-12-01: thread-pool QoS and hardware scrub
/// previews are always on, iOS software AV1 stays on one thread. Its UserDefaults keys (`nanogram.experiment.<name>`)
/// may stay on disk; nothing reads them.
final class RetiredPerformanceExperimentsTests: XCTestCase {
    func testTheSectionAndItsIdsAreGone() {
        for isMainApp in [true, false] {
            var environment = DebugControllerEntriesEnvironment(isMainApp: isMainApp, hasAccount: false, isDevAccount: true, modernVideoMessagePipelineKilled: false, networkEngineKind: nil, useBetaFeatures: false)
            environment.messageWidgetsEnabled = true
            let ids = debugControllerEntries(environment: environment, theme: defaultPresentationTheme, loggingSettings: LoggingSettings.defaultSettings, experimentalSettings: .defaultSettings, networkSettings: nil, networkEngineSettings: NetworkEngineSettings.defaultSettings).map(\.stableId)
            for retired in 160 ... 164 {
                XCTAssertFalse(ids.contains(retired), "retired id \(retired) is not reused")
            }
        }
    }

    func testDeviceChips() {
        XCTAssertEqual(debugDeviceChip(identifier: "iPhone15,2"), "iPhone 14 Pro (A16), iPhone15,2")
        XCTAssertEqual(debugDeviceChip(identifier: "iPhone14,7"), "iPhone 14 (A15), iPhone14,7")
        XCTAssertEqual(debugDeviceChip(identifier: "iPhone17,1"), "iPhone17,1")
        XCTAssertEqual(debugDeviceChip(identifier: ""), "unknown device")
    }
}
