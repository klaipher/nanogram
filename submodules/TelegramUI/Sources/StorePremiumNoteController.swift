import Foundation
import UIKit
import AsyncDisplayKit
import Display
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import InAppPurchaseManager

/// Store build stand-in for every Premium pitch screen (intro, demo, limit). The Premium factories return a
/// `ViewController` that callers push, present or `replace(with:)`, so this is an invisible host that shows the
/// neutral "This is a Telegram Premium feature." alert on appearing and removes itself when the alert is closed.
final class StorePremiumNoteController: ViewController {
    private let context: AccountContext
    private let note: PremiumUpsellNote
    private var didPresentNote = false
    var onClose: (() -> Void)?

    init(context: AccountContext, note: PremiumUpsellNote) {
        self.context = context
        self.note = note

        super.init(navigationBarPresentationData: nil)

        self.navigationPresentation = .standaloneFlatModal
        self.statusBar.statusBarStyle = .Ignore
    }

    required init(coder aDecoder: NSCoder) {
        preconditionFailure()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.backgroundColor = .clear
        self.displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        transition.updateFrame(node: self.displayNode, frame: CGRect(origin: CGPoint(), size: layout.size))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        if self.didPresentNote {
            return
        }
        self.didPresentNote = true

        let alert = textAlertController(context: self.context, title: self.note.title, text: self.note.text, actions: [
            TextAlertAction(type: .defaultAction, title: self.note.okTitle, action: { [weak self] in
                self?.onClose?()
                self?.dismiss()
            })
        ])
        self.present(alert, in: .window(.root))
    }
}
