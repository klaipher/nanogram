import Foundation
import SwiftSignalKit

/// What every distributed build uses: SpeechAnalyzer (iOS 26) is the engine, with the legacy recognizer as its fallback.
/// A release build reads no defaults key.
let speechAnalyzerShippedDefault = true

/// Debug builds only: `-NanogramSpeechAnalyzer NO` (or the default set to false) turns SpeechAnalyzer off.
let speechAnalyzerDefaultsKey = "NanogramSpeechAnalyzer"

/// The value stored under `speechAnalyzerDefaultsKey`, or nil when nothing is stored.
func speechAnalyzerOverride(defaults: UserDefaults) -> Bool? {
    if defaults.object(forKey: speechAnalyzerDefaultsKey) == nil {
        return nil
    }
    return defaults.bool(forKey: speechAnalyzerDefaultsKey)
}

/// Release: the shipped default. Debug: the stored override, if any.
func isSpeechAnalyzerEnabled(defaults: UserDefaults = .standard) -> Bool {
    #if DEBUG
    return speechAnalyzerOverride(defaults: defaults) ?? speechAnalyzerShippedDefault
    #else
    return speechAnalyzerShippedDefault
    #endif
}

/// What the locale's model needs before the analyzer can run.
enum SpeechModelAction: Equatable {
    case none
    case install
    case unavailable
}

enum SpeechModelStatus: Equatable {
    case installed
    case downloading
    case supported
    case unsupported
}

func speechModelAction(for status: SpeechModelStatus) -> SpeechModelAction {
    switch status {
    case .installed:
        return .none
    case .downloading, .supported:
        return .install
    case .unsupported:
        return .unavailable
    }
}

/// An empty transcription has no segments; dividing by their count gave NaN, which breaks the confidence sort.
func averageTranscriptionConfidence(_ confidences: [Float]) -> Float {
    if confidences.isEmpty {
        return 0.0
    }
    return confidences.reduce(0.0, +) / Float(confidences.count)
}

func joinedTranscriptionText(_ fragments: [String]) -> String? {
    let text = fragments.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

enum TranscriptionEngine: Equatable {
    case analyzer
    case legacy
}

func transcriptionEngine(flagEnabled: Bool, osSupportsAnalyzer: Bool) -> TranscriptionEngine {
    return flagEnabled && osSupportsAnalyzer ? .analyzer : .legacy
}

/// The analyzer yields nil without a model or locale support; the on-device recognizer then takes over.
func transcriptionWithFallback<T>(primary: Signal<T?, NoError>, fallback: @escaping () -> Signal<T?, NoError>) -> Signal<T?, NoError> {
    return primary
    |> mapToSignal { result -> Signal<T?, NoError> in
        if let result {
            return .single(result)
        }
        return fallback()
    }
}
