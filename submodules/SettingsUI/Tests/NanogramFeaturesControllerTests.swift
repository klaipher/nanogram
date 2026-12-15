import XCTest
import TelegramUIPreferences
import ChatInputDictationEngine
@testable import SettingsUI

/// The user-facing switches that moved out of Debug Settings are offered on the Nanogram Features screen.
final class NanogramFeaturesControllerTests: XCTestCase {
    func testMovedSwitchesAreOnTheScreen() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        var found = Set<String>()
        for entry in entries {
            switch entry {
            case .transcriptionOnDevice: found.insert("transcription")
            case .callsSystemNoiseSuppression: found.insert("systemNoise")
            case .callsAdvancedDucking: found.insert("ducking")
            case .callsGroupNoiseMode: found.insert("groupNoise")
            case .callsThermalVideoLadder: found.insert("thermal")
            case .glanceables: found.insert("glanceables")
            case .news: found.insert("news")
            default: break
            }
        }
        XCTAssertEqual(found, ["transcription", "systemNoise", "ducking", "groupNoise", "thermal", "glanceables", "news"])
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

    func testStableIdsAreUnique() {
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings)
        XCTAssertEqual(Set(entries.map { $0.stableId }).count, entries.count)
    }

    private func language(_ code: String, chosen: Bool, state: TranscriptionLanguageState, engine: TranscriptionEngine? = .tinyasr) -> NanogramTranscriptionScreenState.Language {
        return NanogramTranscriptionScreenState.Language(code: code, name: code, chosen: chosen, engine: engine, state: state)
    }

    /// Voice Transcription shows every option whatever the state (App Review 5.6): the switch, both engines, the
    /// languages and the server button's switch, also with on-device off or unavailable.
    func testVoiceTranscriptionShowsEveryOption() {
        var state = NanogramTranscriptionScreenState.initial
        state.onDevice = false
        state.available = false
        state.languages = [self.language("en", chosen: true, state: .notDownloaded), self.language("de", chosen: false, state: .notDownloaded, engine: .apple(.dictationTranscriber))]
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, transcription: state)
        var engines: [TranscriptionEngineChoice] = []
        var languages: [String] = []
        var hasSwitch = false
        var hasServerSwitch = false
        for entry in entries {
            switch entry {
            case .transcriptionOnDevice:
                hasSwitch = true
            case let .transcriptionEngine(choice, _):
                engines.append(choice)
            case let .transcriptionLanguage(_, language):
                languages.append(language.code)
            case .transcriptionServerButton:
                hasServerSwitch = true
            default:
                break
            }
        }
        XCTAssertTrue(hasSwitch)
        XCTAssertEqual(engines, [.automatic, .appleFirst])
        XCTAssertEqual(languages, ["en", "de"])
        XCTAssertTrue(hasServerSwitch)
        XCTAssertEqual(Set(entries.map { $0.stableId }).count, entries.count)
    }

    func testDownloadRowOnlyWhileAChosenLanguageIsMissing() {
        var state = NanogramTranscriptionScreenState.initial
        state.languages = [self.language("en", chosen: true, state: .downloaded), self.language("de", chosen: false, state: .notDownloaded)]
        XCTAssertFalse(nanogramTranscriptionEntries(state).contains(where: { if case .transcriptionDownload = $0 { return true } else { return false } }))
        state.languages.append(self.language("uk", chosen: true, state: .notDownloaded))
        XCTAssertTrue(nanogramTranscriptionEntries(state).contains(where: { if case .transcriptionDownload = $0 { return true } else { return false } }))
        state.onDevice = false
        XCTAssertFalse(nanogramTranscriptionEntries(state).contains(where: { if case .transcriptionDownload = $0 { return true } else { return false } }))
    }

    func testRowTextsSayTheDownloadState() {
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("uk", chosen: true, state: .downloaded)), "Telegram's model · Downloaded")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("uk", chosen: true, state: .notDownloaded)), "Telegram's model · Not downloaded yet")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("it", chosen: false, state: .notDownloaded)), "Telegram's model · Downloads when chosen")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("uk", chosen: true, state: .failed)), "Telegram's model · Couldn't download")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("de", chosen: true, state: .downloading(0.427), engine: .apple(.dictationTranscriber))), "Apple's model · Downloading 42%")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("ja", chosen: false, state: .unavailable, engine: nil)), "Not available on this phone")
    }

    /// The row's tap chooses the language, so its text says a state, never an action (the review of 2026-12-02: a chosen
    /// row's "Download" read as a button, and tapping it unchose the language).
    func testRowTextsHaveNoActionVerb() {
        let states: [TranscriptionLanguageState] = [.downloaded, .notDownloaded, .downloading(0.3), .unavailable, .limitReached, .failed]
        for chosen in [true, false] {
            for state in states {
                for engine in [TranscriptionEngine.tinyasr, .apple(.dictationTranscriber)] {
                    let text = NanogramTranscriptionScreenState.stateText(self.language("uk", chosen: chosen, state: state, engine: engine))
                    let words = text.components(separatedBy: CharacterSet.letters.inverted)
                    XCTAssertFalse(words.first == "Download" || words.contains(where: { $0 == "Download" || $0 == "Tap" }), text)
                }
            }
        }
    }

    /// Where on-device transcription can't run, nothing offers a download, and every option is still shown.
    func testNothingDownloadsWhereOnDeviceCantRun() {
        var state = NanogramTranscriptionScreenState.initial
        state.available = false
        state.languages = [self.language("uk", chosen: true, state: .unavailable, engine: nil)]
        let entries = nanogramTranscriptionEntries(state)
        XCTAssertFalse(entries.contains(where: { if case .transcriptionDownload = $0 { return true } else { return false } }))
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(state.languages[0]), "Not available on this phone")
    }

    func testAFailedDownloadOffersTheDownloadRowAgain() {
        var state = NanogramTranscriptionScreenState.initial
        state.languages = [self.language("uk", chosen: true, state: .failed)]
        XCTAssertTrue(nanogramTranscriptionEntries(state).contains(where: { if case .transcriptionDownload = $0 { return true } else { return false } }))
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

    /// Without the runtime extension the switch is still shown (App Review 5.6: every option is visible) and the footer
    /// says widgets can't run here.
    func testBotWidgetsSwitchIsShownWithoutTheExtension() {
        let shown = self.botWidgetEntries(NanogramBotWidgetsScreenState(on: false, available: false))
        XCTAssertEqual(shown.switchValue, false)
        XCTAssertEqual(shown.footerAvailable, false)
        let entries = nanogramFeaturesControllerEntries(features: .defaultSettings, experimental: .defaultSettings, botWidgets: NanogramBotWidgetsScreenState(on: true, available: false))
        XCTAssertEqual(Set(entries.map { $0.stableId }).count, entries.count)
    }
}
