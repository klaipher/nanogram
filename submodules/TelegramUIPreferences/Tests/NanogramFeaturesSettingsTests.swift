import XCTest
import TelegramCore
@testable import TelegramUIPreferences

final class NanogramFeaturesSettingsTests: XCTestCase {
    func testOnDeviceSwitchesAreOffByDefault() {
        XCTAssertFalse(NanogramFeaturesSettings.defaultSettings.onDeviceTranslation)
        XCTAssertFalse(ExperimentalUISettings.defaultSettings.localTranscription)
    }

    func testOnDeviceTranslationIsOffWhenTheKeyIsMissing() throws {
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"searchOperators\":true}".utf8))
        XCTAssertFalse(settings.onDeviceTranslation)
        XCTAssertTrue(settings.searchOperators)
    }

    func testOnDeviceTranslationChoiceSurvivesARoundTrip() throws {
        var settings = NanogramFeaturesSettings.defaultSettings
        settings.onDeviceTranslation = true
        let decoded = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.onDeviceTranslation)
    }

    func testOldTranscriptionDefaultDoesNotCarryOver() throws {
        let blob = Data("{\"localTranscriptionOnDevice\":1}".utf8)
        let settings = try JSONDecoder().decode(ExperimentalUISettings.self, from: blob)
        XCTAssertFalse(settings.localTranscription)
    }

    func testVoiceEnhancementIsOffByDefault() {
        XCTAssertFalse(NanogramFeaturesSettings.defaultSettings.voiceEnhancement)
    }

    func testVoiceEnhancementIsOffWhenTheKeyIsMissing() throws {
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"searchOperators\":true,\"onDeviceTranslation\":true}".utf8))
        XCTAssertFalse(settings.voiceEnhancement)
        XCTAssertTrue(settings.onDeviceTranslation)
    }

    func testVoiceEnhancementChoiceSurvivesARoundTrip() throws {
        var settings = NanogramFeaturesSettings.defaultSettings
        settings.voiceEnhancement = true
        let decoded = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.voiceEnhancement)
        XCTAssertEqual(decoded, settings)
    }

    // MARK: - Video call codec (owner decision 2026-12-15)

    func testCallVideoCodecIsAutoByDefaultAndWhenTheKeyIsMissing() throws {
        XCTAssertEqual(NanogramFeaturesSettings.defaultSettings.callVideoCodec, .auto)
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"searchOperators\":false,\"news\":true}".utf8))
        XCTAssertEqual(settings.callVideoCodec, .auto)
    }

    func testUnknownCallVideoCodecValueReadsAsAuto() throws {
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"callVideoCodec\":99}".utf8))
        XCTAssertEqual(settings.callVideoCodec, .auto)
    }

    func testSaveBatteryCallVideoCodecSurvivesARoundTrip() throws {
        var settings = NanogramFeaturesSettings.defaultSettings
        settings.callVideoCodec = .saveBattery
        let decoded = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.callVideoCodec, .saveBattery)
        XCTAssertEqual(decoded, settings)
        let postbox = try EngineDecoder.decode(NanogramFeaturesSettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertEqual(postbox, settings)
    }

    func testAv1SendAllowedDecision() {
        XCTAssertTrue(av1SendAllowed(power: true, codec: .auto))
        XCTAssertFalse(av1SendAllowed(power: false, codec: .auto))
        XCTAssertFalse(av1SendAllowed(power: true, codec: .saveBattery))
        XCTAssertFalse(av1SendAllowed(power: false, codec: .saveBattery))
    }

    // MARK: - News (owner decision 2026-12-15)

    func testNewsIsOnByDefaultAndWhenTheKeyIsMissing() throws {
        XCTAssertTrue(NanogramFeaturesSettings.defaultSettings.news)
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"searchOperators\":false}".utf8))
        XCTAssertTrue(settings.news)
    }

    func testNewsOffSurvivesARoundTrip() throws {
        var settings = NanogramFeaturesSettings.defaultSettings
        settings.news = false
        let decoded = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.news)
        XCTAssertEqual(decoded, settings)
        let postbox = try EngineDecoder.decode(NanogramFeaturesSettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertEqual(postbox, settings)
    }

    // MARK: - Voice Transcription (the owner's design of 2026-12-02)

    func testVoiceTranscriptionDefaults() {
        let settings = NanogramFeaturesSettings.defaultSettings
        XCTAssertEqual(settings.transcriptionEngine, 0)
        XCTAssertEqual(settings.transcriptionLanguages, ["en", "ru", "uk"])
        XCTAssertTrue(settings.transcribeOnServerButton)
        // On-device transcription itself is the speech settings' switch: on for everyone by default.
        XCTAssertTrue(SpeechRecognitionSettings.defaultSettings.transcribesLocally(isPremium: true))
        XCTAssertTrue(SpeechRecognitionSettings.defaultSettings.transcribesLocally(isPremium: false))
    }

    func testVoiceTranscriptionDefaultsWhenTheKeysAreMissing() throws {
        let settings = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: Data("{\"searchOperators\":false,\"voiceEnhancement\":true}".utf8))
        XCTAssertEqual(settings.transcriptionEngine, 0)
        XCTAssertEqual(settings.transcriptionLanguages, ["en", "ru", "uk"])
        XCTAssertTrue(settings.transcribeOnServerButton)
        XCTAssertTrue(settings.voiceEnhancement)
        XCTAssertFalse(settings.searchOperators)
    }

    func testVoiceTranscriptionChoicesSurviveARoundTrip() throws {
        var settings = NanogramFeaturesSettings.defaultSettings
        settings.transcriptionEngine = 1
        settings.transcriptionLanguages = ["uk", "de"]
        settings.transcribeOnServerButton = false
        let decoded = try JSONDecoder().decode(NanogramFeaturesSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        let postbox = try EngineDecoder.decode(NanogramFeaturesSettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertEqual(postbox, settings)
    }

    /// The old switch's "on" becomes the new switch on, for Premium and without; "off" (also its default, so it can't
    /// be told from untouched) leaves the new default.
    func testTheOldSwitchIsMigrated() throws {
        let stored = SpeechRecognitionSettings.defaultSettings.settingOnDeviceTranscription(false)
        let migrated = try XCTUnwrap(NanogramTranscriptionMigration.migrated(legacyOnDevice: true, speech: stored))
        XCTAssertTrue(migrated.transcribesLocally(isPremium: true))
        XCTAssertTrue(migrated.transcribesLocally(isPremium: false))
        XCTAssertEqual(migrated.liveText, stored.liveText)
        XCTAssertNil(NanogramTranscriptionMigration.migrated(legacyOnDevice: false, speech: stored))
        XCTAssertNil(NanogramTranscriptionMigration.migrated(legacyOnDevice: false, speech: .defaultSettings))
    }

    func testTheOldSwitchIsStillReadForTheMigration() throws {
        var settings = ExperimentalUISettings.defaultSettings
        settings.localTranscription = true
        let decoded = try EngineDecoder.decode(ExperimentalUISettings.self, from: try EngineEncoder.encode(settings))
        XCTAssertTrue(decoded.localTranscription)
    }
}
