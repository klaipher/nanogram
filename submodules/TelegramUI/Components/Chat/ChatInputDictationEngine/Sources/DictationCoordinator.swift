import Foundation

/// One dictation, as the integration guide's §7.1 runs it:
///
/// - Recognition starts at once, on the starting route (`SpeechRouting.startingRoute`), and the whole capture is kept.
/// - Speech is found by energy (`SpeechTrim`); every time below is seconds of that speech.
/// - With an identifier (Auto-Detect), tinylid hears each piece of the speech once (`LanguageTrack`, SO-87 ... SO-91;
///   the owner, 2026-12-03: "the best-practice way"): a piece closes at a pause (`pauseSeconds` with no kept frame) once
///   it holds `minimumPiece`, and at `maximumPiece`; at `verdictPoints` the open piece is heard as it is so far (the
///   first decisions, at 1 and 2 s, as before; it isn't kept). One identification at a time; points passed meanwhile
///   collapse into the next.
///   - The track's best path (a hidden Markov model over the pieces of the latest `languageWindow` of speech, tinylid's
///     probabilities as evidence, a switch penalty, the starting language favoured) names the latest piece's language
///     and where its run of pieces starts. When that language has a route other than the current one, the recognizer is
///     replaced and the new one hears the capture from there: the finalized words that end before it stay (`keptHead`),
///     its text follows them (`joined`), and from the dictation's start it hears the whole capture. When the route's own
///     language runs back over text another route wrote (a switch later evidence doesn't hold up: the undo; a turn
///     placed late), that text is written again in it. Text older than the window is never rewritten.
///   - A language the track leads with by `LanguageTrack.Configuration.confirmMargin` is confirmed and reported
///     (`languageConfirmed`) for next time, unless only `other` named it: `other` as tinylid's top class stands for
///     `otherFallback` (the remembered language on a remembered start) until a real language is confirmed, and confirms
///     the route for this dictation only.
/// - `finish()`: the recognizer finishes. If no language was ever confirmed in the speech itself (none, or only
///   `other`'s guess), one more verdict on the speech (its latest `languageWindow`): a real language at `finalSureBar`
///   or more (after at least a second of speech) `routeFor`, reported only when its route writes it (the pass wrote,
///   or none was needed); else `routeAmong`; else, with `other` on top at that bar, no
///   `other` confirmation yet and no real language at the floor, the fallback's route. A route that differs is one
///   full-context pass over the capture (`transcribeFile`), whose text is the result. Past the window with nothing
///   confirmed that pass rewrites the whole recording too: only a real language at `SpeechVerdict.switchBar` moves
///   the route then, never `routeAmong` or the fallback (SO-86). With a language confirmed, the open piece (at least
///   `minimumPiece`) is heard as the last piece; a route the track then names is one pass over the capture from its
///   run's start.
/// - A recognizer that always answers (tinyasr) is waited for however long its backlog takes; any other one is given up
///   on after `noAnswerTimeout` without progress, counted from `finish()` and from each update after it.
/// - A stand-in (`makeStandIn`, the user's decisions of 2026-11-18): while the route's pack downloads (its maker said
///   so) and the language is known (no identifier and a route of one language, or one the track confirmed or switched
///   to), Apple's on-device recognizer writes it: it gets the whole capture, then the live audio, and its text is the
///   dictation's.
///   The pack's recognizer takes over when it is ready, hearing the whole capture again as a switch does; when the
///   stand-in has written, unseen (the user's call: the stand-in is transparent): the stand-in writes on and the pack's
///   text is held until it has caught up (`hasCaughtUp`: as many words, or a pause it has heard into) or is final, then
///   replaces the stand-in's in one piece (`transcriptUpdated`'s `replacesText`). A stop before the pack, or during the
///   catch-up with the pack's recognizer more than `stopCatchUpAllowance` behind, ends on the stand-in's text, with no
///   wait for it, unless the stand-in has written nothing by the time the pack lands; a pack that fails leaves the
///   stand-in writing to the end. Before the language is known, or with no stand-in (the maker refuses, or the language
///   is ruled out), the pack is waited for. `standInState` tells the session when to hide the download line.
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
        /// Seconds of speech at which the open piece is heard as it is so far (not kept): the first decisions.
        public var verdictPoints: [Double] = [1.0, 2.0]
        /// A pause this long (no kept frame) closes the open piece once it holds `minimumPiece`.
        public var pauseSeconds: Double = 1.0
        /// The least speech a piece is heard with (a shorter stretch joins the next).
        public var minimumPiece: Double = 1.0
        /// The open piece closes at this much speech even without a pause, so a turn inside a long stretch is placed to
        /// within it (SO-89). 3 s: tinylid told ru from uk on 96% of 3 s FLEURS pieces (2 s: 94%; en from ru on 100%).
        public var maximumPiece: Double = 3.0
        /// Seconds of speech tinylid hears at most (it reads only the first 30 s of what it is given): the latest that
        /// much of the dictation's speech, at the stop with nothing confirmed; and how far back the track may revise
        /// (`LanguageTrack.Configuration.horizon`).
        public var languageWindow: Double = 30.0
        /// The track's penalties, priors and margins (`LanguageTrack`); its horizon is `languageWindow`.
        public var track = LanguageTrack.Configuration()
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
    /// The track confirmed this language (or the stop's verdict was sure of it and its route writes it): the next
    /// dictation starts in it. Never for `other`'s fallback (the guide remembers only "the last language tinylid was sure
    /// of in the user's own speech"); at the stop only once its route has written it.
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
    /// The language the track confirmed for the speech now (`LanguageTrack.Decision.isConfirmed`), `other`'s fallback
    /// included (`isConfirmedFromOther`); nil after a switch to another language until that one is confirmed.
    public private(set) var confirmedLanguage: String?
    /// `confirmedLanguage` came from `other` on top: the route is confirmed, but it wasn't reported.
    private var isConfirmedFromOther = false
    /// The language tinylid was last sure of in the speech itself (never `other`'s fallback): from then on `other`
    /// stands for nothing (SO-87: it names none of the person's languages, so it is no evidence for the keyboard's over
    /// a language heard), and the stop runs no last verdict over all the speech.
    private var lastRealConfirmed: String?
    /// The dictation started in the remembered language (`Configuration.remembered`).
    private var startedFromRemembered = false
    /// Still on the remembered start, tinylid sure of nothing yet: only evidence moves it (the user, 2026-11-25:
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
    /// tinylid is hearing a piece (or the stop's verdict) (tests pace on it).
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
    /// The pieces tinylid has heard and the best path over them (with an identifier).
    private var track: LanguageTrack?
    /// The capture sample the open piece starts at: the speech before it was heard in pieces already, each once.
    private var pieceFrom = 0

    /// The words kept at a switch whose cut isn't the start (`keptHead(of:before:)`), and the capture's sample the
    /// route's recognizers (the pack's and a stand-in's) hear from: their text follows those words (`joined`). Nil: they
    /// hear the whole capture and their text is the dictation's.
    private struct KeptHead: Equatable {
        var transcript: DictationTranscript
        var from: Int
    }
    private var keptHead: KeptHead?

    /// The language the text shown is in over the capture: each part from its sample to the next part's (the kept words'
    /// routes, then the route's own from `hearsFrom`). What a decision rewrites is where it isn't the track's language.
    private struct TextPart: Equatable {
        var from: Int
        var language: String
    }
    private var textParts: [TextPart] = []
    /// The track switched the route to its language (not confirmed yet, perhaps): the language is known enough for a
    /// stand-in.
    private var isRouteFromTrack = false
    /// Languages the track confirmed that no route here writes, reported once.
    private var reportedUnwritable: Set<String> = []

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
    private var workingTextParts: [TextPart] = []
    private var confirmedBeforeSwitch: (language: String?, fromOther: Bool, lastReal: String?, fromTrack: Bool) = (nil, false, nil, false)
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
            self.textParts = [TextPart(from: 0, language: route.firstLanguage)]
            if self.identifier != nil {
                var track = self.configuration.track
                track.horizon = self.configuration.languageWindow
                self.track = LanguageTrack(start: route.firstLanguage, configuration: track)
            }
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

    // MARK: - Pieces and the track

    private enum VerdictKind {
        /// At a verdict point: the open piece as heard so far, not kept.
        case point
        /// The open piece, closed at a pause.
        case pause
        /// The open piece, closed at `maximumPiece` without a pause.
        case piece
        /// At the stop, with a language confirmed: the open piece as the last one.
        case last
    }

    /// The open piece: the kept speech (`kept`, the trim's ranges) from `pieceFrom` on, as ranges of the capture.
    private func openPieceRanges(_ kept: [Range<Int>]) -> [Range<Int>] {
        return kept.compactMap { range in
            let lower = max(range.lowerBound, self.pieceFrom)
            return lower < range.upperBound ? lower ..< range.upperBound : nil
        }
    }

    private static func sampleCount(_ ranges: [Range<Int>]) -> Int {
        return ranges.reduce(0) { $0 + $1.count }
    }

    private func scheduleVerdict() {
        guard self.identifier != nil, !self.isDone, !self.isFinishing, !self.isIdentifying else {
            return
        }
        // One scan of the trim a buffer (`SpeechTrim.kept`).
        let kept = self.trim.kept()
        let open = self.openPieceRanges(kept.ranges)
        let openSeconds = Double(DictationCoordinator.sampleCount(open)) / Double(DictationAudioStore.sampleRate)
        guard openSeconds > 0.0 else {
            return
        }
        let speech = kept.speechSeconds
        let points = self.configuration.verdictPoints
        if self.nextPoint < points.count, speech >= points[self.nextPoint] {
            while self.nextPoint < points.count, speech >= points[self.nextPoint] {
                self.nextPoint += 1
            }
            if openSeconds >= self.configuration.minimumPiece {
                self.runPiece(.point, ranges: open)
                return
            }
        }
        guard openSeconds >= self.configuration.minimumPiece else {
            return
        }
        if let silence = kept.silenceAfterSpeechSeconds, silence >= self.configuration.pauseSeconds {
            self.log?("pause after \(String(format: "%.1f", speech)) s of speech")
            self.runPiece(.pause, ranges: open)
        } else if openSeconds >= self.configuration.maximumPiece {
            self.runPiece(.piece, ranges: open)
        }
    }

    /// tinylid hears `ranges` (the open piece) alone. A piece that closes (not `.point`) moves `pieceFrom` past it, so
    /// no speech is heard in two pieces.
    private func runPiece(_ kind: VerdictKind, ranges: [Range<Int>]) {
        guard let identifier = self.identifier, let first = ranges.first, let last = ranges.last else {
            self.pieceSettled(kind)
            return
        }
        var samples: [Float] = []
        for range in ranges where range.upperBound <= self.capture.count {
            samples += self.capture[range]
        }
        guard !samples.isEmpty else {
            self.pieceSettled(kind)
            return
        }
        if kind != .point {
            self.pieceFrom = last.upperBound
        }
        let seconds = Double(samples.count) / Double(DictationAudioStore.sampleRate)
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
                self.handlePiece(kind, scores: scores, start: first.lowerBound, end: last.upperBound, seconds: seconds, milliseconds: DictationModelStore.milliseconds(since: start))
            }
        }
    }

    private static func describeScores(_ scores: [String: Double]) -> String {
        return scores.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }).prefix(3).map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: ", ")
    }

    /// A piece heard: the track takes it (a point's only for this decision) and its best path is followed.
    private func handlePiece(_ kind: VerdictKind, scores rawScores: [String: Double]?, start: Int, end: Int, seconds: Double, milliseconds: Int) {
        let scores = rawScores ?? [:]
        // `other` on top, sure at the piece's bar (`SpeechVerdict.bar`), stands for the fallback (the user's words: "when
        // the language detected is 'other'"; the bars they ruled with) until a real language is confirmed; after, it
        // names none of the person's languages, so it counts for none (SO-87). Unsure, it counts for none either: a
        // Portuguese phrase heard as `other` 0.68 isn't Russian evidence (the review of b71bb46562).
        var piece = LanguageTrack.Piece(start: start, end: end, seconds: seconds, scores: scores)
        if piece.topClass == "other", self.lastRealConfirmed == nil, let fallback = self.otherFallback, !fallback.isEmpty, let bar = SpeechVerdict.bar(speechSeconds: seconds), (scores["other"] ?? 0.0) >= bar {
            piece.otherStandsFor = fallback
        }
        let otherNote = piece.otherStandsFor.map { " → \($0)" } ?? ""
        self.log?("check \(String(format: "%.1f", seconds)) s of speech (\(kind)): \(rawScores == nil ? "no model" : DictationCoordinator.describeScores(scores))\(otherNote), \(milliseconds) ms")
        guard var track = self.track, !scores.isEmpty else {
            self.pieceSettled(kind)
            return
        }
        if kind != .point {
            let parts = self.textParts
            track.add(piece, textLanguage: { sample in
                parts.last(where: { $0.from <= sample })?.language
            })
            self.track = track
        }
        let provisional: LanguageTrack.Piece? = kind == .point ? piece : nil
        let current = self.route
        let routing = self.routing
        let including = self.configuration.candidates + self.textParts.map(\.language) + (current.map { [$0.firstLanguage] } ?? [])
        let languages = track.languages(including: including, provisional: provisional, isRoutable: { language in
            routing.route(for: language, current: current, isSure: true) != nil
        })
        guard let decision = track.decide(languages: languages, preferring: current?.firstLanguage, preferredWasChosen: self.isRouteFromTrack, provisional: provisional) else {
            self.pieceSettled(kind)
            return
        }
        self.log?("track: \(decision.language) from \(DictationCoordinator.seconds(decision.from)) s, lead \(String(format: "%.1f", decision.lead))\(decision.isConfirmed ? ", sure" : "")\(decision.isNamed ? "" : ", other's")\(decision.isDecisive ? "" : ", under the margin")")
        self.follow(decision, latest: piece, kind: kind)
    }

    /// A piece is done: the stop goes on (after the last piece it ends), else the next piece may be heard.
    private func pieceSettled(_ kind: VerdictKind) {
        if kind == .last {
            self.complete()
        } else if self.isFinishing {
            self.continueFinishing()
        } else {
            self.scheduleVerdict()
        }
    }

    /// The text from the decision's run start on is made its language: where the text shown isn't in it yet
    /// (`rewriteStart`), the route that writes it hears the capture from there (a switch; or the same route again when
    /// its language runs back over another route's text: a switch undone, a turn placed late), the finalized words
    /// before it staying. At the stop that is one pass over the capture from there. A confirmed decision then confirms
    /// its language.
    private func follow(_ decision: LanguageTrack.Decision, latest: LanguageTrack.Piece, kind: VerdictKind) {
        let language = decision.language
        let atStop = kind == .last
        var pass: (route: SpeechRoute, head: KeptHead?)?
        if decision.isDecisive, let current = self.route, let next = self.routing.route(for: language, current: current, isSure: true), !self.failedRoutes.contains(next), var cut = self.rewriteStart(for: language, from: decision.from) {
            if cut == decision.from, cut > 0 {
                // The run's start places the turn to a piece: a sentence end shown within a piece before it takes the
                // turn (`sentenceCut`), never before the pieces still on the path, nor back across text another
                // language wrote: the sentence end is a word of the text part the cut falls in, which its route wrote
                // from the part's start on (the words kept before it end by then: one sample after it, as `keptHead`
                // rounds). The review of 41b701edf: en, one short es piece the track kept, then ru; the ru turn went
                // back to the en "you." and the es text was written again in Russian.
                let pathFloor = self.track.flatMap { $0.before != nil ? $0.pieces.first?.start : nil } ?? 0
                let partStart = self.textParts.last(where: { $0.from <= cut })?.from ?? 0
                let floor = max(pathFloor, partStart > 0 ? partStart + 1 : 0)
                let atSentence = DictationCoordinator.sentenceCut(in: self.transcript, before: cut, notBefore: floor, within: self.configuration.maximumPiece)
                if atSentence < cut {
                    self.log?("the turn at the sentence end before \(DictationCoordinator.seconds(atSentence)) s, the run from \(DictationCoordinator.seconds(cut)) s")
                    cut = atSentence
                }
            }
            let differs = next.differs(from: current)
            let head = self.head(before: cut)
            // The same route again only when it would hear from earlier than it does.
            if differs || (head?.from ?? 0) < self.hearsFrom {
                if atStop {
                    pass = (next, head)
                } else {
                    let note = differs ? "" : ", \(language) from \(DictationCoordinator.seconds(cut)) s again"
                    self.switchRoute(to: next, head: head, note: note)
                    self.isRouteFromTrack = true
                    if self.confirmedLanguage != language {
                        // A confirmation is of the speech its route wrote: this run's language is confirmed on its own.
                        self.confirmedLanguage = nil
                        self.isConfirmedFromOther = false
                    }
                }
            }
        }
        if let pass {
            // As the stop's verdict: confirmed (and reported) once the pass writes it.
            self.runFilePass(pass.route, found: decision.isConfirmed && decision.isNamed ? language : nil, head: pass.head)
            return
        }
        let isWritable = self.routing.route(for: language, current: self.route, isSure: true).map { !self.failedRoutes.contains($0) } ?? false
        if decision.isConfirmed, !isWritable {
            // tinylid is sure of a language no route here can write (its pack couldn't be had): reported, as it is the
            // speech's, but the dictation's language stays the route's.
            if decision.isNamed, !self.reportedUnwritable.contains(language) {
                self.reportedUnwritable.insert(language)
                self.lastRealConfirmed = language
                self.log?("confirmed \(language), which no route here writes")
                self.languageConfirmed?(language)
            }
        } else if decision.isConfirmed {
            self.confirm(language, fromOther: !decision.isNamed)
        } else if let stood = latest.otherStandsFor, stood == language, self.route?.firstLanguage == language {
            // A sure `other` confirms its fallback for this dictation, unreported, as it always has (the user,
            // 2026-11-18): the route is the fallback's now, which the stop's unsure verdict keeps.
            self.confirm(language, fromOther: true)
        }
        // The language is known now: the route's pack may be downloading (a switch's says so once it is asked for).
        self.considerStandIn()
        self.pieceSettled(kind)
    }

    /// The first capture sample at or after `from` where the text shown isn't in `language`; nil when it is all the way.
    private func rewriteStart(for language: String, from: Int) -> Int? {
        for (index, part) in self.textParts.enumerated() {
            let end = index + 1 < self.textParts.count ? self.textParts[index + 1].from : Int.max
            if end <= from {
                continue
            }
            if part.language != language {
                return max(part.from, from)
            }
        }
        return nil
    }

    /// The words a rewrite from `cut` keeps: every word shown that ends by it, finalized or not
    /// (`keptHead(of:before:includingVolatile:)`): the rewrite replaces the recognizer that wrote them, so they can't
    /// change any more, and tinyasr commits a sentence only at a pause it hears as the end or 1.5 s after it, so at a turn
    /// the sentence before it is often still unsure (the review of 5b2a585cd: on the real models the en→ru clip's second
    /// English sentence was never committed, and the whole capture was replayed in Russian). At the stop the recognizer
    /// has finished and every word is final. With none timed (Apple's text without times), the words kept at an earlier
    /// switch stay kept, as before (the route then hears from where they end, even after the cut: text is never
    /// rewritten for want of times); nil from the dictation's start, or with no words kept at all (the whole capture is
    /// heard again). Kept as shown, a last word can keep tinyasr's "...": in a pause its end-of-turn head says the
    /// speaker goes on after, tinyasr shows the last word's plain full stop (or no mark) as "..." until speech comes
    /// back, shown only, never committed (third-party/tinyasr `session.rs`). Rare here: only when the old recognizer
    /// wrote nothing for the new language's speech, so the word before the turn is still the last one shown; kept as
    /// the user ruled for "..." (2026-11-21: "Keep tinyasr's '...'"; the review of 41b701edf left restoring the full
    /// stop to the owner).
    private func head(before cut: Int) -> KeptHead? {
        guard cut > 0 else {
            return nil
        }
        if let kept = DictationCoordinator.keptHead(of: self.transcript, before: cut, includingVolatile: true) {
            return KeptHead(transcript: kept.transcript, from: kept.from)
        }
        return self.keptHead
    }

    /// What the stop's verdict hears: the latest `languageWindow` of the speech, as ranges of the capture.
    private func verdictRanges() -> [Range<Int>] {
        return self.trim.latestKeptRanges(limitSamples: Int(self.configuration.languageWindow * Double(DictationAudioStore.sampleRate)))
    }

    /// The stop's verdict, with no language confirmed in the speech itself: tinylid hears the latest `languageWindow`.
    private func runFinalVerdict() {
        guard let identifier = self.identifier else {
            self.complete()
            return
        }
        let rate = Double(DictationAudioStore.sampleRate)
        let ranges = self.verdictRanges()
        var samples: [Float] = []
        for range in ranges where range.upperBound <= self.capture.count {
            samples += self.capture[range]
        }
        guard !samples.isEmpty else {
            self.complete()
            return
        }
        let window = Double(samples.count) / rate
        // Past the window: the speech before this sample was not heard (the pieces judged it).
        let firstSpeech = self.trim.keptRanges().first?.lowerBound ?? 0
        let lateStart = ranges.first.flatMap { $0.lowerBound > firstSpeech ? $0.lowerBound : nil }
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
                self.handleFinalVerdict(scores: scores, window: window, lateStart: lateStart, milliseconds: DictationModelStore.milliseconds(since: start))
            }
        }
    }

    /// `lateStart`: the capture's sample the verdict's window started at when it heard only the latest
    /// `languageWindow` of the speech (past the window), else nil.
    private func handleFinalVerdict(scores rawScores: [String: Double]?, window: Double, lateStart: Int?, milliseconds: Int) {
        let scores = rawScores ?? [:]
        // `other` on top stands for the fallback (the user's words: "when the language detected is 'other'").
        let barConfirmation = self.isConfirmedFromOther ? self.lastRealConfirmed : self.confirmedLanguage
        let verdict = SpeechVerdict.judge(scores, speechSeconds: window, confirmed: barConfirmation, otherFallback: self.otherFallback)
        let otherNote = verdict.flatMap { $0.isOther ? " → \($0.language)" : nil } ?? ""
        self.log?("check \(String(format: "%.1f", window)) s of speech (final): \(rawScores == nil ? "no model" : DictationCoordinator.describeScores(scores))\(otherNote)\(verdict?.isSure == true ? ", sure" : ""), \(milliseconds) ms")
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
        } else if let among = self.routing.routeAmong(scores, current: self.route, keepingCurrent: self.confirmedLanguage != nil || self.isRouteFromTrack) {
            // The current language is kept within the margin only when confirmed (here only `other`'s can be) or
            // switched to on the track's evidence: an unconfirmed starting language is no better than the verdict (the
            // review of the one-language change).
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
            self.runFilePass(next, found: found, head: self.keptHead)
        } else {
            if let found {
                // The route writes it already.
                self.confirm(found, fromOther: false)
            }
            self.complete()
        }
        return
    }

    /// The route is replaced: the new one hears the capture from `head`'s cut (all of it without one) and its text
    /// follows `head`'s words. The same route again restarts its recognizer from the cut.
    private func switchRoute(to next: SpeechRoute, head: KeptHead?, note: String) {
        guard let current = self.route else {
            return
        }
        self.confirmedBeforeSwitch = (self.confirmedLanguage, self.isConfirmedFromOther, self.lastRealConfirmed, self.isRouteFromTrack)
        self.keptHead = head
        self.setTextParts(from: self.hearsFrom, language: next.firstLanguage)
        let kept = head.map { ", the text before \(DictationCoordinator.seconds($0.from)) s kept (\(DictationCoordinator.wordCount($0.transcript.text)) words)" } ?? ""
        self.log?("switch \(DictationCoordinator.describe(current)) → \(DictationCoordinator.describe(next)) at \(String(format: "%.1f", self.trim.speechSeconds)) s\(note)\(kept)")
        self.route = next
        self.routeChanged?(next)
        self.startRecognizer(next)
    }

    /// From capture sample `from` on, the text shown is (to be) written in `language`.
    private func setTextParts(from: Int, language: String) {
        self.textParts = self.textParts.filter { $0.from < from }
        if self.textParts.last?.language != language {
            self.textParts.append(TextPart(from: from, language: language))
        }
    }

    /// The track's confirmed language is the dictation's. `fromOther`: only `other` on top named it, standing for the
    /// fallback: it confirms the route for this dictation (a stand-in may write it), but it isn't reported, and when it
    /// is the only confirmation the stop still runs its last verdict. A real confirmation of the same language later
    /// reports it; `other` standing for a language already confirmed for real leaves that confirmation as it was.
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
            self.isRouteFromTrack = before.fromTrack
            if self.confirmedLanguage != before.language || self.isConfirmedFromOther != before.fromOther {
                self.confirmedLanguage = before.language
                self.isConfirmedFromOther = before.fromOther
                // One `other` made is restored unreported, as it was made.
                if let language = before.language, !before.fromOther {
                    self.languageConfirmed?(language)
                }
            }
            // With the words that route kept (none when it heard the whole capture), and their languages. The track goes
            // on naming the failed route's language, which isn't switched to again.
            self.keptHead = self.workingKeptHead
            self.textParts = self.workingTextParts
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
            self.workingTextParts = self.textParts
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
        self.workingTextParts = self.textParts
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

    /// Where a rewrite from the track's run start (`cut`) takes the turn among the words shown (`transcript`, times in
    /// the capture's): the track places a turn to a piece, so the old recognizer's words for the new language's first
    /// second or two can end before the run starts, and a dictation's language is likelier to turn at a sentence end
    /// than inside a sentence. When a word shown that ends a sentence (. ? ! … 。 ？ ！, closing quotes and brackets after it allowed)
    /// ends within `seconds` before `cut` and not before `floor`, the turn is just after the last such word: halfway to
    /// the next word, never after `cut`. Else `cut`. `follow` passes as `floor` the first piece still on the path and
    /// one sample after the start of the text part the cut falls in: the turn never reaches back across text another
    /// language wrote. (The review of 5b2a585cd: on the real models a switch kept "... fine with you. Sududy of
    /// masque", the English recognizer's rendering of the Russian's first second; the replay tuned the window to a
    /// piece, 3 s: held out 1.8% → 1.6% of the speech in the wrong language. That is the best case: every turn in the
    /// replay's data is at a sentence end (a FLEURS clip's end). A language turned to mid-sentence costs the old
    /// language's words after the last sentence end, up to a piece of them, written again in the new language: in
    /// `testASwitchTakesTheTurnAtTheLastSentenceEndBeforeItsRun` "sududy" lies in the English audio and is written
    /// again in Russian.) A word tinyasr shows ending "..." counts as a sentence end; see `head(before:)`.
    public static func sentenceCut(in transcript: DictationTranscript, before cut: Int, notBefore floor: Int, within seconds: Double) -> Int {
        let rate = Double(DictationAudioStore.sampleRate)
        let limit = Double(cut) / rate
        let earliest = max(Double(floor) / rate, limit - seconds)
        let text = transcript.text as NSString
        let segments = transcript.segments
        var turn: Int?
        for (index, segment) in segments.enumerated() {
            guard segment.end <= limit, NSMaxRange(segment.range) <= text.length else {
                break
            }
            guard segment.end >= earliest else {
                continue
            }
            let next = index + 1 < segments.count ? segments[index + 1] : nil
            // The word with what follows it up to the next whitespace or word.
            let wordsEnd = min(text.length, next?.range.location ?? text.length)
            var end = NSMaxRange(segment.range)
            while end < wordsEnd, let scalar = UnicodeScalar(text.character(at: end)), !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                end += 1
            }
            let word = text.substring(with: NSRange(location: segment.range.location, length: end - segment.range.location))
            guard DictationCoordinator.endsSentence(word) else {
                continue
            }
            var at = segment.end
            if let next, next.start > segment.end {
                at = (segment.end + next.start) * 0.5
            }
            turn = min(cut, Int((min(at, limit) * rate).rounded(.up)))
        }
        return turn ?? cut
    }

    private static let sentenceMarks: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]
    private static let closingMarks: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]", "」", "』"]

    private static func endsSentence(_ word: String) -> Bool {
        var trimmed = Substring(word)
        while let last = trimmed.last, DictationCoordinator.closingMarks.contains(last) {
            trimmed = trimmed.dropLast()
        }
        return trimmed.last.map { DictationCoordinator.sentenceMarks.contains($0) } ?? false
    }

    /// What a rewrite from `windowStart` (the cut, a capture sample) keeps of the text shown (`transcript`, times in the
    /// capture's): its finalized words that end by it (with `includingVolatile`, its unsure ones too: the recognizer
    /// that wrote them is replaced at the cut, so they can't change any more), each with what follows it up
    /// to the next word (punctuation), and the sample the route that follows hears from: halfway from the last of them
    /// to the next word (the silence between), the end of the last when there is no next one, never after
    /// `windowStart`. Nil when no timed word ends by then (none written yet, or Apple's text without times).
    public static func keptHead(of transcript: DictationTranscript, before windowStart: Int, includingVolatile: Bool = false) -> (transcript: DictationTranscript, from: Int)? {
        let rate = Double(DictationAudioStore.sampleRate)
        let limit = Double(windowStart) / rate
        let text = transcript.text as NSString
        let keptLength = includingVolatile ? text.length : min((transcript.finalized as NSString).length, text.length)
        var count = 0
        for segment in transcript.segments {
            guard NSMaxRange(segment.range) <= keptLength, segment.end <= limit else {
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
        let wordsEnd = min(keptLength, next?.range.location ?? keptLength)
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

    /// The words kept at a switch (`head`), then what the route that follows wrote (`tail`, over the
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
    /// fixed or picked language) and a route of that one language, or the language the track confirmed or switched the
    /// route to. A stand-in in another language (one confirmed on the same route since) starts over in this one.
    private func considerStandIn() {
        guard let makeStandIn = self.makeStandIn, !self.isDone, self.isMakingRecognizer, self.isWaitingForDownload, !self.isFilePassRunning else {
            return
        }
        guard self.identifier == nil || self.confirmedLanguage != nil || self.isRouteFromTrack, let language = self.language, !language.isEmpty else {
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

    /// The stop's last verdict over all the speech runs when tinylid was never sure of a language in the speech itself:
    /// nothing confirmed, or only `other`'s guess (item 0 of the flag pass, the coordinator's call: a short phrase heard
    /// as `other` at 2 s still gets the verdict on all its speech). A real confirmation, even one an `other` guess or a
    /// switch replaced since, skips it: the open piece is heard as the last piece instead (at least `minimumPiece`).
    private var needsFinalVerdict: Bool {
        return self.lastRealConfirmed == nil
    }

    private func recognizerCompleted() {
        self.noAnswerTimer?.cancel()
        self.noAnswerTimer = nil
        if self.identifier != nil, !self.didFinalVerdict, self.trim.speechSeconds > 0.0 {
            self.didFinalVerdict = true
            if self.needsFinalVerdict {
                self.runFinalVerdict()
                return
            }
            let open = self.openPieceRanges(self.trim.keptRanges())
            if Double(DictationCoordinator.sampleCount(open)) / Double(DictationAudioStore.sampleRate) >= self.configuration.minimumPiece {
                self.runPiece(.last, ranges: open)
                return
            }
        }
        self.complete()
    }

    /// `found`: the real language the stop was sure of, confirmed (and reported) only if the pass writes; one that writes
    /// nothing leaves the dictation's text and language as they were. `head`: the words the pass's text follows, its
    /// cut where the pass hears the capture from (the route's `keptHead` for the stop's verdict; the last piece's run
    /// start for the track's).
    private func runFilePass(_ route: SpeechRoute, found: String?, head: KeptHead?) {
        let from = min(head?.from ?? 0, self.capture.count)
        let samples = from > 0 ? Array(self.capture[from...]) : self.capture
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
                    self.keptHead = head
                    self.setTextParts(from: self.hearsFrom, language: route.firstLanguage)
                    if self.confirmedLanguage != route.firstLanguage {
                        // A confirmation (`other`'s guess, or one the last piece left) is gone with its route (the
                        // review of fix pass 3 (b)): the language is the pass's (`language` reads the route's first).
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
