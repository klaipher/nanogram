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

/// The cancel of a step that blocks the transcriber's queue on work running elsewhere (Apple's recognizer, on Swift's
/// cooperative pool). `MessageTranscriber.cancel()` fires it, so the work stops and the queue is let go at once: a
/// dictation, a memory warning or leaving the job then frees what the step holds (the review of 2026-12-02: an
/// abandoned Apple pass kept its model, its download and the samples beside the next job). Any thread.
public final class TranscriptionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [() -> Void] = []

    public init() {
    }

    public var isCancelled: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.cancelled
    }

    /// Runs `handler` once on cancel (at once, here, when already cancelled).
    public func onCancel(_ handler: @escaping () -> Void) {
        self.lock.lock()
        if self.cancelled {
            self.lock.unlock()
            handler()
            return
        }
        self.handlers.append(handler)
        self.lock.unlock()
    }

    public func cancel() {
        self.lock.lock()
        if self.cancelled {
            self.lock.unlock()
            return
        }
        self.cancelled = true
        let handlers = self.handlers
        self.handlers = []
        self.lock.unlock()
        for handler in handlers {
            handler()
        }
    }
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
    /// Nanogram's engines for a message (Settings ▸ Data and Storage ▸ Transcription (languages), Debug Settings (engine)). Every closure is called on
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
        /// model downloads (the person tapped Transcribe). It returns soon after `cancellation` fires (any answer: the
        /// transcriber reports `.cancelled`).
        public var apple: (_ samples: [Float], _ language: String, _ module: AppleSpeechModule, _ progress: @escaping (Double) -> Void, _ cancellation: TranscriptionCancellation) -> AppleTranscriptionOutcome
        /// The route taken, once a message.
        public var report: (TranscriptionRouteReport) -> Void

        public init(choice: TranscriptionEngineChoice, chosenLanguages: [String], packLanguages: Set<String>, appleLanguages: @escaping () -> AppleSpeechLanguages, apple: @escaping (_ samples: [Float], _ language: String, _ module: AppleSpeechModule, _ progress: @escaping (Double) -> Void, _ cancellation: TranscriptionCancellation) -> AppleTranscriptionOutcome, report: @escaping (TranscriptionRouteReport) -> Void) {
            self.choice = choice
            self.chosenLanguages = chosenLanguages
            self.packLanguages = packLanguages
            self.appleLanguages = appleLanguages
            self.apple = apple
            self.report = report
        }
    }
}
