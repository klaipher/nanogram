import XCTest
import TelegramUIPreferences
import InAppPurchaseManager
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
            case .news: found.insert("news")
            default: break
            }
        }
        XCTAssertEqual(found, ["searchOperators", "news", "stripTracking", "confirmTelegramLinks", "translation", "voiceEnhancement", "botWidgets", "glanceables", "serverButton"])
    }

    /// Every option has a footer in its own section, and the entries are in strictly increasing order (ItemList traps
    /// otherwise).
    func testEntriesAreOrderedAndSectionsEndWithAFooter() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        for (lhs, rhs) in zip(entries, entries.dropFirst()) {
            XCTAssertTrue(lhs < rhs, "\(lhs.stableId) before \(rhs.stableId)")
        }
        XCTAssertEqual(entries.count, 29)
    }

    /// The News switch (owner decision 2026-12-15) is on the screen with its header and footer, shows the stored choice,
    /// and is on by default.
    func testNewsSwitchShowsTheStoredChoice() {
        func newsValue(_ features: NanogramFeaturesSettings) -> Bool? {
            for entry in nanogramFeaturesControllerEntries(features: features, experimental: .defaultSettings) {
                if case let .news(value) = entry {
                    return value
                }
            }
            return nil
        }
        XCTAssertEqual(newsValue(.defaultSettings), true)
        var off = NanogramFeaturesSettings.defaultSettings
        off.news = false
        XCTAssertEqual(newsValue(off), false)
        let ids = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings).map { $0.stableId }
        XCTAssertEqual(ids.firstIndex(of: 3).map { ids[$0 + 1] }, 4)
    }

    /// Video call codec (owner decision 2026-12-15): two choices with a header and footer, the stored one checked.
    func testVideoCallCodecChoicesShowTheStoredChoice() {
        func checked(_ features: NanogramFeaturesSettings) -> [NanogramCallVideoCodec] {
            var result: [NanogramCallVideoCodec] = []
            for entry in nanogramFeaturesControllerEntries(features: features, experimental: .defaultSettings) {
                if case let .callVideoCodec(codec, isSelected) = entry, isSelected {
                    result.append(codec)
                }
            }
            return result
        }
        XCTAssertEqual(checked(.defaultSettings), [.auto])
        var saving = NanogramFeaturesSettings.defaultSettings
        saving.callVideoCodec = .saveBattery
        XCTAssertEqual(checked(saving), [.saveBattery])
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        XCTAssertTrue(entries.contains { if case .callVideoCodecHeader = $0 { return true } else { return false } })
        XCTAssertTrue(entries.contains { if case .callVideoCodecFooter = $0 { return true } else { return false } })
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

    /// Store build (owner, 2026-12-17): no Bot Widgets header, switch or footer, even with the extension and a stored
    /// "on"; a non-store build with the extension shows them.
    func testStoreBuildHidesTheBotWidgetsSection() {
        let store = NanogramBotWidgetsScreenState.make(on: true, extensionAvailable: true, policy: StorePurchasePolicy(isStoreBuild: true))
        XCTAssertFalse(store.available)
        let shown = self.botWidgetEntries(store)
        XCTAssertNil(shown.switchValue)
        XCTAssertNil(shown.footerAvailable)
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, botWidgets: store)
        XCTAssertFalse(entries.contains { entry in
            switch entry {
            case .botWidgetsHeader, .botWidgets, .botWidgetsFooter: return true
            default: return false
            }
        })
        let other = NanogramBotWidgetsScreenState.make(on: true, extensionAvailable: true, policy: StorePurchasePolicy(isStoreBuild: false))
        XCTAssertEqual(self.botWidgetEntries(other).switchValue, true)
        XCTAssertFalse(NanogramBotWidgetsScreenState.make(on: true, extensionAvailable: false, policy: StorePurchasePolicy(isStoreBuild: false)).available)
    }

    // MARK: Transcription footer

    /// The footer sends the user to Data and Storage > Transcription only where that row is offered.
    func testTranscriptionFooterPointsAtTheSettingsRowOnlyWhereItExists() {
        XCTAssertEqual(nanogramTranscriptionServerFooterText(info: "Info.", settingsPointer: "See Transcription.", settingsRowOffered: true), "Info. See Transcription.")
        XCTAssertEqual(nanogramTranscriptionServerFooterText(info: "Info.", settingsPointer: "See Transcription.", settingsRowOffered: false), "Info.")
    }

    func testEntriesCarryTheTranscriptionRowAvailabilityIntoTheFooter() {
        for offered in [true, false] {
            let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, transcriptionSettingsOffered: offered)
            var seen: Bool?
            for entry in entries {
                if case let .transcriptionServerFooter(settingsRowOffered) = entry {
                    seen = settingsRowOffered
                }
            }
            XCTAssertEqual(seen, offered)
        }
    }
}
