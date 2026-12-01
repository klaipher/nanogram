import Foundation
import Postbox
internal import TelegramApi
import SwiftSignalKit


private enum PeerReadStateMarker: Equatable {
    case Global(Int32)
    case Channel(Int32)
}

/// The stored peer, or nil (logged) when it is not stored: the operation then ends instead of waiting for it, as
/// `loadedPeerWithId` did for ever (R-5).
private func storedPeer(postbox: Postbox, peerId: PeerId) -> Signal<Peer?, PeerReadStateValidationError> {
    return postbox.transaction { transaction -> Peer? in
        return transaction.getPeer(peerId)
    }
    |> castError(PeerReadStateValidationError.self)
    |> map { peer -> Peer? in
        if peer == nil {
            Logger.shared.log("SynchronizePeerReadStates", "\(peerId): the peer is not stored; the operation ends")
        }
        return peer
    }
}

/// nil when the peer is not stored (`storedPeer`).
private func inputPeer(postbox: Postbox, peerId: PeerId) -> Signal<Api.InputPeer?, PeerReadStateValidationError> {
    return storedPeer(postbox: postbox, peerId: peerId)
    |> mapToSignal { peer -> Signal<Api.InputPeer?, PeerReadStateValidationError> in
        guard let peer = peer else {
            return .single(nil)
        }
        if let inputPeer = apiInputPeer(peer) {
            return .single(inputPeer)
        } else {
            return .fail(.retry)
        }
    }
}

/// nil when the peer is not stored (`storedPeer`).
private func inputSecretChat(postbox: Postbox, peerId: PeerId) -> Signal<Api.InputEncryptedChat?, PeerReadStateValidationError> {
    return storedPeer(postbox: postbox, peerId: peerId)
    |> mapToSignal { peer -> Signal<Api.InputEncryptedChat?, PeerReadStateValidationError> in
        guard let peer = peer else {
            return .single(nil)
        }
        if let inputPeer = apiInputSecretChat(peer) {
            return .single(inputPeer)
        } else {
            return .fail(.retry)
        }
    }
}

private func dialogTopMessage(network: Network, postbox: Postbox, peerId: PeerId) -> Signal<(Int32, Int32)?, PeerReadStateValidationError> {
    return inputPeer(postbox: postbox, peerId: peerId)
    |> mapToSignal { inputPeer -> Signal<(Int32, Int32)?, PeerReadStateValidationError> in
        guard let inputPeer = inputPeer else {
            return .single(nil)
        }
        // A transient error is asked again with the backoff; a definite answer ends the validation, logged (R-5: any
        // error confirmed the operation without validating).
        return readStateRequestRetryingTransientErrors(network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: Int32.max, offsetDate: Int32.max, addOffset: 0, limit: 1, maxId: Int32.max, minId: 1, hash: 0)), describe: { "\(peerId): validation's messages.getHistory" })
        |> mapToSignalPromotingError { result -> Signal<(Int32, Int32)?, PeerReadStateValidationError> in
            guard let result = result else {
                return .single(nil)
            }
            let apiMessages: [Api.Message]
            switch result {
                case let .channelMessages(channelMessagesData):
                    let messages = channelMessagesData.messages
                    apiMessages = messages
                case let .messages(messagesData):
                    let messages = messagesData.messages
                    apiMessages = messages
                case let .messagesSlice(messagesSliceData):
                    let messages = messagesSliceData.messages
                    apiMessages = messages
                case .messagesNotModified:
                    apiMessages = []
            }
            if let message = apiMessages.first, let timestamp = message.timestamp {
                return .single((message.rawId, timestamp))
            } else {
                return .single(nil)
            }
        }
    }
}

/// Whether the peer has a cloud message stored here, which is as good as the probe at telling the chat is not empty.
private func hasStoredCloudMessage(postbox: Postbox, peerId: PeerId) -> Signal<Bool, PeerReadStateValidationError> {
    return postbox.transaction { transaction -> Bool in
        return transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud) != nil
    }
    |> castError(PeerReadStateValidationError.self)
}

/// The dialog's read state from `messages.getPeerDialogs`. `noDialog` is what the answer decides when it holds no
/// dialog for the peer.
private func peerDialogReadState(network: Network, postbox: Postbox, accountPeerId: PeerId, peerId: PeerId, noDialog: Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError>) -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> {
    return inputPeer(postbox: postbox, peerId: peerId)
    |> mapToSignal { inputPeer -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> in
        guard let inputPeer = inputPeer else {
            return .single(nil)
        }
        // A definite answer (CHANNEL_PRIVATE) ends the validation, logged; `retryRequest` asked it again for ever (R-5).
        return readStateRequestRetryingTransientErrors(network.request(Api.functions.messages.getPeerDialogs(peers: [.inputDialogPeer(.init(peer: inputPeer))])), describe: { "\(peerId): validation's messages.getPeerDialogs" })
        |> mapToSignalPromotingError { result -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> in
            guard let result = result else {
                return .single(nil)
            }
            switch result {
            case let .peerDialogs(peerDialogsData):
                let (dialogs, state) = (peerDialogsData.dialogs, peerDialogsData.state)
                if let dialog = dialogs.filter({ $0.peerId == peerId }).first {
                    let apiTopMessage: Int32
                    let apiReadInboxMaxId: Int32
                    let apiReadOutboxMaxId: Int32
                    let apiUnreadCount: Int32
                    let apiMarkedUnread: Bool
                    var apiChannelPts: Int32 = 0
                    var apiDraft: Api.DraftMessage?
                    switch dialog {
                        case let .dialog(dialogData):
                            let (flags, topMessage, readInboxMaxId, readOutboxMaxId, unreadCount, pts) = (dialogData.flags, dialogData.topMessage, dialogData.readInboxMaxId, dialogData.readOutboxMaxId, dialogData.unreadCount, dialogData.pts)
                            apiDraft = dialogData.draft
                            apiTopMessage = topMessage
                            apiReadInboxMaxId = readInboxMaxId
                            apiReadOutboxMaxId = readOutboxMaxId
                            apiUnreadCount = unreadCount
                            apiMarkedUnread = (flags & (1 << 3)) != 0
                            if let pts = pts {
                                apiChannelPts = pts
                            }
                        case .dialogCommunity:
                            return .single(nil)
                        case .dialogFolder:
                            assertionFailure()
                            return .fail(.retry)
                    }
                    
                    let marker: PeerReadStateMarker
                    if peerId.namespace == Namespaces.Peer.CloudChannel {
                        marker = .Channel(apiChannelPts)
                    } else {
                        let pts: Int32
                        switch state {
                        case let .state(stateData):
                            let (statePts) = (stateData.pts)
                            pts = statePts
                        }
                        
                        marker = .Global(pts)
                    }
                    
                    let readState: PeerReadState = .idBased(maxIncomingReadId: apiReadInboxMaxId, maxOutgoingReadId: apiReadOutboxMaxId, maxKnownId: apiTopMessage, count: apiUnreadCount, markedUnread: apiMarkedUnread)
                    // The dialog's draft, non-empty and newer than the local one (the truth server's drafts, finding
                    // A; owner, 2026-11-05: "Apply it (Recommended)").
                    return postbox.transaction { transaction -> Void in
                        _internal_applyFetchedDialogDraft(transaction: transaction, accountPeerId: accountPeerId, peerId: peerId, threadId: nil, draft: apiDraft)
                    }
                    |> castError(PeerReadStateValidationError.self)
                    |> map { _ -> (PeerReadState, PeerReadStateMarker)? in
                        return (readState, marker)
                    }
                } else {
                    return noDialog
                }
            }
        }
    }
}

/// The server's read state of the dialog, or nil when the chat is empty (nothing to validate).
///
/// The probe (`getHistory(limit: 1)`) only tells whether the chat is empty before `getPeerDialogs` is asked. A cloud
/// message stored here already tells it is not, so the probe is left out (Nanogram). If `getPeerDialogs` then has no
/// dialog for the peer (a chat emptied or deleted on the server while a message is still stored here), the probe is
/// asked once: empty confirms (nil), non-empty retries as it always did.
private func dialogReadState(network: Network, postbox: Postbox, accountPeerId: PeerId, peerId: PeerId) -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> {
    let probeThenRetry = dialogTopMessage(network: network, postbox: postbox, peerId: peerId)
    |> mapToSignal { topMessage -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> in
        if topMessage == nil {
            return .single(nil)
        } else {
            return .fail(.retry)
        }
    }

    return hasStoredCloudMessage(postbox: postbox, peerId: peerId)
    |> mapToSignal { hasStoredMessage -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> in
        if hasStoredMessage {
            return peerDialogReadState(network: network, postbox: postbox, accountPeerId: accountPeerId, peerId: peerId, noDialog: probeThenRetry)
        }
        return dialogTopMessage(network: network, postbox: postbox, peerId: peerId)
        |> mapToSignal { topMessage -> Signal<(PeerReadState, PeerReadStateMarker)?, PeerReadStateValidationError> in
            guard let _ = topMessage else {
                return .single(nil)
            }
            return peerDialogReadState(network: network, postbox: postbox, accountPeerId: accountPeerId, peerId: peerId, noDialog: .fail(.retry))
        }
    }
}

private func localReadStateMarker(transaction: Transaction, peerId: PeerId) -> PeerReadStateMarker? {
    if peerId.namespace == Namespaces.Peer.CloudChannel {
        if let state = transaction.getPeerChatState(peerId) as? ChannelState {
            return .Channel(state.pts)
        } else {
            return nil
        }
    } else {
        if let state = (transaction.getState() as? AuthorizedAccountState)?.state {
            return .Global(state.pts)
        } else {
            return nil
        }
    }
}

private func localReadStateMarker(network: Network, postbox: Postbox, peerId: PeerId) -> Signal<PeerReadStateMarker, PeerReadStateValidationError> {
    return postbox.transaction { transaction -> PeerReadStateMarker? in
        return localReadStateMarker(transaction: transaction, peerId: peerId)
    }
    |> mapToSignalPromotingError { marker -> Signal<PeerReadStateMarker, PeerReadStateValidationError> in
        if let marker = marker {
            return .single(marker)
        } else {
            return .fail(.retry)
        }
    }
}

enum PeerReadStateValidationError {
    case retry
}

/// Clears the peer's pending synchronization operation. Every path that decides there is
/// nothing left to do must end here: the operation is persisted, and
/// `SynchronizePeerReadStatesContextImpl` restarts whatever it still finds in the table.
private func confirmSynchronized(postbox: Postbox, peerId: PeerId) -> Signal<Void, PeerReadStateValidationError> {
    return postbox.transaction { transaction -> Void in
        transaction.confirmSynchronizedIncomingReadState(peerId)
    }
    |> castError(PeerReadStateValidationError.self)
}

/// Whether a local incoming read mark is kept over the server's: it is ahead, and the server still reports
/// something unread (a server with nothing unread has caught up whatever its mark). Both the replay of
/// `.ResetReadState` and validation decide by this.
func localReadMarkIsAheadOfServer(localMaxIncomingReadId: MessageId.Id, serverMaxIncomingReadId: MessageId.Id, serverCount: Int32, serverMarkedUnread: Bool) -> Bool {
    return (serverCount != 0 || serverMarkedUnread) && localMaxIncomingReadId > serverMaxIncomingReadId
}

private func validatePeerReadState(network: Network, postbox: Postbox, stateManager: AccountStateManager, peerId: PeerId, ledger: PeerReadStatePushLedger?) -> Signal<Never, PeerReadStateValidationError> {
    if peerId.namespace == Namespaces.Peer.SecretChat {
        // A secret chat has no Api.InputPeer, so there is no dialog to read an authoritative
        // read state from: every step below fails at inputPeer and asks to retry, forever.
        // Treat it like a peer the server reports no dialog for, which is already confirmed
        // rather than retried. This does discard a validation that a detected inconsistency
        // asked for - a hole among deleted unread messages, an undercount - without
        // recounting, so a wrong unread badge survives until something else corrects it. A
        // local recount is the honest answer, since for a secret chat the client is the
        // authority; the loop this replaces recounted nothing either.
        return confirmSynchronized(postbox: postbox, peerId: peerId)
        |> ignoreValues
    }

    let readStateWithInitialState = dialogReadState(network: network, postbox: postbox, accountPeerId: stateManager.accountPeerId, peerId: peerId)
    
    let maybeAppliedReadState = readStateWithInitialState
    |> mapToSignal { data -> Signal<Never, PeerReadStateValidationError> in
        guard let (readState, _) = data else {
            return confirmSynchronized(postbox: postbox, peerId: peerId)
            |> ignoreValues
        }
        return stateManager.addCustomOperation(postbox.transaction { transaction -> PeerReadStateValidationError? in
            // The server's read state, for the push ledger (Nanogram): a server behind a recorded push drops it, so the
            // push below (a local mark kept, R-2) sends the read mark again instead of taking it as accepted.
            if case let .idBased(serverMaxIncomingReadId, _, _, _, serverMarkedUnread) = readState {
                ledger?.note(peerId: peerId, serverMaxIncomingReadId: serverMaxIncomingReadId, serverMarkedUnread: serverMarkedUnread)
            }
            var updatedReadState = readState
            if case let .idBased(updatedMaxIncomingReadId, updatedMaxOutgoingReadId, updatedMaxKnownId, updatedCount, updatedMarkedUnread) = readState, let readStates = transaction.getPeerReadStates(peerId) {
                for (namespace, state) in readStates {
                    if namespace == Namespaces.Message.Cloud {
                        switch state {
                        case let .idBased(_, maxOutgoingReadId, _, _, _):
                            updatedReadState = .idBased(maxIncomingReadId: updatedMaxIncomingReadId, maxOutgoingReadId: max(updatedMaxOutgoingReadId, maxOutgoingReadId), maxKnownId: updatedMaxKnownId, count: updatedCount, markedUnread: updatedMarkedUnread)
                        case .indexBased:
                            break
                        }
                        break
                    }
                }
            }
            // A local mark ahead of the server's is kept and pushed (R-2, R-3); this asked to be run again at once,
            // and found the server behind again until something else pushed.
            let localReadState = transaction.getPeerReadStates(peerId)?.first(where: { $0.0 == Namespaces.Message.Cloud })?.1
            if let kept = readStateKeepingLocalMark(local: localReadState, server: updatedReadState) {
                Logger.shared.log("SynchronizePeerReadStates", "\(peerId): validation found the local read mark ahead of the server's (\(String(describing: localReadState)) over \(updatedReadState)); kept, and pushed")
                resetIncomingReadStates(transaction: transaction, [peerId: [Namespaces.Message.Cloud: kept]], pushingLocalMarksOf: [peerId], keepingValidation: false)
                return nil
            }
            transaction.resetIncomingReadStates([peerId: [Namespaces.Message.Cloud: updatedReadState]])
            return nil
        }
        |> mapToSignalPromotingError { error -> Signal<Never, PeerReadStateValidationError> in
            if let error = error {
                return .fail(error)
            } else {
                return .complete()
            }
        })
    }
    
    return maybeAppliedReadState
}

/// Ends a push: records it in the ledger when every request of it succeeded, then hands the pushed state on.
private func recordingPush(_ push: Signal<Bool, NoError>, ledger: PeerReadStatePushLedger?, peerId: PeerId, payload: PeerReadStatePushLedger.Payload, generation: Int, readState: PeerReadState) -> Signal<PeerReadState, PeerReadStateValidationError> {
    return push
    |> mapToSignal { succeeded -> Signal<PeerReadState, NoError> in
        if succeeded {
            ledger?.record(peerId: peerId, payload: payload, generation: generation)
        }
        return .single(readState)
    }
    |> castError(PeerReadStateValidationError.self)
}

/// Sends `readState`'s read mark: `channels.readHistory` / `messages.readHistory`, then `messages.markDialogUnread` when
/// it is marked unread. With a `ledger` (Nanogram), a mark the server already accepted (same maximum read id and unread
/// mark, see `PeerReadStatePushLedger`) is not sent again, and a mark is recorded only when every request of it was
/// answered (a definite error, R-1, records nothing).
private func pushPeerReadState(network: Network, postbox: Postbox, stateManager: AccountStateManager, peerId: PeerId, readState: PeerReadState, ledger: PeerReadStatePushLedger?) -> Signal<PeerReadState, PeerReadStateValidationError> {
    if peerId.namespace == Namespaces.Peer.SecretChat {
        // Decide whether a request is needed before looking the peer up: inputSecretChat fails
        // with .retry when the peer is not a TelegramSecretChat, which would respin an operation
        // that has already been decided against. (A peer that is not stored ends it, R-5.)
        guard case let .indexBased(maxIncomingReadIndex, _, _, _) = readState else {
            return .single(readState)
        }
        // The marker is still at MessageIndex.lowerBound while nothing has been read, and
        // several paths schedule a push without moving it - marking the chat unread, or a
        // bare .Push that no read state change accompanied. Its zero date is not one the
        // server accepts: it answers MAX_DATE_INVALID, and there is nothing to report.
        if maxIncomingReadIndex.timestamp <= 0 {
            return .single(readState)
        }
        return inputSecretChat(postbox: postbox, peerId: peerId)
        |> mapToSignal { inputPeer -> Signal<PeerReadState, PeerReadStateValidationError> in
            guard let inputPeer = inputPeer else {
                return .single(readState)
            }
            // A rejected push must not be retried: the operation is only cleared once it
            // succeeds, so a permanent rejection would loop without end. (The cloud branches
            // below ask a transient error again and end on a definite answer, R-1.)
            return network.request(Api.functions.messages.readEncryptedHistory(peer: inputPeer, maxDate: maxIncomingReadIndex.timestamp))
            |> `catch` { _ -> Signal<Api.Bool, NoError> in
                return .complete()
            }
            |> mapToSignal { _ -> Signal<PeerReadState, NoError> in
                return .complete()
            }
            |> castError(PeerReadStateValidationError.self)
            |> then(Signal<PeerReadState, PeerReadStateValidationError>.single(readState))
        }
    } else {
        return inputPeer(postbox: postbox, peerId: peerId)
        |> mapToSignal { inputPeer -> Signal<PeerReadState, PeerReadStateValidationError> in
            guard let inputPeer = inputPeer else {
                return .single(readState)
            }
            switch inputPeer {
            case let .inputPeerChannel(inputPeerChannelData):
                let (channelId, accessHash) = (inputPeerChannelData.channelId, inputPeerChannelData.accessHash)
                switch readState {
                case let .idBased(maxIncomingReadId, _, _, _, markedUnread):
                    let payload = PeerReadStatePushLedger.Payload(maxIncomingReadId: maxIncomingReadId, markedUnread: markedUnread)
                    if ledger?.lastPush(peerId: peerId) == payload {
                        Logger.shared.log("SynchronizePeerReadStates", "\(peerId): read mark \(maxIncomingReadId) already accepted by the server, not sent again")
                        return .single(readState)
                    }
                    let generation = ledger?.generation(peerId: peerId) ?? 0
                    // A transient error is asked again with the backoff; a definite answer ends the push, logged (R-1).
                    var pushSignal: Signal<Bool, NoError> = readStateRequestRetryingTransientErrors(network.request(Api.functions.channels.readHistory(channel: Api.InputChannel.inputChannel(.init(channelId: channelId, accessHash: accessHash)), maxId: maxIncomingReadId)), describe: { "\(peerId): channels.readHistory(\(maxIncomingReadId))" })
                    |> map { result -> Bool in
                        return result != nil
                    }
                    if markedUnread {
                        pushSignal = pushSignal
                        |> mapToSignal { readSucceeded -> Signal<Bool, NoError> in
                            return readStateRequestRetryingTransientErrors(network.request(Api.functions.messages.markDialogUnread(flags: 1 << 0, parentPeer: nil, peer: .inputDialogPeer(.init(peer: inputPeer)))), describe: { "\(peerId): markDialogUnread" })
                            |> map { result -> Bool in
                                return readSucceeded && result != nil
                            }
                        }
                    }
                    return recordingPush(pushSignal, ledger: ledger, peerId: peerId, payload: payload, generation: generation, readState: readState)
                case .indexBased:
                    return .single(readState)
                }
            default:
                switch readState {
                case let .idBased(maxIncomingReadId, _, _, _, markedUnread):
                    let payload = PeerReadStatePushLedger.Payload(maxIncomingReadId: maxIncomingReadId, markedUnread: markedUnread)
                    if ledger?.lastPush(peerId: peerId) == payload {
                        Logger.shared.log("SynchronizePeerReadStates", "\(peerId): read mark \(maxIncomingReadId) already accepted by the server, not sent again")
                        return .single(readState)
                    }
                    let generation = ledger?.generation(peerId: peerId) ?? 0
                    // A transient error is asked again with the backoff; a definite answer ends the push, logged (R-1).
                    var pushSignal: Signal<Bool, NoError> = readStateRequestRetryingTransientErrors(network.request(Api.functions.messages.readHistory(peer: inputPeer, maxId: maxIncomingReadId)), describe: { "\(peerId): messages.readHistory(\(maxIncomingReadId))" })
                    |> map { result -> Bool in
                        if let result = result {
                            switch result {
                                case let .affectedMessages(affectedMessagesData):
                                    let (pts, ptsCount) = (affectedMessagesData.pts, affectedMessagesData.ptsCount)
                                    stateManager.addUpdateGroups([.updatePts(pts: pts, ptsCount: ptsCount)])
                            }
                        }
                        return result != nil
                    }

                    if markedUnread {
                        pushSignal = pushSignal
                        |> mapToSignal { readSucceeded -> Signal<Bool, NoError> in
                            return readStateRequestRetryingTransientErrors(network.request(Api.functions.messages.markDialogUnread(flags: 1 << 0, parentPeer: nil, peer: .inputDialogPeer(.init(peer: inputPeer)))), describe: { "\(peerId): markDialogUnread" })
                            |> map { result -> Bool in
                                return readSucceeded && result != nil
                            }
                        }
                    }
                    
                    return recordingPush(pushSignal, ledger: ledger, peerId: peerId, payload: payload, generation: generation, readState: readState)
                case .indexBased:
                    return .single(readState)
                }
            }
        }
    }
}

/// Whether a push of `pushed` leaves the server at or past `local`'s incoming mark, with the same unread mark (R-1).
func pushedReadStateCoversLocalMark(local: PeerReadState, pushed: PeerReadState) -> Bool {
    switch (local, pushed) {
    case let (.idBased(localMaxIncomingReadId, _, _, _, localMarkedUnread), .idBased(pushedMaxIncomingReadId, _, _, _, pushedMarkedUnread)):
        return localMaxIncomingReadId <= pushedMaxIncomingReadId && localMarkedUnread == pushedMarkedUnread
    case let (.indexBased(localMaxIncomingReadIndex, _, _, localMarkedUnread), .indexBased(pushedMaxIncomingReadIndex, _, _, pushedMarkedUnread)):
        return localMaxIncomingReadIndex <= pushedMaxIncomingReadIndex && localMarkedUnread == pushedMarkedUnread
    default:
        return false
    }
}

private func pushPeerReadState(network: Network, postbox: Postbox, stateManager: AccountStateManager, peerId: PeerId, willValidate: Bool, ledger: PeerReadStatePushLedger?) -> Signal<Never, PeerReadStateValidationError> {
    let currentReadState = postbox.transaction { transaction -> (MessageId.Namespace, PeerReadState)? in
        if let readStates = transaction.getPeerReadStates(peerId) {
            for (namespace, readState) in readStates {
                if namespace == Namespaces.Message.Cloud || namespace == Namespaces.Message.SecretIncoming {
                    return (namespace, readState)
                }
            }
        }
        return nil
    }
    
    let pushedState = currentReadState
    |> mapToSignalPromotingError { namespaceAndReadState -> Signal<(MessageId.Namespace, PeerReadState), PeerReadStateValidationError> in
        if let (namespace, readState) = namespaceAndReadState {
            return pushPeerReadState(network: network, postbox: postbox, stateManager: stateManager, peerId: peerId, readState: readState, ledger: ledger)
            |> map { updatedReadState -> (MessageId.Namespace, PeerReadState) in
                return (namespace, updatedReadState)
            }
        } else if willValidate {
            // Validation runs next and owns the confirm; leave the operation in place so it
            // survives a crash in between.
            return .complete()
        } else {
            // No read state to push, so the verification below never runs and would never
            // confirm. Completing on its own leaves the persisted operation in place for the
            // manager to pick straight back up - the same unbounded restart this guards.
            return confirmSynchronized(postbox: postbox, peerId: peerId)
            |> mapToSignal { _ -> Signal<(MessageId.Namespace, PeerReadState), PeerReadStateValidationError> in
                return .complete()
            }
        }
    }
    
    let verifiedState = pushedState
    |> mapToSignal { namespaceAndReadState -> Signal<Never, PeerReadStateValidationError> in
        return stateManager.addCustomOperation(postbox.transaction { transaction -> PeerReadStateValidationError? in
            if let readStates = transaction.getPeerReadStates(peerId) {
                for (namespace, currentReadState) in readStates where namespace == namespaceAndReadState.0 {
                    // The server's mark is the pushed one: a local mark that moved past it since (a read over outgoing
                    // messages keeps the count) is pushed again (R-1).
                    if currentReadState.count == namespaceAndReadState.1.count && pushedReadStateCoversLocalMark(local: currentReadState, pushed: namespaceAndReadState.1) {
                        transaction.confirmSynchronizedIncomingReadState(peerId)
                        return nil
                    }
                }
                return .retry
            } else {
                transaction.confirmSynchronizedIncomingReadState(peerId)
                return nil
            }
        }
        |> mapToSignalPromotingError { error -> Signal<Never, PeerReadStateValidationError> in
            if let error = error {
                return .fail(error)
            } else {
                return .complete()
            }
        })
    }
    
    return verifiedState
}

func synchronizePeerReadState(network: Network, postbox: Postbox, stateManager: AccountStateManager, peerId: PeerId, push: Bool, validate: Bool, ledger: PeerReadStatePushLedger? = nil) -> Signal<Never, PeerReadStateValidationError> {
    // A channel the account is not a member of has no read state on the server
    // (NonMemberChannelReadState.swift): nothing is pushed or validated, and the queued operation
    // is confirmed so the manager does not pick it up again. This also covers paths that queue one
    // without going through the interactive read (a support account's send, the chat list's
    // read toggle, operations persisted by earlier builds).
    let keepsReadState = postbox.transaction { transaction -> Bool in
        return peerKeepsReadState(transaction.getPeer(peerId))
    }
    |> castError(PeerReadStateValidationError.self)

    return keepsReadState
    |> mapToSignal { keepsReadState -> Signal<Never, PeerReadStateValidationError> in
        if !keepsReadState {
            return confirmSynchronized(postbox: postbox, peerId: peerId)
            |> ignoreValues
        }
        var signal: Signal<Never, PeerReadStateValidationError> = .complete()
        if push {
            signal = signal
            |> then(pushPeerReadState(network: network, postbox: postbox, stateManager: stateManager, peerId: peerId, willValidate: validate, ledger: ledger))
        }
        if validate {
            signal = signal
            |> then(validatePeerReadState(network: network, postbox: postbox, stateManager: stateManager, peerId: peerId, ledger: ledger))
        }
        return signal
    }
}
