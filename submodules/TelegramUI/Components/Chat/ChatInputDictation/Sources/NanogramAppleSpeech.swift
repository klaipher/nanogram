import Foundation
import AVFoundation
import Speech
import ChatInputDictationEngine

/// Nanogram: Apple's on-device recognizers (SpeechAnalyzer's SpeechTranscriber and DictationTranscriber) for voice and
/// video messages, reached only through Voice Transcription ▸ Engine (`TranscriptionEngineRouting`), always in the
/// language tinylid heard, never the device's locale. The audio never leaves the phone: both transcribers run on the
/// device ("transcription is entirely on device but the models need to be fetched", WWDC25 277), and their models come
/// from Apple through `AssetInventory`, which reserves a language per model up to a per-device limit
/// (`maximumReservedLocales`).
///
/// Nothing here runs on the main queue's time: the async calls run on Swift's cooperative pool, and the blocking ones
/// (`languagesBlocking`, `transcribeBlocking`) are for the message transcriber's own queue only.
public final class NanogramAppleSpeech: @unchecked Sendable {
    public static let shared = NanogramAppleSpeech()

    public enum AssetState: Equatable, Sendable {
        case installed
        case downloading
        /// Apple has it; not on the device.
        case supported
        case unsupported
    }

    public enum InstallResult: Equatable, Sendable {
        case installed
        /// The phone's limit of reserved languages is reached (`AssetInventory.maximumReservedLocales`).
        case limitReached(maximum: Int)
        case unsupported
        case failed
    }

    /// What the device's recognizers support, read once a launch: their locales (for `locale(for:module:)`) and the
    /// languages they make.
    private struct Supported: Sendable {
        var speechTranscriber: [Locale]
        var dictationTranscriber: [Locale]
        var languages: AppleSpeechLanguages
    }

    private let lock = NSLock()
    private var languagesValue: AppleSpeechLanguages?
    private var supportedTask: Task<Supported, Never>?

    private init() {
    }

    // MARK: - Languages

    private func supported() async -> Supported {
        let task: Task<Supported, Never> = self.lock.withLock {
            if let current = self.supportedTask {
                return current
            }
            let task = Task.detached(priority: .utility) {
                return await NanogramAppleSpeech.readSupported()
            }
            self.supportedTask = task
            return task
        }
        let value = await task.value
        self.lock.withLock {
            self.languagesValue = value.languages
        }
        return value
    }

    /// Apple's languages on this device, read once a launch (Apple publishes no list; it differs by device and system).
    public func languages() async -> AppleSpeechLanguages {
        return await self.supported().languages
    }

    /// What `languages()` found, if it has run; never waits.
    public var cachedLanguages: AppleSpeechLanguages? {
        return self.lock.withLock {
            return self.languagesValue
        }
    }

    /// `languages()`, waited for. The message transcriber's queue only.
    public func languagesBlocking() -> AppleSpeechLanguages {
        if let value = self.cachedLanguages {
            return value
        }
        final class Box: @unchecked Sendable {
            var value = AppleSpeechLanguages.none
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            box.value = await NanogramAppleSpeech.shared.languages()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    private static func readSupported() async -> Supported {
        var speechLocales: [Locale] = []
        if SpeechTranscriber.isAvailable {
            speechLocales = await SpeechTranscriber.supportedLocales
        }
        let dictationLocales = await DictationTranscriber.supportedLocales
        let languages = AppleSpeechLanguages(
            speechTranscriber: Set(speechLocales.map { DictationLanguageLabel.label(forIdentifier: $0.identifier) }),
            dictationTranscriber: Set(dictationLocales.map { DictationLanguageLabel.label(forIdentifier: $0.identifier) })
        )
        return Supported(speechTranscriber: speechLocales, dictationTranscriber: dictationLocales, languages: languages)
    }

    /// The locale a language is written in: of the module's locales of the language, the device's region's, else the
    /// first (`DictationStandInLocale`); nil when the module doesn't have the language. From the locales read once a
    /// launch, not asked of the framework again.
    private func locale(for language: String, module: AppleSpeechModule) async -> Locale? {
        let supported = await self.supported()
        let locales: [Locale]
        switch module {
        case .speechTranscriber:
            locales = supported.speechTranscriber
        case .dictationTranscriber:
            locales = supported.dictationTranscriber
        }
        if locales.isEmpty {
            return nil
        }
        return DictationStandInLocale.choose(language: language, candidate: nil, deviceRegion: (Locale.current as NSLocale).countryCode, available: locales)?.locale
    }

    private static func makeModule(_ module: AppleSpeechModule, locale: Locale) -> any SpeechModule {
        switch module {
        case .speechTranscriber:
            return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        case .dictationTranscriber:
            return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [])
        }
    }

    // MARK: - Models

    public func assetState(language: String, module: AppleSpeechModule) async -> AssetState {
        guard let locale = await self.locale(for: language, module: module) else {
            return .unsupported
        }
        switch await AssetInventory.status(forModules: [NanogramAppleSpeech.makeModule(module, locale: locale)]) {
        case .installed:
            return .installed
        case .downloading:
            return .downloading
        case .supported:
            return .supported
        default:
            return .unsupported
        }
    }

    /// Downloads the language's model (the person turned the feature on, chose the language, or tapped Transcribe), with
    /// its progress 0...1. Installing reserves the language; at the phone's limit nothing is asked of Apple.
    public func install(language: String, module: AppleSpeechModule, progress: @escaping (Double) -> Void) async -> InstallResult {
        guard let locale = await self.locale(for: language, module: module) else {
            return .unsupported
        }
        if Task.isCancelled {
            return .failed
        }
        let speechModule = NanogramAppleSpeech.makeModule(module, locale: locale)
        if await AssetInventory.status(forModules: [speechModule]) == .installed {
            return .installed
        }
        let maximum = AssetInventory.maximumReservedLocales
        let reserved = await AssetInventory.reservedLocales
        let isReserved = reserved.contains(where: { DictationLanguageLabel.label(forIdentifier: $0.identifier) == language })
        if !isReserved && reserved.count >= maximum {
            return .limitReached(maximum: maximum)
        }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [speechModule]) {
                let observation = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { value, _ in
                    progress(value.fractionCompleted)
                }
                defer {
                    observation.invalidate()
                }
                // A cancelled transcription stops the download too (the request's progress is its cancel).
                let requestProgress = UncheckedBox(request.progress)
                try await withTaskCancellationHandler(operation: {
                    try await request.downloadAndInstall()
                }, onCancel: {
                    requestProgress.value.cancel()
                })
            }
        } catch {
            let reservedAfter = await AssetInventory.reservedLocales
            if reservedAfter.count >= AssetInventory.maximumReservedLocales && !reservedAfter.contains(where: { DictationLanguageLabel.label(forIdentifier: $0.identifier) == language }) {
                return .limitReached(maximum: AssetInventory.maximumReservedLocales)
            }
            return .failed
        }
        return await AssetInventory.status(forModules: [speechModule]) == .installed ? .installed : .failed
    }

    /// The language is no longer chosen: its reservation goes, so another language can take the slot (the model stays
    /// until the system removes it).
    public func release(language: String) async {
        for locale in await AssetInventory.reservedLocales where DictationLanguageLabel.label(forIdentifier: locale.identifier) == language {
            _ = await AssetInventory.release(reservedLocale: locale)
        }
    }

    // MARK: - Transcription

    /// Writes 16 kHz mono samples in `language`. A model not on the device is downloaded first (the person tapped
    /// Transcribe), with `progress`. Cancelling the task stops the download or the analysis (`cancelAndFinishNow`).
    public func transcribe(samples: [Float], language: String, module: AppleSpeechModule, progress: @escaping (Double) -> Void) async -> AppleTranscriptionOutcome {
        guard let locale = await self.locale(for: language, module: module) else {
            return .unavailable
        }
        switch await self.install(language: language, module: module, progress: progress) {
        case .installed:
            break
        case .limitReached, .unsupported:
            return .unavailable
        case .failed:
            return .failed
        }
        if Task.isCancelled {
            return .failed
        }
        switch module {
        case .speechTranscriber:
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
            let results = Task { () -> [String] in
                var fragments: [String] = []
                do {
                    for try await result in transcriber.results where result.isFinal {
                        fragments.append(String(result.text.characters))
                    }
                } catch {
                }
                return fragments
            }
            return await NanogramAppleSpeech.analyze(samples, module: transcriber, results: results)
        case .dictationTranscriber:
            let transcriber = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [])
            let results = Task { () -> [String] in
                var fragments: [String] = []
                do {
                    for try await result in transcriber.results where result.isFinal {
                        fragments.append(String(result.text.characters))
                    }
                } catch {
                }
                return fragments
            }
            return await NanogramAppleSpeech.analyze(samples, module: transcriber, results: results)
        }
    }

    /// `transcribe`, waited for. The message transcriber's queue only. `cancellation` cancels the task (its download
    /// and analysis stop) and lets the queue go at once, without waiting for them to wind down.
    public func transcribeBlocking(samples: [Float], language: String, module: AppleSpeechModule, progress: @escaping (Double) -> Void, cancellation: TranscriptionCancellation) -> AppleTranscriptionOutcome {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var value: AppleTranscriptionOutcome = .failed
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .userInitiated) {
            let value = await NanogramAppleSpeech.shared.transcribe(samples: samples, language: language, module: module, progress: progress)
            box.lock.withLock {
                box.value = value
            }
            semaphore.signal()
        }
        cancellation.onCancel {
            task.cancel()
            semaphore.signal()
        }
        semaphore.wait()
        if cancellation.isCancelled {
            return .failed
        }
        return box.lock.withLock {
            return box.value
        }
    }

    /// Seconds of audio converted and handed to the analyzer at a time.
    private static let chunkSeconds = 10.0
    private static let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000.0, channels: 1, interleaved: false)

    /// The pieces of a message in the analyzer's format, made one at a time as the analyzer asks for the next (at most
    /// a piece or two converted at once, and the conversion overlaps the analysis). Sendable by hand: only the stream's
    /// one consumer calls `next()`.
    private final class ChunkSource: @unchecked Sendable {
        private let samples: [Float]
        private let inputFormat: AVAudioFormat
        private let format: AVAudioFormat
        private let converter: AVAudioConverter
        private let chunk: Int
        private var offset = 0

        init(samples: [Float], inputFormat: AVAudioFormat, format: AVAudioFormat, converter: AVAudioConverter, chunk: Int) {
            self.samples = samples
            self.inputFormat = inputFormat
            self.format = format
            self.converter = converter
            self.chunk = max(1, chunk)
        }

        func next() -> AnalyzerInput? {
            while self.offset < self.samples.count {
                if Task.isCancelled {
                    return nil
                }
                let end = min(self.samples.count, self.offset + self.chunk)
                let isLast = end == self.samples.count
                let slice = self.samples[self.offset ..< end]
                self.offset = end
                if let converted = NanogramAppleSpeech.convert(slice, from: self.inputFormat, to: self.format, converter: self.converter, isLast: isLast) {
                    return AnalyzerInput(buffer: converted)
                }
            }
            return nil
        }
    }

    private static func analyze(_ samples: [Float], module: any SpeechModule, results: Task<[String], Never>) async -> AppleTranscriptionOutcome {
        guard let inputFormat = NanogramAppleSpeech.inputFormat, let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            results.cancel()
            return .failed
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            results.cancel()
            return .failed
        }
        if Task.isCancelled {
            results.cancel()
            return .failed
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let source = ChunkSource(samples: samples, inputFormat: inputFormat, format: format, converter: converter, chunk: Int(NanogramAppleSpeech.chunkSeconds * inputFormat.sampleRate))
        let stream = AsyncStream<AnalyzerInput>(unfolding: {
            return source.next()
        })
        let analyzerBox = UncheckedBox(analyzer)
        let finished: Bool = await withTaskCancellationHandler(operation: {
            do {
                if let last = try await analyzer.analyzeSequence(stream) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return true
            } catch {
                await analyzer.cancelAndFinishNow()
                return false
            }
        }, onCancel: {
            // Stops the analysis and lets its model and buffers go.
            results.cancel()
            Task {
                await analyzerBox.value.cancelAndFinishNow()
            }
        })
        if !finished || Task.isCancelled {
            results.cancel()
            return .failed
        }
        let text = await results.value.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .noSpeech : .text(text)
    }

    /// `isLast`: the message's last piece, after which the converter gives out what it still holds.
    private static func convert(_ samples: ArraySlice<Float>, from inputFormat: AVAudioFormat, to format: AVAudioFormat, converter: AVAudioConverter, isLast: Bool) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)), let channel = input.floatChannelData?[0] else {
            return nil
        }
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        if inputFormat == format {
            return input
        }
        let capacity = AVAudioFrameCount((Double(samples.count) * format.sampleRate / inputFormat.sampleRate).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error, withInputFrom: { _, inputStatus in
            if given {
                // More comes with the next piece: the converter keeps its state. After the last, it is drained.
                inputStatus.pointee = isLast ? .endOfStream : .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return input
        })
        if status == .error || error != nil || output.frameLength == 0 {
            return nil
        }
        return output
    }
}

/// A value handed to a `@Sendable` cancel handler that only calls a thread-safe method on it.
private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T

    init(_ value: T) {
        self.value = value
    }
}
