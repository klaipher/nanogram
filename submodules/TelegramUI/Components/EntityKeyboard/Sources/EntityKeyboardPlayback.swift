import Foundation
import SwiftSignalKit
import TelegramUIPreferences

/// The part of `EnergyUsageSettings` that decides whether sticker and emoji panel items animate.
struct EntityKeyboardPlaybackSettings: Equatable {
    let loopStickers: Bool
    let loopEmoji: Bool
    
    init(_ settings: EnergyUsageSettings) {
        self.loopStickers = settings.loopStickers
        self.loopEmoji = settings.loopEmoji
    }
    
    func allowsPlayback(isStickers: Bool) -> Bool {
        return isStickers ? self.loopStickers : self.loopEmoji
    }
}

/// Emits when `loopStickers` or `loopEmoji` change (and once with the current value), on the main queue.
func entityKeyboardPlaybackSettingsUpdates(_ settings: Signal<EnergyUsageSettings, NoError>) -> Signal<EntityKeyboardPlaybackSettings, NoError> {
    return settings
    |> map { EntityKeyboardPlaybackSettings($0) }
    |> distinctUntilChanged
    |> deliverOnMainQueue
}
