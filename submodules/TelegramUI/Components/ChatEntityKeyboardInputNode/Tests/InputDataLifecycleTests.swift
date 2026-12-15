import XCTest
@testable import ChatEntityKeyboardInputNode

final class InputDataLifecycleTests: XCTestCase {
    private typealias Effect = InputDataLifecycle.Effect

    private func startedAndFocused() -> InputDataLifecycle {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true)
        XCTAssertTrue(lifecycle.hasStarted)
        return lifecycle
    }

    func testAFreshChatSchedulesTheIdleBuildAndBuildsOnce() {
        var lifecycle = InputDataLifecycle()
        XCTAssertEqual(lifecycle.panelsLoaded(isMediaMode: false), [.scheduleIdle(after: InputDataStartGate.idleDelay)])
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)])
        XCTAssertEqual(lifecycle.trigger(.demand), [], "only once")
    }

    func testAChatInPanelModeBuildsAtOnce() {
        var lifecycle = InputDataLifecycle()
        XCTAssertEqual(lifecycle.panelsLoaded(isMediaMode: true), [.cancelIdle, .start(.demand)])
    }

    func testTheIdleBuildRetriesWhileTheHistoryScrolls() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: 0.0, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.scheduleIdle(after: InputDataStartGate.scrollQuietPeriod)])
        XCTAssertFalse(lifecycle.hasStarted)
    }

    func testACoveredChatReleasesAfterTheDelayAndARefocusCancelsIt() {
        var lifecycle = startedAndFocused()
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: false, isMediaMode: false), [.scheduleRelease(after: InputDataStartGate.coveredReleaseDelay)])
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease])
        XCTAssertEqual(lifecycle.releaseTimerFired(isPanelInUse: false), [], "a stale timer does nothing while the chat is in focus")
        XCTAssertTrue(lifecycle.hasStarted)
    }

    func testTheCoveredReleaseDropsTheDataAndAnUnstartedChatSchedulesNothing() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.releaseTimerFired(isPanelInUse: false), [.cancelRelease, .cancelIdle, .dropData])
        XCTAssertFalse(lifecycle.hasStarted)

        var fresh = InputDataLifecycle()
        _ = fresh.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(fresh.focusChanged(isInFocus: false, isMediaMode: false), [.cancelRelease])
    }

    func testAPanelInUseIsNeverReleased() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.releaseTimerFired(isPanelInUse: true), [])
        XCTAssertTrue(lifecycle.hasStarted)
    }

    // RR-04: back after a release, the first emoji tap must not pay the whole build.
    func testRefocusAfterAReleaseRunsTheIdlePathLikeAFreshChat() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        _ = lifecycle.releaseTimerFired(isPanelInUse: false)
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease, .scheduleIdle(after: InputDataStartGate.idleDelay)])
        XCTAssertFalse(lifecycle.hasStarted, "not rebuilt eagerly: the idle path decides when")
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)])
    }

    func testRefocusAfterAReleaseInPanelModeBuildsAtOnce() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        _ = lifecycle.releaseTimerFired(isPanelInUse: false)
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: true), [.cancelRelease, .cancelIdle, .start(.demand)])
    }

    // LC-2: every foreground rebuilt the open chat's data (about 250 ms of CPU). The release on background stays, the rebuild
    // is lazy: touch-down, text focus or demand, or at once in panel mode.
    func testForegroundAfterABackgroundReleaseDoesNotRebuildAndDoesNotScheduleTheIdlePath() {
        var lifecycle = startedAndFocused()
        XCTAssertEqual(lifecycle.systemReleaseRequested(isPanelInUse: false), [.cancelRelease, .cancelIdle, .dropData])
        XCTAssertEqual(lifecycle.foregrounded(isMediaMode: false), [])
        XCTAssertFalse(lifecycle.hasStarted)
    }

    func testForegroundInPanelModeBuildsAtOnce() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
        XCTAssertEqual(lifecycle.foregrounded(isMediaMode: true), [.cancelIdle, .start(.demand)])
    }

    func testAfterABackgroundReleaseTouchDownTextFocusAndDemandStillBuild() {
        for trigger in [InputDataStartGate.Trigger.prewarm, .demand] {
            var lifecycle = startedAndFocused()
            _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
            _ = lifecycle.foregrounded(isMediaMode: false)
            XCTAssertEqual(lifecycle.trigger(trigger), [.cancelIdle, .start(trigger)])
        }
        var lifecycle = startedAndFocused()
        _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
        _ = lifecycle.foregrounded(isMediaMode: false)
        XCTAssertEqual(lifecycle.textFocused(), [.scheduleIdle(after: InputDataStartGate.focusPrewarmWait)])
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)])
    }

    // The idle re-arm stays for a refocus after a covered release only.
    func testABackgroundReleaseOfAFocusedChatIsNotRearmedByALaterRefocus() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease])
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: true), [.cancelRelease, .cancelIdle, .start(.demand)], "panel mode still builds at once")
    }

    // LC-3: a start after a release clears the release.
    func testAStartClearsTheReleasedFlag() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
        XCTAssertTrue(lifecycle.isReleased)
        _ = lifecycle.trigger(.demand)
        XCTAssertFalse(lifecycle.isReleased)
        // A later refocus must not re-arm a release that no longer exists.
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease])
    }

    // LC-1: the in-app notification quick-reply (.overlay) never gets a focus update.
    func testAnOverlayChatStartedInFocusBuildsOnTheIdlePathAndPrewarmsOnTextFocus() {
        var lifecycle = InputDataLifecycle(isInFocus: true)
        XCTAssertEqual(lifecycle.panelsLoaded(isMediaMode: false), [.scheduleIdle(after: InputDataStartGate.idleDelay)])
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)])
    }

    func testATextFocusPrewarmBypassesTheCoveredCheckButAPlainIdleDoesNot() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(lifecycle.textFocused(), [.scheduleIdle(after: InputDataStartGate.focusPrewarmWait)])
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)], "the keyboard is rising: the chat is visible")

        var plain = InputDataLifecycle()
        _ = plain.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(plain.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [], "covered: nothing is built")
        XCTAssertTrue(plain.idleWasSkipped)
    }

    func testATextFocusPrewarmKeepsItsBypassAcrossARetry() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.textFocused()
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: 0.0, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.scheduleIdle(after: InputDataStartGate.scrollQuietPeriod)])
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [.cancelIdle, .start(.idle)])
    }

    func testCoveringTheChatEndsAPendingFocusPrewarmBypass() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.textFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [], "covered again: no bypass left over")
        XCTAssertTrue(lifecycle.idleWasSkipped)
    }

    func testForegroundWhileCoveredDoesNotArm() {
        var lifecycle = startedAndFocused()
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        _ = lifecycle.systemReleaseRequested(isPanelInUse: false)
        XCTAssertEqual(lifecycle.foregrounded(isMediaMode: false), [])
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease, .scheduleIdle(after: InputDataStartGate.idleDelay)])
    }

    // RR-05: no build while the chat is covered, and the idle path runs again when it is seen again.
    func testAnIdleTimerFiringWhileCoveredBuildsNothingAndRearmsOnRefocus() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.focusChanged(isInFocus: false, isMediaMode: false)
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true), [])
        XCTAssertFalse(lifecycle.hasStarted, "nothing built under a covering screen")
        XCTAssertTrue(lifecycle.idleWasSkipped)
        XCTAssertEqual(lifecycle.focusChanged(isInFocus: true, isMediaMode: false), [.cancelRelease, .scheduleIdle(after: InputDataStartGate.idleDelay)])
        XCTAssertFalse(lifecycle.idleWasSkipped)
    }

    // RR-06: the re-arm uses the rule that skipped the build, not only canSend.
    func testASkippedIdleRearmsWhenTheTextPanelAppearsEvenIfPostingIsStillNotAllowed() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: false, isTextInputPanelShown: false), [])
        XCTAssertTrue(lifecycle.idleWasSkipped)
        XCTAssertEqual(lifecycle.canPostChanged(canSendMessages: false, isTextInputPanelShown: false), [], "still nothing to build for")
        XCTAssertEqual(lifecycle.canPostChanged(canSendMessages: false, isTextInputPanelShown: true), [.scheduleIdle(after: InputDataStartGate.idleDelay)])
        XCTAssertFalse(lifecycle.idleWasSkipped)
    }

    func testASkippedIdleRearmsWhenPostingBecomesAllowed() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: false, isTextInputPanelShown: false)
        XCTAssertEqual(lifecycle.canPostChanged(canSendMessages: true, isTextInputPanelShown: false), [.scheduleIdle(after: InputDataStartGate.idleDelay)])
    }

    func testRearmAfterASkipWaitsForFocus() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: true, isTextInputPanelShown: true)
        XCTAssertEqual(lifecycle.canPostChanged(canSendMessages: true, isTextInputPanelShown: true), [], "covered: wait for the refocus")
    }

    func testADemandWhileSkippedStillBuildsAndClearsTheSkip() {
        var lifecycle = InputDataLifecycle()
        _ = lifecycle.focusChanged(isInFocus: true, isMediaMode: false)
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        _ = lifecycle.idleTimerFired(secondsSinceLastScroll: nil, secondsSinceLastTextChange: nil, canSendMessages: false, isTextInputPanelShown: false)
        XCTAssertEqual(lifecycle.trigger(.demand), [.cancelIdle, .start(.demand)])
        XCTAssertFalse(lifecycle.idleWasSkipped)
    }

    func testTextFocusPrewarmWaitsForTheKeyboardAndOnlyBeforeABuild() {
        var lifecycle = InputDataLifecycle()
        XCTAssertEqual(lifecycle.textFocused(), [], "panels not loaded yet")
        _ = lifecycle.panelsLoaded(isMediaMode: false)
        XCTAssertEqual(lifecycle.textFocused(), [.scheduleIdle(after: InputDataStartGate.focusPrewarmWait)])
        _ = lifecycle.trigger(.demand)
        XCTAssertEqual(lifecycle.textFocused(), [])
    }
}
