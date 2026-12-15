import Foundation
import UIKit
import UserNotifications
import SwiftSignalKit
import TelegramCore
import Display
import AccountContext
import AlertUI
import PresentationDataUtils
import TelegramPresentationData
import WatchReport

/// One-tap re-login of the Apple Watch: when the watch is on its QR login screen it sends its login link here, and
/// this asks "Sign in Apple Watch?" for the account. Only the person's tap approves (`WatchLoginRouter.confirm`), through
/// TelegramCore's `approveAuthTransferToken`, the call the Devices screen's QR scanner makes. The token is never logged.
///
/// With the app in the background (the watch's message woke it) there is no alert to show: a local notification
/// with the same title and the account name asks instead, and opening the app from it (or any other way) shows the
/// alert. A prompt lives as long as its link (about 30 s): it is taken down when the link expires or a newer one
/// replaces it, and a tap on a link that just expired says so instead of doing nothing. Test-environment accounts and
/// accounts the watch already has are never offered.
final class WatchLoginApproval {
    private static let notificationIdentifier = "nanogram.watchLogin"

    private weak var sharedContext: SharedAccountContextImpl?
    private var router = WatchLoginRouter()
    private let accountsDisposable = MetaDisposable()
    private let approveDisposable = MetaDisposable()
    private let foregroundDisposable = MetaDisposable()
    private let expiryDisposable = MetaDisposable()
    private var inForeground: Bool
    /// The prompt is pending but could not be shown because the app is in the background.
    private var awaitingForeground: WatchLoginAccount?
    private var candidates: [AccountWithInfo] = []
    private weak var presented: AlertController?

    init(sharedContext: SharedAccountContextImpl) {
        self.sharedContext = sharedContext
        self.inForeground = UIApplication.shared.applicationState == .active
        WatchReportClient.shared.setLoginHandler { [weak self] request in
            Queue.mainQueue().async {
                self?.receive(request)
            }
        }
        self.foregroundDisposable.set((sharedContext.applicationBindings.applicationInForeground
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] value in
            self?.inForeground = value
            if value {
                self?.presentAwaiting()
            }
        }))
    }

    deinit {
        self.accountsDisposable.dispose()
        self.approveDisposable.dispose()
        self.foregroundDisposable.dispose()
        self.expiryDisposable.dispose()
    }

    private func receive(_ request: WatchLoginRequest) {
        guard let sharedContext = self.sharedContext else {
            return
        }
        self.accountsDisposable.set((sharedContext.activeAccountsWithInfo
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] primary, accounts in
            guard let self, let sharedContext = self.sharedContext else {
                return
            }
            // Test-environment accounts have their own user ids and cannot approve a production login.
            let eligible = accounts.filter { !$0.account.testingEnvironment }
            let presentationData = sharedContext.currentPresentationData.with { $0 }
            let accountsForRouter = eligible.map { info in
                WatchLoginAccount(userId: info.peer.id.id._internalGetInt64Value(), name: info.peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder))
            }
            let activeUserId = eligible.first(where: { $0.account.id == primary })?.peer.id.id._internalGetInt64Value()
            let decision = self.router.receive(request, accounts: accountsForRouter, activeUserId: activeUserId, now: Date().timeIntervalSince1970)
            switch decision {
            case let .prompt(account):
                self.candidates = eligible
                self.scheduleExpiry(of: request)
                if self.inForeground {
                    self.present(account: account, presentationData: presentationData)
                } else {
                    self.awaitingForeground = account
                    self.postNotification(account: account, presentationData: presentationData)
                }
            case .replaced:
                self.scheduleExpiry(of: request)
            case .ignore:
                break
            }
        }))
    }

    /// Takes the prompt down when its link runs out, if nothing newer arrived (a newer link re-arms this).
    private func scheduleExpiry(of request: WatchLoginRequest) {
        let remaining = max(0.5, request.issuedAt + WatchLoginMessage.maximumAge - Date().timeIntervalSince1970 + 0.5)
        self.expiryDisposable.set((Signal<Never, NoError>.complete()
        |> delay(remaining, queue: Queue.mainQueue())).start(completed: { [weak self] in
            guard let self, self.router.expire(now: Date().timeIntervalSince1970) else {
                return
            }
            self.takeDownPrompt()
        }))
    }

    private func takeDownPrompt() {
        self.awaitingForeground = nil
        self.presented?.dismissAnimated()
        self.presented = nil
        self.removeNotification()
    }

    private func presentAwaiting() {
        guard let account = self.awaitingForeground, self.router.hasPrompt, let sharedContext = self.sharedContext else {
            return
        }
        self.awaitingForeground = nil
        self.removeNotification()
        self.present(account: account, presentationData: sharedContext.currentPresentationData.with { $0 })
    }

    private func postNotification(account: WatchLoginAccount, presentationData: PresentationData) {
        let content = UNMutableNotificationContent()
        content.title = presentationData.strings.WatchLogin_Title
        content.body = account.name
        content.sound = .default
        content.threadIdentifier = Self.notificationIdentifier
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil), withCompletionHandler: nil)
    }

    private func removeNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
    }

    private func present(account: WatchLoginAccount, presentationData: PresentationData) {
        let strings = presentationData.strings
        guard let sharedContext = self.sharedContext else {
            return
        }
        let controller = textAlertController(sharedContext: sharedContext, title: strings.WatchLogin_Title, text: strings.WatchLogin_Text(account.name).string, actions: [
            TextAlertAction(type: .genericAction, title: strings.WatchLogin_NotNow, action: { [weak self] in
                self?.router.decline(now: Date().timeIntervalSince1970)
                self?.removeNotification()
                WatchReportClient.shared.sendLoginDeclined()
            }),
            TextAlertAction(type: .defaultAction, title: strings.WatchLogin_SignIn, action: { [weak self] in
                self?.approve()
            })
        ], dismissOnOutsideTap: false)
        self.presented = controller
        sharedContext.presentGlobalController(controller, nil)
    }

    private func approve() {
        self.removeNotification()
        switch self.router.confirm(now: Date().timeIntervalSince1970) {
        case .nothingPending:
            return
        case .expired:
            self.presentMessage({ $0.WatchLogin_Expired })
        case let .approved(approval):
            guard let info = self.candidates.first(where: { $0.peer.id.id._internalGetInt64Value() == approval.account.userId }) else {
                return
            }
            let engine = TelegramEngine(account: info.account)
            self.approveDisposable.set((approveAuthTransferToken(account: info.account, token: approval.request.token, activeSessionsContext: engine.privacy.activeSessions())
            |> deliverOnMainQueue).start(error: { [weak self] _ in
                self?.presentMessage({ $0.WatchLogin_Failed })
            }))
        }
    }

    private func presentMessage(_ text: (PresentationStrings) -> String) {
        guard let sharedContext = self.sharedContext else {
            return
        }
        let strings = sharedContext.currentPresentationData.with { $0 }.strings
        sharedContext.presentGlobalController(textAlertController(sharedContext: sharedContext, title: nil, text: text(strings), actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]), nil)
    }
}
