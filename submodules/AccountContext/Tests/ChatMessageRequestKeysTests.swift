import XCTest
import Postbox
import TelegramCore
import AccountContext

// Review 2026-12-03 of owner decision 2026-12-02 (N2): the chat's translation requests were keyed by message and language
// only, and its fact-check requests by message only. An edit drops a message's translation (`mergedServerMessageUpdate`
// keeps it only for the same text and entities) and brings a fact-check with a new hash, so the edited message waited for
// every attempt made for its old content: a bot menu paged by edits, or a live post, stayed untranslated for up to 5 min
// after each edit. A key names the content the answer is for, so an edit is a new request.
final class ChatMessageRequestKeysTests: XCTestCase {
    private let messageId = MessageId(peerId: PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(7)), namespace: Namespaces.Message.Cloud, id: 42)

    private func message(text: String, attributes: [MessageAttribute] = [], stableVersion: UInt32 = 0) -> EngineMessage {
        return EngineMessage(Message(stableId: 1, stableVersion: stableVersion, id: self.messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: text, attributes: attributes, media: [], peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:]))
    }

    private func translation(_ toLang: String) -> TranslationMessageAttribute {
        return TranslationMessageAttribute(text: "translated", entities: [], toLang: toLang)
    }

    // MARK: - Translation

    func testAnEditedTextIsAnotherTranslationRequest() {
        let original = ChatTranslationRequestKey(message: self.message(text: "Page 1"), toLang: "en")
        let edited = ChatTranslationRequestKey(message: self.message(text: "Page 2", attributes: [EditedMessageAttribute(date: 200, isHidden: true)]), toLang: "en")
        XCTAssertNotNil(original)
        XCTAssertNotNil(edited)
        XCTAssertNotEqual(original, edited, "an edited text was the same request as the old one")
    }

    func testAnEditThatKeepsTheTextIsAnotherTranslationRequest() {
        // Entities alone changed: the merge drops the translation too. The edit date tells the two apart.
        let first = ChatTranslationRequestKey(message: self.message(text: "Same", attributes: [EditedMessageAttribute(date: 200, isHidden: false)]), toLang: "en")
        let second = ChatTranslationRequestKey(message: self.message(text: "Same", attributes: [EditedMessageAttribute(date: 260, isHidden: false)]), toLang: "en")
        XCTAssertNotEqual(first, second)
    }

    func testTheSameContentIsTheSameTranslationRequest() {
        // Other writes to the message (views, reactions, a fact-check) bump its version but not what is translated:
        // the backoff must hold for them.
        let first = ChatTranslationRequestKey(message: self.message(text: "Hello", stableVersion: 1), toLang: "en")
        let second = ChatTranslationRequestKey(message: self.message(text: "Hello", attributes: [ViewCountMessageAttribute(count: 10)], stableVersion: 9), toLang: "en")
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
    }

    func testAnotherLanguageIsAnotherTranslationRequest() {
        let english = ChatTranslationRequestKey(message: self.message(text: "Hallo"), toLang: "en")
        let french = ChatTranslationRequestKey(message: self.message(text: "Hallo"), toLang: "fr")
        XCTAssertNotEqual(english, french)
    }

    func testAMessageTranslatedIntoTheLanguageNeedsNoRequest() {
        XCTAssertNil(ChatTranslationRequestKey(message: self.message(text: "Hallo", attributes: [self.translation("en")]), toLang: "en"))
        XCTAssertNotNil(ChatTranslationRequestKey(message: self.message(text: "Hallo", attributes: [self.translation("fr")]), toLang: "en"))
    }

    // MARK: - Fact-check

    func testAFactCheckWithANewHashIsAnotherRequest() {
        let first = ChatFactCheckRequestKey(message: self.message(text: "Post", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 1)]))
        let second = ChatFactCheckRequestKey(message: self.message(text: "Post, edited", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 2)]))
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second, "a new fact-check after an edit was the same request as the pending old one")
    }

    func testThePendingFactCheckIsTheSameRequestWhateverElseChanged() {
        // The pending write itself bumps the message's version: keyed by that, the backoff would never hold.
        let first = ChatFactCheckRequestKey(message: self.message(text: "Post", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 1)], stableVersion: 1))
        let second = ChatFactCheckRequestKey(message: self.message(text: "Post", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 1), ViewCountMessageAttribute(count: 3)], stableVersion: 5))
        XCTAssertEqual(first, second)
    }

    func testOnlyAPendingFactCheckNeedsARequest() {
        XCTAssertNil(ChatFactCheckRequestKey(message: self.message(text: "Post")))
        XCTAssertNil(ChatFactCheckRequestKey(message: self.message(text: "Post", attributes: [FactCheckMessageAttribute(content: .Loaded(text: "Context", entities: [], country: "US"), hash: 1)])))
    }

    // MARK: - With the backoff

    func testAnEditedMessageDoesNotWaitForTheAttemptsForItsOldText() {
        var backoff = PerKeyRequestBackoff<ChatTranslationRequestKey>(initialDelay: 5.0, maximumDelay: 300.0)
        guard let original = ChatTranslationRequestKey(message: self.message(text: "Page 1"), toLang: "en") else {
            XCTFail("no request for an untranslated message")
            return
        }
        var now = 0.0
        for _ in 0 ..< 5 {
            XCTAssertEqual(backoff.begin([original], now: now), [original])
            backoff.finish([original], now: now)
            now = backoff.retryTime(for: original) ?? now
        }
        guard let edited = ChatTranslationRequestKey(message: self.message(text: "Page 2", attributes: [EditedMessageAttribute(date: 200, isHidden: true)]), toLang: "en") else {
            XCTFail("no request for an edited, untranslated message")
            return
        }
        XCTAssertEqual(backoff.begin([original, edited], now: now - 1.0), [edited], "the edited message waited for the attempts made for its old text")
    }

    func testANewFactCheckDoesNotWaitForThePendingLoopOfTheOldOne() {
        var backoff = PerKeyRequestBackoff<ChatFactCheckRequestKey>(initialDelay: 5.0, maximumDelay: 300.0)
        guard let pending = ChatFactCheckRequestKey(message: self.message(text: "Post", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 1)])) else {
            XCTFail("no request for a pending fact-check")
            return
        }
        var now = 0.0
        for _ in 0 ..< 7 {
            XCTAssertEqual(backoff.begin([pending], now: now), [pending])
            backoff.finish([pending], now: now)
            now = backoff.retryTime(for: pending) ?? now
        }
        guard let renewed = ChatFactCheckRequestKey(message: self.message(text: "Post, edited", attributes: [FactCheckMessageAttribute(content: .Pending, hash: 2)])) else {
            XCTFail("no request for a pending fact-check")
            return
        }
        XCTAssertEqual(backoff.begin([renewed], now: now - 299.0), [renewed], "the new fact-check inherited the old one's wait")
    }
}
