import Foundation
import TelegramCore

/// A chat's translation request for one message (`PerKeyRequestBackoff`, owner decision 2026-12-02): the message, the
/// target language and the content the answer is for. Another language is another request, and so is an edit: the
/// merge of an edit keeps the translation only for the same text and entities (`mergedServerMessageUpdate`), so the
/// edited message needs a new one and must not wait for the attempts made for its old text (review 2026-12-03).
/// Other writes to the message (views, reactions, a fact-check) leave the key as it is, so the backoff still holds a
/// translation that keeps failing.
public struct ChatTranslationRequestKey: Hashable {
    public let messageId: EngineMessage.Id
    public let toLang: String
    /// The text and the date of the last edit (an edit of the entities alone changes the date). A hash, compared only
    /// within this process.
    public let content: Int

    /// nil when the message already has a translation into `toLang` (the test the chat's candidate scan makes): there is
    /// nothing to ask.
    public init?(message: EngineMessage, toLang: String) {
        if let translation = message.attributes.first(where: { $0 is TranslationMessageAttribute }) as? TranslationMessageAttribute, translation.toLang == toLang {
            return nil
        }
        let editDate = (message.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.date
        var hasher = Hasher()
        hasher.combine(message.text)
        hasher.combine(editDate)
        self.messageId = message.id
        self.toLang = toLang
        self.content = hasher.finalize()
    }
}

/// A chat's fact-check request for one message (`PerKeyRequestBackoff`, owner decision 2026-12-02): the message and the
/// hash of its pending fact-check. An edit brings a fact-check with a new hash, which must not wait for the attempts made
/// while the old one stayed pending (review 2026-12-03). Not the message's version: the pending write itself bumps that.
public struct ChatFactCheckRequestKey: Hashable {
    public let messageId: EngineMessage.Id
    public let hash: Int64

    /// nil unless the message's fact-check is pending: there is nothing to ask.
    public init?(message: EngineMessage) {
        for attribute in message.attributes {
            if let factCheck = attribute as? FactCheckMessageAttribute {
                guard case .Pending = factCheck.content else {
                    return nil
                }
                self.messageId = message.id
                self.hash = factCheck.hash
                return
            }
        }
        return nil
    }
}
