import XCTest
import SwiftSignalKit
import TelegramUIPreferences
@testable import EntityKeyboard

// Automatic Power Saving turns loopStickers/loopEmoji off and back on; the panel has to follow both changes.
final class EntityKeyboardPlaybackTests: XCTestCase {
    private func settings(loopStickers: Bool, loopEmoji: Bool) -> EnergyUsageSettings {
        var result = EnergyUsageSettings.default
        result.loopStickers = loopStickers
        result.loopEmoji = loopEmoji
        return result
    }

    func testStickersFollowLoopStickersAndEmojiFollowLoopEmoji() {
        let flags = EntityKeyboardPlaybackSettings(self.settings(loopStickers: false, loopEmoji: true))
        XCTAssertFalse(flags.allowsPlayback(isStickers: true))
        XCTAssertTrue(flags.allowsPlayback(isStickers: false))
        let other = EntityKeyboardPlaybackSettings(self.settings(loopStickers: true, loopEmoji: false))
        XCTAssertTrue(other.allowsPlayback(isStickers: true))
        XCTAssertFalse(other.allowsPlayback(isStickers: false))
    }

    func testPlaybackResumesWhenSettingsComeBack() {
        let promise = ValuePromise<EnergyUsageSettings>(ignoreRepeated: true)
        var received: [EntityKeyboardPlaybackSettings] = []
        let disposable = entityKeyboardPlaybackSettingsUpdates(promise.get()).startStrict(next: { received.append($0) })
        promise.set(self.settings(loopStickers: true, loopEmoji: true))
        promise.set(self.settings(loopStickers: false, loopEmoji: false))
        promise.set(self.settings(loopStickers: true, loopEmoji: true))
        disposable.dispose()
        XCTAssertEqual(received.map { $0.allowsPlayback(isStickers: true) }, [true, false, true])
    }

    func testUnrelatedSettingChangesAreNotForwarded() {
        let promise = ValuePromise<EnergyUsageSettings>(ignoreRepeated: true)
        var count = 0
        let disposable = entityKeyboardPlaybackSettingsUpdates(promise.get()).startStrict(next: { _ in count += 1 })
        var base = self.settings(loopStickers: true, loopEmoji: true)
        promise.set(base)
        base.autoplayGif = !base.autoplayGif
        promise.set(base)
        disposable.dispose()
        XCTAssertEqual(count, 1)
    }
}
