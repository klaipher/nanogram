import Foundation

/// One dictation, as the integration guide's §7.1 runs it:
///
/// - Recognition starts at once, on the starting route (`SpeechRouting.startingRoute`), and the whole capture is kept.
/// - Speech is found by energy (`SpeechTrim`); every time below is seconds of that speech.
/// - With an identifier (Auto-Detect), tinylid hears the latest `languageWindow` of the speech (all of it for the first
///   30 s; the owner, 2026-12-03: a language the person turns to later is found) at each of `verdictPoints`, and after
///   each pause (`pauseSeconds` with no kept frame) that follows new speech, unless it would hear just what the last
///   verdict heard. One verdict at a time; points passed meanwhile collapse into the next.
///   - A sure language (`SpeechVerdict.judge`; `other` as the top class stands for `otherFallback`) on another route:
///     the recognizer is replaced, the new one gets the whole capture in pieces of at most `replayPiece`, and its text
///     replaces the old as it grows. Past the window (the verdict heard only the latest `languageWindow` of the
///     speech) with nothing confirmed, that rewrites the whole recording on 30 s of it, so the switch takes
///     `SpeechVerdict.switchBar` (SO-86); under it the verdict changes nothing. Past the window with a language
///     confirmed, the speech before the window was judged already: its words stay (`keptHead`:
///     the finalized ones that end before the window), the new recognizer gets the capture from between the last of
///     them and the next word, and its text follows them (`joined`). The review of 33bd33e30: the whole capture then
///     rewrote minutes of text in the new language. Before such a switch tinylid hears the window's pieces alone, the
///     latest first (`findTurn`, `turnPieces`), and the first it is sure is another language places the cut after it,
///     so the speech in the window before the turn keeps its words too (the review of f33f47f3e, finding 2). A switch
///     back to the language the last switch left, with no piece of another language in its window, undoes that
///     switch while no verdict that heard none of its window has confirmed its language (`Undo`; finding 1): the
///     returning route hears from that switch's cut.
///   - A sure language on the same route is confirmed. Either way it is reported (`languageConfirmed`) for next time,
///     unless it was `other`'s fallback: that one confirms the route for this dictation only, and sets no switch bar
///     of its own (leaving it takes the last real confirmation's).
/// - `finish()`: the recognizer finishes. If no language was ever confirmed in the speech itself (none, or only
///   `other`'s guess), one more verdict on the speech (its latest `languageWindow`): a real language at `finalSureBar`
///   or more (after at least a second of speech) `routeFor`, reported only when it is sure at the live bar for that
///   much speech and its route writes it (the pass wrote, or none was needed); else `routeAmong`; else, with `other` on top at that bar, no
///   `other` confirmation yet and no real language at the floor, the fallback's route. A route that differs is one
///   full-context pass over the capture (`transcribeFile`), whose text is the result. Past the window with nothing
///   confirmed that pass rewrites the whole recording too: only a real language at `SpeechVerdict.switchBar` moves
///   the route then, never `routeAmong` or the fallback (SO-86).
/// - A recognizer that always answers (tinyasr) is waited for however long its backlog takes; any other one is given up
///   on after `noAnswerTimeout` without progress, counted from `finish()` and from each update after it.
/// - A stand-in (`makeStandIn`, the user's decisions of 2026-11-18): while the route's pack downloads (its maker said
///   so) and the language is known (no identifier and a route of one language, or one tinylid was sure of), Apple's
///   on-device recognizer writes it: it gets the whole capture, then the live audio, and its text is the dictation's.
///   The pack's recognizer takes over when it is ready, hearing the whole capture again as a switch does; when the
///   stand-in has written, unseen (the user's call: the stand-in is transparent): the stand-in writes on and the pack's
///   text is held until it has caught up (`hasCaughtUp`: as many words, or a pause it has heard into) or is final, then
///   replaces the stand-in's in one piece (`transcriptUpdated`'s `replacesText`). A stop before the pack, or during the
///   catch-up with the pack's recognizer more than `stopCatchUpAllowance` behind, ends on the stand-in's text, with no
///   wait for it, unless the stand-in has written nothing by the time the pack lands; a pack that fails leaves the
///   stand-in writing to the end. Before a sure verdict, or with no stand-in (the maker refuses, or the language is
///   ruled out), the pack is waited for. `standInState` tells the session when to hide the download line.
///
/// Confined to `queue`: every method is called on it and every callback is delivered on it.
public final class DictationCoordinator {
    public struct Configuration {
        /// tinylid labels in priority order.
        public var candidates: [String]
        public var routing: SpeechRouting
        /// What tinylid's `other` stands for when it is the top class (a tinylid label; `SpeechVerdict.judge`), in the
        /// verdicts during the recording and the stop's: the session's keyboard or system language that a pack writes.
        /// Never summed into anything, and never counted by `routeAmong`. Nil: `other` counts for nothing.
        public var otherFallback: String?
        /// The language tinylid was last sure of in the person's speech (a label; the guide's §7.1): it starts the
        /// dictation when a pack writes it (`SpeechRouting.startingRoute(remembered:)`). No candidate.
        public var remembered: String?
        public var verdictPoints: [Double] = [1.0, 2.0, 5.0, 10.0]
        public var pauseSeconds: Double = 1.0
        /// Seconds of speech tinylid hears at most (it reads only the first 30 s of what it is given): the latest that
        /// much of the dictation's speech.
        public var languageWindow: Double = 30.0
        /// The least speech tinylid hears alone when a late switch looks for its turn (`turnPieces`): 2 s, where
        /// tinylid v12 told en from ru on 99%+ of FLEURS clips (ru from uk on 86%).
        public var turnPiece: Double = 2.0
        /// The stop's verdict: sure at this, after at least `finalMinimumSpeech` seconds.
        public var finalSureBar: Double = 0.60
        public var finalMinimumSpeech: Double = 1.0
        /// How long a finished recognizer that doesn't promise to answer (`answersFinish`) may go without progress.
        public var noAnswerTimeout: Double = 2.5
        /// The most audio handed to a recognizer at once when it is given the capture (320 ms).
        public var replayPiece: Int = TinyASRRecognizer.maximumPush
        /// At a hand-over, how much of the live audio the pack's recognizer may still have to hear for its text to
        /// replace the stand-in's with fewer words (`hasCaughtUp`): 1 s. It reports what it has consumed only after each
        /// piece it gets through (at most `TinyASRRecognizer.maximumPush`, 320 ms), and the live audio keeps landing
        /// meanwhile, so one piece would hardly ever be reached on a slow phone; three are, at any real-time factor under
        /// about 0.7, and what is left unshown is then under a second of speech, which comes in as it is heard.
        public var catchUpAllowance: Int = DictationAudioStore.sampleRate
        /// That allowance applies only in a pause: the trim's silence after speech (`SpeechTrim.silenceAfterSpeechSeconds`,
        /// which counts from the end of its 210 ms margin, so this is about 0.6 s after the last frame of speech) at least
        /// this long, and heard into by the pack's recognizer. Mid-speech its text lags what it has consumed, so fewer
        /// words then would shrink the text shown (the review of the stand-in's fix pass, 2026-11-18).
        public var catchUpPause: Double = 0.4
        /// A stop during the catch-up waits for the pack's recognizer only when at most this much of the capture is
        /// still unheard by it (1.5 s): the catch-up's own allowance plus about one piece, since consumption is seen
        /// only after each piece and the stop lands between them. Its finish then costs about what an ordinary stop's
        /// does (under 0.75 s of decoding at a real-time factor of 0.5). Further behind, the stop comes first, as before
        /// the pack (the user's decision): the stand-in finishes and its text, the one shown, is final.
        public var stopCatchUpAllowance: Int = DictationAudioStore.sampleRate * 3 / 2
        /// Languages (tinylid labels) with no stand-in in this dictation: Apple's isn't on the device for them (or not
        /// allowed). Read when a stand-in is first considered (a pack downloads and the language is known), once in the
        /// dictation, not before: the session reads Speech Recognition's status for it on the main queue. Never asked
        /// for.
        public var standInsRuledOut: () -> Set<String> = { [] }
        /// How long the making of Apple's stand-in may take (seconds) before it is given up on (taken as refused) when
        /// something waits on it (its SpeechAnalyzer path doesn't promise to answer): the stop, which then waits for the
        /// pack, or a pack whose download failed meanwhile, which then ends
        /// the dictation as without a stand-in, rather than never. With nothing waiting it stays asked for, and one that
        /// answers later is used; a stop or a failed pack after the limit gives up on it at once (the review of the
        /// flag's fix pass, M-a). Past the limit the download line shows as after a refusal.
        public var standInMakeTimeout: Double = 3.0

        public init(candidates: [String], routing: SpeechRouting, otherFallback: String? = nil) {
            self.candidates = candidates
            self.routing = routing
            self.otherFallback = otherFallback
        }
    }

    /// The running transcript. `replacesText`: the stand-in's text gives way to the pack's in one piece (the hand-over,
    /// once the pack's has caught up): shown at once, without its words coming in again. Otherwise the text grows (or a
    /// switch's replay rewrites it as it goes).
    public var transcriptUpdated: ((_ transcript: DictationTranscript, _ replacesText: Bool) -> Void)?
    /// The route was replaced (a switch, or the stop's file pass).
    public var routeChanged: ((SpeechRoute) -> Void)?
    /// tinylid was sure of this language, and a route writes it: the next dictation starts in it. Never for `other`'s
    /// fallback (the guide remembers only "the last language tinylid was sure of in the user's own speech"); at the stop
    /// only at the live bar, once its route has written it.
    public var languageConfirmed: ((String) -> Void)?
    /// The first recognizer is ready and has the recording.
    public var recognizerStarted: (() -> Void)?
    public var finished: ((DictationTranscript) -> Void)?
    public var failed: ((DictationFailure) -> Void)?
    public var log: ((String) -> Void)?
    /// Apple's stand-in while the route's pack downloads.
    public enum StandInState: Equatable {
        case none
        /// Asked for: the maker hasn't answered yet (Apple's model being checked; no prompt). It may refuse.
        case asking
        /// It writes the dictation's text.
        case writing
    }

    /// `standInState` changed: the session hides the download line while a stand-in writes, and while one is asked for
    /// keeps the line as it was (`ChatInputDictationDownloadText.shownProgress`).
    public var standInChanged: ((StandInState) -> Void)?

    public private(set) var route: SpeechRoute?
    public private(set) var standInState: StandInState = .none
    /// A stand-in (Apple's, on device) writes while the route's pack downloads.
    public var isStandingIn: Bool {
        return self.standInState == .writing
    }
    /// The language tinylid was last sure of, `other`'s fallback included (`isConfirmedFromOther`).
    public private(set) var confirmedLanguage: String?
    /// `confirmedLanguage` came from `other` on top: the route is confirmed, but it wasn't reported, and the switch bar is
    /// the last real confirmation's (`lastRealConfirmed`), none when there was none.
    private var isConfirmedFromOther = false
    /// The language tinylid was last sure of in the speech itself (never `other`'s fallback): while an `other`
    /// confirmation stands, leaving it still takes `SpeechVerdict.switchBar` (the review of fix pass 3, M1).
    private var lastRealConfirmed: String?
    /// The dictation started in the remembered language (`Configuration.remembered`).
    private var startedFromRemembered = false
    /// Still on the remembered start, tinylid sure of nothing yet: only a sure verdict moves it (the user, 2026-11-25:
    /// "use that as the first language until tinylid is sure"). `other` stands for it meanwhile, and the stop's unsure
    /// verdict keeps it.
    private var isOnRememberedStart: Bool {
        return self.startedFromRemembered && self.lastRealConfirmed == nil
    }
    /// What tinylid's `other` counts for: the remembered language on a remembered start, else the keyboard's or the
    /// system's (`Configuration.otherFallback`).
    private var otherFallback: String? {
        return self.isOnRememberedStart ? self.configuration.remembered : self.configuration.otherFallback
    }
    /// A verdict is in flight, or a late switch's walk (`findTurn`) (tests pace on it).
    public private(set) var isIdentifying = false

    /// The language the speech is taken to be in: the confirmed one, else the route's first.
    public var language: String? {
        return self.confirmedLanguage ?? self.route?.firstLanguage
    }

    private let configuration: Configuration
    private let identifier: DictationLanguageIdentifying?
    private let makeRecognizer: DictationRecognizerMaker
    private let transcribeFile: DictationFileTranscriber
    private let makeStandIn: DictationStandInMaker?
    private let queue: DispatchQueue

    private var capture: [Float] = []
    private var trim = SpeechTrim()
    private var didStart = false
    private var nextPoint = 0
    /// The speech seconds when the last verdict ran (or a pause found nothing new to hear): a pause verdict needs
    /// speech after it.
    private var lastVerdictSpeech: Double = 0.0
    /// The capture's ranges the last verdict heard. A pause whose window would be the same (the trim's threshold fell
    /// and earlier quiet sound now counts, so the speech seconds grew with nothing new at the end) runs no verdict: no
    /// tinylid pass on what it has already judged (30 s is ~100 ms of tinylid on the host M4 with Accelerate).
    private var lastVerdictRanges: [Range<Int>] = []

    /// The words kept at a switch past the window (`keptHead(of:before:)`), and the capture's sample the route's
    /// recognizers (the pack's and a stand-in's) hear from: their text follows those words (`joined`). Nil: they hear the
    /// whole capture and their text is the dictation's.
    private struct KeptHead: Equatable {
        var transcript: DictationTranscript
        var from: Int
    }
    private var keptHead: KeptHead?

    /// The last switch, while a switch back can undo it (`placeLateSwitch`): the confirmed language it left, the words
    /// it kept (nil: its route heard the whole capture) and where its verdict's window ended. Dropped once a verdict
    /// whose window starts there or later (it heard none of the switch's) confirms the switch's language: that speech
    /// was then judged on its own, as the speech before any window was.
    private struct Undo {
        var left: String
        var keptHead: KeptHead?
        var windowEnd: Int
    }
    private var undo: Undo?
    /// `undo` before the last switch: a switch whose recognizer can't be made puts it back.
    private var undoBeforeSwitch: Undo?

    /// A switch past the window while tinylid hears its window's pieces alone, the latest first (`findTurn`).
    private struct TurnSearch {
        var verdict: SpeechVerdict
        var next: SpeechRoute
        var window: Double
        var windowEnd: Int
        /// Still to hear, the latest first (`turnPieces`).
        var pieces: [[Range<Int>]]
        /// The start of the earliest piece heard that tinylid wasn't sure is another language; the window's end before
        /// any.
        var turn: Int
        var heard = 0
        /// The piece that ended the walk was this language, sure.
        var stoppedBy: SpeechVerdict?
        var start: CFAbsoluteTime
    }

    /// Where the route's recognizers hear the capture from.
    private var hearsFrom: Int {
        return self.keptHead?.from ?? 0
    }
    /// The text shown after the kept words: what the route's recognizer (or stand-in) wrote, as it wrote it. The
    /// hand-over compares the pack's text with it.
    private var shownHeardText = ""

    private var recognizer: DictationRecognizing?
    /// The route whose recognizer last became ready, and the language confirmed before a switch: a switch whose
    /// recognizer can't be made (a pack that can't download) goes back to it instead of ending the dictation. With it the
    /// words it kept (none for a route that heard the whole capture).
    private var workingRoute: SpeechRoute?
    private var workingKeptHead: KeptHead?
    private var confirmedBeforeSwitch: (language: String?, fromOther: Bool, lastReal: String?) = (nil, false, nil)
    /// Routes whose recognizer couldn't be made: not switched to again in this dictation.
    private var failedRoutes: [SpeechRoute] = []
    /// Bumped for every recognizer made: callbacks and completions of older ones are ignored.
    private var generation = 0
    private var cancelMake: (() -> Void)?
    private var isMakingRecognizer = false
    private var didReportStart = false
    private var recognizerStart: CFAbsoluteTime = 0.0
    private var isRecognizerFinished = false
    private var transcript = DictationTranscript(finalized: "", volatile: "")

    /// The recognizer being made waits for its pack to download (its maker said so).
    private var isWaitingForDownload = false
    /// `recognizer` is the stand-in.
    private var isStandInWriting = false
    private var isMakingStandIn = false
    /// Gives up on the stand-in being made after `standInMakeTimeout` if something waits on it, else marks it overdue.
    private var standInMakeTimeout: DispatchWorkItem?
    /// The stand-in being made is past `standInMakeTimeout` with nothing having waited on it: still used if it answers,
    /// given up on as soon as the stop or a failed pack waits on it (`giveUpOnOverdueStandIn`).
    private var isStandInMakeOverdue = false
    /// The language the stand-in writes (or is asked for in).
    private var standInLanguage: String?
    /// Bumped for every stand-in asked for and every one let go: callbacks and completions of older ones are ignored
    /// (Apple's recognizers post updates asynchronously, so one may come after the hand-over).
    private var standInGeneration = 0
    /// Languages with no stand-in in this dictation: ruled out (`standInsRuledOut`, once read), the maker refused, or the
    /// stand-in ended before the stop.
    private var refusedStandIns: Set<String> = []
    private var didReadRuledOutStandIns = false
    /// The pack's make failed while a stand-in was being asked for: settled by the stand-in's answer.
    private var deferredMakeFailure: (route: SpeechRoute, failure: DictationFailure)?
    /// The current stand-in has written something (a text with a word in it). Only then is its text kept over the
    /// pack's at a stop, or held over the pack's at a hand-over; `transcript` alone can't tell, since it may still be an
    /// earlier route's text (or an earlier stand-in's).
    private var standInWrote = false

    /// The hand-over after the stand-in has written: the pack's recognizer hears the whole capture again while the
    /// stand-in goes on writing (both hear the live audio), and its text is held until it has caught up (`hasCaughtUp`)
    /// or is final; then it replaces the stand-in's in one piece.
    private struct CatchUp {
        /// The pack's recognizer while the stand-in is still `recognizer`; nil once it is `recognizer` itself (at the
        /// stop, or when the stand-in ended), its text still held.
        var pending: DictationRecognizing?
        /// How far into the capture it has heard (`hearsFrom` and its `consumed`), against the live capture's length.
        var consumed: Int
        /// Its latest text, not shown yet, as it wrote it (without the kept words).
        var held: DictationTranscript?
    }
    private var catchUp: CatchUp?

    private var isFinishing = false
    private var didFinalVerdict = false
    private var isFilePassRunning = false
    private var cancelFilePass: (() -> Void)?
    private var isDone = false

    /// `identifier`: nil with Auto-Detect off (no verdicts at all). `makeStandIn`: nil for no stand-in while a pack
    /// downloads.
    public init(configuration: Configuration, identifier: DictationLanguageIdentifying?, makeRecognizer: @escaping DictationRecognizerMaker, transcribeFile: @escaping DictationFileTranscriber, makeStandIn: DictationStandInMaker? = nil, queue: DispatchQueue) {
        self.configuration = configuration
        self.identifier = identifier
        self.makeRecognizer = makeRecognizer
        self.transcribeFile = transcribeFile
        self.makeStandIn = makeStandIn
        self.queue = queue
    }

    // MARK: - Routes

    /// The routes this dictation may take.
    private var routing: SpeechRouting {
        return self.configuration.routing
    }

    // MARK: - Input

    /// `isLive`: false for audio kept before the dictation and replayed now (logged only).
    public func append(_ samples: [Float], isLive: Bool = true) {
        guard !self.isDone, !self.isFinishing, !samples.isEmpty else {
            return
        }
        if !self.didStart {
            self.didStart = true
            guard let route = self.routing.startingRoute(remembered: self.configuration.remembered, fallsBack: self.identifier != nil) else {
                self.log?("candidates \(self.configuration.candidates), auto-detect \(self.identifier != nil)")
                self.log?("no route for the candidates")
                self.fail(.unavailable)
                return
            }
            self.startedFromRemembered = self.configuration.remembered.map { route.firstLanguage == $0 } ?? false
            self.log?("candidates \(self.configuration.candidates), remembered \(self.configuration.remembered ?? "-")\(self.startedFromRemembered ? " (the start)" : ""), auto-detect \(self.identifier != nil)\(self.identifier != nil ? ", other → \(self.otherFallback ?? "nothing")" : "")")
            self.log?("starting route \(DictationCoordinator.describe(route))")
            self.route = route
            self.startRecognizer(route)
        }
        self.capture += samples
        self.trim.append(samples)
        if let recognizer = self.recognizer {
            recognizer.append(samples)
        }
        // During a catch-up the stand-in and the pack's recognizer both hear the live audio.
        self.catchUp?.pending?.append(samples)
        self.scheduleVerdict()
    }

    public func finish() {
        guard !self.isDone, !self.isFinishing else {
            return
        }
        self.isFinishing = true
        self.log?("audio ended at \(DictationCoordinator.seconds(self.capture.count)) s, \(String(format: "%.1f", self.trim.speechSeconds)) s of speech")
        self.continueFinishing()
    }

    public func cancel() {
        guard !self.isDone else {
            return
        }
        self.isDone = true
        self.generation += 1
        self.recognizer?.cancel()
        self.recognizer = nil
        self.cancelCatchUp()
        self.cancelFilePass?()
        self.cancelFilePass = nil
        self.noAnswerTimer?.cancel()
        self.log?("cancelled")
    }

    // MARK: - Verdicts

    private enum VerdictKind {
        case point
        case pause
        /// At the stop, with no language confirmed.
        case final
    }

    private func scheduleVerdict() {
        guard self.identifier != nil, !self.isDone, !self.isFinishing, !self.isIdentifying else {
            return
        }
        let speech = self.trim.speechSeconds
        let points = self.configuration.verdictPoints
        if self.nextPoint < points.count, speech >= points[self.nextPoint] {
            while self.nextPoint < points.count, speech >= points[self.nextPoint] {
                self.nextPoint += 1
            }
            self.runVerdict(.point)
            return
        }
        if speech >= (points.first ?? 0.0), speech - self.lastVerdictSpeech > 0.1, let silence = self.trim.silenceAfterSpeechSeconds, silence >= self.configuration.pauseSeconds {
            if self.verdictRanges() == self.lastVerdictRanges {
                // Nothing new at the end: the latest window is what the last verdict heard.
                self.lastVerdictSpeech = speech
                return
            }
            self.log?("pause after \(String(format: "%.1f", speech)) s of speech")
            self.runVerdict(.pause)
        }
    }

    /// What a verdict hears: the latest `languageWindow` of the speech, as ranges of the capture.
    private func verdictRanges() -> [Range<Int>] {
        return self.trim.latestKeptRanges(limitSamples: Int(self.configuration.languageWindow * Double(DictationAudioStore.sampleRate)))
    }

    private func runVerdict(_ kind: VerdictKind) {
        guard let identifier = self.identifier else {
            return
        }
        let rate = Double(DictationAudioStore.sampleRate)
        let ranges = self.verdictRanges()
        var samples: [Float] = []
        for range in ranges where range.upperBound <= self.capture.count {
            samples += self.capture[range]
        }
        guard !samples.isEmpty else {
            if kind == .final {
                self.complete()
            }
            return
        }
        let window = Double(samples.count) / rate
        // Past the window: the speech before this sample was not heard (it was judged by earlier verdicts).
        let firstSpeech = self.trim.keptRanges().first?.lowerBound ?? 0
        let lateStart = ranges.first.flatMap { $0.lowerBound > firstSpeech ? $0.lowerBound : nil }
        self.lastVerdictSpeech = self.trim.speechSeconds
        self.lastVerdictRanges = ranges
        self.isIdentifying = true
        let start = CFAbsoluteTimeGetCurrent()
        let queue = self.queue
        identifier.identify(samples, exact: false) { [weak self] scores in
            queue.async {
                guard let self else {
                    return
                }
                self.isIdentifying = false
                guard !self.isDone else {
                    return
                }
                self.handleVerdict(kind, scores: scores, window: window, ranges: ranges, lateStart: lateStart, milliseconds: DictationModelStore.milliseconds(since: start))
            }
        }
    }

    /// `ranges`: what the verdict heard, as ranges of the capture. `lateStart`: the capture's sample the verdict's window
    /// started at when it heard only the latest `languageWindow` of the speech (past the window), else nil.
    private func handleVerdict(_ kind: VerdictKind, scores rawScores: [String: Double]?, window: Double, ranges: [Range<Int>], lateStart: Int?, milliseconds: Int) {
        let scores = rawScores ?? [:]
        // `other` on top stands for the fallback (the user's words: "when the language detected is 'other'"). A
        // confirmation it made sets no switch bar of its own (fix pass 3's ruling): the bar is the last real
        // confirmation's (the review of fix pass 3, M1).
        let barConfirmation = self.isConfirmedFromOther ? self.lastRealConfirmed : self.confirmedLanguage
        let verdict = SpeechVerdict.judge(scores, speechSeconds: window, confirmed: barConfirmation, otherFallback: self.otherFallback)
        let top = scores.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }).prefix(3).map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: ", ")
        let otherNote = verdict.flatMap { $0.isOther ? " → \($0.language)" : nil } ?? ""
        self.log?("check \(String(format: "%.1f", window)) s of speech (\(kind)): \(rawScores == nil ? "no model" : top)\(otherNote)\(verdict?.isSure == true ? ", sure" : ""), \(milliseconds) ms")

        if kind == .final {
            var next: SpeechRoute?
            // A real language found sure enough to be remembered: reported once its route is settled (below).
            var found: String?
            let isLongEnough = window >= self.configuration.finalMinimumSpeech
            // Past the window with nothing confirmed, the pass rewrites the whole recording on a verdict that heard only
            // the latest `languageWindow`: as live (SO-86), only a real language at the switch bar moves it, and neither
            // `routeAmong` nor `other`'s fallback, which take less, runs (the review of 2d276d7a1).
            let isLateWithNothingConfirmed = lateStart != nil && self.confirmedLanguage == nil
            let sureBar = isLateWithNothingConfirmed ? max(self.configuration.finalSureBar, SpeechVerdict.switchBar) : self.configuration.finalSureBar
            if let verdict, !verdict.isOther, !SpeechVerdict.catchAll.contains(verdict.language), verdict.probability >= sureBar, isLongEnough {
                // A real language sure over all the speech at the stop's bar: its route, remembered once its route writes
                // it (the pass wrote, or no pass). The user, 2026-11-25: a dictation flipped to Russian at the stop wasn't
                // remembered (it had to be sure at the live bar too, 0.75 for a short one), and the next started in
                // English again; the pass writing stays the condition (the review of Force SpeechAnalyzer, ruling (c)).
                next = self.routing.route(for: verdict.language, current: self.route, isSure: true)
                if next != nil {
                    found = verdict.language
                }
            } else if self.isOnRememberedStart {
                // Tinylid wasn't sure over all the speech: a remembered start stays (the user, 2026-11-25).
                next = nil
            } else if isLateWithNothingConfirmed {
                let heard = verdict.map { " (\($0.language) \(String(format: "%.2f", $0.probability)))" } ?? ""
                self.log?("past the window with nothing confirmed, the stop's verdict\(heard) is under the switch bar (\(String(format: "%.2f", SpeechVerdict.switchBar))): the stop rewrites nothing")
                next = nil
            } else if let among = self.routing.routeAmong(scores, current: self.route, keepingCurrent: self.confirmedLanguage != nil) {
                // The current language is kept within the margin only when confirmed (here only `other`'s can be): an
                // unconfirmed starting language is no better than the verdict (the review of the one-language change).
                // The scores as tinylid gave them: `routeAmong` leaves `other` out (a catch-all, no language's share).
                // With `other` on top it comes first (the review of fix pass 3, I1; the user: "routeAmong first is
                // fine"): `other` means tinylid can't name the language, and a pack language at the floor means it
                // can. Never reported: tinylid wasn't sure.
                next = among
            } else if let verdict, verdict.isOther, !self.isConfirmedFromOther, verdict.probability >= self.configuration.finalSureBar, isLongEnough, !self.routing.writesAtFloor(scores) {
                // Nothing real at the floor: `other` stands for the fallback (unreported, as during the recording). After
                // an `other` confirmation the dictation is on the fallback's route already: the stop moves only to a real
                // language. A real language at the floor whose model `routeAmong` may not take (not on the device, no
                // candidate) keeps the live text instead: the fallback runs only when no real language reaches the floor
                // (the user's "routeAmong first"; the review of b71bb46562, where the fallback's Russian pass ran over a
                // Portuguese phrase). A ruling (the re-review of 21de266078): also with the fallback's own language at the
                // floor, as `other` 0.66, pt 0.20 (no model), ru 0.10 is the same shape as Russian heard as `other` 0.62,
                // es 0.25, ru 0.12; the second's English live text stays.
                next = self.routing.route(for: verdict.language, current: self.route, isSure: true)
            }
            if let next, let current = self.route, next.differs(from: current) {
                self.runFilePass(next, found: found)
            } else {
                if let found {
                    // The route writes it already.
                    self.confirm(found, fromOther: false)
                }
                self.complete()
            }
            return
        }

        if let verdict, verdict.isSure, let next = self.routing.route(for: verdict.language, current: self.route, isSure: true), !self.failedRoutes.contains(next) {
            if self.route.map({ next.differs(from: $0) }) ?? false {
                if lateStart != nil, self.confirmedLanguage != nil, let windowEnd = ranges.last?.upperBound {
                    // Past the window, after a confirmation: the speech before the window was judged in the language
                    // being left, and its words stay. Where the language turned inside the window is looked for first
                    // (the review of f33f47f3e, finding 2); the switch is made there.
                    let minimum = Int(self.configuration.turnPiece * Double(DictationAudioStore.sampleRate))
                    self.findTurn(TurnSearch(verdict: verdict, next: next, window: window, windowEnd: windowEnd, pieces: DictationCoordinator.turnPieces(self.walkRanges(ranges, verdict: verdict), minimum: minimum), turn: windowEnd, start: CFAbsoluteTimeGetCurrent()))
                    return
                }
                if lateStart != nil, self.confirmedLanguage == nil, verdict.probability < SpeechVerdict.switchBar {
                    // Past the window with nothing confirmed, the switch below replays and rewrites the whole recording
                    // on a verdict that heard only the latest 30 s, whose bar (0.50) is the lowest: it takes the switch
                    // bar, as leaving a confirmed language does (SO-86, recommended by the review, pending the owner).
                    // Under it the verdict is as unsure: no switch and no confirmation (the route writes another
                    // language); the stop's verdict takes the same bar (the `.final` branch above).
                    self.log?("\(verdict.language) \(String(format: "%.2f", verdict.probability)) past the window is under the switch bar (\(String(format: "%.2f", SpeechVerdict.switchBar))) with nothing confirmed: no switch")
                    self.verdictSettled()
                    return
                }
                // Inside the window, or with nothing confirmed (the start was a guess) and the switch bar reached past
                // it, the language heard is the whole speech's: the new route hears it all. Words kept at an earlier
                // switch stay kept.
                self.switchRoute(to: next, head: self.confirmedLanguage == nil ? nil : self.keptHead, windowEnd: ranges.last?.upperBound ?? self.capture.count, window: window, note: "")
            } else if let undo = self.undo, let windowStart = ranges.first?.lowerBound, windowStart >= undo.windowEnd {
                self.log?("\(verdict.language) confirmed on speech the last switch's verdict didn't hear: that switch stays")
                self.undo = nil
            }
            self.settleSure(verdict)
        }
        self.verdictSettled()
    }

    /// After a sure verdict, its switch made (or none needed): its language is the dictation's.
    private func settleSure(_ verdict: SpeechVerdict) {
        self.confirm(verdict.language, fromOther: verdict.isOther)
        // The language is known now: the route's pack may be downloading (a switch's says so once it is asked for).
        self.considerStandIn()
    }

    /// A verdict (and a late switch's walk) is done: the stop goes on, else the next verdict may run.
    private func verdictSettled() {
        if self.isFinishing {
            self.continueFinishing()
        } else {
            self.scheduleVerdict()
        }
    }

    /// The route is replaced: the new one hears the capture from `head`'s cut (all of it without one) and its text
    /// follows `head`'s words. `windowEnd`: where the switch's verdict window ended (`Undo`).
    private func switchRoute(to next: SpeechRoute, head: KeptHead?, windowEnd: Int, window: Double, note: String) {
        guard let current = self.route else {
            return
        }
        self.confirmedBeforeSwitch = (self.confirmedLanguage, self.isConfirmedFromOther, self.lastRealConfirmed)
        self.undoBeforeSwitch = self.undo
        // Leaving a confirmed language, the switch may be undone by a switch back to it (`placeLateSwitch`).
        self.undo = self.confirmedLanguage.map { Undo(left: $0, keptHead: head, windowEnd: windowEnd) }
        self.keptHead = head
        let kept = head.map { ", the text before \(DictationCoordinator.seconds($0.from)) s kept (\(DictationCoordinator.wordCount($0.transcript.text)) words)" } ?? ""
        self.log?("switch \(DictationCoordinator.describe(current)) → \(DictationCoordinator.describe(next)) at \(String(format: "%.1f", window)) s\(note)\(kept)")
        self.route = next
        self.routeChanged?(next)
        self.startRecognizer(next)
    }

    /// What a late switch's walk hears (`findTurn`): the verdict's window, and, when the switch is back to the language
    /// the last switch left (`undo`, which `placeLateSwitch` may run), the kept speech from that switch's cut to the
    /// window too. The undo rewrites from that cut, so the walk hears all it would rewrite: a window that started after
    /// the cut undid a real turn whose speech it never heard (SO-91, the review of 506cde634, finding 1). About 3 ms of
    /// tinylid per second of speech.
    private func walkRanges(_ ranges: [Range<Int>], verdict: SpeechVerdict) -> [Range<Int>] {
        guard let undo = self.undo, undo.left == verdict.language, let first = ranges.first else {
            return ranges
        }
        let cut = undo.keptHead?.from ?? 0
        guard cut < first.lowerBound else {
            return ranges
        }
        var before = self.trim.keptRanges().compactMap { range -> Range<Int>? in
            let lower = max(range.lowerBound, cut)
            let upper = min(range.upperBound, first.lowerBound)
            return lower < upper ? lower ..< upper : nil
        }
        var window = ranges
        if let last = before.last, last.upperBound == first.lowerBound {
            // The stretch the window's start cut in two is one again: `turnPieces` never splits a stretch.
            before.removeLast()
            window[0] = last.lowerBound ..< first.upperBound
        }
        return before + window
    }

    /// A late switch's walk: tinylid hears the window's pieces alone, the latest first, until one is another language
    /// (sure at the piece's bar and at least `SpeechVerdict.switchBar`, as leaving a confirmed language takes; `other`
    /// names none) or none is left. One piece at a time, as a verdict (`isIdentifying`): no verdict runs meanwhile, and
    /// the stop waits for it. ~9 ms of tinylid per 5 s piece with Accelerate on the host M4: a 30 s window is ~100 ms.
    private func findTurn(_ search: TurnSearch) {
        guard let identifier = self.identifier, let piece = search.pieces.first else {
            self.placeLateSwitch(search)
            return
        }
        var samples: [Float] = []
        for range in piece where range.upperBound <= self.capture.count {
            samples += self.capture[range]
        }
        let seconds = Double(samples.count) / Double(DictationAudioStore.sampleRate)
        self.isIdentifying = true
        let queue = self.queue
        identifier.identify(samples, exact: false) { [weak self] scores in
            queue.async {
                guard let self else {
                    return
                }
                self.isIdentifying = false
                guard !self.isDone else {
                    return
                }
                var walked = search
                walked.pieces.removeFirst()
                walked.heard += 1
                if let scores, let verdict = SpeechVerdict.judge(scores, speechSeconds: seconds, confirmed: search.verdict.language), verdict.isSure, verdict.language != search.verdict.language {
                    walked.stoppedBy = verdict
                    self.placeLateSwitch(walked)
                    return
                }
                walked.turn = piece.first?.lowerBound ?? walked.turn
                self.findTurn(walked)
            }
        }
    }

    /// The walk is done: the switch is made at the turn found. The words before it stay (`keptHead(of:before:)`: the
    /// finalized ones that end by the turn), and the new route hears the rest. With no piece of another language in what
    /// the walk heard (the window, back to that switch's cut: `walkRanges`), a switch back to the language the last
    /// switch left, while `undo` holds, undoes that switch: nothing
    /// says the language being left was ever spoken, so its words are not kept, and the returning route hears from
    /// that switch's cut, its kept words kept again (the review of f33f47f3e, finding 1: a false switch's words before
    /// the window stayed for good).
    private func placeLateSwitch(_ search: TurnSearch) {
        let verdict = search.verdict
        let found = search.stoppedBy.map { "\(search.heard) heard alone, the last \($0.language) \(String(format: "%.2f", $0.probability))" } ?? "\(search.heard) heard alone, none of another language"
        self.log?("the turn: \(found), \(DictationModelStore.milliseconds(since: search.start)) ms")
        guard let current = self.route, search.next.differs(from: current) else {
            // A failed make took the route back to this one meanwhile: the verdict confirms it.
            self.settleSure(verdict)
            self.verdictSettled()
            return
        }
        guard !self.failedRoutes.contains(search.next) else {
            self.verdictSettled()
            return
        }
        if search.heard == 1, let latest = search.stoppedBy, latest.language == self.confirmedLanguage {
            // The latest speech alone is the confirmed language, the one being left: a switch would give the new route
            // none of the speech its verdict judged to be its language, and the live speech the walk just found to be
            // the old one. The verdict is settled as unsure: no switch, nothing confirmed or reported (SO-91, the review
            // of 506cde634, finding 2).
            self.log?("the latest piece alone is \(latest.language) (\(String(format: "%.2f", latest.probability))), the confirmed language: no switch to \(verdict.language), nothing confirmed")
            self.verdictSettled()
            return
        }
        var head = self.keptHead
        var note = ""
        if search.stoppedBy == nil, let undo = self.undo, undo.left == verdict.language {
            head = undo.keptHead
            note = ", the switch from \(undo.left) undone (no piece of the window is \(self.confirmedLanguage ?? "-"), nor did a verdict on its own confirm it)"
        } else if let kept = DictationCoordinator.keptHead(of: self.transcript, before: search.turn) {
            head = KeptHead(transcript: kept.transcript, from: kept.from)
        }
        // Else no timed word ends before the turn: words kept at an earlier switch stay kept (a stand-in's text has no
        // times).
        self.switchRoute(to: search.next, head: head, windowEnd: search.windowEnd, window: search.window, note: note)
        self.settleSure(verdict)
        self.verdictSettled()
    }

    /// A sure verdict's language is the dictation's. `fromOther`: it was `other` on top, standing for the fallback: it
    /// confirms the route for this dictation (a stand-in may write it), but it isn't reported, it sets no switch bar of
    /// its own (leaving it takes the last real confirmation's bar), and when it is the only confirmation the stop still
    /// runs its last verdict. A real verdict of the same language later makes it a real confirmation (and reports it);
    /// `other` standing for a language already confirmed for real leaves that confirmation as it was.
    private func confirm(_ language: String, fromOther: Bool) {
        if !fromOther {
            self.lastRealConfirmed = language
        }
        if self.confirmedLanguage != language {
            self.confirmedLanguage = language
            self.isConfirmedFromOther = fromOther
        } else if self.isConfirmedFromOther && !fromOther {
            self.isConfirmedFromOther = false
        } else {
            return
        }
        if fromOther {
            self.log?("confirmed \(language) for tinylid's other: not reported")
        } else {
            self.log?("confirmed \(language)")
            self.languageConfirmed?(language)
        }
    }

    // MARK: - Recognizer

    private func startRecognizer(_ route: SpeechRoute) {
        // A pack's recognizer still catching up writes the route being left: it goes (when it is `recognizer`, below).
        self.cancelCatchUp()
        // A stand-in writes the language being left: it goes too. The line isn't told yet: the new route's maker may
        // say at once that its pack downloads too, and a new stand-in keeps the line hidden (published below).
        self.dropStandIn(publish: false)
        if let recognizer = self.recognizer {
            recognizer.cancel()
            self.log?("recognizer \(recognizer.language) cancelled")
        }
        // Still being made (its pack downloading): not wanted any more, cancelled once the new one is asked for, so a
        // download both need has the new request by then and goes on.
        let previousMake = self.isMakingRecognizer ? self.cancelMake : nil
        self.cancelMake = nil
        self.recognizer = nil
        self.noAnswerTimer?.cancel()
        self.noAnswerTimer = nil
        self.generation += 1
        let generation = self.generation
        self.isMakingRecognizer = true
        self.isWaitingForDownload = false
        self.deferredMakeFailure = nil
        self.isRecognizerFinished = false
        self.recognizerStart = CFAbsoluteTimeGetCurrent()
        let queue = self.queue
        let callbacks = DictationRecognizerCallbacks(queue: queue, update: { [weak self] transcript in
            guard let self, self.generation == generation, !self.isDone, !self.isFilePassRunning else {
                return
            }
            self.recognizerUpdated(transcript)
        }, completed: { [weak self] in
            guard let self, self.generation == generation, !self.isDone else {
                return
            }
            // Its last text is final: one still held after a catch-up replaces the stand-in's now, before the end.
            self.endCatchUp()
            self.recognizerCompleted()
        }, failed: { [weak self] in
            guard let self, self.generation == generation, !self.isDone else {
                return
            }
            if let catchUp = self.catchUp {
                // Its text was never shown: the stand-in's stays.
                self.catchUp = nil
                if let pending = catchUp.pending {
                    // The stand-in still writes, and goes on to the end, as when the pack can't be had.
                    pending.cancel()
                    self.failedRoutes.append(route)
                    self.log?("the pack's recognizer failed while catching up: the stand-in writes to the end")
                    self.continueFinishing()
                    return
                }
                self.log?("the pack's recognizer failed while catching up: the stand-in's text stays")
            }
            if self.transcript.text.isEmpty {
                self.fail(.generic)
            } else {
                self.complete()
            }
        }, languageChanged: { [weak self] language in
            guard let self, self.generation == generation, !self.isDone else {
                return
            }
            self.log?("the recognizer settled on \(language)")
        }, consumed: { [weak self] count in
            guard let self, self.generation == generation, !self.isDone else {
                return
            }
            self.recognizerConsumed(count)
        })
        defer {
            if let previousMake {
                previousMake()
                self.log?("the recognizer being made is cancelled")
            }
            // After the maker: its `downloading` (and the stand-in that follows) is on the queue before this.
            queue.async { [weak self] in
                self?.publishStandingIn()
            }
        }
        self.cancelMake = self.makeRecognizer(route, callbacks, { [weak self] in
            queue.async {
                guard let self, self.generation == generation, !self.isDone, self.isMakingRecognizer else {
                    return
                }
                self.isWaitingForDownload = true
                self.log?("the recognizer for \(DictationCoordinator.describe(route)) waits for its pack to download")
                self.considerStandIn()
            }
        }) { [weak self] result in
            queue.async {
                guard let self, self.generation == generation, !self.isDone else {
                    if case let .success(recognizer) = result {
                        recognizer.cancel()
                    }
                    return
                }
                self.isMakingRecognizer = false
                self.isWaitingForDownload = false
                self.cancelMake = nil
                switch result {
                case let .success(recognizer):
                    if self.isFinishing && self.isStandInWriting && self.standInWrote {
                        // Stopped while the stand-in wrote: its text is final. One that has written nothing yet gives
                        // way to the pack (below), which hears the whole capture and writes.
                        self.log?("the pack came after the stop: the stand-in's text stays")
                        recognizer.cancel()
                        return
                    }
                    self.recognizerReady(recognizer)
                case let .failure(failure):
                    self.log?("no recognizer for \(DictationCoordinator.describe(route)): \(failure)")
                    if self.isStandInWriting {
                        self.log?("the stand-in writes to the end")
                        self.failedRoutes.append(route)
                        self.continueFinishing()
                    } else if self.isMakingStandIn {
                        // Settled by the stand-in's answer: it writes to the end, or this failure is handled as usual.
                        // One past its limit already isn't waited for (M-a).
                        self.deferredMakeFailure = (route, failure)
                        self.giveUpOnOverdueStandIn(because: "the pack's recognizer failed")
                    } else {
                        self.makeFailed(route: route, failure: failure)
                    }
                }
            }
        }
    }

    /// `route`'s recognizer couldn't be made: back to the route that worked, else the dictation fails.
    private func makeFailed(route: SpeechRoute, failure: DictationFailure) {
        if let working = self.workingRoute, working != route {
            // A switch that can't be made: back to the route that worked, with the whole capture.
            self.log?("back to \(DictationCoordinator.describe(working))")
            self.failedRoutes.append(route)
            self.route = working
            self.routeChanged?(working)
            let before = self.confirmedBeforeSwitch
            self.lastRealConfirmed = before.lastReal
            if self.confirmedLanguage != before.language || self.isConfirmedFromOther != before.fromOther {
                self.confirmedLanguage = before.language
                self.isConfirmedFromOther = before.fromOther
                // One `other` made is restored unreported, as it was made.
                if let language = before.language, !before.fromOther {
                    self.languageConfirmed?(language)
                }
            }
            // With the words that route kept (none when it heard the whole capture), and the switch that made it still
            // undoable as it was.
            self.keptHead = self.workingKeptHead
            self.undo = self.undoBeforeSwitch
            self.startRecognizer(working)
        } else {
            self.fail(failure)
        }
    }

    private func recognizerReady(_ recognizer: DictationRecognizing) {
        if self.isStandInWriting && self.standInWrote && !self.isFinishing {
            // The hand-over, unseen: the pack's recognizer hears the whole capture again (from `hearsFrom`, as the
            // stand-in did) while the stand-in writes on; its text replaces the stand-in's once it has caught up
            // (`recognizerUpdated`). (After the stop the pack is used only when the stand-in wrote nothing: nothing to
            // catch up with then.)
            self.catchUp = CatchUp(pending: recognizer, consumed: self.hearsFrom, held: nil)
            self.workingRoute = self.route
            self.workingKeptHead = self.keptHead
            self.replayCapture(into: recognizer)
            self.log?("the pack is in: recognizer \(recognizer.language) started in \(DictationModelStore.milliseconds(since: self.recognizerStart)) ms, given \(DictationCoordinator.seconds(self.capture.count - self.hearsFrom)) s, and catches up while the stand-in writes on")
            return
        }
        if self.isStandInWriting || self.isMakingStandIn {
            // The hand-over before the stand-in wrote anything: the pack's recognizer hears the whole capture, as a
            // switch does, and its text replaces what was there as it grows.
            self.log?("the pack is in: the stand-in, which wrote nothing, hands over")
            self.dropStandIn(publish: true)
        }
        self.recognizer = recognizer
        self.isRecognizerFinished = false
        self.workingRoute = self.route
        self.workingKeptHead = self.keptHead
        self.replayCapture(into: recognizer)
        self.log?("recognizer \(recognizer.language) started in \(DictationModelStore.milliseconds(since: self.recognizerStart)) ms, given \(DictationCoordinator.seconds(self.capture.count - self.hearsFrom)) s")
        self.reportStarted()
        if self.isFinishing {
            self.continueFinishing()
        }
    }

    /// The whole capture (after the kept words: from `hearsFrom`), in pieces: a replay's text grows.
    private func replayCapture(into recognizer: DictationRecognizing) {
        var offset = self.hearsFrom
        while offset < self.capture.count {
            let end = min(offset + self.configuration.replayPiece, self.capture.count)
            recognizer.append(Array(self.capture[offset ..< end]))
            offset = end
        }
    }

    private func reportStarted() {
        if !self.didReportStart {
            self.didReportStart = true
            self.recognizerStarted?()
        }
    }

    /// The route's recognizer wrote. Catching up, its text is held until it has caught up with what is shown.
    private func recognizerUpdated(_ transcript: DictationTranscript) {
        if var catchUp = self.catchUp {
            catchUp.held = transcript
            self.catchUp = catchUp
            self.endCatchUpIfCaughtUp()
        } else {
            self.publish(transcript, replacesText: false)
        }
        if self.isRecognizerFinished {
            // Still working through what it was given: the no-answer timeout counts from its last progress.
            self.armNoAnswerTimer()
        }
    }

    /// The route's recognizer got through more of its audio: during a catch-up, it may have caught up (in a silence its
    /// text doesn't change, so only this says so).
    private func recognizerConsumed(_ count: Int) {
        guard var catchUp = self.catchUp else {
            return
        }
        catchUp.consumed = self.hearsFrom + count
        self.catchUp = catchUp
        self.endCatchUpIfCaughtUp()
    }

    /// Against the text shown now and the live capture now.
    private func endCatchUpIfCaughtUp() {
        guard let catchUp = self.catchUp else {
            return
        }
        let rate = Double(DictationAudioStore.sampleRate)
        // Nil: no speech found at all, so no pause after it either.
        let pauseSamples = self.trim.silenceAfterSpeechSeconds.map { Int($0 * rate) } ?? 0
        // Both texts as their recognizers wrote them, after the same kept words.
        if DictationCoordinator.hasCaughtUp(catchUp.held, shownText: self.shownHeardText, unheardSamples: self.capture.count - catchUp.consumed, pauseSamples: pauseSamples, allowance: self.configuration.catchUpAllowance, minimumPause: Int(self.configuration.catchUpPause * rate)) {
            self.endCatchUp()
        }
    }

    /// `heard`: the route's recognizer's (or stand-in's, or the stop's pass's) text over the capture from `hearsFrom`, its
    /// times counted from there. Shown after the kept words, in the capture's times.
    private func publish(_ heard: DictationTranscript, replacesText: Bool) {
        let transcript: DictationTranscript
        if let head = self.keptHead {
            transcript = DictationCoordinator.joined(head: head.transcript, tail: heard, tailFrom: head.from)
        } else {
            transcript = heard
        }
        self.shownHeardText = heard.text
        self.transcript = transcript
        self.transcriptUpdated?(transcript, replacesText)
    }

    /// Whether the pack's recognizer, hearing the capture again at a hand-over while the live audio goes on, has caught
    /// up with the stand-in's text shown (`shownText`): it has at least as many words (the live card's rule for a
    /// recording heard again, `chatInputDictationLiveHoldsText`); or, with fewer, it has written something, the speaker
    /// is in a pause (`pauseSamples`, the live capture's silence after speech, at least `minimumPause`) that it has heard
    /// into, and less than `allowance` of the audio given so far is still to be heard (`unheardSamples`: the live
    /// capture's length less what it has consumed, less than the pause too). Measured by consumption, not by its last
    /// word's end, which stays far behind the live end in silence. Mid-speech its text lags what it has consumed, so
    /// fewer words then would shrink the text shown. Its final text has caught up, whatever it is (`endCatchUp`).
    public static func hasCaughtUp(_ transcript: DictationTranscript?, shownText: String, unheardSamples: Int, pauseSamples: Int, allowance: Int, minimumPause: Int) -> Bool {
        let words = transcript.map { DictationCoordinator.wordCount($0.text) } ?? 0
        if words >= DictationCoordinator.wordCount(shownText) {
            return true
        }
        return words > 0 && pauseSamples >= minimumPause && unheardSamples < min(allowance, pauseSamples)
    }

    private static func wordCount(_ text: String) -> Int {
        return text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// What a switch past the window keeps of the text shown (`transcript`, times in the capture's): its finalized words
    /// that end by `windowStart` (the capture's sample the verdict's window started at), each with what follows it up
    /// to the next word (punctuation), and the sample the route that follows hears from: halfway from the last of them
    /// to the next word (the silence between), the end of the last when there is no next one, never after
    /// `windowStart`. Nil when no timed word ends by then (none written yet, or Apple's text without times).
    public static func keptHead(of transcript: DictationTranscript, before windowStart: Int) -> (transcript: DictationTranscript, from: Int)? {
        let rate = Double(DictationAudioStore.sampleRate)
        let limit = Double(windowStart) / rate
        let text = transcript.text as NSString
        let finalizedLength = min((transcript.finalized as NSString).length, text.length)
        var count = 0
        for segment in transcript.segments {
            guard NSMaxRange(segment.range) <= finalizedLength, segment.end <= limit else {
                break
            }
            count += 1
        }
        guard count > 0 else {
            return nil
        }
        let segments = Array(transcript.segments.prefix(count))
        let last = segments[count - 1]
        let next = count < transcript.segments.count ? transcript.segments[count] : nil
        var end = NSMaxRange(last.range)
        let wordsEnd = min(finalizedLength, next?.range.location ?? finalizedLength)
        while end < wordsEnd, let scalar = UnicodeScalar(text.character(at: end)), !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            end += 1
        }
        var fromSeconds = last.end
        if let next, next.start > last.end {
            fromSeconds = (last.end + next.start) * 0.5
        }
        let from = max(0, min(windowStart, Int((min(fromSeconds, limit) * rate).rounded())))
        return (DictationTranscript(finalized: text.substring(to: end), volatile: "", segments: segments), from)
    }

    /// The pieces a late switch's walk hears alone (`findTurn`): the window's kept ranges (its stretches of speech
    /// between pauses) from the latest back, each joined with the ones before it until it holds at least `minimum`
    /// samples; an earliest one with less joins the piece after it. The latest piece first. A stretch is never split:
    /// a turn without a pause inside it is placed at one end of it.
    public static func turnPieces(_ ranges: [Range<Int>], minimum: Int) -> [[Range<Int>]] {
        var pieces: [[Range<Int>]] = []
        var piece: [Range<Int>] = []
        var count = 0
        for range in ranges.reversed() {
            piece.insert(range, at: 0)
            count += range.count
            if count >= minimum {
                pieces.append(piece)
                piece = []
                count = 0
            }
        }
        if !piece.isEmpty {
            if let earliest = pieces.popLast() {
                pieces.append(piece + earliest)
            } else {
                pieces.append(piece)
            }
        }
        return pieces
    }

    /// The words kept at a switch past the window (`head`), then what the route that follows wrote (`tail`, over the
    /// capture from its sample `tailFrom`, its times counted from there): one transcript in the capture's times, a space
    /// between the two, the tail's unsure part still the end. A tail with words but no times (Apple's may give none)
    /// leaves the whole without times, as `DictationWordTimes` does: nothing is then cut by time rather than the wrong
    /// words.
    public static func joined(head: DictationTranscript, tail: DictationTranscript, tailFrom: Int) -> DictationTranscript {
        let tail = tail.offsetting(by: Double(tailFrom) / Double(DictationAudioStore.sampleRate))
        let headText = head.text
        guard !headText.isEmpty else {
            return tail
        }
        guard !tail.text.isEmpty else {
            return DictationTranscript(finalized: headText, volatile: "", segments: head.segments)
        }
        let separator = tail.text.first.map { $0.isWhitespace || $0.isNewline } == true ? "" : " "
        let shift = (headText as NSString).length + (separator as NSString).length
        var segments: [DictationTranscript.Segment] = []
        if !tail.segments.isEmpty || DictationCoordinator.wordCount(tail.text) == 0 {
            segments = head.segments + tail.segments.map { segment in
                DictationTranscript.Segment(range: NSRange(location: segment.range.location + shift, length: segment.range.length), start: segment.start, end: segment.end)
            }
        }
        if tail.finalized.isEmpty {
            return DictationTranscript(finalized: headText, volatile: separator + tail.volatile, segments: segments)
        }
        return DictationTranscript(finalized: headText + separator + tail.finalized, volatile: tail.volatile, segments: segments)
    }

    /// The catch-up ends (caught up, or final): the stand-in goes if it still writes, and the pack's text replaces its
    /// in one piece. A final text with no word in it leaves the stand-in's (as the stop's file pass that writes nothing
    /// leaves the live text).
    private func endCatchUp() {
        guard self.catchUp != nil else {
            return
        }
        self.promoteCatchUp()
        guard let catchUp = self.catchUp else {
            return
        }
        self.catchUp = nil
        guard let held = catchUp.held else {
            self.log?("the pack's recognizer ended its catch-up with no text: the stand-in's stays")
            return
        }
        if DictationCoordinator.wordCount(held.text) == 0 && DictationCoordinator.wordCount(self.shownHeardText) > 0 {
            self.log?("the pack's recognizer ended its catch-up with no words: the stand-in's text stays")
            return
        }
        self.log?("the pack's recognizer has caught up: its text replaces the stand-in's")
        self.publish(held, replacesText: true)
    }

    /// The stand-in goes while the pack's recognizer is still catching up (the stop with it nearly there: the stand-in
    /// hears nothing more; or the stand-in ended): the pack's becomes `recognizer`, its text still held; the stand-in's
    /// text stays shown meanwhile. A stand-in that ended before the stop leaves the pack's recognizer to finish whatever
    /// its backlog at the stop: the stand-in's text stops where Apple's did.
    private func promoteCatchUp() {
        guard var catchUp = self.catchUp, let pending = catchUp.pending else {
            return
        }
        if self.isStandInWriting, let standIn = self.recognizer {
            standIn.cancel()
            self.log?("stand-in \(standIn.language) let go: the pack's recognizer hears on alone")
        }
        // Armed for the stand-in, it would let the pack's recognizer go.
        self.noAnswerTimer?.cancel()
        self.noAnswerTimer = nil
        self.recognizer = pending
        self.isRecognizerFinished = false
        catchUp.pending = nil
        self.catchUp = catchUp
        self.isStandInWriting = false
        self.standInWrote = false
        self.standInLanguage = nil
        self.standInGeneration += 1
        self.publishStandingIn()
    }

    /// The pack's recognizer being caught up is let go with what it wrote (a switch, the end).
    private func cancelCatchUp() {
        if let pending = self.catchUp?.pending {
            pending.cancel()
            self.log?("the pack's recognizer catching up is cancelled")
        }
        self.catchUp = nil
    }

    // MARK: - Stand-in

    /// Asks for a stand-in when the route's recognizer waits for its pack and the language is known: no identifier (a
    /// fixed or picked language) and a route of that one language, or the language tinylid was sure of. A stand-in in
    /// another language (one confirmed on the same route since) starts over in this one.
    private func considerStandIn() {
        guard let makeStandIn = self.makeStandIn, !self.isDone, self.isMakingRecognizer, self.isWaitingForDownload, !self.isFilePassRunning else {
            return
        }
        guard self.identifier == nil || self.confirmedLanguage != nil, let language = self.language, !language.isEmpty else {
            return
        }
        // (A route with several languages, Auto-Detect off with several enabled, had no stand-in: which one was not
        // known. Every route has one language since 2026-11-24, and that case has tinylid among the enabled ones.)
        if (self.isStandInWriting || self.isMakingStandIn) && self.standInLanguage == language {
            return
        }
        if !self.didReadRuledOutStandIns {
            // Now that one is wanted, not before (nothing downloads in most dictations).
            self.didReadRuledOutStandIns = true
            self.refusedStandIns.formUnion(self.configuration.standInsRuledOut())
        }
        guard !self.refusedStandIns.contains(language) else {
            // None in this language: one writing another is let go, and the pack is waited for.
            self.dropStandIn(publish: true)
            return
        }
        self.dropStandIn(publish: false)
        self.standInGeneration += 1
        let standInGeneration = self.standInGeneration
        self.isMakingStandIn = true
        self.isStandInMakeOverdue = false
        self.standInLanguage = language
        self.log?("a stand-in in \(language) is asked for while the pack downloads")
        self.publishStandingIn()
        let queue = self.queue
        let start = CFAbsoluteTimeGetCurrent()
        let callbacks = DictationRecognizerCallbacks(queue: queue, update: { [weak self] transcript in
            guard let self, self.isCurrentStandIn(standInGeneration), !self.isFilePassRunning else {
                return
            }
            self.standInUpdated(transcript)
        }, completed: { [weak self] in
            guard let self, self.isCurrentStandIn(standInGeneration) else {
                return
            }
            self.standInEnded(failed: false)
        }, failed: { [weak self] in
            guard let self, self.isCurrentStandIn(standInGeneration) else {
                return
            }
            self.standInEnded(failed: true)
        })
        makeStandIn(language, callbacks) { [weak self] recognizer in
            queue.async {
                guard let self, self.standInGeneration == standInGeneration, self.isMakingStandIn, !self.isDone else {
                    recognizer?.cancel()
                    return
                }
                self.standInMakeTimeout?.cancel()
                self.standInMakeTimeout = nil
                guard let recognizer else {
                    self.log?("no stand-in in \(language): the pack is waited for")
                    self.standInRefused(language)
                    return
                }
                if self.isStandInMakeOverdue {
                    self.log?("stand-in \(language) came after its limit, with nothing waiting on it: it writes")
                }
                self.isMakingStandIn = false
                self.isStandInMakeOverdue = false
                self.recognizer = recognizer
                self.isStandInWriting = true
                self.standInWrote = false
                self.isRecognizerFinished = false
                // Asked for → writing: the download line goes now (not while it was asked for).
                self.publishStandingIn()
                self.replayCapture(into: recognizer)
                self.log?("stand-in \(recognizer.language) started in \(DictationModelStore.milliseconds(since: start)) ms, given \(DictationCoordinator.seconds(self.capture.count - self.hearsFrom)) s")
                if let deferred = self.deferredMakeFailure {
                    self.deferredMakeFailure = nil
                    self.failedRoutes.append(deferred.route)
                    self.log?("the stand-in writes to the end")
                }
                self.reportStarted()
                self.continueFinishing()
            }
        }
        // Its SpeechAnalyzer path may never answer. At the limit it is given up
        // on (taken as refused) only when something waits on it: the stop (then the pack is waited for) or a pack whose
        // make failed meanwhile (then that failure is handled as without a stand-in). Otherwise it stays asked for, and
        // a late answer is used; the stop or a failed pack after the limit gives up on it at once (the review of the
        // flag's fix pass, M-a). An answer after it was given up on finds `isMakingStandIn` false and is let go.
        self.standInMakeTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.standInGeneration == standInGeneration, self.isMakingStandIn, !self.isDone else {
                return
            }
            self.standInMakeTimeout = nil
            if self.isFinishing || self.deferredMakeFailure != nil {
                self.log?("stand-in \(language) not made in \(self.configuration.standInMakeTimeout) s, and \(self.isFinishing ? "the stop" : "the pack's failure") waits on it: taken as refused")
                self.standInRefused(language)
            } else {
                self.isStandInMakeOverdue = true
                self.log?("stand-in \(language) not made in \(self.configuration.standInMakeTimeout) s: used if it answers, given up on once the stop or a failed pack waits on it")
                // The download line shows as after a refusal; a late stand-in hides it again.
                self.publishStandingIn()
            }
        }
        self.standInMakeTimeout = timeout
        queue.asyncAfter(deadline: .now() + self.configuration.standInMakeTimeout, execute: timeout)
    }

    /// The stand-in being made in `language` was refused (or not made in time): none in that language for this dictation;
    /// a pack whose make failed meanwhile is handled now, as without a stand-in.
    private func standInRefused(_ language: String) {
        self.isMakingStandIn = false
        self.isStandInMakeOverdue = false
        self.standInMakeTimeout?.cancel()
        self.standInMakeTimeout = nil
        self.refusedStandIns.insert(language)
        self.standInLanguage = nil
        self.publishStandingIn()
        if let deferred = self.deferredMakeFailure {
            self.deferredMakeFailure = nil
            // A make that failed while the stand-in was asked for, as it failed.
            self.makeFailed(route: deferred.route, failure: deferred.failure)
        } else {
            self.continueFinishing()
        }
    }

    /// Something now waits on a stand-in past its limit (`isStandInMakeOverdue`): the stop, or a pack whose make failed
    /// (`deferredMakeFailure`). It is given up on, as at the limit with that waiter (`standInRefused`, which handles the
    /// failure, or goes on finishing). Nothing for one still within its limit: the limit settles it.
    private func giveUpOnOverdueStandIn(because waiter: String) {
        guard self.isMakingStandIn, self.isStandInMakeOverdue, let language = self.standInLanguage else {
            return
        }
        self.log?("stand-in \(language) past its limit, and \(waiter): given up on")
        self.standInRefused(language)
    }

    private func isCurrentStandIn(_ standInGeneration: Int) -> Bool {
        return self.standInGeneration == standInGeneration && self.isStandInWriting && !self.isDone
    }

    /// The stand-in wrote: its text is the dictation's (during a catch-up too, until the pack's has caught up with it).
    private func standInUpdated(_ transcript: DictationTranscript) {
        if DictationCoordinator.wordCount(transcript.text) > 0 {
            self.standInWrote = true
        }
        self.publish(transcript, replacesText: false)
        if self.catchUp != nil {
            // Revised down to what the pack's recognizer already has, perhaps.
            self.endCatchUpIfCaughtUp()
            return
        }
        if self.isRecognizerFinished {
            // Finished after the stop: the no-answer timeout counts from its last progress.
            self.armNoAnswerTimer()
        }
    }

    /// Apple's recognizer answered its end, or failed. After the stop, as any recognizer's end, except a failure with
    /// nothing written while the pack is still coming: the pack writes then, as without a stand-in. Before the stop, the
    /// stand-in is let go (not asked for again) and the text it wrote stays: the pack is waited for, or, when the pack
    /// failed, the stop ends on that text. During a catch-up its text stays until the pack's has caught up.
    private func standInEnded(failed: Bool) {
        if self.catchUp != nil {
            self.log?("stand-in \(self.standInLanguage ?? "") \(failed ? "failed" : "ended") during the catch-up: its text stays until the pack's has caught up")
            self.promoteCatchUp()
            self.continueFinishing()
            return
        }
        if self.isFinishing && failed && !self.standInWrote && self.isMakingRecognizer {
            self.log?("stand-in \(self.standInLanguage ?? "") failed after the stop with nothing written: the pack is waited for")
            // Armed for the stand-in: it would end the dictation on nothing.
            self.noAnswerTimer?.cancel()
            self.noAnswerTimer = nil
            self.refusedStandIns.insert(self.standInLanguage ?? "")
            self.dropStandIn(publish: true)
            self.continueFinishing()
            return
        }
        if self.isFinishing {
            if failed && self.transcript.text.isEmpty {
                self.fail(.generic)
            } else if failed {
                self.complete()
            } else {
                self.recognizerCompleted()
            }
            return
        }
        let language = self.standInLanguage ?? ""
        self.log?("stand-in \(language) \(failed ? "failed" : "ended") before the stop")
        self.refusedStandIns.insert(language)
        self.dropStandIn(publish: true)
    }

    /// Lets the stand-in go: one writing is cancelled, one being made is ignored when it comes.
    private func dropStandIn(publish: Bool) {
        guard self.isStandInWriting || self.isMakingStandIn else {
            return
        }
        if self.isStandInWriting, let recognizer = self.recognizer {
            recognizer.cancel()
            self.recognizer = nil
            // Armed for it after the stop, it would end the dictation (or let the pack's recognizer that follows go).
            self.noAnswerTimer?.cancel()
            self.noAnswerTimer = nil
            self.log?("stand-in \(recognizer.language) let go")
        }
        self.isStandInWriting = false
        self.isMakingStandIn = false
        self.isStandInMakeOverdue = false
        self.standInWrote = false
        self.standInLanguage = nil
        self.standInGeneration += 1
        if publish {
            self.publishStandingIn()
        }
    }

    private func publishStandingIn() {
        // Past its limit a stand-in still asked for shows the line as a refused one would (M-a).
        let value: StandInState = self.isStandInWriting ? .writing : (self.isMakingStandIn && !self.isStandInMakeOverdue ? .asking : .none)
        guard !self.isDone, value != self.standInState else {
            return
        }
        self.standInState = value
        self.standInChanged?(value)
    }

    // MARK: - End

    private func continueFinishing() {
        // A verdict in flight may still switch, and a stand-in being asked for may write: wait for them.
        guard self.isFinishing, !self.isDone, !self.isIdentifying, !self.isFilePassRunning else {
            return
        }
        if self.isMakingStandIn {
            // Within its limit it is waited for (the limit gives up on it then). Past it, the stop gives up on it at
            // once, and goes on finishing from there (M-a).
            self.giveUpOnOverdueStandIn(because: "the stop waits on it")
            return
        }
        if let catchUp = self.catchUp, catchUp.pending != nil {
            let backlog = self.capture.count - catchUp.consumed
            if backlog <= self.configuration.stopCatchUpAllowance {
                // Stopped during a catch-up, the pack's recognizer nearly there: it finishes (it always answers), and its
                // text replaces the stand-in's then; the stand-in, which hears nothing more, goes, its text shown
                // meanwhile (the result if the pack's recognizer fails).
                self.log?("stopped during the catch-up \(DictationCoordinator.seconds(backlog)) s behind: the pack's recognizer finishes")
                self.promoteCatchUp()
            } else {
                // Far behind: Edit, Enhance or Send would wait for its replay, then take a text never shown. The stop
                // comes first, as before the pack: the stand-in finishes below and its text is final. The pack's
                // recognizer goes for this dictation; nothing it has posted or still posts counts (its callbacks carry
                // the old generation).
                self.log?("stopped during the catch-up \(DictationCoordinator.seconds(backlog)) s behind: the stand-in's text is final")
                self.generation += 1
                self.cancelCatchUp()
            }
        }
        if self.isStandInWriting {
            // Apple's text is final: no wait for the pack, whose download goes on for next time.
            self.finishRecognizer()
            return
        }
        // And for a recognizer being made.
        guard !self.isMakingRecognizer else {
            return
        }
        if self.recognizer != nil {
            self.finishRecognizer()
        } else {
            self.recognizerCompleted()
        }
    }

    private func finishRecognizer() {
        guard let recognizer = self.recognizer, !self.isRecognizerFinished else {
            return
        }
        self.isRecognizerFinished = true
        recognizer.finish()
        self.armNoAnswerTimer()
    }

    /// The stop's last verdict runs when tinylid was never sure of a language in the speech itself: nothing confirmed,
    /// or only `other`'s guess (item 0 of the flag pass, the coordinator's call: a short phrase heard as `other` at 2 s
    /// still gets the verdict on all its speech). A real confirmation, even one an `other` guess replaced since, skips it.
    private var needsFinalVerdict: Bool {
        return self.confirmedLanguage == nil || (self.isConfirmedFromOther && self.lastRealConfirmed == nil)
    }

    private func recognizerCompleted() {
        self.noAnswerTimer?.cancel()
        self.noAnswerTimer = nil
        if self.identifier != nil, self.needsFinalVerdict, !self.didFinalVerdict, self.trim.speechSeconds > 0.0 {
            self.didFinalVerdict = true
            self.runVerdict(.final)
            return
        }
        self.complete()
    }

    /// `found`: the real language the stop's verdict was sure of at the live bar, confirmed (and reported) only if the pass
    /// writes; one that writes nothing leaves the dictation's language as it was. Words kept at a switch past the window
    /// stay: the pass hears what the route heard (from `hearsFrom`).
    private func runFilePass(_ route: SpeechRoute, found: String?) {
        let samples = self.hearsFrom > 0 ? Array(self.capture[min(self.hearsFrom, self.capture.count)...]) : self.capture
        self.log?("the last check names \(DictationCoordinator.describe(route)): one pass over \(DictationCoordinator.seconds(samples.count)) s")
        self.isFilePassRunning = true
        let start = CFAbsoluteTimeGetCurrent()
        let queue = self.queue
        let generation = self.generation
        self.cancelFilePass = self.transcribeFile(route, samples) { [weak self] transcript in
            queue.async {
                guard let self, self.generation == generation, !self.isDone else {
                    return
                }
                self.isFilePassRunning = false
                self.cancelFilePass = nil
                if let transcript, !transcript.text.isEmpty {
                    self.log?("the pass wrote \(transcript.text.count) characters in \(DictationModelStore.milliseconds(since: start)) ms")
                    self.route = route
                    if self.isConfirmedFromOther {
                        // `other`'s guess is gone with its route (the review of fix pass 3 (b)): the language is the
                        // pass's (`language` reads the route's first).
                        self.confirmedLanguage = nil
                        self.isConfirmedFromOther = false
                    }
                    if let found {
                        self.confirm(found, fromOther: false)
                    }
                    self.routeChanged?(route)
                    self.publish(transcript, replacesText: false)
                } else {
                    self.log?("the pass wrote nothing: the live text stays\(found.map { ", \($0) not reported" } ?? "")")
                }
                self.complete()
            }
        }
    }

    private var noAnswerTimer: DispatchWorkItem?

    /// A recognizer that heard nothing may never answer; don't keep the UI waiting on it. The timeout counts from
    /// `finish()` and again from each update after it. One that always answers (tinyasr, `answersFinish`) is waited
    /// for: that is the only way not to lose its words.
    private func armNoAnswerTimer() {
        self.noAnswerTimer?.cancel()
        self.noAnswerTimer = nil
        guard let recognizer = self.recognizer, !recognizer.answersFinish else {
            return
        }
        let generation = self.generation
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation, !self.isDone else {
                return
            }
            self.log?("recognizer \(recognizer.language) didn't answer in \(self.configuration.noAnswerTimeout) s")
            recognizer.cancel()
            self.recognizer = nil
            self.recognizerCompleted()
        }
        self.noAnswerTimer = timer
        self.queue.asyncAfter(deadline: .now() + self.configuration.noAnswerTimeout, execute: timer)
    }

    private func complete() {
        guard !self.isDone else {
            return
        }
        self.isDone = true
        self.noAnswerTimer?.cancel()
        if let recognizer = self.recognizer, !self.isRecognizerFinished {
            recognizer.cancel()
        }
        self.cancelCatchUp()
        let result = DictationTranscript(finalized: self.transcript.text, volatile: "", segments: self.transcript.segments)
        self.log?("finished in \(self.language ?? "-"), \(result.text.count) characters")
        self.finished?(result)
    }

    private func fail(_ failure: DictationFailure) {
        guard !self.isDone else {
            return
        }
        self.isDone = true
        self.generation += 1
        self.recognizer?.cancel()
        self.recognizer = nil
        self.cancelCatchUp()
        self.cancelFilePass?()
        self.noAnswerTimer?.cancel()
        self.log?("failed: \(failure)")
        self.failed?(failure)
    }

    private static func describe(_ route: SpeechRoute) -> String {
        switch route {
        case let .pack(pack, languages):
            return "\(pack.name) [\(languages.joined(separator: ","))]"
        case let .system(language):
            return "system \(language)"
        }
    }

    private static func seconds(_ count: Int) -> String {
        return String(format: "%.2f", Double(count) / Double(DictationAudioStore.sampleRate))
    }
}
