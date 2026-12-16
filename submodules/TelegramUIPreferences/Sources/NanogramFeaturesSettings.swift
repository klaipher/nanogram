import Foundation
import TelegramCore
import SwiftSignalKit

/// Settings > Nanogram Features > Video call codec. Auto (the default) is Telegram's behaviour: the app may send AV1 on
/// devices that allow it, under `Av1SendPowerPolicy`. Save Battery never sends AV1 (hardware H.265/H.264 only); receiving
/// AV1 is unaffected.
public enum NanogramCallVideoCodec: Int32, Equatable {
    case auto = 0
    case saveBattery = 1
}

/// Whether a call may send AV1: the power policy's answer, and not Save Battery.
public func av1SendAllowed(power: Bool, codec: NanogramCallVideoCodec) -> Bool {
    return power && codec != .saveBattery
}

/// Settings > Nanogram features: switches for Nanogram's own tweaks. Defaults are listed in the spec
/// docs/specs/search-operators.md (search operators on, link hygiene off).
public struct NanogramFeaturesSettings: Codable, Equatable {
    public var searchOperators: Bool
    public var stripTrackingParameters: Bool
    public var confirmTelegramLinks: Bool
    public var onDeviceTranslation: Bool
    /// Opus speech enhancement (LACE/NoLACE and bandwidth extension) while playing voice messages. Default off. Read when a
    /// decoder is opened, so a change applies from the next message played.
    public var voiceEnhancement: Bool
    /// Voice Transcription ▸ Engine: `TranscriptionEngineChoice`'s raw value (0 Automatic, the default; 1 Apple First).
    /// Whether messages are transcribed on the device at all is `SpeechRecognitionSettings`' switch, which upstream's
    /// Data and Storage ▸ Transcription shares.
    public var transcriptionEngine: Int32
    /// Voice Transcription ▸ Languages: the languages (tinylid labels) prepared ahead, and the one taken while tinylid
    /// isn't on the device yet (the first). English, Russian and Ukrainian by default.
    public var transcriptionLanguages: [String]
    /// Voice Transcription ▸ Show "Transcribe on Server" Button (on by default): under an on-device transcription, a tap
    /// asks Telegram's server for it (Premium, a boosted group, or the free weekly trial).
    public var transcribeOnServerButton: Bool
    /// News (on by default): the News tab, Add to News and everything behind them. Off, the tab is not built and no feed
    /// request, event or background run happens; the feed's caches are left as they are. News is for every account,
    /// whatever the server's `news_feed` says (owner decision 2026-12-15).
    public var news: Bool

    /// Video call codec: `NanogramCallVideoCodec`'s raw value (0 Auto, the default; 1 Save Battery). Follows changes during a call.
    public var callVideoCodecRaw: Int32

    public var callVideoCodec: NanogramCallVideoCodec {
        get {
            return NanogramCallVideoCodec(rawValue: self.callVideoCodecRaw) ?? .auto
        }
        set {
            self.callVideoCodecRaw = newValue.rawValue
        }
    }

    public static let defaultTranscriptionLanguages = ["en", "ru", "uk"]

    public static var defaultSettings: NanogramFeaturesSettings {
        return NanogramFeaturesSettings(searchOperators: true, stripTrackingParameters: false, confirmTelegramLinks: false, onDeviceTranslation: false, voiceEnhancement: false)
    }

    public init(searchOperators: Bool, stripTrackingParameters: Bool, confirmTelegramLinks: Bool, onDeviceTranslation: Bool = false, voiceEnhancement: Bool = false, transcriptionEngine: Int32 = 0, transcriptionLanguages: [String] = NanogramFeaturesSettings.defaultTranscriptionLanguages, transcribeOnServerButton: Bool = true, news: Bool = true, callVideoCodec: NanogramCallVideoCodec = .auto) {
        self.searchOperators = searchOperators
        self.stripTrackingParameters = stripTrackingParameters
        self.confirmTelegramLinks = confirmTelegramLinks
        self.onDeviceTranslation = onDeviceTranslation
        self.voiceEnhancement = voiceEnhancement
        self.transcriptionEngine = transcriptionEngine
        self.transcriptionLanguages = transcriptionLanguages
        self.transcribeOnServerButton = transcribeOnServerButton
        self.news = news
        self.callVideoCodecRaw = callVideoCodec.rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let defaults = NanogramFeaturesSettings.defaultSettings
        self.searchOperators = try container.decodeIfPresent(Bool.self, forKey: "searchOperators") ?? defaults.searchOperators
        self.stripTrackingParameters = try container.decodeIfPresent(Bool.self, forKey: "stripTrackingParameters") ?? defaults.stripTrackingParameters
        self.confirmTelegramLinks = try container.decodeIfPresent(Bool.self, forKey: "confirmTelegramLinks") ?? defaults.confirmTelegramLinks
        self.onDeviceTranslation = try container.decodeIfPresent(Bool.self, forKey: "onDeviceTranslation") ?? defaults.onDeviceTranslation
        self.voiceEnhancement = try container.decodeIfPresent(Bool.self, forKey: "voiceEnhancement") ?? defaults.voiceEnhancement
        self.transcriptionEngine = try container.decodeIfPresent(Int32.self, forKey: "transcriptionEngine") ?? defaults.transcriptionEngine
        self.transcriptionLanguages = try container.decodeIfPresent([String].self, forKey: "transcriptionLanguages") ?? defaults.transcriptionLanguages
        self.transcribeOnServerButton = try container.decodeIfPresent(Bool.self, forKey: "transcribeOnServerButton") ?? defaults.transcribeOnServerButton
        self.news = try container.decodeIfPresent(Bool.self, forKey: "news") ?? defaults.news
        self.callVideoCodecRaw = try container.decodeIfPresent(Int32.self, forKey: "callVideoCodec") ?? defaults.callVideoCodecRaw
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.searchOperators, forKey: "searchOperators")
        try container.encode(self.stripTrackingParameters, forKey: "stripTrackingParameters")
        try container.encode(self.confirmTelegramLinks, forKey: "confirmTelegramLinks")
        try container.encode(self.onDeviceTranslation, forKey: "onDeviceTranslation")
        try container.encode(self.voiceEnhancement, forKey: "voiceEnhancement")
        try container.encode(self.transcriptionEngine, forKey: "transcriptionEngine")
        try container.encode(self.transcriptionLanguages, forKey: "transcriptionLanguages")
        try container.encode(self.transcribeOnServerButton, forKey: "transcribeOnServerButton")
        try container.encode(self.news, forKey: "news")
        try container.encode(self.callVideoCodecRaw, forKey: "callVideoCodec")
    }

    /// The value the app last read, for places that cannot wait for a signal (opening and copying a link).
    /// SharedAccountContext keeps it up to date.
    public static let current = Atomic<NanogramFeaturesSettings>(value: NanogramFeaturesSettings.defaultSettings)

    /// `current`'s News switch.
    public static var newsIsSwitchedOn: Bool {
        return NanogramFeaturesSettings.current.with { $0.news }
    }
}

public func updateNanogramFeaturesSettingsInteractively(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (NanogramFeaturesSettings) -> NanogramFeaturesSettings) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.nanogramFeaturesSettings, { entry in
            let currentSettings: NanogramFeaturesSettings
            if let entry = entry?.get(NanogramFeaturesSettings.self) {
                currentSettings = entry
            } else {
                currentSettings = NanogramFeaturesSettings.defaultSettings
            }
            return SharedPreferencesEntry(f(currentSettings))
        })
    }
}
