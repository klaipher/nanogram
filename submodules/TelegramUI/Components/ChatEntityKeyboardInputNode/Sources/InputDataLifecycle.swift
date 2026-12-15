import Foundation

/// The release and re-arm state machine of a chat's emoji and sticker panel data, without any view or timer: it answers each
/// event with the effects the chat performs (schedule or cancel a timer, build, drop). `ChatControllerNode` applies them, and
/// the tests drive this type directly.
///
/// Rules: nothing is built while the chat is covered (except a text-focus prewarm: the keyboard is rising, so the chat is on
/// screen); a covered chat that built its data releases it after `coveredReleaseDelay`, and a refocus cancels that; a chat
/// that released its data while covered, or whose idle build was skipped, runs the same idle path a fresh chat does when it
/// is seen again. On background the data is released at once, and on foreground nothing is rebuilt by itself.
public struct InputDataLifecycle {
    public enum Effect: Equatable {
        case start(InputDataStartGate.Trigger)
        case scheduleIdle(after: Double)
        case cancelIdle
        case scheduleRelease(after: Double)
        case cancelRelease
        /// Drop the built data and its subscription (the gate has been reset).
        case dropData
    }

    public private(set) var gate = InputDataStartGate()
    public private(set) var isInFocus = false
    /// The data was dropped and not built again yet.
    public private(set) var isReleased = false
    /// The drop happened while the chat was covered: only then a refocus runs the idle path again. A drop on background
    /// (the chat in focus) is not re-armed: the data is built again by touch-down, text focus or demand.
    public private(set) var releasedWhileCovered = false
    /// The text input got focus and its prewarm is waiting for the keyboard: it runs even when the chat never received a
    /// focus update (the in-app quick reply), because a rising keyboard means the chat is on screen.
    public private(set) var focusPrewarmPending = false
    public private(set) var idleWasSkipped = false
    public private(set) var isInitialized = false

    /// `isInFocus: true` for a chat that is never covered and never receives focus updates (the `.overlay` quick reply).
    public init(isInFocus: Bool = false) {
        self.isInFocus = isInFocus
    }

    public var hasStarted: Bool {
        return self.gate.hasStarted
    }

    /// The chat's panels were loaded for the first time.
    public mutating func panelsLoaded(isMediaMode: Bool) -> [Effect] {
        if self.isInitialized {
            return []
        }
        self.isInitialized = true
        if isMediaMode {
            return self.trigger(.demand)
        }
        return [.scheduleIdle(after: InputDataStartGate.idleDelay)]
    }

    /// A demand or a prewarm (panel requested, touch-down on the panel button).
    public mutating func trigger(_ trigger: InputDataStartGate.Trigger) -> [Effect] {
        guard self.isInitialized, self.gate.shouldStart(trigger) else {
            return []
        }
        self.idleWasSkipped = false
        self.isReleased = false
        self.releasedWhileCovered = false
        self.focusPrewarmPending = false
        return [.cancelIdle, .start(trigger)]
    }

    /// The text input got focus: the keyboard is rising.
    public mutating func textFocused() -> [Effect] {
        guard self.isInitialized, !self.gate.hasStarted else {
            return []
        }
        self.focusPrewarmPending = true
        return [.scheduleIdle(after: InputDataStartGate.focusPrewarmWait)]
    }

    public mutating func focusChanged(isInFocus: Bool, isMediaMode: Bool) -> [Effect] {
        self.isInFocus = isInFocus
        if isInFocus {
            var effects: [Effect] = [.cancelRelease]
            effects.append(contentsOf: self.rearm(isMediaMode: isMediaMode))
            return effects
        }
        self.focusPrewarmPending = false
        if self.gate.hasStarted {
            return [.scheduleRelease(after: InputDataStartGate.coveredReleaseDelay)]
        }
        return [.cancelRelease]
    }

    /// The covered-release timer fired.
    public mutating func releaseTimerFired(isPanelInUse: Bool) -> [Effect] {
        if self.isInFocus {
            return []
        }
        return self.drop(isPanelInUse: isPanelInUse)
    }

    /// The app went to the background or got a memory warning: drop at once, whatever the focus.
    public mutating func systemReleaseRequested(isPanelInUse: Bool) -> [Effect] {
        return self.drop(isPanelInUse: isPanelInUse)
    }

    /// The app is coming back to the foreground. Nothing is scheduled: rebuilding on every foreground cost about 250 ms of CPU
    /// for a chat nobody touches. The data comes back through touch-down, text focus or demand, or at once in panel mode.
    public mutating func foregrounded(isMediaMode: Bool) -> [Effect] {
        guard self.isInFocus, self.isInitialized, self.isReleased, isMediaMode else {
            return []
        }
        return self.trigger(.demand)
    }

    /// The idle timer fired.
    public mutating func idleTimerFired(secondsSinceLastScroll: Double?, secondsSinceLastTextChange: Double?, canSendMessages: Bool, isTextInputPanelShown: Bool) -> [Effect] {
        if !self.isInFocus && !self.focusPrewarmPending {
            // Nothing is built while the chat is covered. Seen again, the idle path runs once more.
            self.idleWasSkipped = true
            return []
        }
        switch InputDataStartGate.idleDecision(secondsSinceLastScroll: secondsSinceLastScroll, secondsSinceLastTextChange: secondsSinceLastTextChange) {
        case .startNow:
            // A chat where nobody can post never opens the panel: nothing is built for it. The gate stays unstarted, so a
            // demand or a prewarm still builds; when the chat becomes able to post the idle path runs again.
            if InputDataStartGate.mayStartIdle(canSendMessages: canSendMessages, isTextInputPanelShown: isTextInputPanelShown) {
                return self.trigger(.idle)
            }
            self.focusPrewarmPending = false
            self.idleWasSkipped = true
            return []
        case let .retry(after):
            return [.scheduleIdle(after: after)]
        }
    }

    /// The chat's presentation state changed: whether the user can post, or whether the text panel is shown.
    public mutating func canPostChanged(canSendMessages: Bool, isTextInputPanelShown: Bool) -> [Effect] {
        if self.idleWasSkipped, self.isInFocus, InputDataStartGate.mayStartIdle(canSendMessages: canSendMessages, isTextInputPanelShown: isTextInputPanelShown) {
            self.idleWasSkipped = false
            return [.scheduleIdle(after: InputDataStartGate.idleDelay)]
        }
        return []
    }

    private mutating func drop(isPanelInUse: Bool) -> [Effect] {
        guard InputDataStartGate.mayRelease(hasStarted: self.gate.hasStarted, isPanelInUse: isPanelInUse) else {
            return []
        }
        self.gate.release()
        self.isReleased = true
        self.releasedWhileCovered = !self.isInFocus
        self.focusPrewarmPending = false
        return [.cancelRelease, .cancelIdle, .dropData]
    }

    /// Back on screen (focus): a chat that released its data while covered does not rebuild eagerly, it runs the idle path a
    /// fresh chat does (a chat in panel mode needs the data at once); a chat whose idle build was skipped runs it again.
    private mutating func rearm(isMediaMode: Bool) -> [Effect] {
        guard self.isInFocus, self.isInitialized else {
            return []
        }
        if self.isReleased && isMediaMode {
            return self.trigger(.demand)
        }
        if self.releasedWhileCovered {
            self.isReleased = false
            self.releasedWhileCovered = false
            self.idleWasSkipped = false
            return [.scheduleIdle(after: InputDataStartGate.idleDelay)]
        }
        if self.idleWasSkipped {
            self.idleWasSkipped = false
            return [.scheduleIdle(after: InputDataStartGate.idleDelay)]
        }
        return []
    }
}
