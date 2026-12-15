import Foundation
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
final class WatchLoginApproval {
    private weak var sharedContext: SharedAccountContextImpl?
    private var router = WatchLoginRouter()
    private let accountsDisposable = MetaDisposable()
    private let approveDisposable = MetaDisposable()

    init(sharedContext: SharedAccountContextImpl) {
        self.sharedContext = sharedContext
        WatchReportClient.shared.setLoginHandler { [weak self] request in
            Queue.mainQueue().async {
                self?.receive(request)
            }
        }
    }

    deinit {
        self.accountsDisposable.dispose()
        self.approveDisposable.dispose()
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
            let presentationData = sharedContext.currentPresentationData.with { $0 }
            let candidates = accounts.map { info in
                WatchLoginAccount(userId: info.peer.id.id._internalGetInt64Value(), name: info.peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder))
            }
            let activeUserId = accounts.first(where: { $0.account.id == primary })?.peer.id.id._internalGetInt64Value()
            let decision = self.router.receive(request, accounts: candidates, activeUserId: activeUserId, now: Date().timeIntervalSince1970)
            guard case let .prompt(account) = decision else {
                return
            }
            self.present(account: account, accounts: accounts, presentationData: presentationData)
        }))
    }

    private func present(account: WatchLoginAccount, accounts: [AccountWithInfo], presentationData: PresentationData) {
        let strings = presentationData.strings
        guard let sharedContext = self.sharedContext else {
            return
        }
        let controller = textAlertController(sharedContext: sharedContext, title: strings.WatchLogin_Title, text: strings.WatchLogin_Text(account.name).string, actions: [
            TextAlertAction(type: .genericAction, title: strings.WatchLogin_NotNow, action: { [weak self] in
                self?.router.decline(now: Date().timeIntervalSince1970)
            }),
            TextAlertAction(type: .defaultAction, title: strings.WatchLogin_SignIn, action: { [weak self] in
                self?.approve(accounts: accounts)
            })
        ], dismissOnOutsideTap: false)
        sharedContext.presentGlobalController(controller, nil)
    }

    private func approve(accounts: [AccountWithInfo]) {
        guard let approval = self.router.confirm(now: Date().timeIntervalSince1970),
              let info = accounts.first(where: { $0.peer.id.id._internalGetInt64Value() == approval.account.userId }) else {
            return
        }
        let engine = TelegramEngine(account: info.account)
        self.approveDisposable.set((approveAuthTransferToken(account: info.account, token: approval.request.token, activeSessionsContext: engine.privacy.activeSessions())
        |> deliverOnMainQueue).start(error: { [weak self] _ in
            guard let sharedContext = self?.sharedContext else {
                return
            }
            let strings = sharedContext.currentPresentationData.with { $0 }.strings
            sharedContext.presentGlobalController(textAlertController(sharedContext: sharedContext, title: nil, text: strings.WatchLogin_Failed, actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]), nil)
        }))
    }
}
