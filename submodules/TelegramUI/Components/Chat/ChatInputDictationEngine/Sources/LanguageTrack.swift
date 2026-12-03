import Foundation

/// The dictation's language, piece by piece: one decision rule for the start, a switch, where a switch turns, a false
/// switch undone and how far back text may be rewritten (SO-87 ... SO-91; the owner, 2026-12-03: "do it the
/// best-practice way, so it works as well as possible"). Replaces the verdict bars, the switch bar, the late switch's
/// walk and the undo of 2026-12-02/03.
///
/// tinylid hears each piece of speech once (`DictationCoordinator` cuts them at pauses and at 3 s). Every language the
/// dictation could switch to is a state of a hidden Markov model; a piece is evidence for each state (`evidence`:
/// tinylid's probability, as a log, with `other` and unlisted classes spread evenly over the states, since they name
/// none of them), and a change of language between two pieces costs `switchPenalty` nats. The Viterbi path over the
/// pieces still open to revision gives the language of every piece: the route follows the latest piece's (once it leads
/// the route's own by `decisionMargin` when the track chose that route: hysteresis; the starting route has
/// `startBonus`), and its text is written from where that language's run of pieces starts (`Decision.from`). Like a
/// CUSUM test, a switch needs the new language's evidence summed over its pieces to beat the old one's by the penalty
/// (one piece rarely does: no single late verdict switches), and the run's start is where that evidence began (the
/// turn, to a piece). A switch
/// that later evidence doesn't hold up drops out of the path: the language before it runs over it again and its text
/// is written again (the undo). A second language between two runs of the first stays on the path once its pieces'
/// evidence covers the two changes it costs, however long ago (a real turn and back is kept).
///
/// Bounded: pieces older than `horizon` seconds of speech leave the path, keeping the language their text was written
/// in, so nothing older is ever rewritten and a pass costs at most ~30 pieces times the states. Priors: the starting
/// language (the keyboard's, or the one tinylid was last sure of) leads by `startBonus`. Close languages (tinylid's own
/// groups, ru/uk) are confused on short speech: a piece of `seconds` counts `closeConfusion / seconds` of its
/// probability for its close language too (the confusion measured on FLEURS dev: 2 s of Russian heard as Ukrainian
/// 15% of the time, 1 s 35%). Tuned on FLEURS dev (en, ru, uk) and the engine's clips by a replay of the rule without
/// tinyasr; see the engine's CLAUDE.md, "The language track: the offline replay". Values only.
public struct LanguageTrack {
    public struct Configuration: Equatable {
        /// Nats a change of language costs a path (the HMM's switch penalty).
        public var switchPenalty: Double = 2.5
        /// Nats the starting language leads by before any evidence (its prior).
        public var startBonus: Double = 2.0
        /// Nats the latest language must lead the route's own by before a route the track chose changes (hysteresis on
        /// the decision: two languages about as likely don't take turns, each switch replaying the capture). The
        /// starting route has `startBonus` for that.
        public var decisionMargin: Double = 0.5
        /// The least probability a piece gives a language: one piece can't count for more than log(1 / 0.02), 3.9 nats.
        public var probabilityFloor: Double = 0.02
        /// How much of a piece's probability its close languages share, times its seconds (0.2: a 1 s piece 20%, at most
        /// half).
        public var closeConfusion: Double = 0.2
        /// Seconds of speech whose pieces may still be revised: the latest 30 s, tinylid's window.
        public var horizon: Double = 30.0
        /// Nats the latest language must lead every other by to be confirmed (reported, remembered).
        public var confirmMargin: Double = 4.0
        /// Close languages: tinylid's own groups among the languages a pack writes (`TinyLIDModel.closeLanguage`, the
        /// model file `dc720ee`): Russian and Ukrainian, Indonesian and Malay.
        public var closeLanguages: [Set<String>] = [["ru", "uk"], ["id", "ms"]]

        public init() {
        }
    }

    /// Speech tinylid heard alone.
    public struct Piece: Equatable {
        /// Its first sample and the sample after its last, in the capture.
        public var start: Int
        public var end: Int
        public var seconds: Double
        /// tinylid's probabilities (restricted to the person's languages in the app).
        public var scores: [String: Double]
        /// When `other` was tinylid's top class: the language it stood for (the dictation's fallback, before any real
        /// confirmation), whose evidence is `other`'s probability then, never `other`'s added to its own.
        public var otherStandsFor: String?

        public init(start: Int, end: Int, seconds: Double, scores: [String: Double], otherStandsFor: String? = nil) {
            self.start = start
            self.end = end
            self.seconds = seconds
            self.scores = scores
            self.otherStandsFor = otherStandsFor
        }

        /// tinylid's top class, ties by label.
        public var topClass: String? {
            return self.scores.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) })?.key
        }
    }

    public struct Decision: Equatable {
        /// The latest piece's language on the best path.
        public var language: String
        /// The capture sample its run of pieces starts at: 0 when it runs from the dictation's start.
        public var from: Int
        /// Nats the best path ending in it leads the best path ending in any other language by.
        public var lead: Double
        /// `lead` reaches `confirmMargin`.
        public var isConfirmed: Bool
        /// Nats the best path ending in `language` leads the best path ending in the language preferred (the route's) by:
        /// 0 when they are the same or none was preferred.
        public var leadOverPreferred: Double
        /// The route may change to `language`: it is the one preferred, or it leads that one by `decisionMargin` (when
        /// the preferred one was chosen on evidence).
        public var isDecisive: Bool
        /// Some piece of its run has the language as tinylid's top class: tinylid named it, not only `other` standing for
        /// it or the share of classes that name none of the languages (the sure verdicts before the track needed it on
        /// top; the review of 5b2a585cd). An unnamed confirmation confirms the route only: it isn't reported or
        /// remembered.
        public var isNamed: Bool

        public init(language: String, from: Int, lead: Double, isConfirmed: Bool, isNamed: Bool, leadOverPreferred: Double = 0.0, isDecisive: Bool = true) {
            self.language = language
            self.from = from
            self.lead = lead
            self.isConfirmed = isConfirmed
            self.isNamed = isNamed
            self.leadOverPreferred = leadOverPreferred
            self.isDecisive = isDecisive
        }
    }

    public let configuration: Configuration
    /// The starting route's language.
    public let start: String
    /// The pieces still open to revision, oldest first.
    public private(set) var pieces: [Piece] = []
    /// The language of the text before `pieces` once some have left the horizon; nil while the dictation's start is
    /// still on the path (the prior decides there).
    public private(set) var before: String?

    public init(start: String, configuration: Configuration = Configuration()) {
        self.start = start
        self.configuration = configuration
    }

    /// Adds a piece heard alone. Pieces that leave the horizon (the latest `horizon` seconds of speech stay) take the
    /// language their text was written in (`textLanguage`, by capture sample) with them.
    public mutating func add(_ piece: Piece, textLanguage: (Int) -> String?) {
        self.pieces.append(piece)
        var seconds = self.pieces.reduce(0.0) { $0 + $1.seconds }
        var leaving: Piece?
        while self.pieces.count > 1, seconds > self.configuration.horizon + 1e-9 {
            let first = self.pieces.removeFirst()
            seconds -= first.seconds
            leaving = first
        }
        if let leaving {
            self.before = textLanguage(max(leaving.start, leaving.end - 1)) ?? self.before
        }
    }

    /// The languages a pass weighs: `including` (the route's, the candidates', the text's), the ones tinylid gives at
    /// least `floor` in a piece (with `provisional`), and what `other` stood for, those `isRoutable` allows; by label.
    public func languages(including: [String], provisional: Piece? = nil, floor: Double = SpeechRouting.amongFloor, isRoutable: (String) -> Bool) -> [String] {
        var languages = Set(including)
        if let before = self.before {
            languages.insert(before)
        }
        languages.insert(self.start)
        for piece in self.pieces + (provisional.map { [$0] } ?? []) {
            for (label, probability) in piece.scores where probability >= floor && !SpeechVerdict.catchAll.contains(label) {
                languages.insert(label)
            }
            if let stood = piece.otherStandsFor {
                languages.insert(stood)
            }
        }
        return languages.filter { !SpeechVerdict.catchAll.contains($0) && !$0.isEmpty && isRoutable($0) }.sorted()
    }

    /// A piece's evidence for `language` among `languages` (nats, at most 0): log of its probability, with `other`'s
    /// and the unlisted classes' share spread evenly over `languages`, a close language's share mixed in for short
    /// pieces, and `probabilityFloor` the least.
    public func evidence(_ piece: Piece, for language: String, among languages: [String]) -> Double {
        guard !languages.isEmpty else {
            return 0.0
        }
        var raw: [String: Double] = [:]
        for label in languages {
            raw[label] = max(0.0, piece.scores[label] ?? 0.0)
        }
        if let stood = piece.otherStandsFor, let other = piece.scores["other"], let own = raw[stood] {
            raw[stood] = max(own, other)
        }
        // Summed in `languages`' order, so the result doesn't depend on the dictionary's.
        let rest = max(0.0, 1.0 - languages.reduce(0.0) { $0 + (raw[$1] ?? 0.0) })
        var probability = raw[language] ?? 0.0
        let close = self.closeLanguages(of: language).filter { raw[$0] != nil }
        if !close.isEmpty {
            let confusion = min(0.5, self.configuration.closeConfusion / max(piece.seconds, 0.001))
            let shared = close.reduce(0.0) { $0 + (raw[$1] ?? 0.0) } / Double(close.count)
            probability = (1.0 - confusion) * probability + confusion * shared
        }
        probability += rest / Double(languages.count)
        return log(max(probability, self.configuration.probabilityFloor))
    }

    private func closeLanguages(of language: String) -> [String] {
        var result: [String] = []
        for group in self.configuration.closeLanguages where group.contains(language) {
            for other in group.sorted() where other != language && !result.contains(other) {
                result.append(other)
            }
        }
        return result
    }

    /// The best path's latest language over `languages` (`self.languages(...)`), with `provisional` (the open piece
    /// heard so far) as a last piece that isn't kept. Ties go to `preferring` (the route's language), then by label;
    /// when `preferring` was chosen on evidence (`preferredWasChosen`: the track switched to it), another language is
    /// decisive only `decisionMargin` ahead of it. Nil with no piece or no language.
    public func decide(languages: [String], preferring: String? = nil, preferredWasChosen: Bool = false, provisional: Piece? = nil) -> Decision? {
        let pieces = self.pieces + (provisional.map { [$0] } ?? [])
        guard !pieces.isEmpty, !languages.isEmpty else {
            return nil
        }
        let count = languages.count
        let penalty = self.configuration.switchPenalty
        // Ties: the preferred language, then the earlier label (`languages` is sorted).
        func better(_ a: Int, than b: Int, in score: [Double]) -> Bool {
            if score[a] != score[b] {
                return score[a] > score[b]
            }
            if let preferring, languages[a] == preferring || languages[b] == preferring {
                return languages[a] == preferring
            }
            return a < b
        }
        func best(_ score: [Double]) -> Int {
            var index = 0
            for candidate in 1 ..< count where better(candidate, than: index, in: score) {
                index = candidate
            }
            return index
        }
        var score = [Double](repeating: 0.0, count: count)
        for index in 0 ..< count {
            if let before = self.before {
                score[index] = languages[index] == before ? 0.0 : -penalty
            } else {
                score[index] = languages[index] == self.start ? self.configuration.startBonus : 0.0
            }
        }
        // back[i][l]: the language of piece i - 1 on the best path that has `l` at piece i.
        var back: [[Int]] = []
        for (position, piece) in pieces.enumerated() {
            if position > 0 {
                let previous = best(score)
                var next = score
                var links = Array(0 ..< count)
                // On a tie the change is taken as late as it can be: a run starts where evidence for it starts, and no
                // text is rewritten on speech tinylid couldn't tell.
                for index in 0 ..< count where index != previous {
                    let switched = score[previous] - penalty
                    if switched >= score[index] {
                        next[index] = switched
                        links[index] = previous
                    }
                }
                score = next
                back.append(links)
            }
            for index in 0 ..< count {
                score[index] += self.evidence(piece, for: languages[index], among: languages)
            }
        }
        let last = best(score)
        var runStart = pieces.count - 1
        var state = last
        while runStart > 0 {
            let previous = back[runStart - 1][state]
            if previous != last {
                break
            }
            state = previous
            runStart -= 1
        }
        // With one language there is nothing to lead: never confirmed.
        var lead = count > 1 ? Double.greatestFiniteMagnitude : 0.0
        for index in 0 ..< count where index != last {
            lead = min(lead, score[last] - score[index])
        }
        let language = languages[last]
        let from = (runStart == 0 && self.before == nil) ? 0 : pieces[runStart].start
        let isNamed = pieces[runStart...].contains(where: { $0.topClass == language })
        var leadOverPreferred = 0.0
        if let preferring, preferring != language, let index = languages.firstIndex(of: preferring) {
            leadOverPreferred = score[last] - score[index]
        }
        let margin = preferredWasChosen ? self.configuration.decisionMargin : 0.0
        let isDecisive = preferring == nil || preferring == language || !languages.contains(where: { $0 == preferring }) || leadOverPreferred >= margin
        return Decision(language: language, from: from, lead: lead, isConfirmed: lead >= self.configuration.confirmMargin, isNamed: isNamed, leadOverPreferred: leadOverPreferred, isDecisive: isDecisive)
    }
}
