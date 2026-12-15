import Foundation

// Nanogram: the owner's design of 2026-12-02 for voice and video message transcription on the device (Settings ▸
// Data and Storage ▸ Transcription ▸ Languages for Voice Messages; Debug Settings ▸ Streams & Calls ▸ Voice Transcription Engine). Values only, host-tested (`NanogramTranscriptionTests`):
// - the language always comes from tinylid (or, before tinylid is on the device, the first chosen language), never
//   from the device's locale (the Ukrainian message written as "No, no, no..." by Apple's English model);
// - Engine: Automatic (tinyasr where a pack writes the language, else Apple in it) or Apple First (Apple's recognizer
//   where it has the language, else tinyasr);
// - a result that looks poor is marked, so its bubble offers Telegram's server more strongly;
// - the server is used only when the person taps "Transcribe on Telegram Server" under an on-device result.

/// Debug Settings ▸ Streams & Calls ▸ Voice Transcription Engine.
public enum TranscriptionEngineChoice: Int32, Equatable, CaseIterable, Sendable {
    /// tinylid finds the language; tinyasr writes it when a pack has it, else Apple's recognizer in that language.
    case automatic = 0
    /// Apple's recognizer in the language tinylid finds, where Apple has it; tinyasr for the others (Ukrainian on most
    /// phones).
    case appleFirst = 1
}

/// Apple's two on-device transcribers (SpeechAnalyzer, iOS 26).
public enum AppleSpeechModule: Equatable, Sendable {
    /// The newer long-form model: few languages, and only on hardware that has it (`SpeechTranscriber.isAvailable`).
    case speechTranscriber
    /// The system dictation's on-device models: more languages.
    case dictationTranscriber
}

/// The languages (tinylid labels: "en", "uk") Apple's recognizers write on this device, read at runtime: Apple
/// publishes no list, and it differs by device and system version.
public struct AppleSpeechLanguages: Equatable, Sendable {
    /// SpeechTranscriber's languages; empty when the device doesn't have it.
    public var speechTranscriber: Set<String>
    public var dictationTranscriber: Set<String>

    public init(speechTranscriber: Set<String>, dictationTranscriber: Set<String>) {
        self.speechTranscriber = speechTranscriber
        self.dictationTranscriber = dictationTranscriber
    }

    public static let none = AppleSpeechLanguages(speechTranscriber: [], dictationTranscriber: [])

    /// SpeechTranscriber where it has the language, else DictationTranscriber; nil when neither has it.
    public func module(for language: String) -> AppleSpeechModule? {
        if self.speechTranscriber.contains(language) {
            return .speechTranscriber
        }
        if self.dictationTranscriber.contains(language) {
            return .dictationTranscriber
        }
        return nil
    }

    public var all: Set<String> {
        return self.speechTranscriber.union(self.dictationTranscriber)
    }
}

/// What writes a message on the device.
public enum TranscriptionEngine: Equatable, Sendable {
    case tinyasr
    case apple(AppleSpeechModule)
}

/// The language a message is written in, and what writes it (`TranscriptionEngineRouting.plan`).
public struct TranscriptionEnginePlan: Equatable {
    /// Nil when there is none to write in (tinylid sure of a language it can't name, and no chosen language).
    public var language: String?
    /// Tried in this order; empty when nothing on the device writes `language`.
    public var engines: [TranscriptionEngine]
    /// tinylid wasn't sure: under its bar, `other` on top, or no verdict at all (the first chosen language was taken).
    public var isUnsure: Bool
    /// Why the device doesn't write it, when `engines` is empty.
    public var unwritten: MessageServerReason?
    /// tinylid gave a verdict (false: the language is the first chosen one, a guess).
    public var hasVerdict: Bool

    public init(language: String?, engines: [TranscriptionEngine], isUnsure: Bool, unwritten: MessageServerReason?, hasVerdict: Bool = true) {
        self.language = language
        self.engines = engines
        self.isUnsure = isUnsure
        self.unwritten = unwritten
        self.hasVerdict = hasVerdict
    }
}

public enum TranscriptionEngineRouting {
    /// The spoken language. tinylid's top class when it is a language: sure at `sureBar` (as upstream's
    /// `MessageTranscriber.decide`), unsure under it. `other` on top: sure, a language it can't name (nil); unsure, the
    /// likeliest language it names. No verdict (no scores: too little speech, or tinylid not on the device yet) or
    /// `nospeech` on top: the first chosen language, unsure. Never the device's locale.
    /// `hasVerdict` false: the language is the fallback (the first chosen one), a guess.
    public static func language(scores: [String: Double]?, sureBar: Double, chosenLanguages: [String]) -> (language: String?, isUnsure: Bool, hasVerdict: Bool) {
        let fallback = chosenLanguages.first
        guard let scores, !scores.isEmpty else {
            return (fallback, true, false)
        }
        // Ties by label, as `SpeechVerdict.judge`, so the answer doesn't depend on the dictionary's order.
        let ordered = scores.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) })
        guard let top = ordered.first else {
            return (fallback, true, false)
        }
        if top.key == "nospeech" {
            return (fallback, true, false)
        }
        if top.key == "other" {
            if top.value >= sureBar {
                return (nil, false, true)
            }
            if let named = ordered.first(where: { !SpeechVerdict.catchAll.contains($0.key) }) {
                return (named.key, true, true)
            }
            return (fallback, true, false)
        }
        return (top.key, top.value < sureBar, true)
    }

    /// What writes `language`, in order. Automatic: tinyasr where a pack has it, then Apple (when tinyasr can't be
    /// had); Apple First: Apple where it has it, then tinyasr.
    public static func engines(for language: String, choice: TranscriptionEngineChoice, packLanguages: Set<String>, apple: AppleSpeechLanguages) -> [TranscriptionEngine] {
        var tinyasr: [TranscriptionEngine] = []
        if packLanguages.contains(language) {
            tinyasr.append(.tinyasr)
        }
        var system: [TranscriptionEngine] = []
        if let module = apple.module(for: language) {
            system.append(.apple(module))
        }
        switch choice {
        case .automatic:
            return tinyasr + system
        case .appleFirst:
            return system + tinyasr
        }
    }

    /// Without a verdict only the language's first engine is tried: the language is a guess (the first chosen one), and
    /// handing it on to a second, single-language engine is how a Ukrainian message came out as English ("No, no,
    /// no..."; the review of 2026-12-02: offline, tinyasr's pack can't be had and Apple's English model is already on
    /// the phone for the keyboard). The bubble then says why, with the server line under it.
    public static func plan(scores: [String: Double]?, sureBar: Double, choice: TranscriptionEngineChoice, chosenLanguages: [String], packLanguages: Set<String>, apple: AppleSpeechLanguages) -> TranscriptionEnginePlan {
        let (language, isUnsure, hasVerdict) = TranscriptionEngineRouting.language(scores: scores, sureBar: sureBar, chosenLanguages: chosenLanguages)
        guard let language else {
            return TranscriptionEnginePlan(language: nil, engines: [], isUnsure: isUnsure, unwritten: .otherLanguage("other"), hasVerdict: hasVerdict)
        }
        var engines = TranscriptionEngineRouting.engines(for: language, choice: choice, packLanguages: packLanguages, apple: apple)
        if !hasVerdict {
            engines = Array(engines.prefix(1))
        }
        if engines.isEmpty {
            // An unsure guess names no language worth saying ("Russian can't be transcribed" when it may be Ukrainian).
            return TranscriptionEnginePlan(language: language, engines: [], isUnsure: isUnsure, unwritten: .otherLanguage(isUnsure ? "other" : language), hasVerdict: hasVerdict)
        }
        return TranscriptionEnginePlan(language: language, engines: engines, isUnsure: isUnsure, unwritten: nil, hasVerdict: hasVerdict)
    }

    /// Whether a failed engine hands the message to the next one in the plan: a model that can't be had or a step that
    /// failed, not silence (the next engine would hear nothing either) or a cancel.
    public static func triesNext(after reason: MessageServerReason) -> Bool {
        switch reason {
        case .noModel, .failed:
            return true
        case .noSpeech, .otherLanguage, .tooLong:
            return false
        }
    }

    /// The languages a chosen set needs prepared: those tinyasr writes first (its pack, with tinylid and the VAD), and
    /// those Apple writes first (its model, through `AssetInventory`). tinylid is needed whatever the engine: it picks the
    /// language.
    public static func preparation(chosenLanguages: [String], choice: TranscriptionEngineChoice, packLanguages: Set<String>, apple: AppleSpeechLanguages) -> (tinyasr: [String], apple: [(language: String, module: AppleSpeechModule)]) {
        var tinyasr: [String] = []
        var system: [(language: String, module: AppleSpeechModule)] = []
        for language in chosenLanguages {
            switch TranscriptionEngineRouting.engines(for: language, choice: choice, packLanguages: packLanguages, apple: apple).first {
            case .tinyasr?:
                tinyasr.append(language)
            case let .apple(module)?:
                system.append((language, module))
            case nil:
                break
            }
        }
        return (tinyasr, system)
    }
}

/// Signs that an on-device transcription may be wrong; any one highlights "Transcribe on Telegram Server" and shows
/// "This may be inaccurate" under the text.
public struct TranscriptionQualitySigns: OptionSet, Equatable {
    public let rawValue: Int32

    public init(rawValue: Int32) {
        self.rawValue = rawValue
    }

    /// tinylid wasn't sure of the language (under its bar, `other` on top, or no verdict).
    public static let unsureLanguage = TranscriptionQualitySigns(rawValue: 1 << 0)
    /// The same few words over and over ("No, no, no, no..."): a model forced onto speech it doesn't know.
    public static let repetitive = TranscriptionQualitySigns(rawValue: 1 << 1)
    /// Far too few words for how long the message is.
    public static let tooFewWords = TranscriptionQualitySigns(rawValue: 1 << 2)
    /// Nothing written, or the device couldn't write it.
    public static let failed = TranscriptionQualitySigns(rawValue: 1 << 3)
}

public enum TranscriptionQualityGate {
    /// The repetition gate looks at texts of at least this many words...
    public static let repetitionMinimumTokens = 6
    /// ...and calls one repetitive when fewer than this share of its words are different.
    public static let repetitionUniqueShare = 0.30
    /// The word-rate gate looks at messages at least this long (seconds)...
    public static let rateMinimumSeconds = 8.0
    /// ...and calls one too sparse with fewer than one word in this many seconds (speech runs at 2-3 words a second;
    /// pauses in voice messages are allowed for).
    public static let rateSecondsPerWord = 4.0

    /// The text's words for the gates: lowercased, letters and digits only, empty ones dropped.
    public static func tokens(_ text: String) -> [String] {
        return text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// `text`: what the device wrote (nil or empty: nothing); `audioSeconds`: the whole message's length.
    public static func assess(text: String?, audioSeconds: Double, isUnsureLanguage: Bool) -> TranscriptionQualitySigns {
        var signs: TranscriptionQualitySigns = []
        if isUnsureLanguage {
            signs.insert(.unsureLanguage)
        }
        let tokens = TranscriptionQualityGate.tokens(text ?? "")
        if tokens.isEmpty {
            signs.insert(.failed)
            return signs
        }
        if tokens.count >= TranscriptionQualityGate.repetitionMinimumTokens {
            let unique = Set(tokens).count
            if Double(unique) / Double(tokens.count) < TranscriptionQualityGate.repetitionUniqueShare {
                signs.insert(.repetitive)
            }
        }
        if audioSeconds >= TranscriptionQualityGate.rateMinimumSeconds, Double(tokens.count) < audioSeconds / TranscriptionQualityGate.rateSecondsPerWord {
            signs.insert(.tooFewWords)
        }
        return signs
    }
}

/// "Transcribe on Telegram Server" under an on-device transcription or its failure (the owner's design: never used by
/// itself).
public enum TranscribeOnServerOffer: Equatable {
    case hidden
    /// Premium, or a group boosted enough: no limit.
    case unlimited
    /// The free weekly trial: this many left, when a server answer said so (nil: some are left, how many isn't known).
    case trial(remaining: Int32?)
}

public enum TranscribeOnServerRule {
    public struct Input: Equatable {
        /// Settings ▸ Nanogram Features ▸ Show "Transcribe on Server" Button.
        public var showsButton: Bool
        public var isSecretChat: Bool
        /// The message is in the cloud (the server has it to transcribe).
        public var isCloudMessage: Bool
        /// The trial covers others' messages only (upstream offers it under incoming ones).
        public var isIncoming: Bool
        /// The message shows a finished transcription, or failure, made on the device.
        public var hasOnDeviceResult: Bool
        public var isPremium: Bool
        /// The chat's boost level gives transcription without Premium.
        public var isBoosted: Bool
        /// `transcribe_audio_trial_weekly_number`; 0: no trial.
        public var trialWeeklyCount: Int32
        /// What TelegramCore keeps as left (`AudioTranscription.TrialState.remainingCount`): a server answer's count,
        /// else 1 (its default, and `max(1, …)` after an app-config refresh).
        public var trialRemaining: Int32
        /// `trialRemaining` is a server answer's count, nothing having changed it since
        /// (`LocalMessageTranscription.knownTrialRemaining`).
        public var trialRemainingIsKnown: Bool
        public var trialCooldownUntil: Int32?
        public var now: Int32
        public var durationSeconds: Double
        /// `transcribe_audio_trial_duration_max`: longer messages aren't in the trial.
        public var trialMaxDuration: Int32

        public init(showsButton: Bool, isSecretChat: Bool, isCloudMessage: Bool, isIncoming: Bool, hasOnDeviceResult: Bool, isPremium: Bool, isBoosted: Bool, trialWeeklyCount: Int32, trialRemaining: Int32, trialRemainingIsKnown: Bool, trialCooldownUntil: Int32?, now: Int32, durationSeconds: Double, trialMaxDuration: Int32) {
            self.showsButton = showsButton
            self.isSecretChat = isSecretChat
            self.isCloudMessage = isCloudMessage
            self.isIncoming = isIncoming
            self.hasOnDeviceResult = hasOnDeviceResult
            self.isPremium = isPremium
            self.isBoosted = isBoosted
            self.trialWeeklyCount = trialWeeklyCount
            self.trialRemaining = trialRemaining
            self.trialRemainingIsKnown = trialRemainingIsKnown
            self.trialCooldownUntil = trialCooldownUntil
            self.now = now
            self.durationSeconds = durationSeconds
            self.trialMaxDuration = trialMaxDuration
        }
    }

    /// Never in a secret chat (its messages aren't on the server), never by itself; Premium or a boost without limit;
    /// otherwise only while the weekly trial has some left for an incoming message it covers (upstream's
    /// `serverTranscriptionAllowed` and its Transcribe button). The remaining count mirrors TelegramCore: a cooldown
    /// still running means none; one that has passed means the trial is back (TelegramCore keeps 0 until an app-config
    /// refresh clears it). The count is shown only when a server answer gave it.
    public static func offer(_ input: Input) -> TranscribeOnServerOffer {
        guard input.showsButton, !input.isSecretChat, input.isCloudMessage, input.hasOnDeviceResult else {
            return .hidden
        }
        if input.isPremium || input.isBoosted {
            return .unlimited
        }
        guard input.trialWeeklyCount > 0, input.isIncoming else {
            return .hidden
        }
        let effectiveRemaining: Int32
        var isKnown = input.trialRemainingIsKnown
        if let cooldownUntil = input.trialCooldownUntil {
            if cooldownUntil > input.now {
                return .hidden
            }
            // The cooldown has passed: the week's trial is back, how many isn't stored anywhere.
            effectiveRemaining = max(1, input.trialRemaining)
            isKnown = false
        } else {
            effectiveRemaining = input.trialRemaining
        }
        guard effectiveRemaining > 0 else {
            return .hidden
        }
        if input.durationSeconds >= Double(input.trialMaxDuration) {
            return .hidden
        }
        return .trial(remaining: isKnown ? min(effectiveRemaining, input.trialWeeklyCount) : nil)
    }

    /// "Show On-Device Text" under a server transcription asked for with the button: when the device's text was kept.
    public static func offersDeviceText(savedDeviceText: String?, madeOnDevice: Bool) -> Bool {
        guard let savedDeviceText, !madeOnDevice else {
            return false
        }
        return !savedDeviceText.isEmpty
    }

    /// "Show Server Text" under the device's text brought back with "Show On-Device Text": the server's text was kept,
    /// so going back costs no request (and no trial). It stands in for "Transcribe on Telegram Server" then.
    public static func offersServerText(savedServerText: String?, madeOnDevice: Bool) -> Bool {
        guard let savedServerText, madeOnDevice else {
            return false
        }
        return !savedServerText.isEmpty
    }

    /// A transcription the person asked the server for isn't made anew on the device when it is opened again
    /// (upstream's `LocalTranscriptionWay.remakes` would: made by the server, and the device's path on).
    public static func blocksRemakeOnDevice(serverChosen: Bool) -> Bool {
        return serverChosen
    }
}

/// Where Transcribe on a voice or video message goes (the owner's design of 2026-12-02: the server never by itself).
public enum TranscribeButtonRoute: Equatable {
    /// On the device (`LocalMessageTranscription`).
    case device
    /// On-Device Transcription is on, but the device can't run it now (the dictation killswitch, no model list, a
    /// device without tinyasr): the bubble says so, with "Transcribe on Telegram Server" under it where allowed.
    case deviceUnavailable
    /// Telegram's server: the switch is off, or the person asked the server for this message before.
    case server

    /// `switchOn`: Settings ▸ Data and Storage ▸ Transcription ▸ Voice Message Transcription; `deviceRuns`: `NanogramOnDeviceGate` for this
    /// chat; `serverChosen`: "Transcribe on Telegram Server" was tapped on this message.
    public static func route(switchOn: Bool, isSecretChat: Bool, deviceRuns: Bool, serverChosen: Bool) -> TranscribeButtonRoute {
        if serverChosen && !isSecretChat {
            return .server
        }
        if deviceRuns {
            return .device
        }
        if switchOn || isSecretChat {
            return .deviceUnavailable
        }
        return .server
    }
}

/// What a tap on Transcribe does to the shown transcription of a voice or video message, decided from what the bubble
/// showed when the tap came (`atTap`), not from what it shows after the tap's own work (`now`). Starting a transcription
/// lays the message out at once (`requestMessageUpdate` is synchronous), and that layout opens a transcription that is
/// already there, such as the "No words recognized" a new attempt replaces: read afterwards, the open bubble was taken
/// for a tap that closes it (the owner's recording of 2026-12-02: the text flashed for a frame on every tap).
public enum TranscribeTapExpansion: Equatable {
    /// The transcription's display, as the bubble's button shows it (`AudioTranscriptionButtonComponent`'s states).
    public enum State: Equatable {
        case collapsed
        case inProgress
        case expanded
        case locked
    }

    /// Close it.
    case collapse
    /// Show progress; the layout opens it once it finds the text.
    case showProgress
    /// Leave it as the tap's work left it.
    case keep

    public static func decide(atTap: State, now: State) -> TranscribeTapExpansion {
        switch atTap {
        case .expanded:
            return .collapse
        case .collapsed:
            return now == .collapsed ? .showProgress : .keep
        case .inProgress, .locked:
            return .keep
        }
    }
}

/// Whether a message is transcribed on the device (Nanogram's gate). Upstream's gate plus the owner's decision of
/// 2026-12-02: the `speech_to_text` app config (enabled / premium / disabled) is not read for messages, since writing
/// them on the device costs Telegram nothing; the dictation killswitch, the model list and the device still are.
public enum NanogramOnDeviceGate {
    public static func isEnabled(setting: Bool, isSecretChat: Bool, killswitchValue: Any?, modelsAvailable: Bool, deviceSupported: Bool) -> Bool {
        return LocalMessageTranscriptionGate.isEnabled(setting: setting, isSecretChat: isSecretChat, killswitchValue: killswitchValue, speechToTextAllows: true, modelsAvailable: modelsAvailable, deviceSupported: deviceSupported)
    }
}

/// The Voice Transcription screen's language list: the languages tinyasr's packs write and Apple's recognizers have,
/// the chosen ones first in their order, then the rest by name.
public enum TranscriptionLanguageList {
    public static let defaultChosen = ["en", "ru", "uk"]

    /// The chosen languages are always listed (a row nothing on the phone writes says so), so what is chosen can be seen
    /// and changed before the server's list or Apple's languages are read, and on a phone that runs neither.
    public static func languages(chosen: [String], packLanguages: Set<String>, apple: AppleSpeechLanguages, name: (String) -> String) -> [String] {
        let all = packLanguages.union(apple.all).filter { !SpeechVerdict.catchAll.contains($0) }
        var first: [String] = []
        for language in chosen where !SpeechVerdict.catchAll.contains(language) && !first.contains(language) {
            first.append(language)
        }
        let rest = all.subtracting(first).sorted(by: { lhs, rhs in
            let lhsName = name(lhs)
            let rhsName = name(rhs)
            return lhsName == rhsName ? lhs < rhs : lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
        })
        return first + rest
    }

    /// A language's row tapped: chosen, or no longer (the order kept, a new one last).
    public static func toggling(_ language: String, in chosen: [String]) -> [String] {
        if chosen.contains(language) {
            return chosen.filter { $0 != language }
        }
        return chosen + [language]
    }
}

/// What a language's row says (Downloaded / Not downloaded / Downloading n%), from what its engine needs on the device.
public enum TranscriptionLanguageState: Equatable, Sendable {
    case downloaded
    case notDownloaded
    case downloading(Double)
    /// Nothing on this device writes it, or on-device transcription can't run on this phone now.
    case unavailable
    /// Apple's recognizer can't take another language: the phone's limit of reserved languages is reached.
    case limitReached
    /// Its last download failed (offline, a server error).
    case failed

    /// `engine`: what writes it first (tinyasr: its pack, tinylid and the VAD; Apple: its model, and tinylid).
    /// `progress`: a download running for it now; `identifierProgress`: tinylid's download, which an Apple row waits
    /// for. `available`: on-device transcription can run on this phone (`NanogramOnDeviceGate` without the switch).
    public static func state(engine: TranscriptionEngine?, available: Bool = true, tinyasrReady: Bool, appleInstalled: Bool, languageIdentifierReady: Bool, progress: Double?, identifierProgress: Double? = nil, limitReached: Bool, failed: Bool = false) -> TranscriptionLanguageState {
        guard let engine, available else {
            return .unavailable
        }
        if let progress {
            return .downloading(min(max(progress, 0.0), 1.0))
        }
        let ready: Bool
        switch engine {
        case .tinyasr:
            ready = tinyasrReady
        case .apple:
            if limitReached && !appleInstalled {
                return .limitReached
            }
            if appleInstalled && !languageIdentifierReady, let identifierProgress {
                return .downloading(min(max(identifierProgress, 0.0), 1.0))
            }
            ready = appleInstalled && languageIdentifierReady
        }
        if ready {
            return .downloaded
        }
        return failed ? .failed : .notDownloaded
    }
}
