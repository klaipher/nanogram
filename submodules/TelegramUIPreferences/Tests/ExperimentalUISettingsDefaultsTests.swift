import XCTest
@testable import TelegramUIPreferences

/// Large stickers on the Metal renderer and custom emoji on the YUVA path are on by default (both checked on
/// the owner's iPhone). The settings blob is saved whole, so a phone that ever saved debug settings already
/// holds the old defaults; it is upgraded once, and a choice made after that is kept.
final class ExperimentalUISettingsDefaultsTests: XCTestCase {
    private func decode(_ json: String) throws -> ExperimentalUISettings {
        return try JSONDecoder().decode(ExperimentalUISettings.self, from: Data(json.utf8))
    }

    private func roundTrip(_ settings: ExperimentalUISettings) throws -> ExperimentalUISettings {
        return try JSONDecoder().decode(ExperimentalUISettings.self, from: JSONEncoder().encode(settings))
    }

    func testNewInstallsUseTheGPURenderers() {
        let settings = ExperimentalUISettings.defaultSettings
        XCTAssertEqual(settings.stickerRendererMode, .gpuLarge)
        XCTAssertTrue(settings.compressedEmojiCache)
    }

    func testAnEmptyBlobUsesTheGPURenderers() throws {
        let settings = try self.decode("{}")
        XCTAssertEqual(settings.stickerRendererMode, .gpuLarge)
        XCTAssertTrue(settings.compressedEmojiCache)
    }

    func testSettingsSavedWithTheOldDefaultsAreUpgradedOnce() throws {
        // What builds before this change wrote: both renderers on the CPU, no revision key.
        let settings = try self.decode(#"{"compressedEmojiCache": 0, "stickerRendererMode": "cpu", "fakeGlass": 1}"#)
        XCTAssertEqual(settings.stickerRendererMode, .gpuLarge)
        XCTAssertTrue(settings.compressedEmojiCache)
        XCTAssertTrue(settings.fakeGlass, "other flags are kept")
    }

    /// The Debug Settings glass-group switches were removed; a blob saved with some group switched off still decodes, to
    /// the same settings as one without the key.
    func testTheRetiredGlassGroupsKeyIsIgnored() throws {
        XCTAssertEqual(try self.decode(#"{"glassDebugDisabledGroups": 6}"#), try self.decode("{}"))
    }

    func testAChoiceMadeAfterTheUpgradeIsKept() throws {
        var settings = try self.decode(#"{"compressedEmojiCache": 0, "stickerRendererMode": "cpu"}"#)
        settings.stickerRendererMode = .cpu
        settings.compressedEmojiCache = false
        let saved = try self.roundTrip(settings)
        XCTAssertEqual(saved.stickerRendererMode, .cpu)
        XCTAssertFalse(saved.compressedEmojiCache)
        XCTAssertEqual(try self.roundTrip(saved).stickerRendererMode, .cpu)
    }

    /// The removed "Circle Colour Decode" and the three call switches made permanent (livestream hardware decoding,
    /// native camera frames, system noise suppression) leave keys in old blobs; those blobs still decode.
    func testBlobsWithTheKeysOfRemovedSwitchesStillDecode() throws {
        let settings = try self.decode(#"{"videoMessageCameraMatrix": "cameraTag", "callsLivestreamHardwareDecodingDefaultOn": false, "callsNativeCapturePathDefaultOn": false, "callsSystemNoiseSuppressionDefaultOn": false, "videoMessageCameraMode": "vga"}"#)
        XCTAssertEqual(settings.videoMessageCameraMode, .vga)
        let saved = try self.roundTrip(settings)
        XCTAssertEqual(saved, settings)
    }

    func testGPUForAllIsNotDowngraded() throws {
        let settings = try self.decode(#"{"compressedEmojiCache": 1, "stickerRendererMode": "gpuAll"}"#)
        XCTAssertEqual(settings.stickerRendererMode, .gpuAll)
        XCTAssertTrue(settings.compressedEmojiCache)
    }

    /// Blobs saved by builds that still had the removed performance switches carry extra keys; they are ignored.
    func testBlobsWithRemovedSwitchKeysStillDecode() throws {
        let settings = try self.decode(#"{"displayLinkUpstreamRate": 1, "listAccessibilityImmediate": 1, "listScrollPacingLog": 1, "chatListRowReuse": 0, "chatScrollExperimentsDefaultOn": 0, "emojiPanelDefersHeavyWorkDefaultOn": 0, "backSwipePreparePreviousScreenDefaultOn": 0, "fakeGlass": 1}"#)
        XCTAssertTrue(settings.fakeGlass)
    }
}
