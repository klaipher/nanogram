import XCTest
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
@testable import DebugSettingsUI

/// ItemList traps at runtime when its entries are not in strictly increasing order (section, then sort index),
/// so every stable id has to match the position its entry is appended at. Removing and adding Debug Settings rows
/// is where that goes wrong.
final class DebugControllerEntriesTests: XCTestCase {
    private func allSettings(_ on: Bool) -> ExperimentalUISettings {
        var settings = ExperimentalUISettings.defaultSettings
        settings.keepChatNavigationStack = on
        settings.skipReadHistory = on
        settings.alwaysDisplayTyping = on
        settings.crashOnLongQueries = on
        settings.enableVoipTcp = on
        settings.fakeGlass = on
        settings.compressedEmojiCache = on
        settings.frameHitchLog = on
        settings.nanogramGlanceables = on
        settings.localTranscription = on
        settings.disableQuickReaction = on
        settings.disableLanguageRecognition = on
        settings.disableImageContentAnalysis = on
        settings.crashOnMemoryPressure = on
        settings.groupCallCustomEngine = on
        settings.callVideoDebugControls = on
        settings.groupCallScreenShareAsCamera = on
        settings.groupCallAv1ScreenSharing = on
        settings.groupCallDredLossOverride = on ? 5 : nil
        settings.callDredOverride = on ? true : nil
        settings.concurrentAudioSession = !on
        settings.profileV2 = on
        settings.chatListLegacy = on
        settings.settingsV2 = on
        settings.checkSerializedData = on
        settings.useInputDecEngine = on
        settings.forceListViewImplChatBackend = on
        settings.coreListScrollTrace = on
        settings.chatMediaEditorLegacy = on
        settings.mediaGridLegacy = on
        settings.sharedMediaGridLegacy = on
        settings.storyLegacyVideoWriter = on
        settings.chatLegacyVideoWriter = on
        settings.chatSideListLegacy = on
        settings.respectSystemMicrophone = on
        settings.springSendAnimation = on
        settings.fakeWalletTransfers = on
        settings.useModernVideoMessagePipeline = on ? nil : false
        settings.videoMessageCameraMode = on ? .hdLanczos : .legacy
        settings.videoMessageCloseFocus = on
        settings.stickerRendererMode = on ? .gpuAll : .cpu
        settings.stickerClock = on ? .timer : .displayLink
        settings.stickerSurfaceContents = !on
        settings.videoStickerHardwareVP9 = !on
        settings.gifHardwareDecode = !on
        settings.stickerMetalSurfaceOutput = on
        settings.stickerMetalInt16Coefficients = on
        return settings
    }

    private func entries(isMainApp: Bool, isDevAccount: Bool, engineKind: String?, settings: ExperimentalUISettings) -> [DebugControllerEntry] {
        let environment = DebugControllerEntriesEnvironment(isMainApp: isMainApp, hasAccount: engineKind != nil, isDevAccount: isDevAccount, modernVideoMessagePipelineKilled: false, networkEngineKind: engineKind, useBetaFeatures: false)
        return debugControllerEntries(environment: environment, theme: defaultPresentationTheme, loggingSettings: LoggingSettings.defaultSettings, experimentalSettings: settings, networkSettings: nil, networkEngineSettings: NetworkEngineSettings.defaultSettings)
    }

    /// Reset Debug Settings is offered in every configuration, last in the reset section: Reset Database keeps the Debug
    /// switches, so it is the only way back to the defaults short of a reinstall.
    func testResetDebugSettingsIsAlwaysOffered() {
        for isMainApp in [true, false] {
            let list = self.entries(isMainApp: isMainApp, isDevAccount: false, engineKind: "mtproto", settings: ExperimentalUISettings.defaultSettings)
            XCTAssertTrue(list.contains(where: { if case .resetDebugSettings = $0 { return true } else { return false } }), "isMainApp=\(isMainApp)")
        }
    }

    /// The reset restores every Debug switch, the four call switches included (they are Debug rows again), but keeps what
    /// Settings ▸ Nanogram Features owns.
    func testResetDebugSwitchesKeepsNanogramFeatures() {
        var settings = self.allSettings(true)
        settings.callsAdvancedDucking = !ExperimentalUISettings.defaultSettings.callsAdvancedDucking
        settings.callsThermalVideoLadder = !ExperimentalUISettings.defaultSettings.callsThermalVideoLadder
        settings.callsGroupNoiseMode = ExperimentalUISettings.defaultSettings.callsGroupNoiseMode + 1
        let reset = settings.resettingDebugSwitches()
        XCTAssertEqual(reset.localTranscription, settings.localTranscription)
        XCTAssertEqual(reset.nanogramGlanceables, settings.nanogramGlanceables)
        XCTAssertEqual(reset.callsAdvancedDucking, ExperimentalUISettings.defaultSettings.callsAdvancedDucking)
        XCTAssertEqual(reset.callsGroupNoiseMode, ExperimentalUISettings.defaultSettings.callsGroupNoiseMode)
        XCTAssertEqual(reset.callsThermalVideoLadder, ExperimentalUISettings.defaultSettings.callsThermalVideoLadder)
        XCTAssertEqual(reset.keepChatNavigationStack, ExperimentalUISettings.defaultSettings.keepChatNavigationStack)
        XCTAssertEqual(reset.forceListViewImplChatBackend, ExperimentalUISettings.defaultSettings.forceListViewImplChatBackend)
        XCTAssertEqual(reset.fakeGlass, ExperimentalUISettings.defaultSettings.fakeGlass)
        XCTAssertEqual(reset.chatSideListLegacy, ExperimentalUISettings.defaultSettings.chatSideListLegacy)
    }

    /// The call switches and the transcription engine picker moved here from Settings ▸ Nanogram Features (2026-12-15).
    func testCallSwitchesAndTranscriptionEngineAreDebugRowsInTheMainApp() {
        let list = self.entries(isMainApp: true, isDevAccount: false, engineKind: "mtproto", settings: ExperimentalUISettings.defaultSettings)
        XCTAssertTrue(list.contains(where: { if case .callsAdvancedDucking = $0 { return true } else { return false } }))
        XCTAssertTrue(list.contains(where: { if case .callsGroupNoiseMode = $0 { return true } else { return false } }))
        XCTAssertTrue(list.contains(where: { if case .callsThermalVideoLadder = $0 { return true } else { return false } }))
        XCTAssertTrue(list.contains(where: { if case .transcriptionEngine = $0 { return true } else { return false } }))
    }

    func testEntriesAreInStrictlyIncreasingOrder() {
        for isMainApp in [true, false] {
            for isDevAccount in [true, false] {
                for engineKind in [nil, "rust"] as [String?] {
                    for on in [true, false] {
                        let entries = self.entries(isMainApp: isMainApp, isDevAccount: isDevAccount, engineKind: engineKind, settings: self.allSettings(on))
                        XCTAssertFalse(entries.isEmpty)
                        for (lhs, rhs) in zip(entries, entries.dropFirst()) {
                            XCTAssertTrue(lhs < rhs, "\(lhs.stableId) before \(rhs.stableId) (main app \(isMainApp), dev \(isDevAccount))")
                        }
                        XCTAssertEqual(Set(entries.map(\.stableId)).count, entries.count)
                    }
                }
            }
        }
    }

    /// One Send Report sends every log: the separate send rows (Send Logs menu, Send Profile Logs, Send MetricKit Reports) are
    /// gone. Crash Logs stays as a viewer, Collect CPU Profile as an action that makes data.
    func testOnlySendReportSendsLogs() {
        for isMainApp in [true, false] {
            let entries = self.entries(isMainApp: isMainApp, isDevAccount: false, engineKind: "rust", settings: self.allSettings(false))
            let titles = entries.map { "\($0)" }
            XCTAssertEqual(titles.filter { $0 == "sendReport" }.count, 1)
            XCTAssertFalse(titles.contains { $0.lowercased().contains("sendlogs") || $0.lowercased().contains("sendprofile") || $0.lowercased().contains("sendmetric") }, "\(titles)")
            XCTAssertEqual(titles.contains("crashReports"), isMainApp)
            XCTAssertTrue(titles.contains("collectCpuProfile"))
        }
    }

    /// App Review 5.6 (2026-12-01): Debug Settings is a visible row in Settings, so the message widgets rows (88, 89) are
    /// gone (the user's switch is Settings > Nanogram Features > Bot Widgets since 2026-12-02) and their ids are not reused.
    func testMessageWidgetRowsAreGone() {
        for isMainApp in [true, false] {
            for isDevAccount in [true, false] {
                for on in [true, false] {
                    let ids = self.entries(isMainApp: isMainApp, isDevAccount: isDevAccount, engineKind: "mtproto", settings: self.allSettings(on)).map(\.stableId)
                    XCTAssertFalse(ids.contains(88), "the retired message widgets switch's id is not reused")
                    XCTAssertFalse(ids.contains(89), "the retired widget wallet switch's id is not reused")
                }
            }
        }
    }

    /// "Crash when slow" crashes the app on purpose and "Wallet: fake transfers" shows a made-up balance: debug builds
    /// only, even for a dev account with both stored on.
    func testCrashAndFakeTransferRowsAreDebugOnly() {
        let crash = DebugControllerEntry.crashOnSlowQueries(defaultPresentationTheme, true).stableId
        let fakeTransfers = DebugControllerEntry.fakeWalletTransfers(true).stableId
        let ids = self.entries(isMainApp: true, isDevAccount: true, engineKind: "mtproto", settings: self.allSettings(true)).map(\.stableId)
        #if DEBUG
        XCTAssertTrue(ids.contains(crash))
        XCTAssertTrue(ids.contains(fakeTransfers))
        #else
        XCTAssertFalse(ids.contains(crash))
        XCTAssertFalse(ids.contains(fakeTransfers))
        #endif
        let notDev = self.entries(isMainApp: true, isDevAccount: false, engineKind: "mtproto", settings: self.allSettings(true)).map(\.stableId)
        XCTAssertFalse(notDev.contains(fakeTransfers), "only a dev account is offered fake transfers")
    }

    /// The experiments section ends with a footer that tells users to leave the switches alone, in every configuration.
    func testExperimentsSectionEndsWithTheDiagnosticsFooter() {
        let header = DebugControllerEntry.experimentsHeader(defaultPresentationTheme)
        for isMainApp in [true, false] {
            for on in [true, false] {
                let section = self.entries(isMainApp: isMainApp, isDevAccount: false, engineKind: nil, settings: self.allSettings(on)).filter { $0.section == header.section }
                XCTAssertEqual(section.first?.stableId, header.stableId)
                XCTAssertEqual(section.last?.stableId, DebugControllerEntry.experimentsInfo.stableId, "main app \(isMainApp)")
            }
        }
    }

    func testCircleCloseFocusSwitchFollowsTheVideoMessageCameraRow() {
        for isMainApp in [true, false] {
            let entries = self.entries(isMainApp: isMainApp, isDevAccount: false, engineKind: nil, settings: .defaultSettings)
            guard let index = entries.firstIndex(where: { $0.stableId == DebugControllerEntry.videoMessageCameraMode(.hdBilinear).stableId }) else {
                XCTFail("no Video Message Camera row")
                continue
            }
            XCTAssertTrue(index + 1 < entries.count)
            XCTAssertEqual(entries[index + 1].stableId, DebugControllerEntry.videoMessageCloseFocus(false).stableId)
        }
    }

    /// The PERFORMANCE section keeps the ids it had (ids of retired switches are not reused) and sits in the main app
    /// only. The glanceables switch (145) moved to Settings > Nanogram Features (2026-11-14), so it is not here.
    /// The back-swipe preparation switch (148) was retired on 2026-12-01: the preparation always runs.
    func testPerformanceSectionHoldsTheHitchLog() {
        let header = DebugControllerEntry.performanceHeader(defaultPresentationTheme)
        var settings = ExperimentalUISettings.defaultSettings
        settings.stickerRendererMode = .gpuLarge
        let all = self.entries(isMainApp: true, isDevAccount: false, engineKind: nil, settings: settings)
        XCTAssertEqual(all.filter { $0.section == header.section }.map(\.stableId), [137, 143, 183, 184, 185, 186, 187, 188])
        XCTAssertEqual(all.filter { $0.section == header.section }.map(\.stableId), [header.stableId, DebugControllerEntry.frameHitchLog(false).stableId, DebugControllerEntry.stickerClock(.displayLink).stableId, DebugControllerEntry.stickerSurfaceContents(true).stableId, DebugControllerEntry.videoStickerHardwareVP9(true).stableId, DebugControllerEntry.gifHardwareDecode(true).stableId, DebugControllerEntry.stickerMetalSurfaceOutput(false).stableId, DebugControllerEntry.stickerMetalInt16Coefficients(false).stableId])
        XCTAssertFalse(all.contains(where: { $0.stableId == 148 }), "the retired back-swipe switch's id is not reused")
        XCTAssertFalse(all.contains(where: { $0.stableId == 145 }), "glanceables (145) is in Nanogram Features, not Debug Settings")
        XCTAssertFalse(self.entries(isMainApp: false, isDevAccount: false, engineKind: nil, settings: .defaultSettings).contains(where: { $0.section == header.section }))
    }

    /// "Stickers: parallel queues" (150) and "GIF grid: parallel decode" (151) were retired on 2026-12-01: stickers and GIF
    /// tiles always decode on their single shared queue.
    func testRetiredParallelDecodeSwitchesAreGone() {
        for isMainApp in [true, false] {
            for engineKind in [nil, "mtproto"] as [String?] {
                let ids = self.entries(isMainApp: isMainApp, isDevAccount: true, engineKind: engineKind, settings: .defaultSettings).map(\.stableId)
                XCTAssertFalse(ids.contains(150), "the retired sticker-queue switch's id is not reused")
                XCTAssertFalse(ids.contains(151), "the retired GIF-decode switch's id is not reused")
            }
        }
    }

    /// The render-strategy switches (2026-12-17) are in the main app's performance section, and "Stickers: renderer" stays in
    /// the experiments section.
    func testRenderStrategySwitchesAreShownInTheMainApp() {
        var settings = ExperimentalUISettings.defaultSettings
        settings.stickerRendererMode = .gpuAll
        let main = self.entries(isMainApp: true, isDevAccount: false, engineKind: "mtproto", settings: settings)
        let ids = Set(main.map(\.stableId))
        for entry: DebugControllerEntry in [.stickerRendererMode(.gpuAll), .stickerClock(.displayLink), .stickerSurfaceContents(true), .videoStickerHardwareVP9(true), .gifHardwareDecode(true), .stickerMetalSurfaceOutput(false), .stickerMetalInt16Coefficients(false)] {
            XCTAssertTrue(ids.contains(entry.stableId), "\(entry)")
        }
        let extension_ = Set(self.entries(isMainApp: false, isDevAccount: false, engineKind: "mtproto", settings: .defaultSettings).map(\.stableId))
        XCTAssertFalse(extension_.contains(DebugControllerEntry.stickerClock(.displayLink).stableId))
    }

    func testSwitchingRendererRestoresStoredMetalOptions() {
        var settings = ExperimentalUISettings.defaultSettings
        settings.stickerMetalSurfaceOutput = true
        settings.stickerMetalInt16Coefficients = false
        let section = DebugControllerEntry.performanceHeader(defaultPresentationTheme).section
        for mode in [ExperimentalUISettings.StickerRendererMode.cpu, .gpuLarge, .cpu, .gpuAll] {
            settings.stickerRendererMode = mode
            let rows = self.entries(isMainApp: true, isDevAccount: false, engineKind: "mtproto", settings: settings)
            let ids = rows.filter { $0.section == section }.map(\.stableId)
            XCTAssertTrue(rows.contains(.stickerRendererMode(mode)))
            if mode == .cpu {
                XCTAssertEqual(ids, [137, 143, 183, 184, 185, 186])
            } else {
                XCTAssertEqual(ids, [137, 143, 183, 184, 185, 186, 187, 188])
                XCTAssertTrue(rows.contains(.stickerMetalSurfaceOutput(true)))
                XCTAssertTrue(rows.contains(.stickerMetalInt16Coefficients(false)))
            }
        }
    }

    func testCloseFocusFollowsTheEffectiveCameraAndRestoresItsValue() {
        var settings = ExperimentalUISettings.defaultSettings
        settings.videoMessageCloseFocus = false
        var environment = DebugControllerEntriesEnvironment(isMainApp: true, hasAccount: true, isDevAccount: false, modernVideoMessagePipelineKilled: false, networkEngineKind: "mtproto", useBetaFeatures: false)
        func rows() -> [DebugControllerEntry] {
            return debugControllerEntries(environment: environment, theme: defaultPresentationTheme, loggingSettings: .defaultSettings, experimentalSettings: settings, networkSettings: nil, networkEngineSettings: .defaultSettings)
        }
        let focusId = DebugControllerEntry.videoMessageCloseFocus(false).stableId
        settings.videoMessageCameraMode = .legacy
        XCTAssertFalse(rows().contains(where: { $0.stableId == focusId }))
        settings.videoMessageCameraMode = .hdBilinear
        settings.useModernVideoMessagePipeline = false
        XCTAssertFalse(rows().contains(where: { $0.stableId == focusId }))
        settings.useModernVideoMessagePipeline = nil
        environment.modernVideoMessagePipelineKilled = true
        XCTAssertFalse(rows().contains(where: { $0.stableId == focusId }))
        environment.modernVideoMessagePipelineKilled = false
        XCTAssertTrue(rows().contains(.videoMessageCloseFocus(false)))
    }

    func testNetworkOverridesRequireAnAccount() {
        for kind in [nil, "mtproto", "rust"] as [String?] {
            let rows = self.entries(isMainApp: true, isDevAccount: false, engineKind: kind, settings: .defaultSettings)
            XCTAssertEqual(rows.contains(.enableNetworkFramework(false)), kind != nil)
            XCTAssertEqual(rows.contains(.enableNetworkExperiments(true)), kind != nil)
            XCTAssertTrue(rows.contains(where: { $0.stableId == DebugControllerEntry.rustMTProtoEngine(false).stableId }))
        }
    }

    func testCpuSavingSwitchesAreShown() {
        let ids = Set(self.entries(isMainApp: true, isDevAccount: false, engineKind: "mtproto", settings: .defaultSettings).map(\.stableId))
        for entry: DebugControllerEntry in [.disableImageContentAnalysis(false), .disableLanguageRecognition(false), .enableVoipTcp(false), .forceListViewImplChatBackend(false)] {
            XCTAssertTrue(ids.contains(entry.stableId))
        }
    }
}

/// Settings stored by earlier builds carry keys for switches that no longer exist. They must decode, keeping every
/// value that still exists, or the user's other experimental settings would reset.
final class ExperimentalUISettingsCompatibilityTests: XCTestCase {
    private struct OldSettings: Encodable {
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: StringCodingKey.self)
            try container.encode(1 as Int32, forKey: "keepChatNavigationStack")
            try container.encode(1 as Int32, forKey: "chatListPhotos")
            try container.encode(1 as Int32, forKey: "knockoutWallpaper")
            try container.encode(1 as Int32, forKey: "enableVoipTcp")
            try container.encode(0 as Int32, forKey: "localTranscription")
            try container.encode(true, forKey: "enableReactionOverrides")
            try container.encode(true, forKey: "browserExperiment")
            try container.encode([Int32](), forKey: "accountReactionEffectOverrides")
            try container.encode(true, forKey: "disableImageContentAnalysis")
            try container.encode(true, forKey: "logLanguageRecognition")
            try container.encode(true, forKey: "storiesJpegExperiment")
            try container.encode(true, forKey: "crashOnMemoryPressure")
            try container.encode(true, forKey: "experimentalCallMute")
            try container.encode(true, forKey: "enableUpdates")
            try container.encode(true, forKey: "enablePWA")
            try container.encode(true, forKey: "forceClearGlass")
            try container.encode(true, forKey: "coreListChatBackend")
            try container.encode(true, forKey: "inputDecTextBackend")
            try container.encode(true, forKey: "forceRLottieBackend")
            try container.encode(false, forKey: "useModernVideoMessagePipeline")
            try container.encode("legacy", forKey: "videoMessageCameraMode")
            try container.encode("gpuLarge", forKey: "stickerRendererMode")
        }
    }

    func testOnDeviceTranscriptionIsOffByDefaultAndTheChoiceIsKept() throws {
        XCTAssertFalse(ExperimentalUISettings.defaultSettings.localTranscription)
        var settings = ExperimentalUISettings.defaultSettings
        settings.localTranscription = true
        let decoded = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertTrue(decoded.localTranscription)
    }

    func testOldBlobDecodesAndKeepsLiveValues() throws {
        let data = try EngineEncoder.encode(OldSettings())
        let settings = try EngineDecoder.decode(ExperimentalUISettings.self, from: data)
        XCTAssertTrue(settings.keepChatNavigationStack)
        XCTAssertTrue(settings.enableVoipTcp)
        XCTAssertFalse(settings.localTranscription)
        XCTAssertTrue(settings.disableImageContentAnalysis)
        XCTAssertTrue(settings.crashOnMemoryPressure)
        XCTAssertEqual(settings.useModernVideoMessagePipeline, false)
        XCTAssertEqual(settings.videoMessageCameraMode, .legacy)
        XCTAssertEqual(settings.stickerRendererMode, .cpu)
        // The old "force CoreList on" switch does not turn into the new opt-out.
        XCTAssertFalse(settings.forceListViewImplChatBackend)
    }

    func testCircleCloseFocusIsOnByDefaultAndInOldBlobs() throws {
        XCTAssertTrue(ExperimentalUISettings.defaultSettings.videoMessageCloseFocus)
        let settings = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(OldSettings()))
        XCTAssertTrue(settings.videoMessageCloseFocus)
    }

    /// A blob saved with the retired parallel-decode switches on still decodes, to the same settings as one without them.
    func testRetiredParallelDecodeKeysAreIgnored() throws {
        let withKeys = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(ParallelDecodeOnUnderOldKeys()))
        let withoutKeys = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(ParallelDecodeOnUnderOldKeys(includeRetiredKeys: false)))
        XCTAssertEqual(withKeys, withoutKeys)
    }

    private struct ParallelDecodeOnUnderOldKeys: Encodable {
        var includeRetiredKeys = true

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: StringCodingKey.self)
            try container.encode(Int32(0), forKey: "glassDebugDisabledGroups")
            if self.includeRetiredKeys {
                try container.encode(true, forKey: "stickerParallelQueues")
                try container.encode(true, forKey: "gifGridParallelDecode")
            }
        }
    }

    private struct CloseFocusOffUnderOldKey: Encodable {
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: StringCodingKey.self)
            try container.encode(false, forKey: "videoMessageCloseFocus")
        }
    }

    // Every saved blob from before the default flipped stores `false` under the old key, whether or not the
    // user ever touched the switch, so that value is ignored and the switch turns on once for everyone.
    func testCircleCloseFocusTurnsOnOnceForSettingsSavedWhileItWasOffByDefault() throws {
        let settings = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(CloseFocusOffUnderOldKey()))
        XCTAssertTrue(settings.videoMessageCloseFocus)
    }

    func testCircleCloseFocusTurnedOffAfterTheFlipStaysOff() throws {
        var settings = ExperimentalUISettings.defaultSettings
        settings.videoMessageCloseFocus = false
        let decoded = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertFalse(decoded.videoMessageCloseFocus)
    }

    func testRoundTrip() throws {
        var settings = ExperimentalUISettings.defaultSettings
        settings.forceListViewImplChatBackend = true
        settings.enableVoipTcp = true
        settings.videoMessageCloseFocus = false
        let decoded = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertEqual(decoded, settings)
    }
}
