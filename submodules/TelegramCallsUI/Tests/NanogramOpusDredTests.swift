import XCTest
@testable import TelegramCallsUI

// Nanogram: libopus carries Opus DRED's neural weights (shared/opus/opus-options.sh), so no call fetches them
// (messages.getVoipModels) or holds its join for them; with weights that are not built in, upstream's rule comes back.
final class NanogramOpusDredTests: XCTestCase {
    func testThisBuildHasTheWeightsBuiltIn() {
        XCTAssertTrue(NanogramOpusDred.weightsBuiltIn)
    }

    func testGroupCallsNeverFetchWithBuiltInWeights() {
        for needsEngine in [false, true] {
            for needsWeights in [false, true] {
                XCTAssertFalse(NanogramOpusDred.groupCallFetchesWeights(needsEngine: needsEngine, needsWeights: needsWeights))
                XCTAssertFalse(NanogramOpusDred.groupCallFetchesWeights(needsEngine: needsEngine, needsWeights: needsWeights, weightsBuiltIn: true))
            }
        }
    }

    // Upstream 13.5: a call with an engine (not an RTMP stream) and DRED on either way fetches, and waits up to 4 s.
    func testGroupCallsFetchAsUpstreamWithoutBuiltInWeights() {
        XCTAssertTrue(NanogramOpusDred.groupCallFetchesWeights(needsEngine: true, needsWeights: true, weightsBuiltIn: false))
        XCTAssertFalse(NanogramOpusDred.groupCallFetchesWeights(needsEngine: false, needsWeights: true, weightsBuiltIn: false))
        XCTAssertFalse(NanogramOpusDred.groupCallFetchesWeights(needsEngine: true, needsWeights: false, weightsBuiltIn: false))
        XCTAssertFalse(NanogramOpusDred.groupCallFetchesWeights(needsEngine: false, needsWeights: false, weightsBuiltIn: false))
    }

    func testPrivateCallsNeverFetchWithBuiltInWeights() {
        XCTAssertFalse(NanogramOpusDred.privateCallFetchesWeights(requested: true))
        XCTAssertFalse(NanogramOpusDred.privateCallFetchesWeights(requested: false))
        XCTAssertFalse(NanogramOpusDred.privateCallFetchesWeights(requested: true, weightsBuiltIn: true))
    }

    // Upstream 13.5: a 1:1 call that asks for DRED reads the cached weights and prefetches them when there are none.
    func testPrivateCallsFetchAsUpstreamWithoutBuiltInWeights() {
        XCTAssertTrue(NanogramOpusDred.privateCallFetchesWeights(requested: true, weightsBuiltIn: false))
        XCTAssertFalse(NanogramOpusDred.privateCallFetchesWeights(requested: false, weightsBuiltIn: false))
    }

    func testWeightsDescription() {
        XCTAssertEqual(NanogramOpusDred.weightsDescription(nil), "built in")
        XCTAssertEqual(NanogramOpusDred.weightsDescription(Data(count: 1998208)), "built in")
        XCTAssertEqual(NanogramOpusDred.weightsDescription(Data(count: 1998208), weightsBuiltIn: false), "1998208 bytes")
        XCTAssertEqual(NanogramOpusDred.weightsDescription(nil, weightsBuiltIn: false), "none")
    }

    func testPrivateCallLogLine() {
        XCTAssertEqual(
            NanogramOpusDred.privateCallLogLine(customParameters: nil, debugOverride: nil, weightsSize: nil),
            "Opus DRED (1:1): server audio_dred absent, override none, weights built in"
        )
        XCTAssertEqual(
            NanogramOpusDred.privateCallLogLine(customParameters: #"{"audio_dred":false}"#, debugOverride: true, weightsSize: nil),
            "Opus DRED (1:1): server audio_dred false, override on, weights built in"
        )
        XCTAssertEqual(
            NanogramOpusDred.privateCallLogLine(customParameters: nil, debugOverride: nil, weightsSize: 1998208, weightsBuiltIn: false),
            CallDredSettings.logLine(customParameters: nil, debugOverride: nil, weightsSize: 1998208)
        )
        XCTAssertEqual(
            NanogramOpusDred.privateCallLogLine(customParameters: nil, debugOverride: nil, weightsSize: nil, weightsBuiltIn: false),
            "Opus DRED (1:1): server audio_dred absent, override none, weights none"
        )
    }
}
