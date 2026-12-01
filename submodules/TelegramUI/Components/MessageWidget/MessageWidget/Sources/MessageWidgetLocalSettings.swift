import Foundation

/// Nanogram: the app's own switches for message widgets, apart from the server's kill switch (`MessageWidgetKillSwitch`).
///
/// - Shipped builds: widgets are off in every build since 2026-12-01 (`shipsEnabled`, App Review 5.6: Debug Settings is a
///   visible screen now, and a switch there that lets bots run scripts in the app would be a hidden feature; before that,
///   off by default since 2026-11-11 after tg-widget-rce, a widget's script running on layout, with no tap, in the engine
///   of Telegram 13.2 that a published exploit reaches). `widgetsRun()` and `walletRuns()` are what the app reads: false
///   whatever an earlier build stored, so every widget message shows the unsupported-content pill and no script runs.
/// - The stored switches (`widgetsEnabled`, key `nanogram.messageWidgets.enabled.2`; `walletEnabled`): kept for the widget
///   harness (Tests/WidgetHarness), which exists to run widgets and turns them on for its own process with
///   `runWidgetsInThisProcess()`. No screen of the app sets them any more. The widget wallet also stays off until the
///   real path (prepare, the TON Connect window, the signature, the bot's query) has been tested on a device with a
///   funded test wallet (widgets finding W3).
///
/// A flip posts `MessageWidgetAvailability`'s change, so open chats lay their widgets out again.
public enum MessageWidgetLocalSettings {
    public static let widgetsEnabledKey = "nanogram.messageWidgets.enabled.2"
    public static let walletEnabledKey = "nanogram.messageWidgets.walletEnabled"

    /// Whether the app ships with message widgets. Off in every build (App Review 5.6); nothing turns it on at run time.
    public static let shipsEnabled = false

    private static let processLock = NSLock()
    private static var processRunsWidgets = false

    /// The widget harness only (Tests/WidgetHarness, and tests that drive real widgets): this process runs widgets
    /// although the app does not ship them. Not stored; the app never calls it.
    public static func runWidgetsInThisProcess() {
        self.processLock.lock()
        let changed = !self.processRunsWidgets
        self.processRunsWidgets = true
        self.processLock.unlock()
        if changed {
            MessageWidgetAvailability.noteChange()
        }
    }

    static func widgetsAllowedInThisProcess() -> Bool {
        if self.shipsEnabled {
            return true
        }
        self.processLock.lock()
        defer {
            self.processLock.unlock()
        }
        return self.processRunsWidgets
    }

    /// Whether widget messages may run their scripts here (the server's kill switch and Lockdown Mode come on top,
    /// `chatMessageWidgetRenderingEnabled`). False in the app whatever is stored.
    public static func widgetsRun(defaults: UserDefaults = .standard) -> Bool {
        return self.widgetsRun(defaults: defaults, allowedInThisProcess: self.widgetsAllowedInThisProcess())
    }

    static func widgetsRun(defaults: UserDefaults, allowedInThisProcess: Bool) -> Bool {
        return allowedInThisProcess && self.widgetsEnabled(defaults: defaults)
    }

    /// Whether widgets may get the wallet (`MessageWidgetWalletAvailability.isReady`). False in the app whatever is stored.
    public static func walletRuns(defaults: UserDefaults = .standard) -> Bool {
        return self.walletRuns(defaults: defaults, allowedInThisProcess: self.widgetsAllowedInThisProcess())
    }

    static func walletRuns(defaults: UserDefaults, allowedInThisProcess: Bool) -> Bool {
        return allowedInThisProcess && self.walletEnabled(defaults: defaults)
    }

    public static func widgetsEnabled(defaults: UserDefaults = .standard) -> Bool {
        return defaults.bool(forKey: self.widgetsEnabledKey)
    }

    public static func setWidgetsEnabled(_ enabled: Bool, defaults: UserDefaults = .standard, sentinel: MessageWidgetCrashSentinel = .shared) {
        let changed = self.widgetsEnabled(defaults: defaults) != enabled
        defaults.set(enabled, forKey: self.widgetsEnabledKey)
        if enabled {
            sentinel.clearBlocked()
        }
        if changed {
            MessageWidgetAvailability.noteChange()
        }
    }

    public static func walletEnabled(defaults: UserDefaults = .standard) -> Bool {
        return defaults.bool(forKey: self.walletEnabledKey)
    }

    public static func setWalletEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        let changed = self.walletEnabled(defaults: defaults) != enabled
        defaults.set(enabled, forKey: self.walletEnabledKey)
        if changed {
            MessageWidgetAvailability.noteChange()
        }
    }
}
