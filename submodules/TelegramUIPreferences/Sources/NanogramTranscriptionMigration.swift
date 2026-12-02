import Foundation
import TelegramCore
import SwiftSignalKit

/// Nanogram: the old "On-Device Voice Transcription" switch (Settings ▸ Nanogram Features; `ExperimentalUISettings.
/// localTranscription`, key "nanogramOnDeviceTranscription", Apple's recognizer in the device's locale) became Voice
/// Transcription ▸ On-Device Transcription, which is `SpeechRecognitionSettings`' switch (shared with upstream's Data and
/// Storage ▸ Transcription), on by default for everyone.
///
/// The old switch was off by default and its value is always written with the other experimental settings, so a stored
/// "off" can't be told from one never touched: only "on" is carried over (written to both of the new switch's values,
/// so it outlasts any later change of the default); "off" leaves the new default. The old value is then cleared, so this
/// runs once.
public enum NanogramTranscriptionMigration {
    /// The speech settings to store for the old switch's value, or nil to leave them.
    public static func migrated(legacyOnDevice: Bool, speech: SpeechRecognitionSettings) -> SpeechRecognitionSettings? {
        guard legacyOnDevice else {
            return nil
        }
        return speech.settingOnDeviceTranscription(true)
    }
}

/// Runs the migration once at launch (`ChatInputDictationModels.bind`). One transaction.
public func migrateNanogramOnDeviceTranscriptionIfNeeded(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        let experimental = transaction.getSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings)?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
        guard experimental.localTranscription else {
            return
        }
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.speechRecognitionSettings, { entry in
            let current = entry?.get(SpeechRecognitionSettings.self) ?? SpeechRecognitionSettings.defaultSettings
            return SharedPreferencesEntry(NanogramTranscriptionMigration.migrated(legacyOnDevice: true, speech: current) ?? current)
        })
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings, { entry in
            var settings = entry?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
            settings.localTranscription = false
            return SharedPreferencesEntry(settings)
        })
    }
}
