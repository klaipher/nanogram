import Foundation
import UIKit
import Display
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import InAppPurchaseManager
import ViewControllerComponent
import StorePremiumNote

extension ViewControllerComponentContainer {
    /// Store build: this Premium pitch screen (intro, demo, limit) shows the neutral "This is a Telegram Premium
    /// feature." note instead of its content, however it was constructed (owner decision, App Review 3.1.1). The
    /// screen is built as usual, so its callbacks (`wasDismissed`, `disposed`, ...) still fire when it goes away, but
    /// it never hosts its component: it is an invisible `standaloneFlatModal` that presents the note when it appears
    /// and removes itself when the note is left in any way. Premium users, and a screen about something the user owns
    /// (`isOwnedGiftSource`: a Premium gift, a received gift link), keep the real screen. Call it right after `init`.
    func suppressForStorePremiumNote(context: AccountContext, isOwnedGiftSource: Bool = false) {
        guard StorePurchasePolicy.current.premiumUpsellNote(isPremium: context.isPremium, isOwnedGiftSource: isOwnedGiftSource) != nil else {
            return
        }
        self.navigationPresentation = .standaloneFlatModal
        self.suppressContent(onAppear: { [weak self] in
            guard let self else {
                return
            }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            let closer = StorePremiumNoteClose(removeHost: { [weak self] in
                self?.dismiss()
            })
            let alert = textAlertController(context: context, title: strings.Premium_Title, text: strings.Nanogram_PremiumNote_Text, actions: [
                TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {
                    closer.close()
                })
            ])
            closer.attach(to: alert)
            self.present(alert, in: .window(.root))
        })
    }
}
