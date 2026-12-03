import XCTest
import TelegramUIPreferences
@testable import NewsFeedSupport

/// `NewsBubbleMediaInputs` (Nanogram, NEWS-12): an expanded row keeps its chat bubble only while the settings its media
/// follow are the ones it was made with, so a change in Data and Storage or Power Saving reaches a kept bubble.
/// These tests pin the struct's fields and its `==` only. The view's wiring is not covered: `NewsBubbleInputs.isSame`
/// comparing `media`, and NewsExpandedPostContentView passing the energy settings in effect
/// (`sharedContext.energyUsageSettings`, not `currentAutomaticMediaDownloadSettings.energyUsageSettings`).
final class NewsBubbleMediaInputsTests: XCTestCase {
    private func inputs(downloads: MediaAutoDownloadSettings = .defaultSettings, energy: EnergyUsageSettings = .default, loadsMedia: Bool = true) -> NewsBubbleMediaInputs {
        return NewsBubbleMediaInputs(downloads: downloads, energy: energy, loadsMedia: loadsMedia)
    }

    func testTheSameSettingsKeepTheBubble() {
        XCTAssertEqual(self.inputs(), self.inputs())
        XCTAssertEqual(self.inputs(energy: .powerSavingDefault, loadsMedia: false), self.inputs(energy: .powerSavingDefault, loadsMedia: false))
    }

    // Data and Storage: automatic downloads turned off on cellular, or a lower preset on Wi-Fi.
    func testChangedAutomaticDownloadsMakeTheBubbleAgain() {
        var cellularOff = MediaAutoDownloadSettings.defaultSettings
        cellularOff.cellular.enabled = false
        XCTAssertNotEqual(self.inputs(), self.inputs(downloads: cellularOff))

        var wifiLow = MediaAutoDownloadSettings.defaultSettings
        wifiLow.wifi.preset = .low
        XCTAssertNotEqual(self.inputs(), self.inputs(downloads: wifiLow))
    }

    // Autoplay lives in the stored energy settings (Power Saving's switches), which the downloads carry too.
    func testChangedStoredAutoplayMakesTheBubbleAgain() {
        var noVideoAutoplay = MediaAutoDownloadSettings.defaultSettings
        noVideoAutoplay.energyUsageSettings.autoplayVideo = false
        XCTAssertNotEqual(self.inputs(), self.inputs(downloads: noVideoAutoplay))
    }

    // Power Saving turned on by the battery level or the system leaves the stored settings as they are: only the
    // settings in effect change, and the bubble reads those as it lays out.
    func testPowerSavingInEffectMakesTheBubbleAgain() {
        XCTAssertNotEqual(self.inputs(energy: .default), self.inputs(energy: .powerSavingDefault))

        var noGifAutoplay = EnergyUsageSettings.default
        noGifAutoplay.autoplayGif = false
        XCTAssertNotEqual(self.inputs(), self.inputs(energy: noGifAutoplay))
    }

    // News loaded beside the selected tab makes its bubbles without downloads; the first open makes them again.
    func testTheFirstOpenMakesTheBubbleAgain() {
        XCTAssertNotEqual(self.inputs(loadsMedia: false), self.inputs(loadsMedia: true))
    }
}
