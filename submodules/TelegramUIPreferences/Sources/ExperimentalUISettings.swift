import Foundation
import TelegramCore
import SwiftSignalKit

public struct ExperimentalUISettings: Codable, Equatable {
    public enum VideoMessageCameraMode: String, CaseIterable {
        case legacy
        case vga
        case hdBilinear
        case hdLanczos
    }

    /// Debug Settings ▸ "Stickers: renderer". Which renderer an animated sticker node uses, together
    /// with the matching frame cache: today's CPU path, the Metal renderer for large stickers only, or
    /// the Metal renderer for every sticker node. Read when a node is created.
    public enum StickerRendererMode: String, CaseIterable {
        case cpu
        case gpuLarge
        case gpuAll
    }

    /// What ticks animated stickers; see `AnimatedStickerClock`. Read when stickers start playing.
    public enum StickerClock: String, CaseIterable {
        case displayLink
        case timer
    }

    public var keepChatNavigationStack: Bool
    public var skipReadHistory: Bool
    public var alwaysDisplayTyping: Bool
    public var crashOnLongQueries: Bool
    public var enableVoipTcp: Bool
    public var fakeGlass: Bool
    public var compressedEmojiCache: Bool
    public var localTranscription: Bool
    public var disableQuickReaction: Bool
    public var disableLanguageRecognition: Bool
    public var disableImageContentAnalysis: Bool
    public var crashOnMemoryPressure: Bool
    // Group calls: use GroupInstanceCustomImpl instead of the default, the PeerConnection-based
    // GroupInstanceReferenceImpl (the ios_calls_group_custom_impl app-config killswitch can turn it on too;
    // live streams always use the custom engine).
    public var groupCallCustomEngine: Bool
    // 1:1 calls: an overlay on the call screen that switches the camera's codec and bitrate cap live and shows the
    // engine's latest video stats (call versions 10.0.0 and 11.0.0).
    public var callVideoDebugControls: Bool
    /// A group call's in-app screen share goes out as the camera video of the main connection, on the reference engine.
    public var groupCallScreenShareAsCamera: Bool
    /// A group call's in-app screen share may send its top simulcast layer in AV1 when the SFU lists AV1 (the custom
    /// engine; GroupInstanceDescriptor::allowAv1ScreencastSending).
    public var groupCallAv1ScreenSharing: Bool
    /// Debug Settings ▸ "Group calls: DRED loss": the Opus DRED loss figure group calls send with, replacing the
    /// server's `group_call_dred_loss` (0: no DRED); nil: the server's (TelegramCallsUI `GroupCallDredSettings`).
    public var groupCallDredLossOverride: Int32?
    /// Debug Settings ▸ "Calls: DRED": Opus DRED in 1:1 calls on (true) or off (false) whatever the server's
    /// `audio_dred` says; nil: the server's (TelegramCallsUI `CallDredSettings`).
    public var callDredOverride: Bool?
    public var autoBenchmarkReflectors: Bool?
    public var checkSerializedData: Bool
    public var useInputDecEngine: Bool
    /// Debug Settings ▸ "Widgets in the runtime extension": message widgets booted from now on run in the Enhanced
    /// Security extension (iOS 26 and later, a build that embeds it), not in the app.
    public var widgetsInExtension: Bool
    /// Debug Settings ▸ "Widget engine": 0 the server's key (`ios_widgets_engine`), 1 QuickJS, 2 JavaScriptCore where it
    /// is available (MessageWidgetEngine.Override's raw values).
    public var widgetEngine: Int32
    /// Debug Settings ▸ "Chat: old list (ListViewImpl)". A device-local opt-out of CoreList for the chat history,
    /// which uses CoreList by default. Read when a chat's history list is created.
    public var forceListViewImplChatBackend: Bool
    public var coreListScrollTrace: Bool
    public var chatMediaEditorLegacy: Bool
    public var mediaGridLegacy: Bool
    public var sharedMediaGridLegacy: Bool
    public var storyLegacyVideoWriter: Bool
    public var chatLegacyVideoWriter: Bool
    public var chatSideListLegacy: Bool
    public var respectSystemMicrophone: Bool
    public var springSendAnimation: Bool
    public var chatCompanion: Bool
    /// Debug Settings ▸ "Wallet: fake transfers", offered to dev accounts only (and only honoured for them): a send
    /// from the transfer form sends nothing and closes as a registered transfer would, against a fixed balance.
    public var fakeWalletTransfers: Bool
    /// Debug Settings ▸ "Profile v2": profiles open on the v2 screen (`ProfileScreen`), off by default
    /// (`ProfileV2Killswitch.opensProfileV2`). Read at every open.
    public var profileV2: Bool
    /// Debug Settings ▸ "Chat list: legacy screen [Restart App]": this device keeps the old chat list
    /// (`ChatListControllerImpl`) instead of `ChatListV2Screen`, the default since 2026-11-25. Read once per process at
    /// launch (`SharedAccountContextImpl.latchChatListV2`); the server killswitch `ios_killswitch_disable_chat_list_v2`
    /// keeps the old screen for everybody (`ChatListV2Switch`). Stored under its own key: the old opt-in flag
    /// (`chatListV2`, false on nearly every install) is no longer read.
    public var chatListLegacy: Bool
    /// Debug Settings ▸ "Settings v2 [Restart App]": the Settings tab opens on `SettingsScreen`, off by default. Read once
    /// per process at launch (`SharedAccountContextImpl.latchSettingsV2`); the server killswitch
    /// `ios_killswitch_disable_settings_v2` overrides it (`SettingsV2Switch`).
    public var settingsV2: Bool
    /// The group call screen's Captions toggle, remembered across calls (`GroupCallCaptionsController`).
    public var groupCallCaptionsEnabled: Bool
    /// The captions language; nil until one is chosen or defaulted.
    public var groupCallCaptionsLocale: String?
    public var showCrashReportAlerts: Bool?
    public var useModernVideoMessagePipeline: Bool?
    public var videoMessageCameraMode: VideoMessageCameraMode
    /// Debug Settings ▸ "Concurrent Audio Session [Restart App]": `ConcurrentManagedAudioSession`, on by default; off
    /// selects the stack (`ManagedAudioSessionImpl`) at the next launch. The server's killswitch overrides it
    /// (`ConcurrentAudioSessionSwitch`). Mirrored to `UserDefaults` (`concurrentAudioSessionDefaultsKey`, on when absent)
    /// because the audio session is created before these settings load.
    public var concurrentAudioSession: Bool
    /// Debug Settings ▸ "Circle Close Focus (Macro)". On by default. The round-video camera (CameraNeo) opens
    /// the back camera as a virtual device with the ultra-wide, so iOS can switch to it for close subjects,
    /// with the 1x framing kept (`Camera.RoundVideoCloseFocus`). Read when the camera screen opens.
    public var videoMessageCloseFocus: Bool
    /// Debug Settings ▸ Performance ▸ Frame hitches: log with main-thread stacks. Off by default.
    public var frameHitchLog: Bool
    /// Debug Settings ▸ Streams & Calls ▸ "Advanced Ducking". Off by default (no device evidence yet). iOS 17+: the voice-processing unit lowers
    /// other audio only while someone speaks and by the smallest amount. Local audio-unit setting.
    public var callsAdvancedDucking: Bool
    /// Debug Settings ▸ Streams & Calls ▸ "Group Noise Suppression". 0 runs WebRTC's suppressor and
    /// RNNoise, 1 only WebRTC's, 2 (default, owner decision 2026-11) only RNNoise. Local only; applies from the next group call.
    public var callsGroupNoiseMode: Int32
    /// Debug Settings ▸ Streams & Calls ▸ "Thermal Video Limits". On by default (owner decision, 2026-11). While the device is hot or in Low Power
    /// Mode the camera picture handed to the encoder gets smaller and slower (a local output-format request;
    /// nothing is negotiated). Applies from the next level change.
    public var callsThermalVideoLadder: Bool
    /// Widgets, Live Activities and App Intents beyond the SiriKit widgets. Off by default.
    public var nanogramGlanceables: Bool
    public var stickerRendererMode: StickerRendererMode
    /// What ticks the animated stickers: the display link (default) or the previous GCD timer.
    public var stickerClock: StickerClock
    /// Sticker frames as IOSurface layer contents (default on).
    public var stickerSurfaceContents: Bool
    /// Hardware VP9 decoding of video stickers (default on).
    public var videoStickerHardwareVP9: Bool
    /// FFmpeg's VideoToolbox hwaccel for GIFs (default on).
    public var gifHardwareDecode: Bool
    /// Metal stickers output IOSurfaces, batched per tick (default off).
    public var stickerMetalSurfaceOutput: Bool
    /// Metal stickers' Huffman decoder writes Int16 coefficients (default off).
    public var stickerMetalInt16Coefficients: Bool

    public static let concurrentAudioSessionDefaultsKey = "telegram.experimental.concurrentAudioSession"

    public static var defaultSettings: ExperimentalUISettings {
        return ExperimentalUISettings(
            keepChatNavigationStack: false,
            skipReadHistory: false,
            alwaysDisplayTyping: false,
            crashOnLongQueries: false,
            enableVoipTcp: false,
            fakeGlass: false,
            compressedEmojiCache: true,
            localTranscription: false,
            disableQuickReaction: false,
            disableLanguageRecognition: false,
            disableImageContentAnalysis: false,
            crashOnMemoryPressure: false,
            groupCallCustomEngine: false,
            callVideoDebugControls: false,
            groupCallScreenShareAsCamera: false,
            groupCallAv1ScreenSharing: false,
            groupCallDredLossOverride: nil,
            callDredOverride: nil,
            autoBenchmarkReflectors: nil,
            checkSerializedData: false,
            useInputDecEngine: false,
            widgetsInExtension: false,
            widgetEngine: 0,
            forceListViewImplChatBackend: false,
            coreListScrollTrace: false,
            chatMediaEditorLegacy: false,
            mediaGridLegacy: false,
            sharedMediaGridLegacy: false,
            storyLegacyVideoWriter: false,
            chatLegacyVideoWriter: false,
            chatSideListLegacy: false,
            respectSystemMicrophone: false,
            springSendAnimation: false,
            chatCompanion: false,
            fakeWalletTransfers: false,
            profileV2: false,
            chatListLegacy: false,
            settingsV2: false,
            useModernVideoMessagePipeline: nil,
            showCrashReportAlerts: nil,
            concurrentAudioSession: true
        )
    }
    
    public init(
        keepChatNavigationStack: Bool,
        skipReadHistory: Bool,
        alwaysDisplayTyping: Bool,
        crashOnLongQueries: Bool,
        enableVoipTcp: Bool,
        fakeGlass: Bool,
        compressedEmojiCache: Bool,
        localTranscription: Bool,
        disableQuickReaction: Bool,
        disableLanguageRecognition: Bool,
        disableImageContentAnalysis: Bool,
        crashOnMemoryPressure: Bool,
        groupCallCustomEngine: Bool,
        callVideoDebugControls: Bool,
        groupCallScreenShareAsCamera: Bool,
        groupCallAv1ScreenSharing: Bool,
        groupCallDredLossOverride: Int32?,
        callDredOverride: Bool?,
        autoBenchmarkReflectors: Bool?,
        checkSerializedData: Bool,
        useInputDecEngine: Bool,
        widgetsInExtension: Bool,
        widgetEngine: Int32,
        forceListViewImplChatBackend: Bool,
        coreListScrollTrace: Bool,
        chatMediaEditorLegacy: Bool,
        mediaGridLegacy: Bool,
        sharedMediaGridLegacy: Bool,
        storyLegacyVideoWriter: Bool,
        chatLegacyVideoWriter: Bool,
        chatSideListLegacy: Bool,
        respectSystemMicrophone: Bool,
        springSendAnimation: Bool,
        chatCompanion: Bool,
        fakeWalletTransfers: Bool,
        profileV2: Bool,
        chatListLegacy: Bool,
        settingsV2: Bool = false,
        useModernVideoMessagePipeline: Bool? = nil,
        videoMessageCameraMode: VideoMessageCameraMode = .hdBilinear,
        stickerRendererMode: StickerRendererMode = .cpu,
        stickerClock: StickerClock = .displayLink,
        stickerSurfaceContents: Bool = true,
        videoStickerHardwareVP9: Bool = true,
        gifHardwareDecode: Bool = true,
        stickerMetalSurfaceOutput: Bool = false,
        stickerMetalInt16Coefficients: Bool = false,
        showCrashReportAlerts: Bool? = nil,
        groupCallCaptionsEnabled: Bool = false,
        groupCallCaptionsLocale: String? = nil,
        concurrentAudioSession: Bool = true,
        videoMessageCloseFocus: Bool = true,
        frameHitchLog: Bool = false,
        callsAdvancedDucking: Bool = false,
        callsGroupNoiseMode: Int32 = 2,
        callsThermalVideoLadder: Bool = true,
        nanogramGlanceables: Bool = false
    ) {
        self.keepChatNavigationStack = keepChatNavigationStack
        self.skipReadHistory = skipReadHistory
        self.alwaysDisplayTyping = alwaysDisplayTyping
        self.crashOnLongQueries = crashOnLongQueries
        self.enableVoipTcp = enableVoipTcp
        self.fakeGlass = fakeGlass
        self.compressedEmojiCache = compressedEmojiCache
        self.localTranscription = localTranscription
        self.disableQuickReaction = disableQuickReaction
        self.disableLanguageRecognition = disableLanguageRecognition
        self.disableImageContentAnalysis = disableImageContentAnalysis
        self.crashOnMemoryPressure = crashOnMemoryPressure
        self.groupCallCustomEngine = groupCallCustomEngine
        self.callVideoDebugControls = callVideoDebugControls
        self.groupCallScreenShareAsCamera = groupCallScreenShareAsCamera
        self.groupCallAv1ScreenSharing = groupCallAv1ScreenSharing
        self.groupCallDredLossOverride = groupCallDredLossOverride
        self.callDredOverride = callDredOverride
        self.autoBenchmarkReflectors = autoBenchmarkReflectors
        self.checkSerializedData = checkSerializedData
        self.useInputDecEngine = useInputDecEngine
        self.widgetsInExtension = widgetsInExtension
        self.widgetEngine = widgetEngine
        self.forceListViewImplChatBackend = forceListViewImplChatBackend
        self.coreListScrollTrace = coreListScrollTrace
        self.chatMediaEditorLegacy = chatMediaEditorLegacy
        self.mediaGridLegacy = mediaGridLegacy
        self.sharedMediaGridLegacy = sharedMediaGridLegacy
        self.storyLegacyVideoWriter = storyLegacyVideoWriter
        self.chatLegacyVideoWriter = chatLegacyVideoWriter
        self.chatSideListLegacy = chatSideListLegacy
        self.respectSystemMicrophone = respectSystemMicrophone
        self.springSendAnimation = springSendAnimation
        self.chatCompanion = chatCompanion
        self.fakeWalletTransfers = fakeWalletTransfers
        self.profileV2 = profileV2
        self.chatListLegacy = chatListLegacy
        self.settingsV2 = settingsV2
        self.showCrashReportAlerts = showCrashReportAlerts
        self.useModernVideoMessagePipeline = useModernVideoMessagePipeline
        self.videoMessageCameraMode = videoMessageCameraMode
        self.groupCallCaptionsEnabled = groupCallCaptionsEnabled
        self.groupCallCaptionsLocale = groupCallCaptionsLocale
        self.concurrentAudioSession = concurrentAudioSession
        self.videoMessageCloseFocus = videoMessageCloseFocus
        self.stickerRendererMode = stickerRendererMode
        self.stickerClock = stickerClock
        self.stickerSurfaceContents = stickerSurfaceContents
        self.videoStickerHardwareVP9 = videoStickerHardwareVP9
        self.gifHardwareDecode = gifHardwareDecode
        self.stickerMetalSurfaceOutput = stickerMetalSurfaceOutput
        self.stickerMetalInt16Coefficients = stickerMetalInt16Coefficients
        self.frameHitchLog = frameHitchLog
        self.callsAdvancedDucking = callsAdvancedDucking
        self.callsGroupNoiseMode = callsGroupNoiseMode
        self.callsThermalVideoLadder = callsThermalVideoLadder
        self.nanogramGlanceables = nanogramGlanceables
    }
    
    /// Revision of Nanogram's defaults that a saved blob was written with. Revision 1 turned on large
    /// stickers on the Metal renderer and custom emoji on the YUVA path. Every save writes the current
    /// revision, so an older blob is upgraded once and a later choice is kept. Revision 2 made the CPU renderer the
    /// default again (the Metal path adds GPU work and main hops without removing the CPU work).
    static let nanogramDefaultsRevision: Int32 = 2

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let savedDefaultsRevision = try container.decodeIfPresent(Int32.self, forKey: "nanogramDefaultsRevision") ?? 0

        self.keepChatNavigationStack = (try container.decodeIfPresent(Int32.self, forKey: "keepChatNavigationStack") ?? 0) != 0
        self.skipReadHistory = (try container.decodeIfPresent(Int32.self, forKey: "skipReadHistory") ?? 0) != 0
        self.alwaysDisplayTyping = (try container.decodeIfPresent(Int32.self, forKey: "alwaysDisplayTyping") ?? 0) != 0
        self.crashOnLongQueries = (try container.decodeIfPresent(Int32.self, forKey: "crashOnLongQueries") ?? 0) != 0
        self.enableVoipTcp = (try container.decodeIfPresent(Int32.self, forKey: "enableVoipTcp") ?? 0) != 0
        self.fakeGlass = (try container.decodeIfPresent(Int32.self, forKey: "fakeGlass") ?? 0) != 0
        self.compressedEmojiCache = (try container.decodeIfPresent(Int32.self, forKey: "compressedEmojiCache") ?? 1) != 0
        self.localTranscription = (try container.decodeIfPresent(Int32.self, forKey: "nanogramOnDeviceTranscription") ?? 0) != 0
        self.disableQuickReaction = try container.decodeIfPresent(Bool.self, forKey: "disableQuickReaction") ?? false
        self.disableLanguageRecognition = try container.decodeIfPresent(Bool.self, forKey: "disableLanguageRecognition") ?? false
        self.disableImageContentAnalysis = try container.decodeIfPresent(Bool.self, forKey: "disableImageContentAnalysis") ?? false
        self.crashOnMemoryPressure = try container.decodeIfPresent(Bool.self, forKey: "crashOnMemoryPressure") ?? false
        // "groupCallReferenceEngine" (the old opt-in, upstream 13.2) is no longer read: the reference engine became the
        // default in upstream 13.5 and the switch now opts into the custom engine.
        self.groupCallCustomEngine = try container.decodeIfPresent(Bool.self, forKey: "groupCallCustomEngine") ?? false
        self.callVideoDebugControls = try container.decodeIfPresent(Bool.self, forKey: "callVideoDebugControls") ?? false
        self.groupCallScreenShareAsCamera = try container.decodeIfPresent(Bool.self, forKey: "groupCallScreenShareAsCamera") ?? false
        self.groupCallAv1ScreenSharing = try container.decodeIfPresent(Bool.self, forKey: "groupCallAv1ScreenSharing") ?? false
        self.groupCallDredLossOverride = try container.decodeIfPresent(Int32.self, forKey: "groupCallDredLossOverride")
        self.callDredOverride = try container.decodeIfPresent(Bool.self, forKey: "callDredOverride")
        self.autoBenchmarkReflectors = try container.decodeIfPresent(Bool.self, forKey: "autoBenchmarkReflectors")
        // "forceSpeechAnalyzer" (Debug Settings ▸ "Force SpeechAnalyzer", removed 2026-11-25) may still be stored: not read.
        self.checkSerializedData = try container.decodeIfPresent(Bool.self, forKey: "checkSerializedData") ?? false
        // `?? false` like its neighbours: an existing settings blob predates this key, and a
        // decode failure here would reset every other experimental flag the user has set.
        self.useInputDecEngine = try container.decodeIfPresent(Bool.self, forKey: "useInputDecEngine") ?? false
        self.widgetsInExtension = try container.decodeIfPresent(Bool.self, forKey: "widgetsInExtension") ?? false
        self.widgetEngine = try container.decodeIfPresent(Int32.self, forKey: "widgetEngine") ?? 0
        self.forceListViewImplChatBackend = try container.decodeIfPresent(Bool.self, forKey: "forceListViewImplChatBackend") ?? false
        self.coreListScrollTrace = try container.decodeIfPresent(Bool.self, forKey: "coreListScrollTrace") ?? false
        self.chatMediaEditorLegacy = try container.decodeIfPresent(Bool.self, forKey: "chatMediaEditorLegacy") ?? false
        self.mediaGridLegacy = try container.decodeIfPresent(Bool.self, forKey: "mediaGridLegacy") ?? false
        self.sharedMediaGridLegacy = try container.decodeIfPresent(Bool.self, forKey: "sharedMediaGridLegacy") ?? false
        self.storyLegacyVideoWriter = try container.decodeIfPresent(Bool.self, forKey: "storyLegacyVideoWriter") ?? false
        self.chatLegacyVideoWriter = try container.decodeIfPresent(Bool.self, forKey: "chatLegacyVideoWriter") ?? false
        self.chatSideListLegacy = try container.decodeIfPresent(Bool.self, forKey: "chatSideListLegacy") ?? false
        self.respectSystemMicrophone = try container.decodeIfPresent(Bool.self, forKey: "respectSystemMicrophone") ?? false
        self.springSendAnimation = try container.decodeIfPresent(Bool.self, forKey: "springSendAnimation") ?? false
        self.chatCompanion = try container.decodeIfPresent(Bool.self, forKey: "chatCompanion") ?? false
        self.fakeWalletTransfers = try container.decodeIfPresent(Bool.self, forKey: "fakeWalletTransfers") ?? false
        self.profileV2 = try container.decodeIfPresent(Bool.self, forKey: "profileV2") ?? false
        self.chatListLegacy = try container.decodeIfPresent(Bool.self, forKey: "chatListLegacy") ?? false
        self.settingsV2 = try container.decodeIfPresent(Bool.self, forKey: "settingsV2") ?? false
        self.showCrashReportAlerts = try container.decodeIfPresent(Bool.self, forKey: "showCrashReportAlerts")
        self.useModernVideoMessagePipeline = try container.decodeIfPresent(Bool.self, forKey: "useModernVideoMessagePipeline")
        self.videoMessageCameraMode = (try container.decodeIfPresent(String.self, forKey: "videoMessageCameraMode")).flatMap(VideoMessageCameraMode.init(rawValue:)) ?? .hdBilinear
        self.groupCallCaptionsEnabled = try container.decodeIfPresent(Bool.self, forKey: "groupCallCaptionsEnabled") ?? false
        self.groupCallCaptionsLocale = try container.decodeIfPresent(String.self, forKey: "groupCallCaptionsLocale")
        self.concurrentAudioSession = try container.decodeIfPresent(Bool.self, forKey: "concurrentAudioSession") ?? true
        self.stickerRendererMode = (try container.decodeIfPresent(String.self, forKey: "stickerRendererMode")).flatMap(StickerRendererMode.init(rawValue:)) ?? .cpu
        self.stickerClock = (try container.decodeIfPresent(String.self, forKey: "stickerClock")).flatMap(StickerClock.init(rawValue:)) ?? .displayLink
        self.stickerSurfaceContents = try container.decodeIfPresent(Bool.self, forKey: "stickerSurfaceContents") ?? true
        self.videoStickerHardwareVP9 = try container.decodeIfPresent(Bool.self, forKey: "videoStickerHardwareVP9") ?? true
        self.gifHardwareDecode = try container.decodeIfPresent(Bool.self, forKey: "gifHardwareDecode") ?? true
        self.stickerMetalSurfaceOutput = try container.decodeIfPresent(Bool.self, forKey: "stickerMetalSurfaceOutput") ?? false
        self.stickerMetalInt16Coefficients = try container.decodeIfPresent(Bool.self, forKey: "stickerMetalInt16Coefficients") ?? false
        // Stored under a new key since the default became on: every blob saved before that holds `false` under
        // the old "videoMessageCloseFocus" key whether or not the user touched the switch, so it is ignored.
        self.videoMessageCloseFocus = try container.decodeIfPresent(Bool.self, forKey: "videoMessageCloseFocusOn") ?? true
        self.frameHitchLog = try container.decodeIfPresent(Bool.self, forKey: "frameHitchLog") ?? false
        // The call switches below defaulted to off and became on (owner decision, 2026-11). The whole struct is saved on every change, so
        // an install that ever opened Debug Settings holds an explicit `false` under the old keys that the user never
        // chose. They are read from new keys (as with advanced ducking): only a choice made after the change counts.
        // A new key: it defaulted to on at first, so every blob saved under "callsAdvancedDucking" holds `true`
        // whether or not the user touched the switch. That value is ignored; the switch is off until A/B-tested.
        self.callsAdvancedDucking = try container.decodeIfPresent(Bool.self, forKey: "callsAdvancedDuckingOptIn") ?? false
        // The keys of the removed switches (livestream hardware decoding, native camera frames, system noise suppression, "Circle Colour Decode", low-latency encoder, narrowband processing, keep audio mode, background video drop)
        // are simply no longer read: those behaviours are always on.
        // Same for the group noise mode (it was 0, "both", unless chosen) and the thermal ladder.
        self.callsGroupNoiseMode = try container.decodeIfPresent(Int32.self, forKey: "callsGroupNoiseModeRNNoiseDefault") ?? 2
        self.callsThermalVideoLadder = try container.decodeIfPresent(Bool.self, forKey: "callsThermalVideoLadderDefaultOn") ?? true
        // "glassDebugDisabledGroups" (Debug Settings ▸ Glass groups, removed 2026-12-01) is no longer read: chat glass is never
        // replaced by a solid fill.
        // "stickerParallelQueues" and "gifGridParallelDecode" (removed 2026-12-01) are no longer read: stickers and GIF tiles
        // always decode on their single shared queue.
        self.nanogramGlanceables = try container.decodeIfPresent(Bool.self, forKey: "nanogramGlanceables") ?? false

        if savedDefaultsRevision < 1 {
            // Saved before the GPU renderers became the default: both were the old CPU defaults.
            if self.stickerRendererMode == .cpu {
                self.stickerRendererMode = .gpuLarge
            }
            self.compressedEmojiCache = true
        }
        if savedDefaultsRevision < 2 && self.stickerRendererMode == .gpuLarge {
            // Saved while `.gpuLarge` was the default (revision 1 wrote it for everyone, and every save writes the whole
            // struct), so it is the old default and not a choice. The default is the CPU renderer now. A `.gpuAll` is
            // a choice and stays; an explicit `.gpuLarge` has to be picked again.
            self.stickerRendererMode = .cpu
        }
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)

        try container.encode((self.keepChatNavigationStack ? 1 : 0) as Int32, forKey: "keepChatNavigationStack")
        try container.encode((self.skipReadHistory ? 1 : 0) as Int32, forKey: "skipReadHistory")
        try container.encode((self.alwaysDisplayTyping ? 1 : 0) as Int32, forKey: "alwaysDisplayTyping")
        try container.encode((self.crashOnLongQueries ? 1 : 0) as Int32, forKey: "crashOnLongQueries")
        try container.encode((self.enableVoipTcp ? 1 : 0) as Int32, forKey: "enableVoipTcp")
        try container.encode((self.fakeGlass ? 1 : 0) as Int32, forKey: "fakeGlass")
        try container.encode((self.compressedEmojiCache ? 1 : 0) as Int32, forKey: "compressedEmojiCache")
        try container.encode((self.localTranscription ? 1 : 0) as Int32, forKey: "nanogramOnDeviceTranscription")
        try container.encode(self.disableQuickReaction, forKey: "disableQuickReaction")
        try container.encode(self.disableLanguageRecognition, forKey: "disableLanguageRecognition")
        try container.encode(self.disableImageContentAnalysis, forKey: "disableImageContentAnalysis")
        try container.encode(self.crashOnMemoryPressure, forKey: "crashOnMemoryPressure")
        try container.encode(self.groupCallCustomEngine, forKey: "groupCallCustomEngine")
        try container.encode(self.callVideoDebugControls, forKey: "callVideoDebugControls")
        try container.encode(self.groupCallScreenShareAsCamera, forKey: "groupCallScreenShareAsCamera")
        try container.encode(self.groupCallAv1ScreenSharing, forKey: "groupCallAv1ScreenSharing")
        try container.encodeIfPresent(self.groupCallDredLossOverride, forKey: "groupCallDredLossOverride")
        try container.encodeIfPresent(self.callDredOverride, forKey: "callDredOverride")
        try container.encodeIfPresent(self.autoBenchmarkReflectors, forKey: "autoBenchmarkReflectors")
        try container.encodeIfPresent(self.checkSerializedData, forKey: "checkSerializedData")
        try container.encodeIfPresent(self.useInputDecEngine, forKey: "useInputDecEngine")
        try container.encodeIfPresent(self.widgetsInExtension, forKey: "widgetsInExtension")
        try container.encodeIfPresent(self.widgetEngine, forKey: "widgetEngine")
        try container.encode(self.forceListViewImplChatBackend, forKey: "forceListViewImplChatBackend")
        try container.encodeIfPresent(self.coreListScrollTrace, forKey: "coreListScrollTrace")
        try container.encodeIfPresent(self.chatMediaEditorLegacy, forKey: "chatMediaEditorLegacy")
        try container.encodeIfPresent(self.mediaGridLegacy, forKey: "mediaGridLegacy")
        try container.encodeIfPresent(self.sharedMediaGridLegacy, forKey: "sharedMediaGridLegacy")
        try container.encodeIfPresent(self.storyLegacyVideoWriter, forKey: "storyLegacyVideoWriter")
        try container.encodeIfPresent(self.chatLegacyVideoWriter, forKey: "chatLegacyVideoWriter")
        try container.encodeIfPresent(self.chatSideListLegacy, forKey: "chatSideListLegacy")
        try container.encodeIfPresent(self.respectSystemMicrophone, forKey: "respectSystemMicrophone")
        try container.encodeIfPresent(self.springSendAnimation, forKey: "springSendAnimation")
        try container.encodeIfPresent(self.chatCompanion, forKey: "chatCompanion")
        try container.encodeIfPresent(self.fakeWalletTransfers, forKey: "fakeWalletTransfers")
        try container.encode(self.profileV2, forKey: "profileV2")
        try container.encode(self.chatListLegacy, forKey: "chatListLegacy")
        try container.encode(self.settingsV2, forKey: "settingsV2")
        try container.encodeIfPresent(self.showCrashReportAlerts, forKey: "showCrashReportAlerts")
        try container.encodeIfPresent(self.useModernVideoMessagePipeline, forKey: "useModernVideoMessagePipeline")
        try container.encode(self.videoMessageCameraMode.rawValue, forKey: "videoMessageCameraMode")
        try container.encode(self.groupCallCaptionsEnabled, forKey: "groupCallCaptionsEnabled")
        try container.encodeIfPresent(self.groupCallCaptionsLocale, forKey: "groupCallCaptionsLocale")
        try container.encode(self.concurrentAudioSession, forKey: "concurrentAudioSession")
        try container.encode(self.stickerRendererMode.rawValue, forKey: "stickerRendererMode")
        try container.encode(self.stickerClock.rawValue, forKey: "stickerClock")
        try container.encode(self.stickerSurfaceContents, forKey: "stickerSurfaceContents")
        try container.encode(self.videoStickerHardwareVP9, forKey: "videoStickerHardwareVP9")
        try container.encode(self.gifHardwareDecode, forKey: "gifHardwareDecode")
        try container.encode(self.stickerMetalSurfaceOutput, forKey: "stickerMetalSurfaceOutput")
        try container.encode(self.stickerMetalInt16Coefficients, forKey: "stickerMetalInt16Coefficients")
        try container.encode(self.videoMessageCloseFocus, forKey: "videoMessageCloseFocusOn")
        try container.encode(self.frameHitchLog, forKey: "frameHitchLog")
        try container.encode(self.callsAdvancedDucking, forKey: "callsAdvancedDuckingOptIn")
        try container.encode(self.callsGroupNoiseMode, forKey: "callsGroupNoiseModeRNNoiseDefault")
        try container.encode(self.callsThermalVideoLadder, forKey: "callsThermalVideoLadderDefaultOn")
        try container.encode(self.nanogramGlanceables, forKey: "nanogramGlanceables")
        try container.encode(ExperimentalUISettings.nanogramDefaultsRevision, forKey: "nanogramDefaultsRevision")
    }
}

public extension ExperimentalUISettings {
    /// Debug ▸ Reset Debug Settings: every Debug switch back to its default, keeping the fields Settings ▸ Nanogram
    /// Features owns (the legacy on-device transcription flag, Widgets/Live Activities/Shortcuts). The four call
    /// switches live in Debug Settings again since 2026-12-15, so they are reset like the others. The Bot Widgets switch
    /// is not in these settings (UserDefaults); the Reset Debug Settings row turns it off through
    /// `MessageWidgetLocalSettings.resetToDefaults()`.
    func resettingDebugSwitches() -> ExperimentalUISettings {
        var result = ExperimentalUISettings.defaultSettings
        result.localTranscription = self.localTranscription
        result.nanogramGlanceables = self.nanogramGlanceables
        return result
    }
}

public func updateExperimentalUISettingsInteractively(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (ExperimentalUISettings) -> ExperimentalUISettings) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { entry in
            let currentSettings: ExperimentalUISettings
            if let entry = entry?.get(ExperimentalUISettings.self) {
                currentSettings = entry
            } else {
                currentSettings = .defaultSettings
            }
            return SharedPreferencesEntry(f(currentSettings))
        })
    }
}
