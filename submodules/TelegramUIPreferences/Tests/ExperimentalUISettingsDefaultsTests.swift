import XCTest
@testable import TelegramUIPreferences

/// Stickers render on the CPU by default again (2026-12-17: the Metal path adds GPU work and main hops per frame without
/// removing the CPU work) and custom emoji use the YUVA path. The settings blob is saved whole, so a phone that ever saved
/// debug settings already holds the old defaults; it is upgraded once, and a choice made after that is kept.
final class ExperimentalUISettingsDefaultsTests: XCTestCase {
    private func decode(_ json: String) throws -> ExperimentalUISettings {
        return try JSONDecoder().decode(ExperimentalUISettings.self, from: Data(json.utf8))
    }

    private func roundTrip(_ settings: ExperimentalUISettings) throws -> ExperimentalUISettings {
        return try JSONDecoder().decode(ExperimentalUISettings.self, from: JSONEncoder().encode(settings))
    }

    func testNewInstallsUseTheCPUStickersAndTheBestStrategyEverywhere() {
        let settings = ExperimentalUISettings.defaultSettings
        XCTAssertEqual(settings.stickerRendererMode, .cpu)
        XCTAssertEqual(settings.stickerClock, .displayLink)
        XCTAssertTrue(settings.stickerSurfaceContents)
        XCTAssertTrue(settings.videoStickerHardwareVP9)
        XCTAssertTrue(settings.gifHardwareDecode)
        XCTAssertFalse(settings.stickerMetalSurfaceOutput)
        XCTAssertFalse(settings.stickerMetalInt16Coefficients)
        XCTAssertTrue(settings.compressedEmojiCache)
    }

    func testAnEmptyBlobUsesTheSameDefaults() throws {
        let settings = try self.decode("{}")
        XCTAssertEqual(settings, ExperimentalUISettings.defaultSettings)
        XCTAssertEqual(settings.stickerRendererMode, .cpu)
    }

    func testSettingsSavedWithTheOldDefaultsAreUpgradedOnce() throws {
        // What builds before the GPU default wrote: both renderers on the CPU, no revision key.
        let settings = try self.decode(#"{"compressedEmojiCache": 0, "stickerRendererMode": "cpu", "fakeGlass": 1}"#)
        XCTAssertEqual(settings.stickerRendererMode, .cpu)
        XCTAssertTrue(settings.compressedEmojiCache)
        XCTAssertTrue(settings.fakeGlass, "other flags are kept")
    }

    /// Revision 1 wrote `gpuLarge` for everyone and every save writes the whole struct, so a stored `gpuLarge` (revision 1)
    /// is the old default and moves to the new one; the same value saved at revision 2 is a choice.
    func testTheOldGPULargeDefaultMovesToCPUOnceAndALaterChoiceIsKept() throws {
        let old = try self.decode(#"{"compressedEmojiCache": 1, "stickerRendererMode": "gpuLarge", "nanogramDefaultsRevision": 1}"#)
        XCTAssertEqual(old.stickerRendererMode, .cpu)
        let blobWithoutRevision = try self.decode(#"{"stickerRendererMode": "gpuLarge"}"#)
        XCTAssertEqual(blobWithoutRevision.stickerRendererMode, .cpu)
        var chosen = old
        chosen.stickerRendererMode = .gpuLarge
        XCTAssertEqual(try self.roundTrip(chosen).stickerRendererMode, .gpuLarge, "picked after the upgrade: kept")
        XCTAssertEqual(try self.roundTrip(try self.roundTrip(chosen)).stickerRendererMode, .gpuLarge)
    }

    func testTheNewSwitchesRoundTripAndOldBlobsGetTheirDefaults() throws {
        var settings = try self.decode(#"{"nanogramDefaultsRevision": 1, "stickerRendererMode": "gpuAll"}"#)
        XCTAssertEqual(settings.stickerRendererMode, .gpuAll, "an explicit GPU for all stays")
        XCTAssertEqual(settings.stickerClock, .displayLink)
        XCTAssertTrue(settings.stickerSurfaceContents)
        XCTAssertTrue(settings.videoStickerHardwareVP9)
        XCTAssertTrue(settings.gifHardwareDecode)
        settings.stickerClock = .timer
        settings.stickerSurfaceContents = false
        settings.videoStickerHardwareVP9 = false
        settings.gifHardwareDecode = false
        settings.stickerMetalSurfaceOutput = true
        settings.stickerMetalInt16Coefficients = true
        let saved = try self.roundTrip(settings)
        XCTAssertEqual(saved.stickerClock, .timer)
        XCTAssertFalse(saved.stickerSurfaceContents)
        XCTAssertFalse(saved.videoStickerHardwareVP9)
        XCTAssertFalse(saved.gifHardwareDecode)
        XCTAssertTrue(saved.stickerMetalSurfaceOutput)
        XCTAssertTrue(saved.stickerMetalInt16Coefficients)
        XCTAssertEqual(saved, settings)
        let unknown = try self.decode(#"{"stickerClock": "somethingNew"}"#)
        XCTAssertEqual(unknown.stickerClock, .displayLink, "an unknown value falls back to the default")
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
