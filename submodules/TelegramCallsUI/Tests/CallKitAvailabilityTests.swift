import Foundation
import XCTest
@testable import TelegramCallsUI

final class CallKitAvailabilityTests: XCTestCase {
    func testRegionPolicy() {
        XCTAssertFalse(CallKitIntegration.permitsRegion(Locale.Region("CN")))
        XCTAssertFalse(CallKitIntegration.permitsRegion(Locale.Region("cn")))
        XCTAssertTrue(CallKitIntegration.permitsRegion(Locale.Region("UA")))
        XCTAssertTrue(CallKitIntegration.permitsRegion(nil))
    }

    func testPlatformAvailability() {
        #if targetEnvironment(simulator)
        XCTAssertFalse(CallKitIntegration.isAvailable)
        #else
        XCTAssertEqual(CallKitIntegration.isAvailable, CallKitIntegration.permitsRegion(Locale.current.region))
        #endif
    }
}
