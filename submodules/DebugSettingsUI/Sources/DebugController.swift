import MessageWidget
import Foundation
import DiskWriteAccounting
import UIKit
import Display
import SwiftSignalKit
import MediaCapabilities
import TelegramCore
import MtProtoKit
import MessageUI
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import OverlayStatusController
import AccountContext
import AppBundle
import ZipArchive
import WebKit
import InAppPurchaseManager
import TelegramVoip
import ComponentFlow
import AlertComponent
import AlertCheckComponent
import WalletContext
import CpuProfiler
import CrashReporting
import ContextUI
import ChatMessageLocalTranscription
import ChatInputDictation
import ChatInputDictationEngine

private final class DebugControllerArguments {
    let sharedContext: SharedAccountContext
    let context: AccountContext?
    let presentController: (ViewController, ViewControllerPresentationArguments?) -> Void
    let pushController: (ViewController) -> Void
    let getRootController: () -> UIViewController?
    let getNavigationController: () -> NavigationController?
    
    init(sharedContext: SharedAccountContext, context: AccountContext?, presentController: @escaping (ViewController, ViewControllerPresentationArguments?) -> Void, pushController: @escaping (ViewController) -> Void, getRootController: @escaping () -> UIViewController?, getNavigationController: @escaping () -> NavigationController?) {
        self.sharedContext = sharedContext
        self.context = context
        self.presentController = presentController
        self.pushController = pushController
        self.getRootController = getRootController
        self.getNavigationController = getNavigationController
    }

    /// Where Debug Settings' Send Report starts (see `presentDebugLogExport`).
    var exportHost: DebugLogExportHost {
        return DebugLogExportHost(sharedContext: self.sharedContext, context: self.context, present: { [weak self] controller in
            self?.presentController(controller, nil)
        }, push: { [weak self] controller in
            self?.pushController(controller)
        }, rootViewController: { [weak self] in
            return self?.getRootController()
        })
    }
}

private extension ExperimentalUISettings.VideoMessageCameraMode {
    var debugTitle: String {
        switch self {
        case .legacy:
            return "Legacy"
        case .vga:
            return "VGA (640×480)"
        case .hdBilinear:
            return "HD · Bilinear"
        case .hdLanczos:
            return "HD · Lanczos"
        }
    }
}

private extension ExperimentalUISettings.StickerClock {
    var debugTitle: String {
        switch self {
        case .displayLink:
            return "Display link"
        case .timer:
            return "Timer"
        }
    }
}

private extension ExperimentalUISettings.StickerRendererMode {
    var debugTitle: String {
        switch self {
        case .cpu:
            return "CPU"
        case .gpuLarge:
            return "GPU for large"
        case .gpuAll:
            return "GPU for all"
        }
    }
}

private func debugGroupNoiseModeTitle(_ mode: Int32) -> String {
    switch mode {
    case 1:
        return "WebRTC only"
    case 2:
        return "RNNoise only"
    default:
        return "Both"
    }
}

/// After the transcription engine changed (picked, or put back by Reset Debug Settings): the chosen languages' install state
/// is read again, and what they need downloads when this phone transcribes on the device. `preparesDownloads` is that
/// condition; the two closures are the real downloads' in the app.
func debugApplyTranscriptionEngineChange(choice: TranscriptionEngineChoice, languages: [String], preparesDownloads: Bool, refresh: (TranscriptionEngineChoice, [String]) -> Void, prepare: ([String], TranscriptionEngineChoice) -> Void) {
    refresh(choice, languages)
    if preparesDownloads {
        prepare(languages, choice)
    }
}

private func debugRefreshTranscriptionDownloads(choice: TranscriptionEngineChoice, context: AccountContext?) {
    let features = NanogramFeaturesSettings.current.with { $0 }
    var preparesDownloads = false
    if let context, ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium), ChatInputDictationModels.isAvailable, DictationDeviceCapability.supportsTinyASR {
        preparesDownloads = true
    }
    debugApplyTranscriptionEngineChange(choice: choice, languages: features.transcriptionLanguages, preparesDownloads: preparesDownloads, refresh: { choice, languages in
        NanogramTranscriptionDownloads.shared.refresh(choice: choice, languages: languages)
    }, prepare: { languages, choice in
        NanogramTranscriptionDownloads.shared.prepare(languages: languages, choice: choice)
    })
}

private func debugTranscriptionEngineTitle(_ choice: TranscriptionEngineChoice) -> String {
    switch choice {
    case .automatic:
        return "Automatic"
    case .appleFirst:
        return "Apple First"
    }
}

private enum DebugControllerSection: Int32 {
    case appInfo
    case logs
    case simBinding
    case accounts
    case resetApp
    case sticker
    case experiments
    case streamsAndCalls
    case performance
    case translation
    case web
    case videoExperiments2
    case info
}

enum DebugControllerEntry: ItemListNodeEntry {
    case logsHeader(PresentationTheme)
    case logsInfo(PresentationTheme)
    case resetAppHeader(PresentationTheme)
    case experimentsHeader(PresentationTheme)
    case experimentsInfo
    case sendReport
    case logToFile(PresentationTheme, Bool)
    case logToConsole(PresentationTheme, Bool)
    case redactSensitiveData(PresentationTheme, Bool)
    case logNetworkDumps(PresentationTheme, Bool)
    case crashReports
    case keepChatNavigationStack(PresentationTheme, Bool)
    case skipReadHistory(PresentationTheme, Bool)
    case alwaysDisplayTyping(Bool)
    case crashOnSlowQueries(PresentationTheme, Bool)
    case crashOnMemoryPressure(PresentationTheme, Bool)
    case resetNotifications
    case resetDatabase(PresentationTheme)
    case resetDatabaseAndCache(PresentationTheme)
    case reindexUnread(PresentationTheme)
    case reindexCache
    case resetWebViewCache(PresentationTheme)
    case optimizeDatabase(PresentationTheme)
    case resetDebugSettings
    case fakeGlass(Bool)
    case inputDecEngineEditor(Bool)
    case forceListViewImplChatBackend(Bool)
    case springSendAnimation(Bool)
    case fakeWalletTransfers(Bool)
    case stickerRendererMode(ExperimentalUISettings.StickerRendererMode)
    case disableImageContentAnalysis(Bool)
    case disableLanguageRecognition(Bool)
    case enableVoipTcp(Bool)
    case coreListScrollTrace(Bool)
    case chatMediaEditorLegacy(Bool)
    case mediaGridLegacy(Bool)
    case sharedMediaGridLegacy(Bool)
    case storyLegacyVideoWriter(Bool)
    case chatLegacyVideoWriter(Bool)
    case chatSideListLegacy(Bool)
    case respectSystemMicrophone(Bool)
    case videoMessageCameraMode(ExperimentalUISettings.VideoMessageCameraMode)
    case videoMessageCloseFocus(Bool)
    case compressedEmojiCache(Bool)
    case checkSerializedData(Bool)
    case enableQuickReactionSwitch(Bool)
    case groupCallCustomEngine(Bool)
    case chatListLegacy(Bool)
    case settingsV2(Bool)
    case profileV2(Bool)
    case speechModels
    case concurrentAudioSession(Bool)
    case deleteLocalTranscriptions
    case callVideoDebugControls(Bool)
    case groupCallScreenShareAsCamera(Bool)
    case groupCallAv1ScreenSharing(Bool)
    case groupCallDredLoss(Int32?)
    case callDred(Bool?)
    case simBindingHeader
    case simPlanStatusCheck
    case simPlanStatusInfo
    case useLeanSyncCore(Bool?)
    case callsHeader(PresentationTheme)
    // Moved here from Settings > Nanogram Features (owner, 2026-12-15): same stored keys and defaults.
    case callsAdvancedDucking(Bool)
    case callsGroupNoiseMode(Int32)
    case callsThermalVideoLadder(Bool)
    case transcriptionEngine(Int32)
    case transcriptionEngineInfo
    case performanceHeader(PresentationTheme)
    case frameHitchLog(Bool)
    case stickerClock(ExperimentalUISettings.StickerClock)
    case stickerSurfaceContents(Bool)
    case videoStickerHardwareVP9(Bool)
    case gifHardwareDecode(Bool)
    case stickerMetalSurfaceOutput(Bool)
    case stickerMetalInt16Coefficients(Bool)
    case enableNetworkFramework(Bool)
    case enableNetworkExperiments(Bool)
    case rustMTProtoEngine(Bool)
    case networkEngineInfo(String)
    case versionInfo(PresentationTheme)
    case collectCpuProfile

    var section: ItemListSectionId {
        switch self {
        case .logsHeader, .logsInfo, .sendReport:
            return DebugControllerSection.logs.rawValue
        case .crashReports:
            return DebugControllerSection.logs.rawValue
        case .logToFile, .logToConsole, .redactSensitiveData, .logNetworkDumps:
            return DebugControllerSection.logs.rawValue
        case .resetAppHeader, .resetDatabase, .resetDatabaseAndCache, .resetNotifications, .reindexUnread, .reindexCache, .optimizeDatabase, .resetDebugSettings:
            return DebugControllerSection.resetApp.rawValue
        case .resetWebViewCache:
            return DebugControllerSection.web.rawValue
        case .experimentsHeader, .experimentsInfo, .keepChatNavigationStack, .skipReadHistory, .alwaysDisplayTyping, .crashOnSlowQueries, .crashOnMemoryPressure:
            return DebugControllerSection.experiments.rawValue
        case .compressedEmojiCache, .checkSerializedData, .enableQuickReactionSwitch, .fakeGlass, .inputDecEngineEditor, .forceListViewImplChatBackend, .coreListScrollTrace, .respectSystemMicrophone, .videoMessageCameraMode, .videoMessageCloseFocus, .groupCallCustomEngine:
            return DebugControllerSection.experiments.rawValue
        case .chatListLegacy, .settingsV2, .profileV2, .speechModels, .concurrentAudioSession, .deleteLocalTranscriptions, .callVideoDebugControls, .groupCallScreenShareAsCamera, .groupCallAv1ScreenSharing, .groupCallDredLoss, .callDred:
            return DebugControllerSection.experiments.rawValue
        case .simBindingHeader, .simPlanStatusCheck, .simPlanStatusInfo:
            return DebugControllerSection.simBinding.rawValue
        case .callsHeader, .callsAdvancedDucking, .callsGroupNoiseMode, .callsThermalVideoLadder, .transcriptionEngine, .transcriptionEngineInfo:
            return DebugControllerSection.streamsAndCalls.rawValue
        case .performanceHeader, .frameHitchLog, .stickerClock, .stickerSurfaceContents, .videoStickerHardwareVP9, .gifHardwareDecode, .stickerMetalSurfaceOutput, .stickerMetalInt16Coefficients:
            return DebugControllerSection.performance.rawValue
        case .springSendAnimation, .fakeWalletTransfers, .stickerRendererMode, .disableImageContentAnalysis, .disableLanguageRecognition, .enableVoipTcp, .chatMediaEditorLegacy, .mediaGridLegacy, .sharedMediaGridLegacy, .storyLegacyVideoWriter, .chatLegacyVideoWriter, .chatSideListLegacy:
            return DebugControllerSection.experiments.rawValue
        case .enableNetworkFramework, .enableNetworkExperiments, .rustMTProtoEngine, .networkEngineInfo, .useLeanSyncCore:
            return DebugControllerSection.videoExperiments2.rawValue
        case .versionInfo:
            return DebugControllerSection.appInfo.rawValue
        case .collectCpuProfile:
            return DebugControllerSection.logs.rawValue
        }
    }

    var stableId: Int {
        switch self {
        case .logsHeader:
            return -2
        case .logsInfo:
            return 15
        case .resetAppHeader:
            return 14
        case .experimentsHeader:
            return 17
        case .sendReport:
            return -1
        case .logToFile:
            return 10
        case .logToConsole:
            return 11
        case .redactSensitiveData:
            return 12
        case .logNetworkDumps:
            return 13
        case .crashReports:
            return 2
        case .resetWebViewCache:
            return 71
        case .keepChatNavigationStack:
            return 18
        case .skipReadHistory:
            return 19
        case .alwaysDisplayTyping:
            return 20
        case .forceListViewImplChatBackend:
            return 22
        case .coreListScrollTrace:
            // Takes the id of the removed C++ Lottie renderer switch, right after `forceListViewImplChatBackend`.
            return 23
        case .respectSystemMicrophone:
            return 24
        case .videoMessageCameraMode:
            return 25
        case .videoMessageCloseFocus:
            // Appended right after `videoMessageCameraMode` (moved from 26 to 25 to make room); see the
            // ordering note at `springSendAnimation`.
            return 26
        case .crashOnSlowQueries:
            return 28
        case .crashOnMemoryPressure:
            return 29
        case .resetNotifications:
            return 30
        case .resetDatabase:
            return 34
        case .resetDatabaseAndCache:
            return 35
        case .reindexUnread:
            return 38
        case .reindexCache:
            return 40
        case .optimizeDatabase:
            return 42
        case .resetDebugSettings:
            // Appended right after `optimizeDatabase`, last in its section (sortIndex 12).
            return 165
        case .fakeGlass:
            return 47
        case .inputDecEngineEditor:
            return 50
        case .compressedEmojiCache:
            // Appended right after `stickerRendererMode`, so the two GPU renderer settings sit
            // together; see the ordering note at `springSendAnimation`.
            return 76
        case .disableImageContentAnalysis:
            // Appended right after `compressedEmojiCache`, then the next three in this order.
            return 77
        case .disableLanguageRecognition:
            return 78
        case .enableVoipTcp:
            return 80
        case .chatMediaEditorLegacy:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 82
        case .mediaGridLegacy:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 83
        case .sharedMediaGridLegacy:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 84
        case .storyLegacyVideoWriter:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 85
        case .chatLegacyVideoWriter:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 86
        case .chatSideListLegacy:
            // Appended right after `enableVoipTcp` (81, retired, was the iPad display-link cap), in this order; see the ordering note at `springSendAnimation`.
            return 87
        // 88 and 89 (retired 2026-12-01, were "Message widgets" and "Message widgets: wallet": App Review 5.6; the user's
        // switch is Settings > Nanogram Features > Bot Widgets since 2026-12-02) followed `chatSideListLegacy`, then 150
        // and 151 (retired 2026-12-01, were "Stickers: parallel queues" and "GIF grid: parallel decode").
        case .experimentsInfo:
            // The experiments section's footer, after its last row (`callDred`, 123).
            return 166
        case .checkSerializedData:
            return 58
        case .enableQuickReactionSwitch:
            return 59
        // 60 (retired with upstream 13.5, was "Live Stream V2": upstream removed the setting).
        case .groupCallCustomEngine:
            // Upstream 13.5's rename of "Group calls: reference engine", same id.
            return 62
        case .chatListLegacy:
            // Upstream 13.5's rows from here to `callDred`, appended after `chatSideListLegacy` (87) in this order, with
            // upstream's ids where they are free here (91 was the removed `callsLivestreamHardwareDecoding`, so `profileV2` is 95).
            return 93
        case .settingsV2:
            return 94
        case .profileV2:
            return 95
        case .speechModels:
            return 96
        case .concurrentAudioSession:
            return 97
        case .deleteLocalTranscriptions:
            return 98
        case .callVideoDebugControls:
            return 114
        case .groupCallScreenShareAsCamera:
            return 115
        case .groupCallAv1ScreenSharing:
            return 121
        case .groupCallDredLoss:
            return 122
        case .callDred:
            return 123
        case .simBindingHeader:
            // Its own section (upstream 13.5), so these ids only order it inside itself.
            return 118
        case .simPlanStatusCheck:
            return 119
        case .simPlanStatusInfo:
            return 120
        case .useLeanSyncCore:
            // Appended right after `networkEngineInfo` (108), in the same section (upstream 13.5's id).
            return 116
        case .callsHeader:
            // The "Streams & Calls" section is its own section, so these ids only order it inside itself.
            return 90
        case .callsAdvancedDucking:
            return 171
        case .callsGroupNoiseMode:
            return 172
        case .callsThermalVideoLadder:
            return 173
        case .transcriptionEngine:
            // The engine picker is the last row of "Streams & Calls" (it was a section of its own for a moment).
            return 181
        case .transcriptionEngineInfo:
            return 182
        case .performanceHeader:
            // Its own section, so these ids only order it inside itself (ids of retired switches are not reused).
            return 137
        case .frameHitchLog:
            // Kept its id when the switches between it and the header were retired; see the ordering note at `springSendAnimation`.
            return 143
        case .stickerClock:
            // The render-strategy switches (2026-12-17), in the performance section after the hitch log, in this order.
            return 183
        case .stickerSurfaceContents:
            return 184
        case .videoStickerHardwareVP9:
            return 185
        case .gifHardwareDecode:
            return 186
        case .stickerMetalSurfaceOutput:
            return 187
        case .stickerMetalInt16Coefficients:
            return 188
        case .springSendAnimation:
            // ItemList asserts its entries are in strictly increasing order (`<`: section, then
            // `sortIndex`, which is the stableId here; ItemListControllerNode.swift), so an id must
            // match the position the entry is appended at, or the list traps at runtime inside its
            // own state closure. DebugControllerEntriesTests checks this for every combination.
            return 73
        case .fakeWalletTransfers:
            // Appended right after `springSendAnimation`; see the ordering note above.
            return 74
        case .stickerRendererMode:
            // Appended right after `fakeWalletTransfers`; see the ordering note above.
            return 75
        case .enableNetworkFramework:
            return 105
        case .enableNetworkExperiments:
            return 106
        case .rustMTProtoEngine:
            return 107
        case .networkEngineInfo:
            return 108
        case .versionInfo:
            return -4
        case .collectCpuProfile:
            return 111
        }
    }

    private var sortIndex: Int {
        switch self {
        case .collectCpuProfile: return 5
        case .resetAppHeader: return 0
        case .resetDatabase: return 2
        case .resetDatabaseAndCache: return 3
        case .resetNotifications: return 4
        case .reindexUnread: return 8
        case .reindexCache: return 10
        case .optimizeDatabase: return 11
        case .resetDebugSettings: return 12
        default: return self.stableId
        }
    }

    static func <(lhs: DebugControllerEntry, rhs: DebugControllerEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.sortIndex < rhs.sortIndex
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! DebugControllerArguments
        switch self {
        case .logsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "LOGS", sectionId: self.section)
        case .logsInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain("When enabled, your message text and other sensitive information are excluded from logs."), sectionId: self.section)
        case .simBindingHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "SIM BINDING", sectionId: self.section)
        case .simPlanStatusCheck:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "SIM Plan Check", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                presentSimPlanStatusCheck(context: context, present: { controller in
                    arguments.presentController(controller, nil)
                })
            })
        case .simPlanStatusInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Asks iOS whether this iPhone has an active mobile plan for your number, as India's SIM binding requires. iOS 27 or later."), sectionId: self.section)
        case .resetAppHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "RESET APP", sectionId: self.section)
        case .experimentsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "EXPERIMENTAL SETTINGS", sectionId: self.section)
        case .experimentsInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Developer diagnostics. Leave these at their defaults unless asked by support."), sectionId: self.section)
        case .callsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "STREAMS & CALLS", sectionId: self.section)
        case let .transcriptionEngine(value):
            let choice = TranscriptionEngineChoice(rawValue: value) ?? .automatic
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Voice Transcription Engine", label: debugTranscriptionEngineTitle(choice), sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "Which on-device model writes a voice or video message. Applies from the next message you transcribe.", parseMarkdown: false)
                ]
                for option in TranscriptionEngineChoice.allCases {
                    items.append(ActionSheetButtonItem(title: debugTranscriptionEngineTitle(option), color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let _ = (updateNanogramFeaturesSettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            settings.transcriptionEngine = option.rawValue
                            return settings
                        })
                        |> deliverOnMainQueue).start(completed: {
                            debugRefreshTranscriptionDownloads(choice: option, context: arguments.context)
                        })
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
                arguments.presentController(actionSheet, nil)
            })
        case .transcriptionEngineInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain("The app first hears which language a message is in; your phone's language is never assumed. Automatic writes it with Telegram's on-device model for that language, or Apple's when Telegram has none. Apple First uses Apple's on-device recognizer where it has the language, and Telegram's model for the rest. Default: Automatic."), sectionId: self.section)
        case .performanceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "PERFORMANCE", sectionId: self.section)
        case let .frameHitchLog(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Frame hitches: log with main-thread stacks", text: "While you scroll a chat, the chat list or any list, and while the keyboard opens or closes, every frame is timed. One \"Frame hitches\" line per scroll or keyboard animation (frames, hitches, hitch time, longest gap), followed by what the main thread was doing during its longest stalls (\"Frame hitch stack\"). Holds the screen at its top rate and samples the main thread while measuring, so use it only to collect logs. Turns itself off after 30 minutes and when the app goes to the background. Needs Log to File; send with Send Report. Default: off.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.frameHitchLog = value
                    return settings
                }).start()
            })
        case let .stickerClock(value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Stickers: clock", label: value.debugTitle, sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "What ticks animated stickers. Display link: one tick per screen refresh with a frame-rate hint, half rate in Low Power Mode and when the device is hot (default). Timer: the previous GCD timer, no hint. Takes effect at the next tick, for stickers that are playing too.")
                ]
                for mode in ExperimentalUISettings.StickerClock.allCases {
                    items.append(ActionSheetButtonItem(title: mode.debugTitle, color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            settings.stickerClock = mode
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
                arguments.presentController(actionSheet, nil)
            })
        case let .stickerSurfaceContents(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Stickers: IOSurface contents", text: "CPU-rendered stickers hand their frames to the layer as pooled IOSurfaces (same pixels and colour space as the image) instead of a new image each frame. Applies to stickers that start after the change; one that is already playing keeps its path until it is started again. Default: on.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.stickerSurfaceContents = value
                    return settings
                }).start()
            })
        case let .videoStickerHardwareVP9(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Video stickers: hardware VP9", text: "Video stickers (WebM) decode with the hardware VP9 decoder when the device has one. Off: libvpx on the CPU. Applies to stickers that start after the change. Default: on.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.videoStickerHardwareVP9 = value
                    return settings
                }).start()
            })
        case let .gifHardwareDecode(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "GIFs: hardware decode", text: "The GIF panel decodes large GIFs with the VideoToolbox hardware decoder. Off: FFmpeg software decoding. Applies to GIFs that start after the change. Default: on.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.gifHardwareDecode = value
                    return settings
                }).start()
            })
        case let .stickerMetalSurfaceOutput(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Stickers: Metal surface output", text: "Only with the GPU renderers. Metal frames go into pooled IOSurfaces encoded off the main thread, one command buffer per tick. Applies to stickers that start after the change. Default: off.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.stickerMetalSurfaceOutput = value
                    return settings
                }).start()
            })
        case let .stickerMetalInt16Coefficients(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Stickers: Metal Int16 coefficients", text: "Only with the GPU renderers. The Huffman decoder writes DCT coefficients as Int16, half the bytes. Applies to stickers that start after the change. Default: off.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.stickerMetalInt16Coefficients = value
                    return settings
                }).start()
            })
        case .sendReport:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Send Report", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                presentDebugLogExport(host: arguments.exportHost, prepare: debugReportPrepare(sharedContext: arguments.sharedContext, context: arguments.context))
            })
        case let .logToFile(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Log to File", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateLoggingSettings(accountManager: arguments.sharedContext.accountManager, {
                    $0.withUpdatedLogToFile(value)
                }).start()
            })
        case let .logToConsole(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Log to Console", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateLoggingSettings(accountManager: arguments.sharedContext.accountManager, {
                    $0.withUpdatedLogToConsole(value)
                }).start()
            })
        case .crashReports:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Crash Logs", label: "", sectionId: self.section, style: .blocks, action: {
                arguments.pushController(crashReportsController(sharedContext: arguments.sharedContext, context: arguments.context))
            })
        case let .redactSensitiveData(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Remove Sensitive Data", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateLoggingSettings(accountManager: arguments.sharedContext.accountManager, {
                    $0.withUpdatedRedactSensitiveData(value)
                }).start()
            })
        case let .logNetworkDumps(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Network protocol dumps", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateLoggingSettings(accountManager: arguments.sharedContext.accountManager, {
                    $0.withUpdatedLogNetworkDumps(value)
                }).start()
            })
        case let .keepChatNavigationStack(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Keep Chat Stack", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.keepChatNavigationStack = value
                    return settings
                }).start()
            })
        case let .skipReadHistory(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Skip read history", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.skipReadHistory = value
                    return settings
                }).start()
            })
        case let .alwaysDisplayTyping(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Show Typing", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.alwaysDisplayTyping = value
                    return settings
                }).start()
            })
        case let .crashOnSlowQueries(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Crash when slow", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.crashOnLongQueries = value
                    return settings
                }).start()
            })
        case let .crashOnMemoryPressure(_, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Memory overlay (MB in the corner)", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.crashOnMemoryPressure = value
                    return settings
                }).start()
            })
        case .resetNotifications:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Reset Notifications", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                UIApplication.shared.unregisterForRemoteNotifications()
                
                if let context = arguments.context {
                    let controller = textAlertController(context: context, title: nil, text: "Now restart the app", actions: [TextAlertAction(type: .genericAction, title: "OK", action: {})])
                    arguments.presentController(controller, nil)
                }
            })
        case .resetDatabase:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Clear Database", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                actionSheet.setItemGroups([ActionSheetItemGroup(items: [
                    ActionSheetTextItem(title: "All secret chats will be lost."),
                    ActionSheetButtonItem(title: "Clear Database", color: .destructive, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let databasePath = context.account.basePath + "/postbox/db"
                        let _ = try? FileManager.default.removeItem(atPath: databasePath)
                        exit(0)
                    }),
                    ]), ActionSheetItemGroup(items: [
                        ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                            actionSheet?.dismissAnimated()
                        })
                    ])])
                arguments.presentController(actionSheet, nil)
            })
        case .resetDatabaseAndCache:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Clear Database and Cache", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                actionSheet.setItemGroups([ActionSheetItemGroup(items: [
                    ActionSheetTextItem(title: "All secret chats will be lost."),
                    ActionSheetButtonItem(title: "Clear Database", color: .destructive, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let databasePath = context.account.basePath + "/postbox"
                        let _ = try? FileManager.default.removeItem(atPath: databasePath)
                        exit(0)
                    }),
                    ]), ActionSheetItemGroup(items: [
                        ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                            actionSheet?.dismissAnimated()
                        })
                    ])])
                arguments.presentController(actionSheet, nil)
            })
        case .reindexUnread:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Reindex Unread Counters", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let controller = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: nil))
                arguments.presentController(controller, nil)
                let _ = (context.engine.messages.debugReindexUnreadCounters()
                |> deliverOnMainQueue).start(completed: {
                    controller.dismiss()
                })
            })
        case .reindexCache:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Reindex Cache", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                
                var signal = context.engine.resources.reindexCacheInBackground(lowImpact: false)
                
                var cancelImpl: (() -> Void)?
                let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                let progressSignal = Signal<Never, NoError> { subscriber in
                    let controller = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: {
                        cancelImpl?()
                    }))
                    arguments.presentController(controller, nil)
                    return ActionDisposable { [weak controller] in
                        Queue.mainQueue().async() {
                            controller?.dismiss()
                        }
                    }
                }
                |> runOn(Queue.mainQueue())
                |> delay(0.15, queue: Queue.mainQueue())
                let progressDisposable = progressSignal.start()
                
                let reindexDisposable = MetaDisposable()
                
                signal = signal
                |> afterDisposed {
                    Queue.mainQueue().async {
                        progressDisposable.dispose()
                    }
                }
                cancelImpl = {
                    reindexDisposable.set(nil)
                }
                reindexDisposable.set((signal
                |> deliverOnMainQueue).start(completed: {
                }))
            })
        case .resetWebViewCache:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Clear Web View Cache", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                WKWebsiteDataStore.default().removeData(ofTypes: [
                    WKWebsiteDataTypeDiskCache,
                    WKWebsiteDataTypeOfflineWebApplicationCache,
                    WKWebsiteDataTypeMemoryCache,
                    WKWebsiteDataTypeLocalStorage,
                    WKWebsiteDataTypeCookies,
                    WKWebsiteDataTypeSessionStorage,
                    WKWebsiteDataTypeIndexedDBDatabases,
                    WKWebsiteDataTypeWebSQLDatabases,
                    WKWebsiteDataTypeFetchCache,
                    WKWebsiteDataTypeServiceWorkerRegistrations
                ], modifiedSince: Date(timeIntervalSince1970: 0), completionHandler:{ })
            })
        case .optimizeDatabase:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Optimize Database", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let controller = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: nil))
                arguments.presentController(controller, nil)
                let _ = (context.account.postbox.optimizeStorage()
                |> deliverOnMainQueue).start(completed: {
                    controller.dismiss()
                    
                    let controller = OverlayStatusController(theme: presentationData.theme, type: .success)
                    arguments.presentController(controller, nil)
                })
            })
        case .resetDebugSettings:
            // Every Debug switch back to its default, the Widgets switch kept (`resettingDebugSwitches`). They live outside
            // the account database, so Reset Database keeps them and only a reinstall cleared them (tester report 2026-11-20: chats stopped opening, a reinstall fixed it).
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Reset Debug Settings", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                // Upstream 13.5's concurrent audio session switch is read at launch from its UserDefaults mirror.
                UserDefaults.standard.set(ExperimentalUISettings.defaultSettings.concurrentAudioSession, forKey: ExperimentalUISettings.concurrentAudioSessionDefaultsKey)
                // Bot Widgets (a user switch kept in UserDefaults, not in the shared data) goes back to off too.
                MessageWidgetLocalSettings.resetToDefaults()
                // The transcription engine is a Debug row now, so it goes back to Automatic with the others.
                // The engine changes as when it is picked, so the install state of the chosen languages and their downloads follow.
                let _ = (updateNanogramFeaturesSettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.transcriptionEngine = NanogramFeaturesSettings.defaultSettings.transcriptionEngine
                    return settings
                })
                |> deliverOnMainQueue).start(completed: {
                    debugRefreshTranscriptionDownloads(choice: TranscriptionEngineChoice(rawValue: NanogramFeaturesSettings.defaultSettings.transcriptionEngine) ?? .automatic, context: arguments.context)
                })
                let _ = (updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    return settings.resettingDebugSwitches()
                })
                |> deliverOnMainQueue).start(completed: {
                    if let context = arguments.context {
                        let controller = textAlertController(context: context, title: nil, text: "Debug settings are back to their defaults and Bot Widgets are off (Widgets, Live Activities and Shortcuts are kept). Restart the app.", actions: [TextAlertAction(type: .genericAction, title: "OK", action: {})])
                        arguments.presentController(controller, nil)
                    }
                })
            })
        case let .fakeGlass(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Fake glass", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.fakeGlass = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .inputDecEngineEditor(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Input V3", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.useInputDecEngine = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .forceListViewImplChatBackend(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat: old list (ListViewImpl)", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.forceListViewImplChatBackend = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .springSendAnimation(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat: spring send animation", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.springSendAnimation = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .fakeWalletTransfers(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Wallet: fake transfers", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.fakeWalletTransfers = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .coreListScrollTrace(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat: CoreList scroll trace", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.coreListScrollTrace = value
                    return settings
                }).start()
            })
        case let .respectSystemMicrophone(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Recording: respect system microphone", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.respectSystemMicrophone = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .videoMessageCloseFocus(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Circle Close Focus (Macro)", text: "Back camera switches to the ultra-wide for close subjects (Modern pipeline). Reopen the camera to apply.", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.videoMessageCloseFocus = value
                    return settings
                }).start()
            })
        case let .videoMessageCameraMode(value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Video Message Camera", label: value.debugTitle, sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "Reopen the camera to apply. VGA and HD use the Modern Video Message Pipeline and record 480×480 at 30 FPS.")
                ]
                for mode in ExperimentalUISettings.VideoMessageCameraMode.allCases {
                    items.append(ActionSheetButtonItem(title: mode.debugTitle, color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            // nil, not true, for the modern modes: an explicit value would override the
                            // server killswitch (ios_killswitch_disable_neo_round_camera_v2) for good.
                            settings.useModernVideoMessagePipeline = mode == .legacy ? false : nil
                            settings.videoMessageCameraMode = mode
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
                arguments.presentController(actionSheet, nil)
            })
        case let .stickerRendererMode(value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Stickers: renderer", label: value.debugTitle, sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "Reopen open chats to apply. Default: CPU (the Metal path adds GPU work and main-thread hops per frame without removing the CPU work). GPU renders animated stickers with Metal from a separate DCT frame cache; \"large\" means at least 200×200 pixels (chat stickers and previews, not panels or emoji).")
                ]
                for mode in ExperimentalUISettings.StickerRendererMode.allCases {
                    items.append(ActionSheetButtonItem(title: mode.debugTitle, color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            settings.stickerRendererMode = mode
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
                arguments.presentController(actionSheet, nil)
            })
        case let .compressedEmojiCache(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Emoji: GPU renderer (YUVA)", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.compressedEmojiCache = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .disableImageContentAnalysis(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Photos: skip text and QR recognition", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.disableImageContentAnalysis = value
                    return settings
                }).start()
            })
        case let .disableLanguageRecognition(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Translate: skip language detection", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.disableLanguageRecognition = value
                    return settings
                }).start()
            })
        case let .enableVoipTcp(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Calls: allow TCP fallback", value: value, maximumNumberOfLines: 2, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.enableVoipTcp = value
                    return settings
                }).start()
            })
        case let .chatMediaEditorLegacy(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat: legacy media editor", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.chatMediaEditorLegacy = value
                    return settings
                }).start()
            })
        case let .mediaGridLegacy(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Media picker: legacy grid", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.mediaGridLegacy = value
                    return settings
                }).start()
            })
        case let .sharedMediaGridLegacy(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Shared media: legacy grid", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.sharedMediaGridLegacy = value
                    return settings
                }).start()
            })
        case let .storyLegacyVideoWriter(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Stories: legacy video writer", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.storyLegacyVideoWriter = value
                    return settings
                }).start()
            })
        case let .chatLegacyVideoWriter(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat videos: legacy video writer", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.chatLegacyVideoWriter = value
                    return settings
                }).start()
            })
        case let .chatSideListLegacy(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat side list: legacy strip", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.chatSideListLegacy = value
                    return settings
                }).start()
            })
        case let .checkSerializedData(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Check Serialized Data", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.checkSerializedData = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .enableQuickReactionSwitch(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Enable Quick Reaction", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.disableQuickReaction = !value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .groupCallCustomEngine(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Group calls: custom engine", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.groupCallCustomEngine = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .chatListLegacy(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Chat list: legacy screen [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.chatListLegacy = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .settingsV2(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Settings v2 [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.settingsV2 = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .profileV2(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Profile v2", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.profileV2 = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case .speechModels:
            // The speech models from messages.getTranscriptionModels: what the server lists, what is downloaded.
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Speech Models", label: "", sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                arguments.pushController(speechModelsDebugController(context: context))
            })
        case let .concurrentAudioSession(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Concurrent Audio Session [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                UserDefaults.standard.set(value, forKey: ExperimentalUISettings.concurrentAudioSessionDefaultsKey)
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.concurrentAudioSession = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case .deleteLocalTranscriptions:
            // The transcriptions this phone made of voice and video messages (the guide's beta-only tool; the user,
            // 2026-11-25: in Debug Settings, not Dictation's screen).
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Delete Local Transcriptions", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                guard let context = arguments.context else {
                    return
                }
                let _ = (LocalMessageTranscription.deleteAllMadeOnDevice(context: context)
                |> deliverOnMainQueue).startStandalone(next: { count in
                    arguments.presentController(textAlertController(sharedContext: arguments.sharedContext, title: nil, text: "Deleted the transcriptions of \(count) messages made on this phone.", actions: [
                        TextAlertAction(type: .defaultAction, title: "OK", action: {})
                    ]), nil)
                })
            })
        case let .callVideoDebugControls(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Call video debug controls", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.callVideoDebugControls = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .groupCallScreenShareAsCamera(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Group calls: screen share as camera", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.groupCallScreenShareAsCamera = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .groupCallAv1ScreenSharing(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Group calls: AV1 screen sharing", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = arguments.sharedContext.accountManager.transaction ({ transaction in
                    transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { settings in
                        var settings = settings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
                        settings.groupCallAv1ScreenSharing = value
                        return EnginePreferencesEntry(settings)
                    })
                }).start()
            })
        case let .groupCallDredLoss(value):
            // Like TG_GROUP_CALL_DRED_LOSS (TelegramCallsUI GroupCallDredSettings): the loss figure group calls send
            // Opus DRED with, in place of the server's group_call_dred_loss.
            func title(_ value: Int32?) -> String {
                guard let value else {
                    return "Server"
                }
                return value == 0 ? "Off" : "\(value)%"
            }
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Group calls: DRED loss", label: title(value), sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                var actions: [AlertScreen.Action] = []
                // With in-band FEC off, DRED's share of the bitrate grows with the figure up to 25% and no further
                // (libopus compute_dred_bitrate); above it only the main codec's loss hardening changes.
                for option: Int32? in [nil, 0, 5, 10, 15, 20, 25] {
                    actions.append(.init(title: title(option), action: {
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            settings.groupCallDredLossOverride = option
                            return settings
                        }).start()
                    }))
                }
                actions.append(.init(title: presentationData.strings.Common_Cancel))
                let controller = AlertScreen(
                    configuration: AlertScreen.Configuration(actionAlignment: .vertical),
                    text: "The loss figure the next group call sends Opus DRED with (1 s of DRED at 40 kbit/s, no in-band FEC), in place of the server's group_call_dred_loss. Off sends none. Receiving is unchanged.",
                    actions: actions,
                    updatedPresentationData: (presentationData, arguments.sharedContext.presentationData)
                )
                arguments.presentController(controller, nil)
            })
        case let .callDred(value):
            // Opus DRED in 1:1 calls (TelegramCallsUI CallDredSettings), in place of the server's audio_dred.
            func title(_ value: Bool?) -> String {
                guard let value else {
                    return "Server"
                }
                return value ? "On" : "Off"
            }
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Calls: DRED", label: title(value), sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                var actions: [AlertScreen.Action] = []
                for option: Bool? in [nil, true, false] {
                    actions.append(.init(title: title(option), action: {
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                            var settings = settings
                            settings.callDredOverride = option
                            return settings
                        }).start()
                    }))
                }
                actions.append(.init(title: presentationData.strings.Common_Cancel))
                let controller = AlertScreen(
                    configuration: AlertScreen.Configuration(actionAlignment: .vertical),
                    text: "Opus DRED in the next 1:1 call (call versions 10.0.0 and 11.0.0), in place of the server's audio_dred: the amount follows the loss the other side reports, at 48–64 kbit/s. Both sides decide for themselves.",
                    actions: actions,
                    updatedPresentationData: (presentationData, arguments.sharedContext.presentationData)
                )
                arguments.presentController(controller, nil)
            })
        case let .useLeanSyncCore(value):
            let label: String
            switch value {
            case .none:
                label = "Server key"
            case .some(true):
                label = "On"
            case .some(false):
                label = "Off"
            }
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Lean sync core [Restart App]", label: label, sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "Every account's state sync on the Lean sync core, from the next launch. Kept by the app, so Clear Database keeps it. Server key: each account's app configuration (ios_lean_sync_core) decides.", parseMarkdown: false)
                ]
                let options: [(title: String, value: Bool?)] = [
                    ("Server key", nil),
                    ("On", true),
                    ("Off", false)
                ]
                for option in options {
                    items.append(ActionSheetButtonItem(title: option.title, color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        // Writes the whole override (clears a stored `variant`) so no choice keeps forcing the one machine.
                        let variant: LeanSyncCoreVariant?
                        switch option.value {
                        case .none:
                            variant = nil
                        case .some(true):
                            variant = .core
                        case .some(false):
                            variant = .old
                        }
                        let _ = updateLeanSyncCoreSettings(accountManager: arguments.sharedContext.accountManager, { _ in
                            return LeanSyncCoreSettings.with(overrideVariant: variant)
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
                arguments.presentController(actionSheet, nil)
            })
        case let .callsAdvancedDucking(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Advanced Ducking", text: "Other audio is lowered only while someone speaks, and only a little. Default: off. Applies to the next call.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.callsAdvancedDucking = value
                    return settings
                }).start()
            })
        case let .callsGroupNoiseMode(value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Group Noise Suppression", label: debugGroupNoiseModeTitle(value), sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                let actionSheet = ActionSheetController(presentationData: presentationData)
                var items: [ActionSheetItem] = [
                    ActionSheetTextItem(title: "Which noise suppressors run in group calls. Default: RNNoise only. Applies to the next group call.", parseMarkdown: false)
                ]
                for mode in [Int32(0), Int32(1), Int32(2)] {
                    items.append(ActionSheetButtonItem(title: debugGroupNoiseModeTitle(mode), color: .accent, action: { [weak actionSheet] in
                        actionSheet?.dismissAnimated()
                        let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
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
                arguments.presentController(actionSheet, nil)
            })
        case let .callsThermalVideoLadder(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Thermal Video Limits", text: "When the phone is hot, the outgoing camera video gets smaller and slower. Default: on. Applies at once.", value: value, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateExperimentalUISettingsInteractively(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.callsThermalVideoLadder = value
                    return settings
                }).start()
            })
        case let .enableNetworkFramework(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Network X [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                if let context = arguments.context {
                    let _ = updateNetworkSettingsInteractively(postbox: context.account.postbox, network: context.account.network, { settings in
                        var settings = settings
                        settings.useNetworkFramework = value
                        return settings
                    }).start()
                }
            })
        case let .enableNetworkExperiments(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Download X [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                if let context = arguments.context {
                    let _ = updateNetworkSettingsInteractively(postbox: context.account.postbox, network: context.account.network, { settings in
                        var settings = settings
                        settings.useExperimentalDownload = value
                        return settings
                    }).start()
                }
            })
        case let .rustMTProtoEngine(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Rust MTProto [Restart App]", value: value, sectionId: self.section, style: .blocks, updated: { value in
                let _ = updateNetworkEngineSettings(accountManager: arguments.sharedContext.accountManager, { settings in
                    var settings = settings
                    settings.engine = value ? .rust : .mtProtoKit
                    return settings
                }).start()
            })
        case let .networkEngineInfo(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .versionInfo:
            let bundle = Bundle.main
            let bundleId = bundle.bundleIdentifier ?? ""
            let bundleVersion = bundle.infoDictionary?["CFBundleShortVersionString"] ?? ""
            let bundleBuild = bundle.infoDictionary?[kCFBundleVersionKey as String] ?? ""
            return ItemListTextItem(presentationData: presentationData, text: .plain("Nanogram for iOS \(bundleVersion) (\(bundleBuild))\n\(bundleId)"), sectionId: self.section, textAlignment: .center)
        case .collectCpuProfile:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Collect CPU Profile (10s)", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                let presentationData = arguments.sharedContext.currentPresentationData.with { $0 }
                // A toast, not a blocking overlay: the point is to profile what you do in the app during the
                // next 10 s (scrolling a chat, opening a screen), which the old loading overlay prevented.
                arguments.presentController(OverlayStatusController(theme: presentationData.theme, type: .genericSuccess("Profiling for 10 s. Use the app now.", false)), nil)

                let basePath = arguments.sharedContext.basePath
                CpuProfiler.collectProfile(withDuration: 10.0, sampleRate: 100.0, completion: { report in
                    guard let report = report else {
                        arguments.presentController(OverlayStatusController(theme: presentationData.theme, type: .genericSuccess("A profile is already running", false)), nil)
                        return
                    }

                    let logsPath = basePath + "/logs/profile-logs"
                    let _ = try? FileManager.default.createDirectory(atPath: logsPath, withIntermediateDirectories: true, attributes: nil)

                    let dateFormatter = DateFormatter()
                    dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                    // The "log-" prefix is what Send Report picks up from logs/profile-logs (its CPU profiles part).
                    let fileName = "log-cpu-profile-\(dateFormatter.string(from: Date())).txt"

                    do {
                        try report.write(toFile: logsPath + "/" + fileName, atomically: true, encoding: .utf8)
                        arguments.presentController(OverlayStatusController(theme: presentationData.theme, type: .genericSuccess("Saved \(fileName). It goes with Send Report.", false)), nil)
                    } catch let error {
                        arguments.presentController(OverlayStatusController(theme: presentationData.theme, type: .genericSuccess("Could not save the profile: \(error.localizedDescription)", false)), nil)
                    }
                })
            })
        }
    }
}

/// What the Debug Settings entries depend on besides the stored settings, so the list can be built in tests.
struct DebugControllerEntriesEnvironment {
    var isMainApp: Bool
    var hasAccount: Bool
    /// The app configuration marks a Telegram dev account (`dev == 1`).
    var isDevAccount: Bool
    /// `ios_killswitch_disable_neo_round_camera_v2` is set.
    var modernVideoMessagePipelineKilled: Bool
    var networkEngineKind: String?
    var useBetaFeatures: Bool
}

/// The marketing name and chip for the A15/A16 iPhones (the Send Report info names them); any other device shows its identifier.
func debugDeviceChip(identifier: String) -> String {
    let known: [String: String] = [
        "iPhone14,4": "iPhone 13 mini (A15)",
        "iPhone14,5": "iPhone 13 (A15)",
        "iPhone14,2": "iPhone 13 Pro (A15)",
        "iPhone14,3": "iPhone 13 Pro Max (A15)",
        "iPhone14,7": "iPhone 14 (A15)",
        "iPhone14,8": "iPhone 14 Plus (A15)",
        "iPhone15,2": "iPhone 14 Pro (A16)",
        "iPhone15,3": "iPhone 14 Pro Max (A16)",
        "iPhone15,4": "iPhone 15 (A16)",
        "iPhone15,5": "iPhone 15 Plus (A16)"
    ]
    if let name = known[identifier] {
        return "\(name), \(identifier)"
    }
    return identifier.isEmpty ? "unknown device" : identifier
}

func debugDeviceModelIdentifier() -> String {
    var size = 0
    guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else {
        return ""
    }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else {
        return ""
    }
    return String(cString: buffer)
}

func debugControllerEntries(environment: DebugControllerEntriesEnvironment, theme: PresentationTheme, loggingSettings: LoggingSettings, experimentalSettings: ExperimentalUISettings, networkSettings: NetworkSettings?, networkEngineSettings: NetworkEngineSettings, leanSyncCoreSettings: LeanSyncCoreSettings = LeanSyncCoreSettings.defaultSettings, transcriptionEngine: Int32 = NanogramFeaturesSettings.defaultSettings.transcriptionEngine) -> [DebugControllerEntry] {
    var entries: [DebugControllerEntry] = [.versionInfo(theme)]

    let isMainApp = environment.isMainApp
    
    entries.append(.logsHeader(theme))
    entries.append(.sendReport)
    if isMainApp {
        entries.append(.crashReports)
    }
    entries.append(.collectCpuProfile)

    entries.append(.logToFile(theme, loggingSettings.logToFile))
    entries.append(.logToConsole(theme, loggingSettings.logToConsole))
    entries.append(.redactSensitiveData(theme, loggingSettings.redactSensitiveData))
    entries.append(.logNetworkDumps(theme, loggingSettings.logNetworkDumps))
    entries.append(.logsInfo(theme))

    if isMainApp && environment.hasAccount {
        entries.append(.simBindingHeader)
        entries.append(.simPlanStatusCheck)
        entries.append(.simPlanStatusInfo)
    }

    entries.append(.resetAppHeader(theme))
    entries.append(.resetDatabase(theme))
    entries.append(.resetDatabaseAndCache(theme))
    if isMainApp {
        entries.append(.resetNotifications)
        entries.append(.reindexUnread(theme))
        entries.append(.reindexCache)
    }
    entries.append(.optimizeDatabase(theme))
    entries.append(.resetDebugSettings)

    entries.append(.experimentsHeader(theme))
    if isMainApp {
        entries.append(.keepChatNavigationStack(theme, experimentalSettings.keepChatNavigationStack))
        #if DEBUG
        entries.append(.skipReadHistory(theme, experimentalSettings.skipReadHistory))
        #endif
        entries.append(.alwaysDisplayTyping(experimentalSettings.alwaysDisplayTyping))
    }
    entries.append(.forceListViewImplChatBackend(experimentalSettings.forceListViewImplChatBackend))
    entries.append(.coreListScrollTrace(experimentalSettings.coreListScrollTrace))
    entries.append(.respectSystemMicrophone(experimentalSettings.respectSystemMicrophone))
    let useModernVideoMessagePipeline = (experimentalSettings.useModernVideoMessagePipeline ?? !environment.modernVideoMessagePipelineKilled) && experimentalSettings.videoMessageCameraMode != .legacy
    entries.append(.videoMessageCameraMode(useModernVideoMessagePipeline ? experimentalSettings.videoMessageCameraMode : .legacy))
    if useModernVideoMessagePipeline {
        entries.append(.videoMessageCloseFocus(experimentalSettings.videoMessageCloseFocus))
    }
    #if DEBUG
    // Debug builds only (App Review 5.6): it crashes the app on purpose when a chat loads slowly.
    entries.append(.crashOnSlowQueries(theme, experimentalSettings.crashOnLongQueries))
    #endif
    entries.append(.crashOnMemoryPressure(theme, experimentalSettings.crashOnMemoryPressure))
    if isMainApp {
        entries.append(.fakeGlass(experimentalSettings.fakeGlass))
        entries.append(.inputDecEngineEditor(experimentalSettings.useInputDecEngine))
        entries.append(.checkSerializedData(experimentalSettings.checkSerializedData))
        entries.append(.enableQuickReactionSwitch(!experimentalSettings.disableQuickReaction))
        entries.append(.groupCallCustomEngine(experimentalSettings.groupCallCustomEngine))
        entries.append(.springSendAnimation(experimentalSettings.springSendAnimation))
        #if DEBUG
        // Debug builds only (App Review 5.6): it shows a made-up balance and sends nothing
        // (`walletFakesTransfers`, which also reads it only in debug builds).
        if environment.isDevAccount {
            entries.append(.fakeWalletTransfers(experimentalSettings.fakeWalletTransfers))
        }
        #endif
        entries.append(.stickerRendererMode(experimentalSettings.stickerRendererMode))
        entries.append(.compressedEmojiCache(experimentalSettings.compressedEmojiCache))
        entries.append(.disableImageContentAnalysis(experimentalSettings.disableImageContentAnalysis))
        entries.append(.disableLanguageRecognition(experimentalSettings.disableLanguageRecognition))
        entries.append(.enableVoipTcp(experimentalSettings.enableVoipTcp))
        entries.append(.chatMediaEditorLegacy(experimentalSettings.chatMediaEditorLegacy))
        entries.append(.mediaGridLegacy(experimentalSettings.mediaGridLegacy))
        entries.append(.sharedMediaGridLegacy(experimentalSettings.sharedMediaGridLegacy))
        entries.append(.storyLegacyVideoWriter(experimentalSettings.storyLegacyVideoWriter))
        entries.append(.chatLegacyVideoWriter(experimentalSettings.chatLegacyVideoWriter))
        entries.append(.chatSideListLegacy(experimentalSettings.chatSideListLegacy))
        // The message widgets rows are gone: the switch is Settings > Nanogram Features > Bot Widgets (2026-12-02).
        // Upstream 13.5's rows, in stable-id order. Not taken: its widget rows, chat companion (off upstream too),
        // "[WIP] OS mic mute" (removed here 2026-11-02), and the dictation audio recorder (see CHANGELOG).
        entries.append(.chatListLegacy(experimentalSettings.chatListLegacy))
        entries.append(.settingsV2(experimentalSettings.settingsV2))
        entries.append(.profileV2(experimentalSettings.profileV2))
        if environment.hasAccount {
            entries.append(.speechModels)
        }
        entries.append(.concurrentAudioSession(experimentalSettings.concurrentAudioSession))
        if environment.hasAccount {
            entries.append(.deleteLocalTranscriptions)
        }
        entries.append(.callVideoDebugControls(experimentalSettings.callVideoDebugControls))
        entries.append(.groupCallScreenShareAsCamera(experimentalSettings.groupCallScreenShareAsCamera))
        entries.append(.groupCallAv1ScreenSharing(experimentalSettings.groupCallAv1ScreenSharing))
        entries.append(.groupCallDredLoss(experimentalSettings.groupCallDredLossOverride))
        entries.append(.callDred(experimentalSettings.callDredOverride))
    }
    entries.append(.experimentsInfo)

    if isMainApp {
        // The glanceables switch is Settings > Nanogram Features. The call audio and video switches (noise suppression,
        // ducking, group noise mode, thermal limits) moved back here on 2026-12-15, with the transcription engine.
        entries.append(.callsHeader(theme))
        entries.append(.callsAdvancedDucking(experimentalSettings.callsAdvancedDucking))
        entries.append(.callsGroupNoiseMode(experimentalSettings.callsGroupNoiseMode))
        entries.append(.callsThermalVideoLadder(experimentalSettings.callsThermalVideoLadder))

        entries.append(.transcriptionEngine(transcriptionEngine))
        entries.append(.transcriptionEngineInfo)
        
        entries.append(.performanceHeader(theme))
        entries.append(.frameHitchLog(experimentalSettings.frameHitchLog))
        entries.append(.stickerClock(experimentalSettings.stickerClock))
        entries.append(.stickerSurfaceContents(experimentalSettings.stickerSurfaceContents))
        entries.append(.videoStickerHardwareVP9(experimentalSettings.videoStickerHardwareVP9))
        entries.append(.gifHardwareDecode(experimentalSettings.gifHardwareDecode))
        if experimentalSettings.stickerRendererMode != .cpu {
            entries.append(.stickerMetalSurfaceOutput(experimentalSettings.stickerMetalSurfaceOutput))
            entries.append(.stickerMetalInt16Coefficients(experimentalSettings.stickerMetalInt16Coefficients))
        }
    }

    if isMainApp {
        entries.append(.resetWebViewCache(theme))

        if environment.hasAccount {
            entries.append(.enableNetworkFramework(networkSettings?.useNetworkFramework ?? environment.useBetaFeatures))
            entries.append(.enableNetworkExperiments(networkSettings?.useExperimentalDownload ?? true))
        }
        entries.append(.rustMTProtoEngine(networkEngineSettings.engine == .rust))
        if let networkEngineKind = environment.networkEngineKind {
            // The engine this account actually runs. The switch alone does not say: the factory
            // still declines (WEB proxy, DC address overrides) and mtproto_engine_rust_disabled
            // forces MtProtoKit.
            entries.append(.networkEngineInfo("Engine: \(networkEngineKind)"))
            // Upstream 13.5: overrides `ios_lean_sync_core` for every account when it is opened, from the next launch.
            entries.append(.useLeanSyncCore(leanSyncCoreSettings.useLeanSyncCore))
        }
    }
    
    return entries
}

public func debugController(sharedContext: SharedAccountContext, context: AccountContext?, modal: Bool = false) -> ViewController {
    var presentControllerImpl: ((ViewController, ViewControllerPresentationArguments?) -> Void)?
    var pushControllerImpl: ((ViewController) -> Void)?
    var dismissImpl: (() -> Void)?
    var getRootControllerImpl: (() -> UIViewController?)?
    var getNavigationControllerImpl: (() -> NavigationController?)?
    
    let arguments = DebugControllerArguments(sharedContext: sharedContext, context: context, presentController: { controller, arguments in
        presentControllerImpl?(controller, arguments)
    }, pushController: { controller in
        pushControllerImpl?(controller)
    }, getRootController: {
        return getRootControllerImpl?()
    }, getNavigationController: {
        return getNavigationControllerImpl?()
    })
    
    let preferencesSignal: Signal<EnginePreferencesEntry?, NoError>
    if let context = context {
        preferencesSignal = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.ApplicationSpecificPreference(key: PreferencesKeys.networkSettings))
    } else {
        preferencesSignal = .single(nil)
    }
    
    let signal = combineLatest(sharedContext.presentationData, sharedContext.accountManager.sharedData(keys: Set([SharedDataKeys.loggingSettings, ApplicationSpecificSharedDataKeys.experimentalUISettings, SharedDataKeys.networkEngineSettings, SharedDataKeys.leanSyncCoreSettings, ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings])), preferencesSignal)
    |> map { presentationData, sharedData, preferences -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let loggingSettings: LoggingSettings
        if let value = sharedData.entries[SharedDataKeys.loggingSettings]?.get(LoggingSettings.self) {
            loggingSettings = value
        } else {
            loggingSettings = LoggingSettings.defaultSettings
        }
        
        let experimentalSettings: ExperimentalUISettings = sharedData.entries[ApplicationSpecificSharedDataKeys.experimentalUISettings]?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
        
        let networkSettings: NetworkSettings? = preferences?.get(NetworkSettings.self)
        let networkEngineSettings: NetworkEngineSettings = sharedData.entries[SharedDataKeys.networkEngineSettings]?.get(NetworkEngineSettings.self) ?? NetworkEngineSettings.defaultSettings
        let leanSyncCoreSettings: LeanSyncCoreSettings = sharedData.entries[SharedDataKeys.leanSyncCoreSettings]?.get(LeanSyncCoreSettings.self) ?? LeanSyncCoreSettings.defaultSettings
        
        let transcriptionEngine: Int32 = (sharedData.entries[ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings]?.get(NanogramFeaturesSettings.self) ?? NanogramFeaturesSettings.defaultSettings).transcriptionEngine

        var leftNavigationButton: ItemListNavigationButton?
        if modal {
            leftNavigationButton = ItemListNavigationButton(content: .icon(.close), style: .regular, enabled: true, action: {
                dismissImpl?()
            })
        }
        
        var useBetaFeatures: Bool = false
        if let context {
            useBetaFeatures = context.account.network.useBetaFeatures
        }
        
        var isDevAccount = false
        if let data = context?.currentAppConfiguration.with({ $0 }).data, let isDev = data["dev"] as? Double, isDev == 1.0 {
            isDevAccount = true
        }
        let environment = DebugControllerEntriesEnvironment(
            isMainApp: sharedContext.applicationBindings.isMainApp,
            hasAccount: context != nil,
            isDevAccount: isDevAccount,
            modernVideoMessagePipelineKilled: context?.getAppConfigValue("ios_killswitch_disable_neo_round_camera_v2") != nil,
            networkEngineKind: context?.account.network.engineKind.rawValue,
            useBetaFeatures: useBetaFeatures
        )
        
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("Debug Settings"), leftNavigationButton: leftNavigationButton, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: debugControllerEntries(environment: environment, theme: presentationData.theme, loggingSettings: loggingSettings, experimentalSettings: experimentalSettings, networkSettings: networkSettings, networkEngineSettings: networkEngineSettings, leanSyncCoreSettings: leanSyncCoreSettings, transcriptionEngine: transcriptionEngine), style: .blocks)
        
        return (controllerState, (listState, arguments))
    }
    
    
    let controller = ItemListController(sharedContext: sharedContext, state: signal)
    presentControllerImpl = { [weak controller] c, a in
        controller?.present(c, in: .window(.root), with: a)
    }
    pushControllerImpl = { [weak controller] c in
        (controller?.navigationController as? NavigationController)?.pushViewController(c)
    }
    dismissImpl = { [weak controller] in
        controller?.dismiss()
    }
    getRootControllerImpl = { [weak controller] in
        return controller?.view.window?.rootViewController
    }
    getNavigationControllerImpl = { [weak controller] in
        return controller?.navigationController as? NavigationController
    }
    return controller
}
