import XCTest
import ChatInputDictationEngine
import TelegramUIPreferences
@testable import DebugSettingsUI

/// Picking a transcription engine and putting it back with Reset Debug Settings follow the same steps: the chosen
/// languages' install state is read again, and what they need downloads where this phone transcribes on the device.
final class TranscriptionEngineResetTests: XCTestCase {
    func testPreparesDownloadsAfterTheRefreshWhenTranscribingOnTheDevice() {
        var calls: [String] = []
        debugApplyTranscriptionEngineChange(choice: .automatic, languages: ["en", "uk"], preparesDownloads: true, refresh: { choice, languages in
            calls.append("refresh \(choice) \(languages)")
        }, prepare: { languages, choice in
            calls.append("prepare \(languages) \(choice)")
        })
        XCTAssertEqual(calls, ["refresh automatic [\"en\", \"uk\"]", "prepare [\"en\", \"uk\"] automatic"])
    }

    func testOnlyRefreshesWhenTheServerTranscribes() {
        var calls: [String] = []
        debugApplyTranscriptionEngineChange(choice: .automatic, languages: ["en"], preparesDownloads: false, refresh: { _, _ in
            calls.append("refresh")
        }, prepare: { _, _ in
            calls.append("prepare")
        })
        XCTAssertEqual(calls, ["refresh"])
    }

    /// Reset Debug Settings puts the stored raw value back, and that value must name an engine: an unknown one would fall
    /// back to Automatic in the refresh instead of the engine the settings now hold.
    func testTheDefaultStoredEngineNamesAnEngine() {
        XCTAssertNotNil(TranscriptionEngineChoice(rawValue: NanogramFeaturesSettings.defaultSettings.transcriptionEngine))
    }
}
