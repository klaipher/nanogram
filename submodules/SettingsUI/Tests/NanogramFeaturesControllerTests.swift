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
            default: break
            }
        }
        XCTAssertEqual(found, ["transcription", "systemNoise", "ducking", "groupNoise", "thermal", "glanceables"])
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
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("uk", chosen: true, state: .notDownloaded)), "Telegram's model · Download")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("de", chosen: true, state: .downloading(0.427), engine: .apple(.dictationTranscriber))), "Apple's model · Downloading 42%")
        XCTAssertEqual(NanogramTranscriptionScreenState.stateText(self.language("ja", chosen: false, state: .unavailable, engine: nil)), "Not available on this phone")
    }
}
