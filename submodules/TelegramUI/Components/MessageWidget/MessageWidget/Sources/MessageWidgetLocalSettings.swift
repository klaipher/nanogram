import Foundation

/// Nanogram: the app's own switches for message widgets, apart from the server's kill switch (`MessageWidgetKillSwitch`).
///
/// - Widgets (owner, 2026-12-02, replacing the hard-off of 2026-12-01): a normal user switch, Settings ▸ Nanogram Features
///   ▸ Bot Widgets, off by default (`widgetsEnabled`, key `nanogram.messageWidgets.enabled.3`: new, so an "on" any
///   earlier build stored under `.enabled` or `.enabled.2` does not apply). On, widgets run only in the runtime extension,
///   a separate sandboxed process (`MessageWidgetIsolation.requiresExtension`); where this build or device has none,
///   every widget message shows the pill. Before: off in every build (App Review 5.6, 2026-12-01: the switch was in
///   Debug Settings, a hidden place), and off by default since 2026-11-11 after tg-widget-rce, a widget's script running
///   on layout, with no tap, in the engine of Telegram 13.2 that a published exploit reaches, in the app's process.
/// - The wallet (`walletEnabled`): no screen sets it, and the app never gives widgets the wallet (`walletRuns()` is false
///   whatever is stored) until the real path (prepare, the TON Connect window, the signature, the bot's query) has been
///   tested on a device with a funded test wallet (widgets finding W3). The widget harness (Tests/WidgetHarness), which
///   exists to run widgets, turns it on for its own process with `runWidgetsInThisProcess()`.
///
/// - Store builds (owner, 2026-12-17): widgets never run and the switch is hidden (`widgetsRun(allowedByBuild:)`); the
///   stored value is kept but ignored.
///
/// A flip posts `MessageWidgetAvailability`'s change, so open chats lay their widgets out again.
public enum MessageWidgetLocalSettings {
    public static let widgetsEnabledKey = "nanogram.messageWidgets.enabled.3"
    public static let walletEnabledKey = "nanogram.messageWidgets.walletEnabled"

    private static let processLock = NSLock()
    private static var processRunsWidgets = false

    /// The widget harness only (Tests/WidgetHarness, and tests that drive real widgets): this process runs widgets in
    /// itself, under upstream's placement (`MessageWidgetIsolation.allowInProcess()`; the app runs them only in the
    /// extension), and may give them the wallet. Not stored; the app never calls it.
    public static func runWidgetsInThisProcess() {
        self.processLock.lock()
        let changed = !self.processRunsWidgets
        self.processRunsWidgets = true
        self.processLock.unlock()
        MessageWidgetIsolation.allowInProcess()
        if changed {
            MessageWidgetAvailability.noteChange()
        }
    }

    static func walletAllowedInThisProcess() -> Bool {
        self.processLock.lock()
        defer {
            self.processLock.unlock()
        }
        return self.processRunsWidgets
    }

    /// Whether widget messages may run their scripts: the user's switch, and only where the build allows widgets at all.
    /// `allowedByBuild` is `StorePurchasePolicy.current.runsBotWidgets` (MessageWidget does not depend on the policy):
    /// in a store build (App Store / TestFlight; owner, 2026-12-17) widgets never run whatever is stored, and the
    /// switch is not shown. The server's kill switch, the placement (the pill where the app has no extension) and
    /// Lockdown Mode come on top (`chatMessageWidgetRenderingEnabled`).
    public static func widgetsRun(defaults: UserDefaults = .standard, allowedByBuild: Bool) -> Bool {
        return self.buildAllowsWidgets(allowedByBuild) && self.widgetsEnabled(defaults: defaults)
    }

    /// `allowedByBuild`, or true in a process that runs widgets itself (`runWidgetsInThisProcess()`: only the widget
    /// harness calls it; the app never does), so the harness, built like a store build, still runs its widgets.
    public static func buildAllowsWidgets(_ allowedByBuild: Bool) -> Bool {
        return allowedByBuild || self.processRunsWidgetsItself()
    }

    static func processRunsWidgetsItself() -> Bool {
        self.processLock.lock()
        defer {
            self.processLock.unlock()
        }
        return self.processRunsWidgets
    }

    /// Whether widgets may get the wallet (`MessageWidgetWalletAvailability.isReady`). False in the app whatever is stored.
    public static func walletRuns(defaults: UserDefaults = .standard) -> Bool {
        return self.walletRuns(defaults: defaults, allowedInThisProcess: self.walletAllowedInThisProcess())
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

    /// Debug ▸ Reset Debug Settings (r1215 SET-12): both switches back to their defaults, off. The Bot Widgets switch is
    /// a user switch, but it is the one setting that lets a sandboxed script run on chat layout, so the reset that is
    /// the way out of a broken state (a tester's chats stopped opening, 2026-11-20) covers it too.
    public static func resetToDefaults(defaults: UserDefaults = .standard) {
        self.setWidgetsEnabled(false, defaults: defaults)
        self.setWalletEnabled(false, defaults: defaults)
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
