import UIKit
import XCTest
@testable import ScreenCaptureDetection

final class ScreenCaptureDetectionTests: XCTestCase {
    func testUnspecifiedStateDoesNotResetAnActiveCapture() {
        var state = RecordingState()
        XCTAssertNil(state.update(.unspecified))
        XCTAssertEqual(state.update(.active), true)
        XCTAssertNil(state.update(.active))
        XCTAssertNil(state.update(.unspecified))
        XCTAssertNil(state.update(.active))
        XCTAssertEqual(state.update(.inactive), false)
        XCTAssertEqual(state.update(.active), true)
    }

    @MainActor
    func testExistingRecordingUsesTheObservedControllerAndStopsOnInvalidation() {
        let other = UIViewController()
        let owner = UIViewController()
        owner.traitOverrides.sceneCaptureState = .active
        var values: [Bool] = []
        let observation = RecordingObservation(controller: owner) { values.append($0) }
        XCTAssertEqual(values, [true])
        other.traitOverrides.sceneCaptureState = .inactive
        XCTAssertEqual(values, [true])
        owner.traitOverrides.sceneCaptureState = .inactive
        XCTAssertEqual(values, [true, false])
        observation.invalidate()
        observation.invalidate()
        owner.traitOverrides.sceneCaptureState = .active
        XCTAssertEqual(values, [true, false])
    }

    @MainActor
    func testManagerDoesNotIgnoreActiveRecordingInDebug() {
        let owner = UIViewController()
        owner.traitOverrides.sceneCaptureState = .active
        let manager = ScreenCaptureDetectionManager(controller: owner, check: { false })
        XCTAssertTrue(manager.isRecordingActive)
        owner.traitOverrides.sceneCaptureState = .inactive
        XCTAssertFalse(manager.isRecordingActive)
    }
}

extension ScreenCaptureDetectionTests {
    @MainActor
    func testCaptureCallbacksDoNotRetainTheController() {
        var manager: ScreenCaptureDetectionManager?
        weak var released: UIViewController?
        do {
            let owner = UIViewController()
            released = owner
            manager = ScreenCaptureDetectionManager(controller: owner, check: { false })
        }
        withExtendedLifetime(manager) {
            XCTAssertNil(released)
        }
        manager = nil
    }
}
