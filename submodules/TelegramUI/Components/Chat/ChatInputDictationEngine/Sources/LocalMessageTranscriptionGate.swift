import Foundation

/// Whether Transcribe on a voice or video message takes the on-device path
/// (`docs/superpowers/specs/2026-11-11-tinyasr-message-transcription-design.md`, flow step 1). Values only.
public enum LocalMessageTranscriptionGate {
    /// Longer messages aren't transcribed on the device (seconds): the whole message is decoded to floats, and tinyasr
    /// copies them. 20 minutes since 2026-11-25 (5 before): measured on the Mac (`MessageMemoryMeasurementTests`), the
    /// peak over the loaded model grows about 7 MB a minute on 55 MB, 212 MB at 20 minutes; the guide's 300 MB of
    /// samples (about 82 minutes) would be about 650 MB, too much beside the app on a 3 GB phone (tinyasr runs on every
    /// one with `dotprod`).
    public static let maximumDuration: Double = 1200.0

    /// Whether a free user's trial cooldown locks Transcribe: only where the server would run it, with no text yet. The
    /// device's path has no Premium, trial or cooldown (the guide of 2026-11-24, §8.3; a locked button in a secret chat
    /// never opened the text the device made: the review of phase 4).
    public static func isLockedByTrialCooldown(onDevice: Bool, hasText: Bool, cooldownUntil: Int32?, now: Int32) -> Bool {
        guard !onDevice, !hasText, let cooldownUntil else {
            return false
        }
        return cooldownUntil > now
    }

    /// All of: the speech settings' switch (`SpeechRecognitionSettings.transcribesLocally`, on by default without
    /// Premium), or a secret chat's message (the guide of 2026-11-24, §8.3: always on the device, never the server); the
    /// `speech_to_text` gate (`SpeechToTextGate`, the guide of 2026-11-24); the models; a device that can
    /// run tinyasr; no killswitch (the dictation's, `ios_killswitch_disable_dictation`: both libraries abort the app on a
    /// bug).
    public static func isEnabled(setting: Bool, isSecretChat: Bool = false, killswitchValue: Any?, speechToTextAllows: Bool, modelsAvailable: Bool, deviceSupported: Bool) -> Bool {
        return (setting || isSecretChat) && killswitchValue == nil && speechToTextAllows && modelsAvailable && deviceSupported
    }

    /// Whether Data and Storage ▸ Transcription is shown: on-device message transcription can run here (the models, a
    /// device that runs tinyasr, no killswitch). Not the `speech_to_text` gate: messages ignore it (owner, 2026-12-02), so
    /// the screen that turns them off, or chooses their languages, must stay reachable under "premium" and "disabled"; only
    /// its dictation sections follow that gate (`SpeechToTextGate`).
    public static func isSettingsOffered(killswitchValue: Any?, modelsAvailable: Bool, deviceSupported: Bool) -> Bool {
        return killswitchValue == nil && modelsAvailable && deviceSupported
    }
}
