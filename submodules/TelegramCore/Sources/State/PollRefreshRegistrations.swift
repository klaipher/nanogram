import Foundation
import Postbox

/// The messages whose poll `AccountViewTracker` refreshes (`messages.getPollResults` every 30 s while held, a burst at
/// its deadline): open cloud polls of sent messages. The same test for a history view's loaded window and for the polls a
/// screen reports on screen.
func refreshablePollMessages(_ messages: [Message]) -> (Set<MessageId>, [MessageId: Message]) {
    var messageIds = Set<MessageId>()
    var messagesById: [MessageId: Message] = [:]
    for message in messages {
        for media in message.media {
            if let poll = media as? TelegramMediaPoll, poll.pollId.namespace == Namespaces.Media.CloudPoll, message.id.namespace == Namespaces.Message.Cloud, !poll.isClosed {
                messageIds.insert(message.id)
                messagesById[message.id] = message
                break
            }
        }
    }
    return (messageIds, messagesById)
}

/// Who holds which poll's refresh. A registrant is a history view (upstream: every open poll of its loaded window) or a
/// screen reporting the polls it shows (`AccountViewTracker.updateVisiblePolls`). A poll is refreshed from its first
/// holder to its last; `update` says which refreshes start and stop. Pure.
struct PollRefreshRegistrations {
    private var registrants: [Int32: Set<MessageId>] = [:]
    private var counts: [MessageId: Int] = [:]

    var registeredMessageIds: Set<MessageId> {
        return Set(self.counts.keys)
    }

    var registrantIds: Set<Int32> {
        return Set(self.registrants.keys)
    }

    /// Replaces what `registrant` holds. `added`: polls nobody held before; `removed`: polls nobody holds now.
    mutating func update(registrant: Int32, messageIds: Set<MessageId>) -> (added: [MessageId], removed: [MessageId]) {
        let previous = self.registrants[registrant] ?? Set()
        var added: [MessageId] = []
        var removed: [MessageId] = []
        for messageId in messageIds.subtracting(previous) {
            if let count = self.counts[messageId] {
                self.counts[messageId] = count + 1
            } else {
                self.counts[messageId] = 1
                added.append(messageId)
            }
        }
        for messageId in previous.subtracting(messageIds) {
            guard let count = self.counts[messageId] else {
                continue
            }
            if count <= 1 {
                self.counts.removeValue(forKey: messageId)
                removed.append(messageId)
            } else {
                self.counts[messageId] = count - 1
            }
        }
        if messageIds.isEmpty {
            self.registrants.removeValue(forKey: registrant)
        } else {
            self.registrants[registrant] = messageIds
        }
        return (added, removed)
    }

    /// Ends every registrant not in `kept`; returns the polls nobody holds afterwards.
    mutating func removeAllRegistrants(except kept: Set<Int32>) -> [MessageId] {
        var removed: [MessageId] = []
        for registrant in self.registrantIds.subtracting(kept) {
            removed.append(contentsOf: self.update(registrant: registrant, messageIds: Set()).removed)
        }
        return removed
    }
}
