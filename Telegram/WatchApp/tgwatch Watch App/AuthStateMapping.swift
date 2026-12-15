import Foundation
@preconcurrency import TDShim

func mapAuthState(_ s: AuthorizationState) -> AuthState {
    switch s {
    case .authorizationStateWaitTdlibParameters:
        return .waitTdlibParameters
    case .authorizationStateWaitPhoneNumber:
        return .waitPhoneNumber
    case .authorizationStateWaitCode(let payload):
        return .waitCode(info: codeInfo(from: payload.codeInfo))
    case .authorizationStateReady:
        return .ready
    case .authorizationStateLoggingOut:
        return .loggingOut
    case .authorizationStateClosing:
        return .closing
    case .authorizationStateClosed:
        return .closed
    case .authorizationStateWaitPassword(let payload):
        return .waitPassword(info: PasswordInfo(
            hint: payload.passwordHint,
            hasRecoveryEmail: payload.hasRecoveryEmailAddress
        ))
    case .authorizationStateWaitEmailAddress, .authorizationStateWaitEmailCode:
        return .failed("Email-based login isn't supported in this build yet.")
    case .authorizationStateWaitOtherDeviceConfirmation(let payload):
        return .waitOtherDeviceConfirmation(link: payload.link)
    case .authorizationStateWaitRegistration:
        return .failed("Registration is not supported with QR login.")
    case .authorizationStateWaitPremiumPurchase:
        return .failed("Premium-purchase login isn't supported in this build yet.")
    case .unsupported:
        return .failed("Unsupported authorization state.")
    }
}

/// The user id this client's account is signed in as. `TDClient.account` is a copy taken at creation, and the
/// registry learns the id later (`didFetchMe`), so an account that signed in during this process, or a rebuilt
/// registry entry, has none in the copy. Seeded from the copy, updated by `getMe`, never reset by a restart,
/// so a QR login after a revoke names the account the watch lost.
struct KnownUserId: Equatable, Sendable {
    private(set) var value: Int64?
    init(initial: Int64?) { value = initial }
    var hadUser: Bool { value != nil }
    mutating func fetched(_ userId: Int64) { value = userId }
}

/// Journal detail for a transition that shows Telegram ending a session, nil for ordinary ones. TDLib
/// reports a revoked key only as loggingOut then closing, closed; the server's reason is not in the update.
/// Anything the app asked for (`close()` on an account switch, `logOut()`, the watchdog's `destroy()`) is
/// `requestedByApp` and journals nothing. A close TDLib starts on its own is not a session end: the
/// unexpected-close path in `TDClient` journals it.
func authLossDetail(previous: AuthState, new: AuthState, accountHadUser: Bool, requestedByApp: Bool) -> String? {
    guard !requestedByApp else { return nil }
    switch (previous, new) {
    case (.ready, .loggingOut):
        return "left ready -> loggingOut, not requested by the app"
    case (_, .waitPhoneNumber) where accountHadUser:
        return "login required again for an account that had signed in"
    default:
        return nil
    }
}

/// What `TDClient` does for one authorization-state change, decided apart from TDLib so the lines that decide
/// whether a database is destroyed or a client recreated can be tested: the stuck-logout watchdog, the restart after
/// a close the app did not ask for, what the journal says, and the QR relay.
struct AuthTransitionEffects: Equatable {
    enum Loss: Equatable {
        case sessionEndedByTelegram(String)
        case loginRequiredAgain(String)
    }

    var loss: Loss?
    /// The QR login screen is up: offer its link to the iPhone (production accounts only; the caller checks that).
    var relayLogin = false
    /// Any other state: nothing left to relay.
    var clearRelay = false
    /// Only on TDLib's own `loggingOut`. An ordinary `close()` passes through `closing` and must never end in `destroy()`.
    var armWatchdog = false
    var cancelWatchdog = false
    /// The per-account stores (chat list, open chat, sticker picker) are dropped.
    var dropStores = false
    /// A `closed` the app did not ask for, within the retry budget.
    var scheduleRestart = false
    /// A `closed` the app did not ask for, with the retry budget used up.
    var journalNotRecreated = false

    static func make(previous: AuthState, new: AuthState, requestedByApp: Bool, accountHadUser: Bool, restartAttemptsMade: Int) -> AuthTransitionEffects {
        var effects = AuthTransitionEffects()
        if let detail = authLossDetail(previous: previous, new: new, accountHadUser: accountHadUser, requestedByApp: requestedByApp) {
            if case .loggingOut = new {
                effects.loss = .sessionEndedByTelegram(detail)
            } else {
                effects.loss = .loginRequiredAgain(detail)
            }
        }
        if case .waitOtherDeviceConfirmation = new {
            effects.relayLogin = true
        } else {
            effects.clearRelay = true
        }
        if case .loggingOut = new {
            effects.armWatchdog = true
        } else {
            effects.cancelWatchdog = true
        }
        switch new {
        case .loggingOut, .closing, .closed:
            effects.dropStores = true
        default:
            break
        }
        if case .closed = new {
            if ClientRestartPolicy.shouldRestart(requestedByApp: requestedByApp, attemptsMade: restartAttemptsMade) {
                effects.scheduleRestart = true
            } else if !requestedByApp {
                effects.journalNotRecreated = true
            }
        }
        return effects
    }
}

private func codeInfo(from info: AuthenticationCodeInfo) -> CodeInfo {
    CodeInfo(
        phoneNumber: info.phoneNumber,
        codeLength: codeLength(from: info.type),
        typeDescription: typeDescription(from: info.type)
    )
}

private func codeLength(from type: AuthenticationCodeType) -> Int? {
    switch type {
    case .authenticationCodeTypeSms(let p): return p.length
    case .authenticationCodeTypeTelegramMessage(let p): return p.length
    case .authenticationCodeTypeCall(let p): return p.length
    case .authenticationCodeTypeMissedCall(let p): return p.length
    default: return nil
    }
}

private func typeDescription(from type: AuthenticationCodeType) -> String {
    switch type {
    case .authenticationCodeTypeSms: return "SMS"
    case .authenticationCodeTypeTelegramMessage: return "Telegram message"
    case .authenticationCodeTypeCall: return "Phone call"
    case .authenticationCodeTypeMissedCall: return "Missed call"
    case .authenticationCodeTypeFlashCall: return "Flash call"
    case .authenticationCodeTypeFragment: return "Fragment"
    case .authenticationCodeTypeFirebaseAndroid, .authenticationCodeTypeFirebaseIos: return "App push"
    case .authenticationCodeTypeSmsWord, .authenticationCodeTypeSmsPhrase: return "SMS"
    case .unsupported: return "Code"
    }
}
