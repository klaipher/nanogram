import Foundation

/// What Apple's recognizer made of a message (`MessageTranscriber.NanogramEngines.apple`).
public enum AppleTranscriptionOutcome: Equatable, Sendable {
    case text(String)
    case noSpeech
    /// Its model isn't on the device and can't be had now (the reserved-language limit, no network), or the device
    /// doesn't have it.
    case unavailable
    case failed
}

/// The route a message took, for the quality gate (`TranscriptionQualityGate`).
public struct TranscriptionRouteReport: Equatable {
    public var language: String?
    public var isUnsure: Bool
    /// What wrote it (or last tried); nil when nothing could.
    public var engine: TranscriptionEngine?

    public init(language: String?, isUnsure: Bool, engine: TranscriptionEngine?) {
        self.language = language
        self.isUnsure = isUnsure
        self.engine = engine
    }
}

public extension MessageTranscriber {
    /// Nanogram's engines for a message (Settings ▸ Nanogram Features ▸ Voice Transcription). Every closure is called on
    /// the transcriber's own queue and may block it.
    struct NanogramEngines {
        public var choice: TranscriptionEngineChoice
        /// The chosen languages: the first is taken when tinylid isn't on the device yet.
        public var chosenLanguages: [String]
        /// The languages tinyasr's packs write (the server's list).
        public var packLanguages: Set<String>
        /// The languages Apple's recognizers write on this device.
        public var appleLanguages: () -> AppleSpeechLanguages
        /// Writes the 16 kHz mono samples with Apple's recognizer in `language`, blocking; `progress` 0...1 while its
        /// model downloads (the person tapped Transcribe).
        public var apple: (_ samples: [Float], _ language: String, _ module: AppleSpeechModule, _ progress: @escaping (Double) -> Void) -> AppleTranscriptionOutcome
        /// The route taken, once a message.
        public var report: (TranscriptionRouteReport) -> Void

        public init(choice: TranscriptionEngineChoice, chosenLanguages: [String], packLanguages: Set<String>, appleLanguages: @escaping () -> AppleSpeechLanguages, apple: @escaping (_ samples: [Float], _ language: String, _ module: AppleSpeechModule, _ progress: @escaping (Double) -> Void) -> AppleTranscriptionOutcome, report: @escaping (TranscriptionRouteReport) -> Void) {
            self.choice = choice
            self.chosenLanguages = chosenLanguages
            self.packLanguages = packLanguages
            self.appleLanguages = appleLanguages
            self.apple = apple
            self.report = report
        }
    }
}
