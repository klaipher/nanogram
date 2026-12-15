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
/// Every decision (alert or notification, replace silently, expire, which tap approves what) is made by the pure
/// `WatchLoginPresenter` (WatchReport, host-tested); this class only carries its actions out. With the app in the
/// background there is no alert to show: a local notification (sound once per prompt sequence) stands in, and the
/// alert follows when the app comes to the front, unless the link expired meanwhile. Test-environment accounts and
/// accounts the watch already has are never offered.
final class WatchLoginApproval {
    private static let notificationIdentifier = "nanogram.watchLogin"

    private weak var sharedContext: SharedAccountContextImpl?
    private var presenter: WatchLoginPresenter
    private let accountsDisposable = MetaDisposable()
    private let approveDisposable = MetaDisposable()
    private let foregroundDisposable = MetaDisposable()
    private let expiryDisposable = MetaDisposable()
    private var candidates: [AccountWithInfo] = []
    private weak var presented: AlertController?

    init(sharedContext: SharedAccountContextImpl) {
        self.sharedContext = sharedContext
        self.presenter = WatchLoginPresenter(inForeground: UIApplication.shared.applicationState == .active)
        WatchReportClient.shared.setLoginHandler { [weak self] request in
            Queue.mainQueue().async {
                self?.receive(request)
            }
        }
        self.foregroundDisposable.set((sharedContext.applicationBindings.applicationInForeground
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else {
                return
            }
            if value {
                self.perform(self.presenter.foregrounded(now: Date().timeIntervalSince1970))
            } else {
                self.presenter.backgrounded()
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
            self.candidates = eligible
            self.perform(self.presenter.linkReceived(request, accounts: accountsForRouter, activeUserId: activeUserId, now: Date().timeIntervalSince1970))
        }))
    }

    private func perform(_ actions: [WatchLoginPresenter.Action]) {
        guard let sharedContext = self.sharedContext else {
            return
        }
        let presentationData = sharedContext.currentPresentationData.with { $0 }
        for action in actions {
            switch action {
            case let .presentAlert(account):
                self.present(account: account, presentationData: presentationData)
            case .dismissAlert:
                self.presented?.dismissAnimated()
                self.presented = nil
            case let .postNotification(account, sound):
                self.postNotification(account: account, sound: sound, presentationData: presentationData)
            case .removeNotification:
                self.removeNotification()
            case .sendDecline:
                WatchReportClient.shared.sendLoginDeclined()
            case let .approve(approval):
                self.approve(approval)
            case .showExpiredMessage:
                self.presentMessage({ $0.WatchLogin_Expired })
            case let .scheduleExpiry(at):
                self.scheduleExpiry(at: at)
            }
        }
    }

    /// Re-arms the single expiry timer; the presenter decides what the firing does.
    private func scheduleExpiry(at deadline: TimeInterval) {
        let remaining = max(0.5, deadline - Date().timeIntervalSince1970 + 0.1)
        self.expiryDisposable.set((Signal<Never, NoError>.complete()
        |> delay(remaining, queue: Queue.mainQueue())).start(completed: { [weak self] in
            guard let self else {
                return
            }
            self.perform(self.presenter.timerFired(now: Date().timeIntervalSince1970))
        }))
    }

    private func postNotification(account: WatchLoginAccount, sound: Bool, presentationData: PresentationData) {
        let content = UNMutableNotificationContent()
        content.title = presentationData.strings.WatchLogin_Title
        content.body = account.name
        content.sound = sound ? .default : nil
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
        // The actions are bound to the account this alert was shown for.
        let controller = textAlertController(sharedContext: sharedContext, title: strings.WatchLogin_Title, text: strings.WatchLogin_Text(account.name).string, actions: [
            TextAlertAction(type: .genericAction, title: strings.WatchLogin_NotNow, action: { [weak self] in
                guard let self else {
                    return
                }
                self.perform(self.presenter.notNowTapped(shown: account, now: Date().timeIntervalSince1970))
            }),
            TextAlertAction(type: .defaultAction, title: strings.WatchLogin_SignIn, action: { [weak self] in
                guard let self else {
                    return
                }
                self.perform(self.presenter.signInTapped(shown: account, now: Date().timeIntervalSince1970))
            })
        ], dismissOnOutsideTap: false)
        self.presented = controller
        sharedContext.presentGlobalController(controller, nil)
    }

    private func approve(_ approval: WatchLoginRouter.Approval) {
        guard let info = self.candidates.first(where: { $0.peer.id.id._internalGetInt64Value() == approval.account.userId }) else {
            return
        }
        let engine = TelegramEngine(account: info.account)
        self.approveDisposable.set((approveAuthTransferToken(account: info.account, token: approval.request.token, activeSessionsContext: engine.privacy.activeSessions())
        |> deliverOnMainQueue).start(error: { [weak self] error in
            switch error {
            case .expired:
                self?.presentMessage({ $0.WatchLogin_Expired })
            default:
                self?.presentMessage({ $0.WatchLogin_Failed })
            }
        }))
    }

    private func presentMessage(_ text: (PresentationStrings) -> String) {
        guard let sharedContext = self.sharedContext else {
            return
        }
        let strings = sharedContext.currentPresentationData.with { $0 }.strings
        sharedContext.presentGlobalController(textAlertController(sharedContext: sharedContext, title: nil, text: text(strings), actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]), nil)
    }
}
