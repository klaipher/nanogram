/// One line about a resume: what the first frame after `willEnterForeground` waited for (r1215 A-F3 / E8: the time to
/// the first frame doubled from 48 to 96-118 ms on the same build, and the logs could not say why). The total is split
/// into the main-thread work of the foreground handler itself, the wait for the app to become active, and the rest up to
/// the commit, and the line carries the states the device can change without an update (thermal state, Low Power Mode,
/// "Log to File", the memory it held on return, the time away). Nothing is uploaded.
public struct ResumeFirstFrameReport: Sendable, Equatable {
    /// `willEnterForeground` to the first committed frame, in seconds.
    public var totalSeconds: Double
    /// Time spent inside the foreground handler (synchronous main-thread work), nil if unknown.
    public var handlerSeconds: Double?
    /// `willEnterForeground` to `didBecomeActive`, nil if the frame was committed before the app became active.
    public var secondsUntilActive: Double?
    /// Seconds since the app entered the background, nil if unknown.
    public var secondsInBackground: Double?
    /// `ProcessInfo.ThermalState` as its name: nominal, fair, serious, critical.
    public var thermalState: String
    public var lowPowerMode: Bool
    public var logToFile: Bool
    /// Footprint read right after the frame was committed, nil if unavailable.
    public var footprintBytes: UInt64?
    /// Main-thread time of the `didBecomeActive` handler (the active and foreground flags flip there, so every
    /// subscriber runs in it), and of the two flag fan-outs alone, nil when it did not run before the frame.
    public var activeHandlerSeconds: Double?
    public var flagFanOutSeconds: Double?

    public init(totalSeconds: Double, handlerSeconds: Double?, secondsUntilActive: Double?, secondsInBackground: Double?, thermalState: String, lowPowerMode: Bool, logToFile: Bool, footprintBytes: UInt64?, activeHandlerSeconds: Double? = nil, flagFanOutSeconds: Double? = nil) {
        self.totalSeconds = totalSeconds
        self.handlerSeconds = handlerSeconds
        self.secondsUntilActive = secondsUntilActive
        self.secondsInBackground = secondsInBackground
        self.thermalState = thermalState
        self.lowPowerMode = lowPowerMode
        self.logToFile = logToFile
        self.footprintBytes = footprintBytes
        self.activeHandlerSeconds = activeHandlerSeconds
        self.flagFanOutSeconds = flagFanOutSeconds
    }

    private static func milliseconds(_ seconds: Double) -> String {
        if !seconds.isFinite || seconds < 0.0 {
            return "?"
        }
        return "\(Int((seconds * 1000.0).rounded())) ms"
    }

    private static func duration(_ seconds: Double) -> String {
        if !seconds.isFinite || seconds < 0.0 {
            return "?"
        }
        let tenths = Int((seconds * 10.0).rounded())
        return "\(tenths / 10).\(tenths % 10) s"
    }

    public var logLine: String {
        var parts: [String] = []
        parts.append(Self.milliseconds(self.totalSeconds))
        if let handlerSeconds = self.handlerSeconds {
            parts.append("foreground handler \(Self.milliseconds(handlerSeconds))")
        }
        if let secondsUntilActive = self.secondsUntilActive {
            parts.append("until active \(Self.milliseconds(secondsUntilActive))")
            parts.append("active to frame \(Self.milliseconds(self.totalSeconds - secondsUntilActive))")
        } else {
            parts.append("frame before active")
        }
        if let activeHandlerSeconds = self.activeHandlerSeconds {
            var text = "active handler \(Self.milliseconds(activeHandlerSeconds))"
            if let flagFanOutSeconds = self.flagFanOutSeconds {
                text += " (flag subscribers \(Self.milliseconds(flagFanOutSeconds)))"
            }
            parts.append(text)
        }
        if let secondsInBackground = self.secondsInBackground {
            parts.append("away \(Self.duration(secondsInBackground))")
        }
        parts.append("thermal \(self.thermalState)")
        parts.append("low power \(self.lowPowerMode ? "on" : "off")")
        parts.append("log to file \(self.logToFile ? "on" : "off")")
        if let footprintBytes = self.footprintBytes {
            let tenths = (footprintBytes * 10 + 512 * 1024) / (1024 * 1024)
            parts.append("footprint \(tenths / 10).\(tenths % 10) MB")
        }
        return "Resume first frame: " + parts.joined(separator: "; ")
    }
}
