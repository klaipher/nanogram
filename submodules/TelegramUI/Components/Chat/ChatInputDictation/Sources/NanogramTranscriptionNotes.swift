import Foundation
import ChatInputDictationEngine

/// Nanogram: kept on a voice or video message (derived data, beside upstream's `LocalTranscriptionMark`) when the person
/// tapped "Transcribe on Telegram Server" under the device's transcription: the device's text, so "Show On-Device
/// Text" can bring it back without transcribing again, and the mark that the server's transcription was asked for (it
/// isn't made anew on the device when the message is opened again). Flat: Postbox's adapted coder traps on nested
/// containers.
public struct TranscriptionServerChoice: Codable, Equatable {
    public var deviceText: String
    /// What the quality gate had found on the device's text (`TranscriptionQualitySigns`), for when it comes back.
    public var signs: Int32?

    public init(deviceText: String, signs: TranscriptionQualitySigns = []) {
        self.deviceText = deviceText
        self.signs = signs.isEmpty ? nil : signs.rawValue
    }

    public var qualitySigns: TranscriptionQualitySigns {
        return TranscriptionQualitySigns(rawValue: self.signs ?? 0)
    }
}

/// Nanogram: why the device's transcription of a message may be wrong (`TranscriptionQualityGate`), kept on the message
/// while it shows that transcription. Absent: nothing found.
public struct TranscriptionQualityNote: Codable, Equatable {
    public var signs: Int32

    public init(signs: TranscriptionQualitySigns) {
        self.signs = signs.rawValue
    }

    public var qualitySigns: TranscriptionQualitySigns {
        return TranscriptionQualitySigns(rawValue: self.signs)
    }
}

/// Nanogram: the server's transcription of a message, kept when "Show On-Device Text" brings the device's back, so "Show
/// Server Text" returns to it without asking the server again (no weekly trial used). Flat (Postbox's adapted coder).
public struct TranscriptionServerText: Codable, Equatable {
    public var text: String

    public init(text: String) {
        self.text = text
    }
}
