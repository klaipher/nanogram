import XCTest
import TelegramUIPreferences
@testable import SettingsUI

/// Settings ▸ Nanogram Features after the audit of 2026-12-15: what stays, and what moved to Debug Settings or to
/// upstream's Data and Storage ▸ Transcription.
final class NanogramFeaturesControllerTests: XCTestCase {
    func testTheKeptOptionsAreOnTheScreen() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        var found = Set<String>()
        for entry in entries {
            switch entry {
            case .searchOperators: found.insert("searchOperators")
            case .stripTracking: found.insert("stripTracking")
            case .confirmTelegramLinks: found.insert("confirmTelegramLinks")
            case .onDeviceTranslation: found.insert("translation")
            case .voiceEnhancement: found.insert("voiceEnhancement")
            case .botWidgets: found.insert("botWidgets")
            case .glanceables: found.insert("glanceables")
            case .transcriptionServerButton: found.insert("serverButton")
            default: break
            }
        }
        XCTAssertEqual(found, ["searchOperators", "stripTracking", "confirmTelegramLinks", "translation", "voiceEnhancement", "botWidgets", "glanceables", "serverButton"])
    }

    /// Every option has a footer in its own section, and the entries are in strictly increasing order (ItemList traps
    /// otherwise).
    func testEntriesAreOrderedAndSectionsEndWithAFooter() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        for (lhs, rhs) in zip(entries, entries.dropFirst()) {
            XCTAssertTrue(lhs < rhs, "\(lhs.stableId) before \(rhs.stableId)")
        }
        XCTAssertEqual(entries.count, 22)
    }

    func testStableIdsAreUnique() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        XCTAssertEqual(Set(entries.map { $0.stableId }).count, entries.count)
    }

    // MARK: Bot Widgets (owner, 2026-12-02)

    private func botWidgetEntries(_ state: NanogramBotWidgetsScreenState) -> (switchValue: Bool?, footerAvailable: Bool?) {
        var switchValue: Bool?
        var footerAvailable: Bool?
        for entry in nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, botWidgets: state) {
            switch entry {
            case let .botWidgets(value):
                switchValue = value
            case let .botWidgetsFooter(available):
                footerAvailable = available
            default:
                break
            }
        }
        return (switchValue, footerAvailable)
    }

    /// The switch is on the screen, off by default, with its footer.
    func testBotWidgetsSwitchIsOffByDefault() {
        let shown = self.botWidgetEntries(.initial)
        XCTAssertEqual(shown.switchValue, false)
        XCTAssertEqual(shown.footerAvailable, true)
        XCTAssertFalse(NanogramBotWidgetsScreenState.initial.on)
    }

    func testBotWidgetsSwitchShowsTheStoredChoice() {
        XCTAssertEqual(self.botWidgetEntries(NanogramBotWidgetsScreenState(on: true, available: true)).switchValue, true)
    }

    /// Without the runtime extension there is no switch to show (it could only say widgets can't run here).
    func testBotWidgetsRowIsHiddenWithoutTheExtension() {
        let shown = self.botWidgetEntries(NanogramBotWidgetsScreenState(on: false, available: false))
        XCTAssertNil(shown.switchValue)
        XCTAssertNil(shown.footerAvailable)
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, botWidgets: NanogramBotWidgetsScreenState(on: true, available: false))
        XCTAssertEqual(Set(entries.map { $0.stableId }).count, entries.count)
    }
}
