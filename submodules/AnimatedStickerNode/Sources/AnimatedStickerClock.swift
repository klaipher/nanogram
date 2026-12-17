import Foundation
import SwiftSignalKit
import Display

/// What ticks the animated stickers (Debug Settings ▸ "Stickers: clock").
public enum AnimatedStickerClock: Equatable {
    /// One tick per display refresh from the app's shared display link (`SharedDisplayLinkDriver`), with a frame-rate
    /// hint from the stickers' own rates. Apple: align animation work with the Core Animation refresh cycle, group it
    /// on one link, ask for the lowest rate that looks right. The default.
    case displayLink
    /// The previous clock: one GCD timer with zero leeway that fires at the earliest frame time of any sticker, with
    /// no frame-rate hint. Kept so the two can be compared on a device.
    case timer

    private static let current = Atomic<AnimatedStickerClock>(value: .displayLink)

    /// The process-wide clock. The driver reads it when the first sticker starts playing after none did, so a change
    /// applies to the next time stickers start.
    public static var processWide: AnimatedStickerClock {
        get {
            return self.current.with { $0 }
        }
        set {
            let _ = self.current.swap(newValue)
        }
    }
}

/// Debug Settings ▸ "Video stickers: hardware VP9". Off: every video sticker decodes with libvpx. Read when a sticker
/// asks for a hardware decoder, so sessions that exist keep theirs.
public enum VideoStickerHardwareVP9 {
    private static let enabled = Atomic<Bool>(value: true)

    public static var isEnabled: Bool {
        get {
            return self.enabled.with { $0 }
        }
        set {
            let _ = self.enabled.swap(newValue)
        }
    }
}

/// The pure rules of the display-link clock, mirrored from the emoji renderer's `DCTAnimationTickPolicy` (Power Saving
/// signals are thermal state, Low Power Mode and the number of cores only).
enum AnimatedStickerClockPolicy {
    /// 2 halves every sticker's rate: Low Power Mode, a serious or critical thermal state (Apple: reduce animation work
    /// as the device heats up) and devices with two cores or fewer. 1 otherwise.
    static func rateDivisor(isLowPowerMode: Bool, thermalState: ProcessInfo.ThermalState, processorCount: Int) -> Int {
        if isLowPowerMode || processorCount <= 2 {
            return 2
        }
        switch thermalState {
        case .serious, .critical:
            return 2
        case .nominal, .fair:
            return 1
        @unknown default:
            return 1
        }
    }

    /// The divisor now: the system's signals, kept at 1 while the user has Power Saving off (`AnimationFrameHalvingPolicy`),
    /// as the emoji renderer's.
    static var currentRateDivisor: Int {
        let info = ProcessInfo.processInfo
        return AnimationFrameHalvingPolicy.divisor(self.rateDivisor(isLowPowerMode: info.isLowPowerModeEnabled, thermalState: info.thermalState, processorCount: info.activeProcessorCount))
    }

    /// A sticker's rate under `divisor`: halved rounds up, never below 1 fps.
    static func effectiveRate(contentFramesPerSecond: Int, divisor: Int) -> Int {
        let divisor = max(1, divisor)
        return max(1, (contentFramesPerSecond + divisor - 1) / divisor)
    }

    /// The rate the shared display link is asked for: 15 when every sticker shows at most 15 frames per second (halved 30
    /// fps ones: the link then calls back every second refresh of the 30 Hz the system runs the screen at, and the
    /// decode queue is not woken for the refreshes in between), 30 up to 30 fps, else 60.
    static func linkFramesPerSecond(highestRate: Int) -> Int {
        if highestRate > 30 {
            return 60
        }
        return highestRate <= 15 ? 15 : 30
    }
}
