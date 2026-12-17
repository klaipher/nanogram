/// When the full bitmap-holder report (DCTBitmapHolderDiagnostics.fullReport: layer-tree walks of up to 200,000 layers per
/// site, the render-target census, the witness search) may run. It runs on the main thread, and it used to run every 30 s
/// for as long as a site held ~500 live 12-28 KB buffers, scrolling included: a hitch every 30 s for a tester with that leak
/// (r1215 M2). Now it runs for a site at most once per `minimumInterval` (the cheap summary line stays every 30 s), and
/// never while the user is interacting: a pass is deferred, and asked again a little later.
public struct BitmapHolderReportPolicy: Sendable, Equatable {
    /// A site is reported again no sooner than this (seconds).
    public static let minimumInterval: Double = 5.0 * 60.0
    /// A deferred report is asked again after this (seconds).
    public static let retryDelay: Double = 2.0
    /// A report deferred this many times in a row is dropped until the next 30 s tick.
    public static let maximumDeferrals = 5

    public enum Decision: Sendable, Equatable {
        case run([Int])
        /// Every site was reported within `minimumInterval`.
        case skipReportedRecently
        /// The user is scrolling or touching: ask again after `retryDelay`.
        case deferInteracting
    }

    /// Site length (bytes of the leaking buffer, the report's key) to the time it was last reported.
    private var lastReported: [Int: Double] = [:]

    public init() {
    }

    /// Whether a report for `siteLengths` may run now; a run is recorded. `isInteracting`: the main run loop is not in its
    /// default mode (scrolling and tracking run in their own mode) or a touch is in progress.
    public mutating func decide(siteLengths: [Int], now: Double, isInteracting: Bool) -> Decision {
        let due = siteLengths.filter { length in
            guard let last = self.lastReported[length], now >= last else {
                return true
            }
            return now - last >= Self.minimumInterval
        }
        if due.isEmpty {
            return .skipReportedRecently
        }
        if isInteracting {
            return .deferInteracting
        }
        for length in due {
            self.lastReported[length] = now
        }
        return .run(due)
    }
}
