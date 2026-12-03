import Foundation
import TelegramUIPreferences

/// What an expanded row's chat bubble shows its media with (Nanogram, NEWS-12): the user's automatic downloads (the item
/// takes `currentAutomaticMediaDownloadSettings` when it is made, `makeChatMessageFeedItem`), the energy settings in
/// effect (`energyUsageSettings`: autoplay of videos and GIFs, looping stickers and emoji, which the bubble reads as it
/// lays out; Power Saving turned on by the battery or the system changes only these), and whether the item downloads
/// anything at all (`NewsFeedRowLoading.loadsMedia`). The row keeps its bubble only while all of it is the same, so a
/// changed setting reaches a kept bubble at the row's next update, as it reaches a chat's bubbles.
public struct NewsBubbleMediaInputs: Equatable {
    public let downloads: MediaAutoDownloadSettings
    public let energy: EnergyUsageSettings
    public let loadsMedia: Bool

    public init(downloads: MediaAutoDownloadSettings, energy: EnergyUsageSettings, loadsMedia: Bool) {
        self.downloads = downloads
        self.energy = energy
        self.loadsMedia = loadsMedia
    }
}
