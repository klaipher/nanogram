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
import InAppPurchaseManager
import MessageWidget
import ChatInputDictation

final class NanogramFeaturesControllerArguments {
    let updateFeatures: (@escaping (NanogramFeaturesSettings) -> NanogramFeaturesSettings) -> Void
    let updateExperimental: (@escaping (ExperimentalUISettings) -> ExperimentalUISettings) -> Void
    let setBotWidgets: (Bool) -> Void

    init(updateFeatures: @escaping (@escaping (NanogramFeaturesSettings) -> NanogramFeaturesSettings) -> Void, updateExperimental: @escaping (@escaping (ExperimentalUISettings) -> ExperimentalUISettings) -> Void, setBotWidgets: @escaping (Bool) -> Void = { _ in }) {
        self.updateFeatures = updateFeatures
        self.updateExperimental = updateExperimental
        self.setBotWidgets = setBotWidgets
    }
}

/// Settings ▸ Nanogram Features ▸ Bot Widgets as shown (owner, 2026-12-02). Values only.
struct NanogramBotWidgetsScreenState: Equatable {
    /// The user's switch (`MessageWidgetLocalSettings.widgetsEnabled()`), off by default.
    var on: Bool
    /// This build runs widgets (not a store build) and this device has the runtime extension (`MessageWidgetIsolation.extensionAvailable`), the only place
    /// widgets run. Without it the whole Bot Widgets section is left out (no dead switch, 35aad95dc).
    var available: Bool

    static let initial = NanogramBotWidgetsScreenState(on: false, available: true)

    /// What the screen shows: the section needs the runtime extension and a build that runs widgets at all. A store
    /// build (App Store / TestFlight; owner, 2026-12-17) has no Bot Widgets section: no switch to turn widgets on.
    static func make(on: Bool, extensionAvailable: Bool, policy: StorePurchasePolicy) -> NanogramBotWidgetsScreenState {
        return NanogramBotWidgetsScreenState(on: on, available: extensionAvailable && policy.runsBotWidgets)
    }
}

/// Whether the Bot Widgets row exists in this build on this device (the screen's rule, for Settings search too).
func nanogramBotWidgetsAvailableInThisBuild() -> Bool {
    return NanogramBotWidgetsScreenState.make(on: false, extensionAvailable: MessageWidgetIsolation.extensionAvailable, policy: .current).available
}

private enum NanogramFeaturesSection: Int32 {
    case search
    case news
    case links
    case translation
    case widgets
    case botWidgets
    case voice
    case voiceTranscription
    case callVideoCodec
}

/// Settings ▸ Nanogram Features (its own section right after Chat Folders since 2026-12-15). The titles and footers
/// carry the Mac's words (the Mac's Settings ▸ Nanogram Features), in Title Case here. On-device transcription, its
/// languages and the model downloads are Settings ▸ Data and Storage ▸ Transcription (upstream's screen); the call audio
/// and video switches and the transcription engine are in Debug Settings.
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

    case translationHeader
    case onDeviceTranslation(Bool)
    case translationFooter

    case widgetsHeader
    case glanceables(Bool)
    case widgetsFooter

    case botWidgetsHeader
    case botWidgets(Bool)
    case botWidgetsFooter(available: Bool)

    case voiceHeader
    case voiceEnhancement(Bool)
    case voiceFooter

    case voiceTranscriptionHeader
    case transcriptionServerButton(Bool)
    /// `settingsRowOffered`: Data and Storage > Transcription exists on this device, so the footer may point at it.
    case transcriptionServerFooter(settingsRowOffered: Bool)

    case callVideoCodecHeader
    case callVideoCodec(NanogramCallVideoCodec, Bool)
    case callVideoCodecFooter

    var section: ItemListSectionId {
        switch self {
        case .searchHeader, .searchOperators, .searchFooter:
            return NanogramFeaturesSection.search.rawValue
        case .newsHeader, .news, .newsFooter:
            return NanogramFeaturesSection.news.rawValue
        case .linksHeader, .stripTracking, .confirmTelegramLinks, .linksFooter:
            return NanogramFeaturesSection.links.rawValue
        case .translationHeader, .onDeviceTranslation, .translationFooter:
            return NanogramFeaturesSection.translation.rawValue
        case .widgetsHeader, .glanceables, .widgetsFooter:
            return NanogramFeaturesSection.widgets.rawValue
        case .botWidgetsHeader, .botWidgets, .botWidgetsFooter:
            return NanogramFeaturesSection.botWidgets.rawValue
        case .voiceHeader, .voiceEnhancement, .voiceFooter:
            return NanogramFeaturesSection.voice.rawValue
        case .voiceTranscriptionHeader, .transcriptionServerButton, .transcriptionServerFooter:
            return NanogramFeaturesSection.voiceTranscription.rawValue
        case .callVideoCodecHeader, .callVideoCodec, .callVideoCodecFooter:
            return NanogramFeaturesSection.callVideoCodec.rawValue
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
        case .translationHeader:
            return 15
        case .onDeviceTranslation:
            return 17
        case .translationFooter:
            return 18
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
        case .voiceTranscriptionHeader:
            return 50
        case .transcriptionServerButton:
            return 51
        case .transcriptionServerFooter:
            return 52
        case .callVideoCodecHeader:
            return 60
        case let .callVideoCodec(codec, _):
            return 61 + codec.rawValue
        case .callVideoCodecFooter:
            return 70
        }
    }

    static func <(lhs: NanogramFeaturesEntry, rhs: NanogramFeaturesEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        guard let arguments = arguments as? NanogramFeaturesControllerArguments else {
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "", sectionId: self.section)
        }
        let strings = presentationData.strings
        switch self {
        case .searchHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Search_Header, sectionId: self.section)
        case let .searchOperators(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Search_Operators, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.searchOperators = value
                    return settings
                }
            })
        case .searchFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_Search_Info), sectionId: self.section)
        case .newsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_News_Header, sectionId: self.section)
        case let .news(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_News_Switch, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.news = value
                    return settings
                }
            })
        case .newsFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_News_Info), sectionId: self.section)
        case .linksHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Links_Header, sectionId: self.section)
        case let .stripTracking(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Links_StripTracking, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.stripTrackingParameters = value
                    return settings
                }
            })
        case let .confirmTelegramLinks(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Links_ConfirmTelegram, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.confirmTelegramLinks = value
                    return settings
                }
            })
        case .linksFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_Links_StripTrackingInfo + " " + strings.NanogramFeatures_Links_ConfirmTelegramInfo), sectionId: self.section)
        case .translationHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Translation_Header, sectionId: self.section)
        case let .onDeviceTranslation(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Translation_Switch, text: strings.NanogramFeatures_Translation_Text, value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.onDeviceTranslation = value
                    return settings
                }
            })
        case .translationFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_Translation_Info), sectionId: self.section)
        case .widgetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Widgets_Header, sectionId: self.section)
        case let .glanceables(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Widgets_Switch, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateExperimental { settings in
                    var settings = settings
                    settings.nanogramGlanceables = value
                    return settings
                }
            })
        case .widgetsFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_Widgets_Info), sectionId: self.section)
        case .botWidgetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_BotWidgets_Header, sectionId: self.section)
        case let .botWidgets(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_BotWidgets_Switch, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.setBotWidgets(value)
            })
        case let .botWidgetsFooter(available):
            var text = strings.NanogramFeatures_BotWidgets_Info
            if !available {
                text += " " + strings.NanogramFeatures_BotWidgets_Unavailable
            }
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .voiceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Voice_Header, sectionId: self.section)
        case let .voiceEnhancement(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Voice_Enhance, value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.voiceEnhancement = value
                    return settings
                }
            })
        case .voiceFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_Voice_EnhanceInfo), sectionId: self.section)
        case .voiceTranscriptionHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_Voice_TranscriptionHeader, sectionId: self.section)
        case let .transcriptionServerButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: strings.NanogramFeatures_Voice_ServerButton, value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.transcribeOnServerButton = value
                    return settings
                }
            })
        case let .transcriptionServerFooter(settingsRowOffered):
            return ItemListTextItem(presentationData: presentationData, text: .plain(nanogramTranscriptionServerFooterText(info: strings.NanogramFeatures_Voice_ServerButtonInfo, settingsPointer: strings.NanogramFeatures_Voice_ServerButtonSettingsPointer, settingsRowOffered: settingsRowOffered)), sectionId: self.section)
        case .callVideoCodecHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: strings.NanogramFeatures_CallVideoCodec_Header, sectionId: self.section)
        case let .callVideoCodec(codec, isSelected):
            let title: String
            switch codec {
            case .auto:
                title = strings.NanogramFeatures_CallVideoCodec_Auto
            case .saveBattery:
                title = strings.NanogramFeatures_CallVideoCodec_SaveBattery
            }
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .left, checked: isSelected, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateFeatures { settings in
                    var settings = settings
                    settings.callVideoCodec = codec
                    return settings
                }
            })
        case .callVideoCodecFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(strings.NanogramFeatures_CallVideoCodec_Info), sectionId: self.section)
        }
    }
}

/// The server button's footer. It sends the user to Data and Storage > Transcription only where that row exists
/// (`ChatInputDictationModels.isOfferedForMessages`); elsewhere it would point at nothing.
func nanogramTranscriptionServerFooterText(info: String, settingsPointer: String, settingsRowOffered: Bool) -> String {
    return settingsRowOffered ? info + " " + settingsPointer : info
}

func nanogramFeaturesControllerEntries(features: NanogramFeaturesSettings, experimental: ExperimentalUISettings, botWidgets: NanogramBotWidgetsScreenState = .initial, transcriptionSettingsOffered: Bool = true) -> [NanogramFeaturesEntry] {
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

    entries.append(.translationHeader)
    entries.append(.onDeviceTranslation(features.onDeviceTranslation))
    entries.append(.translationFooter)

    entries.append(.widgetsHeader)
    entries.append(.glanceables(experimental.nanogramGlanceables))
    entries.append(.widgetsFooter)

    // A configuration without the runtime extension has no bot widgets to switch, so it shows no row rather than a
    // switch that cannot work (App Review 5.6: no dead feature). Builds from `tg testflight` always embed it.
    if botWidgets.available {
        entries.append(.botWidgetsHeader)
        entries.append(.botWidgets(botWidgets.on))
        entries.append(.botWidgetsFooter(available: botWidgets.available))
    }

    entries.append(.voiceHeader)
    entries.append(.voiceEnhancement(features.voiceEnhancement))
    entries.append(.voiceFooter)

    entries.append(.voiceTranscriptionHeader)
    entries.append(.transcriptionServerButton(features.transcribeOnServerButton))
    entries.append(.transcriptionServerFooter(settingsRowOffered: transcriptionSettingsOffered))

    entries.append(.callVideoCodecHeader)
    entries.append(.callVideoCodec(.auto, features.callVideoCodec == .auto))
    entries.append(.callVideoCodec(.saveBattery, features.callVideoCodec == .saveBattery))
    entries.append(.callVideoCodecFooter)
    return entries
}

public func nanogramFeaturesController(context: AccountContext) -> ViewController {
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
        setBotWidgets: { value in
            // Posts `MessageWidgetAvailability`'s change: open chats lay their widget messages out again.
            MessageWidgetLocalSettings.setWidgetsEnabled(value)
            botWidgetsOn.set(value)
        }
    )

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings, ApplicationSpecificSharedDataKeys.experimentalUISettings]),
        botWidgetsOn.get()
    )
    |> map { presentationData, sharedData, botWidgetsValue -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let features = sharedData.entries[ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings]?.get(NanogramFeaturesSettings.self) ?? NanogramFeaturesSettings.defaultSettings
        let experimental = sharedData.entries[ApplicationSpecificSharedDataKeys.experimentalUISettings]?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(presentationData.strings.NanogramFeatures_Title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: nanogramFeaturesControllerEntries(features: features, experimental: experimental, botWidgets: NanogramBotWidgetsScreenState.make(on: botWidgetsValue, extensionAvailable: MessageWidgetIsolation.extensionAvailable, policy: .current), transcriptionSettingsOffered: ChatInputDictationModels.isOfferedForMessages(context: context)), style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    return ItemListController(context: context, state: signal)
}
