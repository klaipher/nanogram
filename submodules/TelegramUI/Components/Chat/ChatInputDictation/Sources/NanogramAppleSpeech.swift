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

    private let lock = NSLock()
    private var languagesValue: AppleSpeechLanguages?
    private var languagesTask: Task<AppleSpeechLanguages, Never>?

    private init() {
    }

    // MARK: - Languages

    /// Apple's languages on this device, read once a launch (Apple publishes no list; it differs by device and system).
    public func languages() async -> AppleSpeechLanguages {
        let task: Task<AppleSpeechLanguages, Never> = self.lock.withLock {
            if let current = self.languagesTask {
                return current
            }
            let task = Task.detached(priority: .utility) {
                return await NanogramAppleSpeech.readLanguages()
            }
            self.languagesTask = task
            return task
        }
        let value = await task.value
        self.lock.withLock {
            self.languagesValue = value
        }
        return value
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

    private static func readLanguages() async -> AppleSpeechLanguages {
        var speech = Set<String>()
        if SpeechTranscriber.isAvailable {
            speech = Set(await SpeechTranscriber.supportedLocales.map { DictationLanguageLabel.label(forIdentifier: $0.identifier) })
        }
        let dictation = Set(await DictationTranscriber.supportedLocales.map { DictationLanguageLabel.label(forIdentifier: $0.identifier) })
        return AppleSpeechLanguages(speechTranscriber: speech, dictationTranscriber: dictation)
    }

    /// The locale a language is written in: of the module's locales of the language, the device's region's, else the
    /// first (`DictationStandInLocale`); nil when the module doesn't have the language.
    private static func locale(for language: String, module: AppleSpeechModule) async -> Locale? {
        let supported: [Locale]
        switch module {
        case .speechTranscriber:
            guard SpeechTranscriber.isAvailable else {
                return nil
            }
            supported = await SpeechTranscriber.supportedLocales
        case .dictationTranscriber:
            supported = await DictationTranscriber.supportedLocales
        }
        return DictationStandInLocale.choose(language: language, candidate: nil, deviceRegion: (Locale.current as NSLocale).countryCode, available: supported)?.locale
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
        guard let locale = await NanogramAppleSpeech.locale(for: language, module: module) else {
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
        guard let locale = await NanogramAppleSpeech.locale(for: language, module: module) else {
            return .unsupported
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
                try await request.downloadAndInstall()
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
    /// Transcribe), with `progress`.
    public func transcribe(samples: [Float], language: String, module: AppleSpeechModule, progress: @escaping (Double) -> Void) async -> AppleTranscriptionOutcome {
        guard let locale = await NanogramAppleSpeech.locale(for: language, module: module) else {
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

    /// `transcribe`, waited for. The message transcriber's queue only.
    public func transcribeBlocking(samples: [Float], language: String, module: AppleSpeechModule, progress: @escaping (Double) -> Void) -> AppleTranscriptionOutcome {
        final class Box: @unchecked Sendable {
            var value: AppleTranscriptionOutcome = .failed
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            box.value = await NanogramAppleSpeech.shared.transcribe(samples: samples, language: language, module: module, progress: progress)
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    /// Seconds of audio converted and handed to the analyzer at a time.
    private static let chunkSeconds = 10.0
    private static let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000.0, channels: 1, interleaved: false)

    private static func analyze(_ samples: [Float], module: any SpeechModule, results: Task<[String], Never>) async -> AppleTranscriptionOutcome {
        guard let inputFormat = NanogramAppleSpeech.inputFormat, let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            results.cancel()
            return .failed
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            results.cancel()
            return .failed
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        // The samples in pieces, each converted to the analyzer's format as it goes in (a 20-minute message isn't
        // copied whole).
        let chunk = Int(NanogramAppleSpeech.chunkSeconds * inputFormat.sampleRate)
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + chunk)
            if let converted = NanogramAppleSpeech.convert(samples[offset ..< end], from: inputFormat, to: format, converter: converter) {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
            offset = end
        }
        continuation.finish()
        do {
            if let last = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            results.cancel()
            return .failed
        }
        let text = await results.value.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .noSpeech : .text(text)
    }

    private static func convert(_ samples: ArraySlice<Float>, from inputFormat: AVAudioFormat, to format: AVAudioFormat, converter: AVAudioConverter) -> AVAudioPCMBuffer? {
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
                // More comes with the next piece: the converter keeps its state.
                inputStatus.pointee = .noDataNow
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
