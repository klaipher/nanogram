import XCTest
import UIKit
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AppBundle
import ObjectiveC
@testable import TelegramStringFormatting

// A reply header asks for a message's description on every layout, and for a text message the description is the whole
// text folded onto one line, which the header never shows (it shows the message text itself). The lazy form gives the
// same kind and, when asked, the same string.
final class LazyMessageDescriptionTests: XCTestCase {
    // `defaultPresentationStrings` force-unwraps the English strings' path in the app bundle and loads their key table
    // from it, and in an unhosted runner `getAppBundle()` is the runner's bundle, which has neither. The target bundles
    // both (`//Telegram:InstantPagePreviewTestStrings`); while this class runs, those two lookups on the app bundle go
    // to the test bundle (as in ChatListRichTextPreviewTests). Production bundle code is untouched.
    override class func setUp() {
        super.setUp()
        exchangeResourceLookups()
    }

    override class func tearDown() {
        exchangeResourceLookups()
        super.tearDown()
    }

    private class func exchangeResourceLookups() {
        for (original, replacement) in [
            (#selector(Bundle.path(forResource:ofType:)), #selector(Bundle.lazyDescriptionTestResourcePath(_:ofType:))),
            (#selector(Bundle.path(forResource:ofType:inDirectory:forLocalization:)), #selector(Bundle.lazyDescriptionTestLocalizedResourcePath(_:ofType:inDirectory:forLocalization:)))
        ] {
            guard let originalMethod = class_getInstanceMethod(Bundle.self, original), let replacementMethod = class_getInstanceMethod(Bundle.self, replacement) else {
                continue
            }
            method_exchangeImplementations(originalMethod, replacementMethod)
        }
    }

    private func message(text: String, media: [Media] = []) -> EngineMessage {
        let id = MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(5)), namespace: Namespaces.Message.Cloud, id: 1)
        return EngineMessage(Message(stableId: 1, stableVersion: 0, id: id, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: text, attributes: [], media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:]))
    }

    private func check(_ message: EngineMessage, file: StaticString = #filePath, line: UInt = #line) {
        let strings = defaultPresentationStrings
        let eager = descriptionStringForMessage(contentSettings: ContentSettings.default, message: message, strings: strings, nameDisplayOrder: .firstLast, dateTimeFormat: PresentationDateTimeFormat(), accountPeerId: PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1)))
        let lazy = lazyDescriptionStringForMessage(contentSettings: ContentSettings.default, message: message, strings: strings, nameDisplayOrder: .firstLast, dateTimeFormat: PresentationDateTimeFormat(), accountPeerId: PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1)))
        XCTAssertEqual(lazy.isMedia, eager.1, file: file, line: line)
        XCTAssertEqual(lazy.isText, eager.2, file: file, line: line)
        XCTAssertEqual(lazy.text().string, eager.0.string, file: file, line: line)
    }

    func testATextMessageIsTextAndFoldsTheSame() {
        let message = self.message(text: "First line\n\nsecond line\nthird")
        self.check(message)
        let description = lazyDescriptionStringForMessage(contentSettings: ContentSettings.default, message: message, strings: defaultPresentationStrings, nameDisplayOrder: .firstLast, dateTimeFormat: PresentationDateTimeFormat(), accountPeerId: message.id.peerId)
        XCTAssertTrue(description.isText)
        XCTAssertEqual(description.text().string, "First line second line third")
    }

    func testAMessageWithoutTextIsNotText() {
        let image = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 1), representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        self.check(self.message(text: "", media: [image]))
    }
}

private extension Bundle {
    @objc func lazyDescriptionTestResourcePath(_ name: String?, ofType type: String?) -> String? {
        if name == "PresentationStrings", type == "data", self == getAppBundle() {
            return Bundle(for: LazyMessageDescriptionTests.self).lazyDescriptionTestResourcePath(name, ofType: type)
        }
        return self.lazyDescriptionTestResourcePath(name, ofType: type)
    }

    @objc func lazyDescriptionTestLocalizedResourcePath(_ name: String?, ofType type: String?, inDirectory directory: String?, forLocalization localization: String?) -> String? {
        if name == "Localizable", type == "strings", self == getAppBundle() {
            return Bundle(for: LazyMessageDescriptionTests.self).lazyDescriptionTestLocalizedResourcePath(name, ofType: type, inDirectory: directory, forLocalization: localization)
        }
        return self.lazyDescriptionTestLocalizedResourcePath(name, ofType: type, inDirectory: directory, forLocalization: localization)
    }
}
