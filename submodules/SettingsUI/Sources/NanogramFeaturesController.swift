import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext
import ChatInputDictation
import ChatInputDictationEngine
import MessageWidget

final class NanogramFeaturesControllerArguments {
    let updateFeatures: (@escaping (NanogramFeaturesSettings) -> NanogramFeaturesSettings) -> Void
    let updateExperimental: (@escaping (ExperimentalUISettings) -> ExperimentalUISettings) -> Void
    let openGroupNoiseMode: () -> Void
    let setOnDeviceTranscription: (Bool) -> Void
    let setTranscriptionEngine: (TranscriptionEngineChoice) -> Void
    let toggleTranscriptionLanguage: (String) -> Void
    let downloadTranscriptionLanguages: () -> Void
    let setBotWidgets: (Bool) -> Void

    init(updateFeatures: @escaping (@escaping (NanogramFeaturesSettings) -> NanogramFeaturesSettings) -> Void, updateExperimental: @escaping (@escaping (ExperimentalUISettings) -> ExperimentalUISettings) -> Void, setOnDeviceTranscription: @escaping (Bool) -> Void = { _ in }, setTranscriptionEngine: @escaping (TranscriptionEngineChoice) -> Void = { _ in }, toggleTranscriptionLanguage: @escaping (String) -> Void = { _ in }, downloadTranscriptionLanguages: @escaping () -> Void = {}, setBotWidgets: @escaping (Bool) -> Void = { _ in }, openGroupNoiseMode: @escaping () -> Void) {
        self.updateFeatures = updateFeatures
        self.updateExperimental = updateExperimental
        self.openGroupNoiseMode = openGroupNoiseMode
        self.setOnDeviceTranscription = setOnDeviceTranscription
        self.setTranscriptionEngine = setTranscriptionEngine
        self.toggleTranscriptionLanguage = toggleTranscriptionLanguage
        self.downloadTranscriptionLanguages = downloadTranscriptionLanguages
        self.setBotWidgets = setBotWidgets
    }
}

/// Settings ▸ Nanogram Features ▸ Bot Widgets as shown (owner, 2026-12-02). Values only.
struct NanogramBotWidgetsScreenState: Equatable {
    /// The user's switch (`MessageWidgetLocalSettings.widgetsEnabled()`), off by default.
    var on: Bool
    /// This build and device have the runtime extension (`MessageWidgetIsolation.extensionAvailable`), the only place
    /// widgets run. Without it the switch is still shown and works, and the footer says widgets can't run here.
    var available: Bool

    static let initial = NanogramBotWidgetsScreenState(on: false, available: true)
}

/// Settings ▸ Nanogram Features ▸ Voice Transcription as shown (the owner's design of 2026-12-02). Values only.
struct NanogramTranscriptionScreenState: Equatable {
    struct Language: Equatable {
        let code: String
        let name: String
        let chosen: Bool
        let engine: TranscriptionEngine?
        let state: TranscriptionLanguageState
    }

    /// `SpeechRecognitionSettings`' switch (shared with Data and Storage ▸ Transcription).
    var onDevice: Bool
    /// The server's model list, a device that runs it and no killswitch: on-device transcription can run here.
    var available: Bool
    var engine: TranscriptionEngineChoice
    var languages: [Language]
    var showsServerButton: Bool
    /// Apple's limit of reserved languages, when a language hit it.
    var reservedLimit: Int?
    /// The size of the pack that writes English, Russian and Ukrainian, from the server's list (nil: not listed).
    var sharedPackMegabytes: Int? = nil

    static let initial = NanogramTranscriptionScreenState(onDevice: true, available: true, engine: .automatic, languages: [], showsServerButton: true, reservedLimit: nil)

    /// A chosen language whose models aren't all on the device (nor downloading), or whose download failed.
    var hasChosenToDownload: Bool {
        return self.languages.contains(where: { $0.chosen && ($0.state == .notDownloaded || $0.state == .failed) })
    }

    /// A row's subtitle: a state, never an action (the row's tap chooses the language; "Download Chosen Languages" is
    /// the action). The review of 2026-12-02: "Download" under a chosen row read as a button and the tap unchose it.
    static func stateText(_ language: Language) -> String {
        let engine: String
        switch language.engine {
        case .tinyasr?:
            engine = "Telegram's model"
        case .apple?:
            engine = "Apple's model"
        case nil:
            return "Not available on this phone"
        }
        switch language.state {
        case .downloaded:
            return "\(engine) · Downloaded"
        case .notDownloaded:
            return language.chosen ? "\(engine) · Not downloaded yet" : "\(engine) · Downloads when chosen"
        case let .downloading(progress):
            return "\(engine) · Downloading \(Int((progress * 100.0).rounded(.down)))%"
        case .unavailable:
            return "Not available on this phone"
        case .limitReached:
            return "\(engine) · Apple's language limit reached"
        case .failed:
            return "\(engine) · Couldn't download"
        }
    }
}

private enum NanogramFeaturesSection: Int32 {
    case search
    case news
    case links
    case onDevice
    case calls
    case widgets
    case botWidgets
    case voice
    case transcription
    case transcriptionEngine
    case transcriptionLanguages
    case transcriptionServer
}

private func nanogramGroupNoiseModeTitle(_ mode: Int32) -> String {
    switch mode {
    case 1:
        return "WebRTC only"
    case 2:
        return "RNNoise only"
    default:
        return "Both"
    }
}

enum NanogramFeaturesEntry: ItemListNodeEntry {
    case searchHeader
    case searchOperators(Bool)
    case searchFooter

    case newsHeader
    case news(Bool)
    case newsFooter

    case linksHeader
    case stripTracking(Bool)
    case confirmTelegramLinks(Bool)
    case linksFooter

    case onDeviceHeader
    case onDeviceTranslation(Bool)
    case onDeviceFooter

    case callsHeader
    case callsSystemNoiseSuppression(Bool)
    case callsAdvancedDucking(Bool)
    case callsGroupNoiseMode(Int32)
    case callsThermalVideoLadder(Bool)
    case callsFooter

    case widgetsHeader
    case glanceables(Bool)
    case widgetsFooter

    case botWidgetsHeader
    case botWidgets(Bool)
    case botWidgetsFooter(available: Bool)

    case voiceHeader
    case voiceEnhancement(Bool)
    case voiceFooter

    case transcriptionHeader
    case transcriptionOnDevice(Bool)
    case transcriptionFooter(String)
    case transcriptionEngineHeader
    case transcriptionEngine(TranscriptionEngineChoice, checked: Bool)
    case transcriptionEngineFooter
    case transcriptionLanguagesHeader
    case transcriptionLanguage(index: Int32, NanogramTranscriptionScreenState.Language)
    case transcriptionDownload
    case transcriptionLanguagesFooter(String)
    case transcriptionServerButton(Bool)
    case transcriptionServerFooter

    var section: ItemListSectionId {
        switch self {
        case .searchHeader, .searchOperators, .searchFooter:
            return NanogramFeaturesSection.search.rawValue
        case .newsHeader, .news, .newsFooter:
            return NanogramFeaturesSection.news.rawValue
        case .linksHeader, .stripTracking, .confirmTelegramLinks, .linksFooter:
            return NanogramFeaturesSection.links.rawValue
        case .onDeviceHeader, .onDeviceTranslation, .onDeviceFooter:
            return NanogramFeaturesSection.onDevice.rawValue
        case .callsHeader, .callsSystemNoiseSuppression, .callsAdvancedDucking, .callsGroupNoiseMode, .callsThermalVideoLadder, .callsFooter:
            return NanogramFeaturesSection.calls.rawValue
        case .widgetsHeader, .glanceables, .widgetsFooter:
            return NanogramFeaturesSection.widgets.rawValue
        case .botWidgetsHeader, .botWidgets, .botWidgetsFooter:
            return NanogramFeaturesSection.botWidgets.rawValue
        case .voiceHeader, .voiceEnhancement, .voiceFooter:
            return NanogramFeaturesSection.voice.rawValue
        case .transcriptionHeader, .transcriptionOnDevice, .transcriptionFooter:
            return NanogramFeaturesSection.transcription.rawValue
        case .transcriptionEngineHeader, .transcriptionEngine, .transcriptionEngineFooter:
            return NanogramFeaturesSection.transcriptionEngine.rawValue
        case .transcriptionLanguagesHeader, .transcriptionLanguage, .transcriptionDownload, .transcriptionLanguagesFooter:
            return NanogramFeaturesSection.transcriptionLanguages.rawValue
        case .transcriptionServerButton, .transcriptionServerFooter:
            return NanogramFeaturesSection.transcriptionServer.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .searchHeader:
            return 0
        case .searchOperators:
            return 1
        case .searchFooter:
            return 2
        case .newsHeader:
            return 3
        case .news:
            return 4
        case .newsFooter:
            return 5
        case .linksHeader:
            return 10
        case .stripTracking:
            return 11
        case .confirmTelegramLinks:
            return 12
        case .linksFooter:
            return 13
        case .onDeviceHeader:
            return 15
        case .onDeviceTranslation:
            return 17
        case .onDeviceFooter:
            return 18
        case .callsHeader:
            return 20
        case .callsSystemNoiseSuppression:
            return 21
        case .callsAdvancedDucking:
            return 22
        case .callsGroupNoiseMode:
            return 23
        case .callsThermalVideoLadder:
            return 24
        case .callsFooter:
            return 25
        case .widgetsHeader:
            return 30
        case .glanceables:
            return 31
        case .widgetsFooter:
            return 32
        case .botWidgetsHeader:
            return 35
        case .botWidgets:
            return 36
        case .botWidgetsFooter:
            return 37
        case .voiceHeader:
            return 40
        case .voiceEnhancement:
            return 41
        case .voiceFooter:
            return 42
        case .transcriptionHeader:
            return 50
        case .transcriptionOnDevice:
            return 51
        case .transcriptionFooter:
            return 52
        case .transcriptionEngineHeader:
            return 60
        case let .transcriptionEngine(choice, _):
            return 61 + choice.rawValue
        case .transcriptionEngineFooter:
            return 69
        case .transcriptionLanguagesHeader:
            return 70
        case let .transcriptionLanguage(index, _):
            return 100 + index
        case .transcriptionDownload:
            return 900
        case .transcriptionLanguagesFooter:
            return 901
        case .transcriptionServerButton:
            return 910
        case .transcriptionServerFooter:
            return 911
        }
    }

    static func <(lhs: NanogramFeaturesEntry, rhs: NanogramFeaturesEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        guard let arguments = arguments as? NanogramFeaturesControllerArguments else {
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "", sectionId: self.section)
        }
        switch self {
        case .searchHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "SEARCH", sectionId: self.section)
        case let .searchOperators(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Search Operators", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.searchOperators = value
                    return settings
                }
            })
        case .searchFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Narrow a search inside a chat. Operators: from:@name, before:2026-11-01, after:2026-11-01, date:today, type:photo (also video, file, link, voice, music, gif, round, poll, pinned). Anything else stays ordinary search text."), sectionId: self.section)
        case .newsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "NEWS", sectionId: self.section)
        case let .news(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "News", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.news = value
                    return settings
                }
            })
        case .newsFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("On by default. Shows the News tab to every account. When off, the News tab and Add to News are hidden, nothing is requested from or reported to Telegram's News, and News does no work in the background. What News already saved on this phone is kept, and comes back when you turn it on."), sectionId: self.section)
        case .linksHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "LINKS", sectionId: self.section)
        case let .stripTracking(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Remove Tracking from Links", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.stripTrackingParameters = value
                    return settings
                }
            })
        case let .confirmTelegramLinks(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Confirm Telegram Links", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.confirmTelegramLinks = value
                    return settings
                }
            })
        case .linksFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Removes tracking parameters such as utm_source and fbclid when you open or copy a link. The text of messages you send is never changed. Confirm Telegram Links asks before a t.me or tg:// link opens."), sectionId: self.section)
        case .onDeviceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "ON-DEVICE", sectionId: self.section)
        case let .onDeviceTranslation(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "On-Device Translation", text: "Messages, polls and voice transcriptions in a translated chat are translated on this phone with Apple's Translation, and their text is not sent to Telegram for it. The first use of a language pair asks to download a language model of about 50-100 MB. If you cancel the download, the text stays untranslated. When off, Telegram's own translation is used.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.onDeviceTranslation = value
                    return settings
                }
            })
        case .onDeviceFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Off by default. With it on, nothing falls back to Telegram's servers for translation. Rich-text messages are not translated while it is on, and the Translate action in the message menu can still use Telegram. Voice transcription has its own section below."), sectionId: self.section)
        case .callsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "CALLS", sectionId: self.section)
        case let .callsSystemNoiseSuppression(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "System Noise Suppression", text: "Lets the system voice-processing unit do all noise suppression and drops the extra software one. Applies to the next call.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateExperimental { settings in
                    var settings = settings
                    settings.callsSystemNoiseSuppression = value
                    return settings
                }
            })
        case let .callsAdvancedDucking(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Advanced Ducking", text: "Other audio is lowered only while someone speaks, and only a little. Applies to the next call.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateExperimental { settings in
                    var settings = settings
                    settings.callsAdvancedDucking = value
                    return settings
                }
            })
        case let .callsGroupNoiseMode(value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Group Noise Suppression", label: nanogramGroupNoiseModeTitle(value), sectionId: self.section, style: .blocks, action: {
                arguments.openGroupNoiseMode()
            })
        case let .callsThermalVideoLadder(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Thermal Video Limits", text: "When the phone is hot, the outgoing camera video gets smaller and slower. Applies at once.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateExperimental { settings in
                    var settings = settings
                    settings.callsThermalVideoLadder = value
                    return settings
                }
            })
        case .callsFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Group Noise Suppression chooses which noise suppressors run in group calls (default: RNNoise only). Applies to the next group call."), sectionId: self.section)
        case .widgetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "WIDGETS AND SHORTCUTS", sectionId: self.section)
        case let .glanceables(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Widgets, Live Activities, Shortcuts", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateExperimental { settings in
                    var settings = settings
                    settings.nanogramGlanceables = value
                    return settings
                }
            })
        case .widgetsFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Turns on the chats widget (small and Lock Screen), the Saved Messages control, Live Activities for live location and calls without CallKit, and the Shortcuts actions. Chat names show only while the app is unlocked and, on the Lock Screen, only if names are allowed in notification settings."), sectionId: self.section)
        case .botWidgetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: presentationData.strings.NanogramFeatures_BotWidgets_Header, sectionId: self.section)
        case let .botWidgets(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: presentationData.strings.NanogramFeatures_BotWidgets_Switch, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.setBotWidgets(value)
            })
        case let .botWidgetsFooter(available):
            var text = presentationData.strings.NanogramFeatures_BotWidgets_Info
            if !available {
                text += " " + presentationData.strings.NanogramFeatures_BotWidgets_Unavailable
            }
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .voiceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "VOICE MESSAGES", sectionId: self.section)
        case let .voiceEnhancement(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Enhance voice messages", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.voiceEnhancement = value
                    return settings
                }
            })
        case .voiceFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Cleans up the voice in voice messages while they play, using Opus speech enhancement on this phone. Uses a little more battery during playback. Applies from the next message you play. Off by default."), sectionId: self.section)
        case .transcriptionHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "VOICE TRANSCRIPTION", sectionId: self.section)
        case let .transcriptionOnDevice(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "On-Device Transcription", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.setOnDeviceTranscription(value)
            })
        case let .transcriptionFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .transcriptionEngineHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "ENGINE", sectionId: self.section)
        case let .transcriptionEngine(choice, checked):
            let title: String
            switch choice {
            case .automatic:
                title = "Automatic"
            case .appleFirst:
                title = "Apple First"
            }
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.setTranscriptionEngine(choice)
            })
        case .transcriptionEngineFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("The app first hears which language a message is in; your phone's language is never assumed. Automatic writes it with Telegram's on-device model for that language, or Apple's when Telegram has none. Apple First uses Apple's on-device recognizer where it has the language, and Telegram's model for the rest. Each language below shows which model it uses on this phone."), sectionId: self.section)
        case .transcriptionLanguagesHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "LANGUAGES", sectionId: self.section)
        case let .transcriptionLanguage(_, language):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: language.name, subtitle: NanogramTranscriptionScreenState.stateText(language), style: .left, checked: language.chosen, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.toggleTranscriptionLanguage(language.code)
            })
        case .transcriptionDownload:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Download Chosen Languages", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.downloadTranscriptionLanguages()
            })
        case let .transcriptionLanguagesFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .transcriptionServerButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Show \u{201C}Transcribe on Server\u{201D} Button", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.transcribeOnServerButton = value
                    return settings
                }
            })
        case .transcriptionServerFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Under an on-device transcription, or where the phone couldn't make one, \u{201C}Transcribe on Telegram Server\u{201D} asks Telegram to transcribe that message instead, with Premium or the free transcriptions of the week (the count is shown once Telegram has said it). It stands out when the on-device text may be wrong. It is never offered in secret chats, and nothing is asked of Telegram unless you tap it."), sectionId: self.section)
        }
    }
}

func nanogramFeaturesControllerEntries(features: NanogramFeaturesSettings, experimental: ExperimentalUISettings, transcription: NanogramTranscriptionScreenState = .initial, botWidgets: NanogramBotWidgetsScreenState = .initial) -> [NanogramFeaturesEntry] {
    var entries: [NanogramFeaturesEntry] = []
    entries.append(.searchHeader)
    entries.append(.searchOperators(features.searchOperators))
    entries.append(.searchFooter)

    entries.append(.newsHeader)
    entries.append(.news(features.news))
    entries.append(.newsFooter)

    entries.append(.linksHeader)
    entries.append(.stripTracking(features.stripTrackingParameters))
    entries.append(.confirmTelegramLinks(features.confirmTelegramLinks))
    entries.append(.linksFooter)

    entries.append(.onDeviceHeader)
    entries.append(.onDeviceTranslation(features.onDeviceTranslation))
    entries.append(.onDeviceFooter)

    entries.append(.callsHeader)
    entries.append(.callsSystemNoiseSuppression(experimental.callsSystemNoiseSuppression))
    entries.append(.callsAdvancedDucking(experimental.callsAdvancedDucking))
    entries.append(.callsGroupNoiseMode(experimental.callsGroupNoiseMode))
    entries.append(.callsThermalVideoLadder(experimental.callsThermalVideoLadder))
    entries.append(.callsFooter)

    entries.append(.widgetsHeader)
    entries.append(.glanceables(experimental.nanogramGlanceables))
    entries.append(.widgetsFooter)

    // Shown whatever the state (App Review 5.6): without the extension the footer says widgets can't run here.
    entries.append(.botWidgetsHeader)
    entries.append(.botWidgets(botWidgets.on))
    entries.append(.botWidgetsFooter(available: botWidgets.available))

    entries.append(.voiceHeader)
    entries.append(.voiceEnhancement(features.voiceEnhancement))
    entries.append(.voiceFooter)

    entries.append(contentsOf: nanogramTranscriptionEntries(transcription))
    return entries
}

/// Voice Transcription: every option is shown, whatever the state (App Review 5.6).
func nanogramTranscriptionEntries(_ state: NanogramTranscriptionScreenState) -> [NanogramFeaturesEntry] {
    var entries: [NanogramFeaturesEntry] = []
    entries.append(.transcriptionHeader)
    entries.append(.transcriptionOnDevice(state.onDevice))
    var footer = "Voice and video messages are turned into text on this phone, with or without Premium, and the audio isn't sent anywhere for it. Turning this on downloads the language detector and the models of the languages chosen below. Off, Transcribe uses Telegram's server (Premium, or the free transcriptions of the week)."
    if !state.available {
        footer += " On-device transcription isn't available on this phone right now: Transcribe says so, and nothing is downloaded or sent to Telegram unless you tap \u{201C}Transcribe on Telegram Server\u{201D}."
    }
    entries.append(.transcriptionFooter(footer))

    entries.append(.transcriptionEngineHeader)
    entries.append(.transcriptionEngine(.automatic, checked: state.engine == .automatic))
    entries.append(.transcriptionEngine(.appleFirst, checked: state.engine == .appleFirst))
    entries.append(.transcriptionEngineFooter)

    entries.append(.transcriptionLanguagesHeader)
    for (index, language) in state.languages.enumerated() {
        entries.append(.transcriptionLanguage(index: Int32(clamping: index), language))
    }
    if state.onDevice && state.available && state.hasChosenToDownload {
        entries.append(.transcriptionDownload)
    }
    var languagesFooter = "Tap a language to choose it. Choosing a language, or Download Chosen Languages, downloads its models now; another language downloads the first time a message needs it."
    if let packMegabytes = state.sharedPackMegabytes {
        languagesFooter += " English, Russian and Ukrainian share one model of about \(packMegabytes) MB."
    }
    languagesFooter += " When the language detector isn't on the phone yet, the first chosen language is used."
    if state.languages.contains(where: { $0.chosen && $0.state == .failed }) {
        languagesFooter += " A download failed: tap Download Chosen Languages to try again."
    }
    if let limit = state.reservedLimit {
        languagesFooter += " Apple's recognizer can keep \(limit) languages on this phone: turn off a language that uses Apple's model to add another."
    }
    entries.append(.transcriptionLanguagesFooter(languagesFooter))

    entries.append(.transcriptionServerButton(state.showsServerButton))
    entries.append(.transcriptionServerFooter)
    return entries
}

/// The screen's Voice Transcription state from the settings, the downloads and what is on the device. Main queue.
func nanogramTranscriptionScreenState(context: AccountContext, features: NanogramFeaturesSettings, speech: SpeechRecognitionSettings, downloads: NanogramTranscriptionDownloads.State, languageName: (String) -> String) -> NanogramTranscriptionScreenState {
    let choice = TranscriptionEngineChoice(rawValue: features.transcriptionEngine) ?? .automatic
    let packLanguages = NanogramTranscriptionDownloads.packLanguages
    let apple = downloads.appleLanguages ?? .none
    let available = nanogramOnDeviceTranscriptionAvailable(context: context)
    let codes = TranscriptionLanguageList.languages(chosen: features.transcriptionLanguages, packLanguages: packLanguages, apple: apple, name: languageName)
    // What is on the device comes from `downloads` (read off the main queue when the files change): nothing here asks
    // the library per row.
    let languages = codes.map { code -> NanogramTranscriptionScreenState.Language in
        let engine = TranscriptionEngineRouting.engines(for: code, choice: choice, packLanguages: packLanguages, apple: apple).first
        let state = TranscriptionLanguageState.state(engine: engine, available: available, tinyasrReady: downloads.tinyasrReady.contains(code), appleInstalled: downloads.appleInstalled.contains(code), languageIdentifierReady: downloads.languageIdentifierReady, progress: downloads.progress[code], identifierProgress: downloads.identifierProgress, limitReached: downloads.limitReached.contains(code), failed: downloads.failed.contains(code))
        return NanogramTranscriptionScreenState.Language(code: code, name: languageName(code), chosen: features.transcriptionLanguages.contains(code), engine: available ? engine : nil, state: state)
    }
    var state = NanogramTranscriptionScreenState(
        onDevice: speech.transcribesLocally(isPremium: context.isPremium),
        available: available,
        engine: choice,
        languages: languages,
        showsServerButton: features.transcribeOnServerButton,
        reservedLimit: downloads.limitReached.isEmpty ? nil : downloads.reservedLimit
    )
    if let size = ChatInputDictationModels.catalog.pack(for: "uk")?.size, size > 0 {
        state.sharedPackMegabytes = Int((Double(size) / 1_000_000.0).rounded())
    }
    return state
}

/// On-device transcription can run on this phone now: the server's model list, a device that runs tinyasr, and no
/// dictation killswitch (`NanogramOnDeviceGate` without the switch). When it can't, the screen downloads nothing.
func nanogramOnDeviceTranscriptionAvailable(context: AccountContext) -> Bool {
    return ChatInputDictationModels.isAvailable && DictationDeviceCapability.supportsTinyASR && context.getAppConfigValue(ChatInputDictationModels.killswitchKey) == nil
}

public func nanogramFeaturesController(context: AccountContext) -> ViewController {
    var presentControllerImpl: ((ViewController) -> Void)?

    let accountManager = context.sharedContext.accountManager
    // The bot widgets switch lives in UserDefaults (`MessageWidgetLocalSettings`), not in the shared data below.
    let botWidgetsOn = ValuePromise<Bool>(MessageWidgetLocalSettings.widgetsEnabled(), ignoreRepeated: true)
    let arguments = NanogramFeaturesControllerArguments(
        updateFeatures: { f in
            let _ = updateNanogramFeaturesSettingsInteractively(accountManager: accountManager, f).start()
        },
        updateExperimental: { f in
            let _ = updateExperimentalUISettingsInteractively(accountManager: accountManager, f).start()
        },
        setOnDeviceTranscription: { value in
            let _ = updateSpeechRecognitionSettingsInteractively(accountManager: accountManager, { settings in
                return settings.settingOnDeviceTranscription(value)
            }).start()
            if value && nanogramOnDeviceTranscriptionAvailable(context: context) {
                // Turned on: what the chosen languages need downloads now, with its progress on the rows.
                let features = NanogramFeaturesSettings.current.with { $0 }
                NanogramTranscriptionDownloads.shared.prepare(languages: features.transcriptionLanguages, choice: TranscriptionEngineChoice(rawValue: features.transcriptionEngine) ?? .automatic)
            }
        },
        setTranscriptionEngine: { choice in
            let _ = (updateNanogramFeaturesSettingsInteractively(accountManager: accountManager, { settings in
                var settings = settings
                settings.transcriptionEngine = choice.rawValue
                return settings
            })
            |> deliverOnMainQueue).start(completed: {
                let features = NanogramFeaturesSettings.current.with { $0 }
                NanogramTranscriptionDownloads.shared.refresh(choice: choice, languages: features.transcriptionLanguages)
                if ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium) && nanogramOnDeviceTranscriptionAvailable(context: context) {
                    NanogramTranscriptionDownloads.shared.prepare(languages: features.transcriptionLanguages, choice: choice)
                }
            })
        },
        toggleTranscriptionLanguage: { language in
            let features = NanogramFeaturesSettings.current.with { $0 }
            let choice = TranscriptionEngineChoice(rawValue: features.transcriptionEngine) ?? .automatic
            let wasChosen = features.transcriptionLanguages.contains(language)
            let _ = updateNanogramFeaturesSettingsInteractively(accountManager: accountManager, { settings in
                var settings = settings
                settings.transcriptionLanguages = TranscriptionLanguageList.toggling(language, in: settings.transcriptionLanguages)
                return settings
            }).start()
            if wasChosen {
                NanogramTranscriptionDownloads.shared.release(language: language)
            } else if ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium) && nanogramOnDeviceTranscriptionAvailable(context: context) {
                // Chosen: its model downloads now (an explicit tap: on any network).
                NanogramTranscriptionDownloads.shared.prepare(languages: [language], choice: choice)
                // Apple's install state of the newly chosen row (only chosen rows are read).
                NanogramTranscriptionDownloads.shared.refresh(choice: choice, languages: TranscriptionLanguageList.toggling(language, in: features.transcriptionLanguages))
            }
        },
        downloadTranscriptionLanguages: {
            guard nanogramOnDeviceTranscriptionAvailable(context: context) else {
                return
            }
            let features = NanogramFeaturesSettings.current.with { $0 }
            NanogramTranscriptionDownloads.shared.prepare(languages: features.transcriptionLanguages, choice: TranscriptionEngineChoice(rawValue: features.transcriptionEngine) ?? .automatic)
        },
        setBotWidgets: { value in
            // Posts `MessageWidgetAvailability`'s change: open chats lay their widget messages out again.
            MessageWidgetLocalSettings.setWidgetsEnabled(value)
            botWidgetsOn.set(value)
        },
        openGroupNoiseMode: {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let actionSheet = ActionSheetController(presentationData: presentationData)
            var items: [ActionSheetItem] = [
                ActionSheetTextItem(title: "Which noise suppressors run in group calls. Default: RNNoise only. Applies to the next group call.")
            ]
            for mode in [Int32(0), Int32(1), Int32(2)] {
                items.append(ActionSheetButtonItem(title: nanogramGroupNoiseModeTitle(mode), color: .accent, action: { [weak actionSheet] in
                    actionSheet?.dismissAnimated()
                    let _ = updateExperimentalUISettingsInteractively(accountManager: accountManager, { settings in
                        var settings = settings
                        settings.callsGroupNoiseMode = mode
                        return settings
                    }).start()
                }))
            }
            actionSheet.setItemGroups([
                ActionSheetItemGroup(items: items),
                ActionSheetItemGroup(items: [
                    ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                    })
                ])
            ])
            presentControllerImpl?(actionSheet)
        }
    )

    // Apple's languages and which of them are on the phone: read once now (no polling); the rows follow the downloads.
    let openingFeatures = NanogramFeaturesSettings.current.with { $0 }
    NanogramTranscriptionDownloads.shared.refresh(choice: TranscriptionEngineChoice(rawValue: openingFeatures.transcriptionEngine) ?? .automatic, languages: openingFeatures.transcriptionLanguages)
    let filesChanged: Signal<Void, NoError> = .single(Void()) |> then(ChatInputDictationModels.filesChanged)

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings, ApplicationSpecificSharedDataKeys.experimentalUISettings, ApplicationSpecificSharedDataKeys.speechRecognitionSettings]),
        NanogramTranscriptionDownloads.shared.state,
        filesChanged,
        botWidgetsOn.get()
    )
    |> map { presentationData, sharedData, downloads, _, botWidgetsValue -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let features = sharedData.entries[ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings]?.get(NanogramFeaturesSettings.self) ?? NanogramFeaturesSettings.defaultSettings
        let experimental = sharedData.entries[ApplicationSpecificSharedDataKeys.experimentalUISettings]?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
        let speech = sharedData.entries[ApplicationSpecificSharedDataKeys.speechRecognitionSettings]?.get(SpeechRecognitionSettings.self) ?? SpeechRecognitionSettings.defaultSettings
        let nameLocale = Locale(identifier: presentationData.strings.baseLanguageCode)
        let transcription = nanogramTranscriptionScreenState(context: context, features: features, speech: speech, downloads: downloads, languageName: { code in
            guard let name = nameLocale.localizedString(forLanguageCode: code), !name.isEmpty else {
                return code
            }
            return name.prefix(1).uppercased() + name.dropFirst()
        })

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("Nanogram Features"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: nanogramFeaturesControllerEntries(features: features, experimental: experimental, transcription: transcription, botWidgets: NanogramBotWidgetsScreenState(on: botWidgetsValue, available: MessageWidgetIsolation.extensionAvailable)), style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c in
        controller?.present(c, in: .window(.root))
    }
    return controller
}
