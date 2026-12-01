import Foundation
import UIKit
import AsyncDisplayKit
import Display
import TelegramPresentationData
import WallpaperBackgroundNode
import AnimatedCountLabelNode
import GlassBackgroundComponent
import ComponentFlow
import ComponentDisplayAdapters

private let badgeFont = Font.with(size: 13.0, traits: [.monospacedNumbers])

enum ChatHistoryNavigationButtonType {
    case down
    case up
    case mentions
    case reactions
    case pollVotes
}

class ChatHistoryNavigationButtonNode: ContextControllerSourceNode {
    let containerNode: ContextExtractedContentContainingNode
    private let backgroundView: GlassBackgroundView
    let imageView: GlassBackgroundView.ContentImageView
    /// A tinted fill, not glass: the badge sits on the button's glass, and Apple's rule is no glass on glass (a fill is
    /// what goes on top of it).
    private let badgeBackgroundView: UIView
    private let badgeTextNode: ImmediateAnimatedCountLabelNode
    private var tapRecognizer: UITapGestureRecognizer?
    
    var tapped: (() -> Void)? {
        didSet {
            self.tapRecognizer?.isEnabled = self.tapped != nil && self.isEnabled
        }
    }
    
    var isEnabled: Bool = true {
        didSet {
            self.tapRecognizer?.isEnabled = self.tapped != nil && self.isEnabled
            self.accessibilityTraits = self.isEnabled ? .button : [.button, .notEnabled]
        }
    }
    
    var badge: String = "" {
        didSet {
            if self.badge != oldValue {
                self.layoutBadge()
            }
        }
    }
    
    private var theme: PresentationTheme
    private var preferClearGlass: Bool
    private let type: ChatHistoryNavigationButtonType
    
    /// Whether this button's glass is meant to be seen. It starts hidden: a button that was never shown is not glass. The
    /// shared glass container keeps drawing a member that is only faded or scaled down (an 8 pt dot at the old scale 0.2), so
    /// a hidden button has to give its glass up (`isVisible: false`), not just fade.
    private(set) var glassVisibility = GlassMemberVisibility()
    
    init(theme: PresentationTheme, preferClearGlass: Bool, backgroundNode: WallpaperBackgroundNode, type: ChatHistoryNavigationButtonType) {
        self.theme = theme
        self.preferClearGlass = preferClearGlass
        self.type = type
        
        self.containerNode = ContextExtractedContentContainingNode()

        self.backgroundView = GlassBackgroundView()
        
        self.imageView = GlassBackgroundView.ContentImageView()
        switch type {
        case .down:
            self.imageView.image = PresentationResourcesChat.chatHistoryNavigationButtonImage(theme)
        case .up:
            self.imageView.image = PresentationResourcesChat.chatHistoryNavigationUpButtonImage(theme)
        case .mentions:
            self.imageView.image = PresentationResourcesChat.chatHistoryMentionsButtonImage(theme)
        case .reactions:
            self.imageView.image = PresentationResourcesChat.chatHistoryReactionsButtonImage(theme)
        case .pollVotes:
            self.imageView.image = PresentationResourcesChat.chatHistoryPollVotesButtonImage(theme)
        }
        
        self.badgeBackgroundView = UIView()
        self.badgeBackgroundView.layer.cornerCurve = .circular
        // The badge is always 20 pt high: round from the start, so it does not pop in square while its corner radius animates.
        self.badgeBackgroundView.layer.cornerRadius = 10.0
        self.badgeBackgroundView.backgroundColor = theme.chat.inputPanel.actionControlFillColor
        self.badgeBackgroundView.isUserInteractionEnabled = false
        self.badgeBackgroundView.alpha = 0.0
        
        self.badgeTextNode = ImmediateAnimatedCountLabelNode()
        self.badgeTextNode.isUserInteractionEnabled = false
        self.badgeTextNode.displaysAsynchronously = false
        self.badgeTextNode.reverseAnimationDirection = true
        
        super.init()
        
        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(self.onTapGesture(_:)))
        self.tapRecognizer = tapRecognizer
        self.backgroundView.contentView.addGestureRecognizer(tapRecognizer)
        tapRecognizer.isEnabled = false
        
        self.addSubnode(self.containerNode)
        
        let size = CGSize(width: 40.0, height: 40.0)
        
        self.containerNode.contentNode.frame = CGRect(origin: CGPoint(), size: size)
        self.containerNode.contentRect = CGRect(origin: CGPoint(), size: size)
        
        self.containerNode.contentNode.view.addSubview(self.backgroundView)

        self.backgroundView.frame = CGRect(origin: CGPoint(), size: size)
        self.backgroundView.update(size: size, cornerRadius: size.height * 0.5, isDark: theme.overallDarkAppearance, tintColor: .init(kind: self.preferClearGlass ? .clear : .panel), isInteractive: true, isVisible: self.glassVisibility.isShown, transition: .immediate)
        self.imageView.tintColor = theme.chat.inputPanel.panelControlColor

        self.backgroundView.contentView.addSubview(self.imageView)
        self.imageView.frame = CGRect(origin: CGPoint(), size: size)
        
        self.containerNode.contentNode.view.addSubview(self.badgeBackgroundView)
        self.badgeBackgroundView.addSubview(self.badgeTextNode.view)
        
        self.frame = CGRect(origin: CGPoint(), size: size)
        
        // One element: the label, and the badge as the value, come from `ChatHistoryNavigationButtons`.
        self.isAccessibilityElement = true
        self.accessibilityTraits = .button
    }
    
    override func accessibilityActivate() -> Bool {
        guard self.isEnabled, let tapped = self.tapped else {
            return false
        }
        tapped()
        return true
    }
    
    func updateTheme(theme: PresentationTheme, preferClearGlass: Bool, backgroundNode: WallpaperBackgroundNode) {
        if self.theme !== theme || self.preferClearGlass != preferClearGlass {
            self.theme = theme
            self.preferClearGlass = preferClearGlass

            self.backgroundView.update(size: self.backgroundView.bounds.size, cornerRadius: self.backgroundView.bounds.size.height * 0.5, isDark: theme.overallDarkAppearance, tintColor: .init(kind: self.preferClearGlass ? .clear : .panel), isInteractive: true, isVisible: self.glassVisibility.isShown, transition: .immediate)
            self.imageView.tintColor = theme.chat.inputPanel.panelControlColor
            
            switch self.type {
            case .down:
                self.imageView.image = PresentationResourcesChat.chatHistoryNavigationButtonImage(theme)
            case .up:
                self.imageView.image = PresentationResourcesChat.chatHistoryNavigationUpButtonImage(theme)
            case .mentions:
                self.imageView.image = PresentationResourcesChat.chatHistoryMentionsButtonImage(theme)
            case .reactions:
                self.imageView.image = PresentationResourcesChat.chatHistoryReactionsButtonImage(theme)
            case .pollVotes:
                self.imageView.image = PresentationResourcesChat.chatHistoryPollVotesButtonImage(theme)
            }
            
            self.badgeBackgroundView.backgroundColor = theme.chat.inputPanel.actionControlFillColor
            self.badgeBackgroundView.layer.cornerRadius = self.badgeBackgroundView.bounds.height * 0.5
            
            var segments: [AnimatedCountLabelNode.Segment] = []
            if let value = Int(self.badge) {
                self.currentValue = value
                segments.append(.number(value, NSAttributedString(string: self.badge, font: badgeFont, textColor: self.theme.chat.historyNavigation.badgeTextColor)))
            } else {
                self.currentValue = 0
                segments.append(.text(100, NSAttributedString(string: self.badge, font: badgeFont, textColor: self.theme.chat.historyNavigation.badgeTextColor)))
            }
            self.badgeTextNode.segments = segments
        }
    }
    
    /// Shows or hides this button's glass. Called as the show or the hide STARTS (before the alpha and scale animations), so the
    /// effect is gone while the button fades out and is back before it fades in. Does nothing when the state is unchanged.
    func setGlassShown(_ shown: Bool, transition: ContainedViewLayoutTransition) {
        let changed = shown ? self.glassVisibility.show() : self.glassVisibility.hide()
        guard changed else {
            return
        }
        let size = self.backgroundView.bounds.size
        self.backgroundView.update(size: size, cornerRadius: size.height * 0.5, isDark: self.theme.overallDarkAppearance, tintColor: .init(kind: self.preferClearGlass ? .clear : .panel), isInteractive: true, isVisible: shown, transition: ComponentTransition(transition))
    }
    
    private var absoluteRect: (CGRect, CGSize)?
    func update(rect: CGRect, within containerSize: CGSize, transition: ContainedViewLayoutTransition) {
        self.absoluteRect = (rect, containerSize)
    }
    
    @objc private func onTapGesture(_ recognizer: UITapGestureRecognizer) {
        if case .ended = recognizer.state {
            if let tapped = self.tapped {
                tapped()
            }
        }
    }
    
    private var currentValue: Int = 0
    private func layoutBadge() {
        if !self.badge.isEmpty {
            let previousValue = self.currentValue
            var segments: [AnimatedCountLabelNode.Segment] = []
            if let value = Int(self.badge) {
                self.currentValue = value
                segments.append(.number(value, NSAttributedString(string: self.badge, font: badgeFont, textColor: self.theme.chat.historyNavigation.badgeTextColor)))
            } else {
                self.currentValue = 0
                segments.append(.text(100, NSAttributedString(string: self.badge, font: badgeFont, textColor: self.theme.chat.historyNavigation.badgeTextColor)))
            }
            self.badgeTextNode.segments = segments
            
            let badgeSize = self.badgeTextNode.updateLayout(size: CGSize(width: 200.0, height: 100.0), animated: true)
            let backgroundSize = CGSize(width: self.badge.count == 1 ? 20.0 : max(20.0, badgeSize.width + 10.0 + 1.0), height: 20.0)
            let backgroundFrame = CGRect(origin: CGPoint(x: floor((40.0 - backgroundSize.width) / 2.0), y: -7.0), size: backgroundSize)
            if backgroundFrame.width < self.badgeBackgroundView.frame.width {
                self.badgeBackgroundView.layer.animateFrame(from: self.badgeBackgroundView.frame, to: backgroundFrame, duration: 0.2)
                self.badgeBackgroundView.frame = backgroundFrame
            } else {
                self.badgeBackgroundView.frame = backgroundFrame
            }
            
            let transition: ContainedViewLayoutTransition = .animated(duration: 0.2, curve: .easeInOut)
            self.badgeBackgroundView.backgroundColor = self.theme.chat.inputPanel.actionControlFillColor
            ComponentTransition(transition).setCornerRadius(layer: self.badgeBackgroundView.layer, cornerRadius: backgroundFrame.height * 0.5)
            
            self.badgeTextNode.frame = CGRect(origin: CGPoint(x: floorToScreenPixels((backgroundFrame.width - badgeSize.width) / 2.0), y: 2.0), size: badgeSize)
            
            if self.badgeBackgroundView.alpha < 1.0 {
                self.badgeBackgroundView.alpha = 1.0
                
                self.badgeBackgroundView.layer.animateScale(from: 0.01, to: 1.2, duration: 0.2, removeOnCompletion: false, completion: { [weak self] _ in
                    if let strongSelf = self {
                        strongSelf.badgeBackgroundView.layer.animateScale(from: 1.15, to: 1.0, duration: 0.12, removeOnCompletion: false, completion: { _ in
                            strongSelf.badgeBackgroundView.layer.removeAllAnimations()
                        })
                    }
                })
                self.badgeBackgroundView.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.2)
            } else if previousValue < self.currentValue {
                self.badgeBackgroundView.layer.animateScale(from: 1.0, to: 1.2, duration: 0.12, removeOnCompletion: false, completion: { [weak self] finished in
                    if let strongSelf = self {
                        strongSelf.badgeBackgroundView.layer.animateScale(from: 1.2, to: 1.0, duration: 0.12, removeOnCompletion: false, completion: { _ in
                            strongSelf.badgeBackgroundView.layer.removeAllAnimations()
                        })
                    }
                })
            }
        } else {
            self.currentValue = 0
            if self.badgeBackgroundView.alpha > 0.0 {
                self.badgeBackgroundView.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2)
                self.badgeBackgroundView.layer.animateScale(from: 1.0, to: 0.01, duration: 0.2)
            }
            self.badgeBackgroundView.alpha = 0.0
        }
    }
}
