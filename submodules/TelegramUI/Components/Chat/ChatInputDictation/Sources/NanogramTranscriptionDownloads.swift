import Foundation
import SwiftSignalKit
import ChatInputDictationEngine

/// Nanogram: what Voice Transcription's chosen languages need on the device, downloaded when the person chooses On Device,
/// chooses a language (Settings ▸ Data and Storage ▸ Transcription ▸ Languages for Voice Messages), never by itself:
/// tinylid (it picks the language whatever the engine), and for each language its first engine's model
/// (`TranscriptionEngineRouting.preparation`): the VAD and the tinyasr pack, through upstream's `SpeechModelLibrary`
/// (a missing file downloads on any network, as upstream does for a feature that needs it; the explicit tap also takes a
/// newer file of a pack already here, which otherwise waits for Wi-Fi), or Apple's model through `AssetInventory`.
/// Progress per language for the screen's rows, and what is on the device, worked out off the main queue when the files
/// change (the review of 2026-12-02: the screen asked the library's queue for every row on each progress tick). App-wide,
/// so a download goes on after the screen is closed. Main queue.
public final class NanogramTranscriptionDownloads: @unchecked Sendable {
    public static let shared = NanogramTranscriptionDownloads()

    public struct State: Equatable {
        /// Downloads running, by language: 0...1.
        public var progress: [String: Double] = [:]
        /// Languages Apple's recognizer has on the device now (as last read).
        public var appleInstalled: Set<String> = []
        /// Languages Apple couldn't take: the phone's limit of reserved languages.
        public var limitReached: Set<String> = []
        /// That limit, when Apple said it.
        public var reservedLimit: Int?
        /// Apple's languages on this device, once read.
        public var appleLanguages: AppleSpeechLanguages?
        /// Languages whose last download failed.
        public var failed: Set<String> = []
        /// Languages whose tinyasr pack, tinylid and the VAD are on the device (`refreshReadiness`).
        public var tinyasrReady: Set<String> = []
        /// tinylid is on the device.
        public var languageIdentifierReady = false
        /// tinylid's own download, while it runs alone (an Apple language waits for it): 0...1.
        public var identifierProgress: Double?

        public init() {
        }
    }

    private var stateValue = State()
    private let statePromise = ValuePromise<State>(State(), ignoreRepeated: true)
    /// The library's requests, kept until they end (their downloads finish whatever happens).
    private var requests: [String: SpeechModelRequest] = [:]
    private var appleTasks: [String: Task<Void, Never>] = [:]
    private let readinessQueue = DispatchQueue(label: "org.telegram.nanogram.transcriptionReadiness", qos: .utility)
    private var filesDisposable: Disposable?

    private init() {
        // The files changed (a download landed, a prune, the server's list arrived): what is on the device is read again.
        self.filesDisposable = (ChatInputDictationModels.filesChanged
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.refreshReadiness()
        })
    }

    public var state: Signal<State, NoError> {
        return self.statePromise.get()
    }

    public var currentState: State {
        return self.stateValue
    }

    private func update(_ f: (inout State) -> Void) {
        var state = self.stateValue
        f(&state)
        self.stateValue = state
        self.statePromise.set(state)
    }

    /// The languages tinyasr's packs write on this device (none where it can't run).
    public static var packLanguages: Set<String> {
        guard DictationDeviceCapability.supportsTinyASR else {
            return []
        }
        return ChatInputDictationModels.catalog.packLanguages
    }

    /// Which languages' tinyasr pack, tinylid and the VAD are on the device, and whether tinylid is: one look at each
    /// file (a pack writes several languages), off the main queue, then into `state`. On a files change, a finished
    /// request and when the screen opens; never per row or per progress tick.
    public func refreshReadiness() {
        self.readinessQueue.async { [weak self] in
            let catalog = ChatInputDictationModels.catalog
            let library = ChatInputDictationModels.library
            let identifierReady = catalog.languageIdentifier.map { library.localURL(for: $0) != nil } ?? false
            let voiceActivityReady = catalog.voiceActivity.map { library.localURL(for: $0) != nil } ?? false
            var ready = Set<String>()
            if identifierReady && voiceActivityReady && DictationDeviceCapability.supportsTinyASR {
                for record in catalog.packs where library.localURL(for: record) != nil {
                    ready.formUnion(record.labels)
                }
            }
            DispatchQueue.main.async {
                self?.update { state in
                    state.tinyasrReady = ready
                    state.languageIdentifierReady = identifierReady
                }
            }
        }
    }

    /// Reads Apple's languages and which of the chosen ones Apple writes first under `choice` are installed (the screen
    /// opened, or the engine changed): only the chosen rows say Downloaded or Not downloaded. Off the main queue; no
    /// polling.
    public func refresh(choice: TranscriptionEngineChoice, languages: [String]) {
        let packLanguages = NanogramTranscriptionDownloads.packLanguages
        self.refreshReadiness()
        Task.detached(priority: .utility) {
            let apple = await NanogramAppleSpeech.shared.languages()
            var installed = Set<String>()
            for language in languages {
                guard case let .apple(module)? = TranscriptionEngineRouting.engines(for: language, choice: choice, packLanguages: packLanguages, apple: apple).first else {
                    continue
                }
                if await NanogramAppleSpeech.shared.assetState(language: language, module: module) == .installed {
                    installed.insert(language)
                }
            }
            DispatchQueue.main.async {
                self.update { state in
                    state.appleLanguages = apple
                    state.appleInstalled = installed
                }
            }
        }
    }

    /// Downloads what `languages` need under `choice`, now (the person asked). Progress goes to `state`.
    public func prepare(languages: [String], choice: TranscriptionEngineChoice) {
        let packLanguages = NanogramTranscriptionDownloads.packLanguages
        Task.detached(priority: .userInitiated) {
            let apple = await NanogramAppleSpeech.shared.languages()
            DispatchQueue.main.async {
                self.update { state in
                    state.appleLanguages = apple
                }
                self.prepare(languages: languages, choice: choice, packLanguages: packLanguages, apple: apple)
            }
        }
    }

    private func prepare(languages: [String], choice: TranscriptionEngineChoice, packLanguages: Set<String>, apple: AppleSpeechLanguages) {
        let catalog = ChatInputDictationModels.catalog
        let library = ChatInputDictationModels.library
        let plan = TranscriptionEngineRouting.preparation(chosenLanguages: languages, choice: choice, packLanguages: packLanguages, apple: apple)

        // tinylid picks the language for every engine; its progress shows on the Apple rows waiting for it.
        if let identifier = catalog.languageIdentifier, !languages.isEmpty, self.requests["tinylid"] == nil {
            self.requests["tinylid"] = library.ensure([identifier], updatingOlder: true, progress: { [weak self] value in
                self?.update { state in
                    state.identifierProgress = NanogramTranscriptionDownloads.wholePercent(value)
                }
            }, completion: { [weak self] _ in
                self?.requests.removeValue(forKey: "tinylid")
                self?.update { state in
                    state.identifierProgress = nil
                }
                self?.refreshReadiness()
            })
        }

        // tinyasr: one request a pack (en, ru and uk share one), with tinylid and the VAD.
        var languagesByPack: [Int64: (record: SpeechModelRecord, languages: [String])] = [:]
        for language in plan.tinyasr {
            guard let record = catalog.pack(for: language) else {
                continue
            }
            languagesByPack[record.documentId, default: (record, [])].languages.append(language)
        }
        for (_, entry) in languagesByPack {
            let key = "pack:\(entry.record.documentId)"
            guard self.requests[key] == nil else {
                continue
            }
            var records = [entry.record]
            if let identifier = catalog.languageIdentifier {
                records.append(identifier)
            }
            if let voiceActivity = catalog.voiceActivity {
                records.append(voiceActivity)
            }
            let packLanguagesHere = entry.languages
            self.update { state in
                for language in packLanguagesHere {
                    state.failed.remove(language)
                }
            }
            self.requests[key] = library.ensure(records, updatingOlder: true, progress: { [weak self] value in
                // Whole percents: the screen redraws only when the number shown changes.
                let rounded = NanogramTranscriptionDownloads.wholePercent(value)
                self?.update { state in
                    for language in packLanguagesHere {
                        state.progress[language] = rounded
                    }
                }
            }, completion: { [weak self] success in
                self?.requests.removeValue(forKey: key)
                self?.update { state in
                    for language in packLanguagesHere {
                        state.progress.removeValue(forKey: language)
                        if !success {
                            state.failed.insert(language)
                        }
                    }
                }
                self?.refreshReadiness()
            })
        }

        // Apple: each language's model, one at a time per language.
        for (language, module) in plan.apple {
            guard self.appleTasks[language] == nil else {
                continue
            }
            self.update { state in
                state.progress[language] = 0.0
                state.failed.remove(language)
            }
            self.appleTasks[language] = Task.detached(priority: .userInitiated) { [weak self] in
                let result = await NanogramAppleSpeech.shared.install(language: language, module: module, progress: { value in
                    let value = NanogramTranscriptionDownloads.wholePercent(value)
                    DispatchQueue.main.async {
                        self?.update { state in
                            if state.progress[language] != nil {
                                state.progress[language] = value
                            }
                        }
                    }
                })
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.appleTasks.removeValue(forKey: language)
                    self.update { state in
                        state.progress.removeValue(forKey: language)
                        switch result {
                        case .installed:
                            state.appleInstalled.insert(language)
                            state.limitReached.remove(language)
                        case let .limitReached(maximum):
                            state.limitReached.insert(language)
                            state.reservedLimit = maximum
                        case .unsupported, .failed:
                            state.failed.insert(language)
                        }
                    }
                }
            }
        }
    }

    static func wholePercent(_ value: Double) -> Double {
        return (min(max(value, 0.0), 1.0) * 100.0).rounded(.down) / 100.0
    }

    /// A language is no longer chosen: Apple's reservation for it goes, so another language can take the slot. tinyasr's
    /// files stay (a pack writes several languages; upstream's Data and Storage ▸ Transcription deletes them).
    public func release(language: String) {
        self.update { state in
            state.limitReached.remove(language)
        }
        Task.detached(priority: .utility) {
            await NanogramAppleSpeech.shared.release(language: language)
        }
    }
}
