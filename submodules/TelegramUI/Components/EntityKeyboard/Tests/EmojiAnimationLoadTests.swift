import XCTest
@testable import EntityKeyboard

final class EmojiAnimationLoadTests: XCTestCase {
    func testPreviewOnlyItemsSkipFullAnimationUntilPlaybackIsAllowed() {
        var loads = 0
        var plans = (0 ..< 200).map { _ in EmojiAnimationLoad() }
        for i in plans.indices {
            plans[i].prepare { loads += 1 }
        }
        XCTAssertEqual(loads, 0)
        for i in 0 ..< 6 {
            plans[i].playbackAllowed = true
            plans[i].playbackAllowed = true
        }
        XCTAssertEqual(loads, 6)
        plans.removeAll()
        XCTAssertEqual(loads, 6)
    }

    func testFocusBeforeFirstFrameCompletionStartsOnCompletion() {
        var loads = 0
        let plan = EmojiAnimationLoad()
        plan.playbackAllowed = true
        XCTAssertEqual(loads, 0)
        plan.prepare { loads += 1 }
        plan.requireAnimation()
        XCTAssertEqual(loads, 1)
    }

    func testDiscardedBeforeActivationReleasesPendingWork() {
        final class Token {}
        var plan = EmojiAnimationLoad()
        weak var retained: Token?
        do {
            let token = Token()
            retained = token
            plan.prepare { [token] in
                _ = token
                XCTFail("an offscreen item started a full conversion")
            }
        }
        XCTAssertNotNil(retained)
        plan = EmojiAnimationLoad()
        XCTAssertNil(retained)
    }

    func testFocusLostBeforePreviewCompletes() {
        let plan = EmojiAnimationLoad()
        var loads = 0
        plan.playbackAllowed = true
        plan.playbackAllowed = false
        plan.prepare { loads += 1 }
        XCTAssertEqual(loads, 0)
        plan.playbackAllowed = true
        XCTAssertEqual(loads, 1)
    }

    func testRequiredPreviewRecoveryBeforeOrAfterCompletionIsReentrantSafe() {
        for early in [true, false] {
            let plan = EmojiAnimationLoad()
            var loads = 0
            if early {
                plan.requireAnimation()
            }
            plan.prepare {
                loads += 1
                plan.requireAnimation()
            }
            plan.requireAnimation()
            plan.playbackAllowed = true
            XCTAssertEqual(loads, 1)
        }
    }

    func testDuplicateCompletionDoesNotReplaceLiveSubscription() {
        let plan = EmojiAnimationLoad()
        var loads = 0
        plan.playbackAllowed = true
        plan.prepare { loads += 1 }
        plan.prepare { loads += 1 }
        XCTAssertEqual(loads, 1)
    }
}
