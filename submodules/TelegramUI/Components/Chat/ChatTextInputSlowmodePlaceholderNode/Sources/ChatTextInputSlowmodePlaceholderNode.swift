import Foundation
import UIKit
import AsyncDisplayKit
import Display
import TelegramPresentationData
import TelegramStringFormatting
import AppBundle
import ChatPresentationInterfaceState

public final class ChatTextInputSlowmodePlaceholderNode: ASDisplayNode {
    private var theme: PresentationTheme
    private let iconNode: ASImageNode
    private let iconArrowContainerNode: ASDisplayNode
    private let iconArrowNode: ASImageNode
    private let textNode: ImmediateTextNode
    
    private var slowmodeState: ChatSlowmodeState?
    private var validLayout: CGSize?
    
    private let countdown = SlowmodeCountdown(style: .placeholder)
    private var inWindow = false

    public override var alpha: CGFloat {
        didSet {
            if (self.alpha > 0) != (oldValue > 0) {
                self.update()
            }
        }
    }

    public override var isHidden: Bool {
        didSet {
            if self.isHidden != oldValue {
                self.update()
            }
        }
    }
    
    public init(theme: PresentationTheme) {
        self.theme = theme
        self.textNode = ImmediateTextNode()
        self.textNode.displaysAsynchronously = false
        
        self.iconNode = ASImageNode()
        self.iconNode.displaysAsynchronously = false
        self.iconNode.displayWithoutProcessing = true
        self.iconNode.image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Input/Text/SlowmodeFrame"), color: theme.chat.inputPanel.inputPlaceholderColor)
        
        self.iconArrowNode = ASImageNode()
        self.iconArrowNode.displaysAsynchronously = false
        self.iconArrowNode.displayWithoutProcessing = true
        self.iconArrowNode.image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Input/Text/SlowmodeArrow"), color: theme.chat.inputPanel.inputPlaceholderColor)
        self.iconArrowNode.frame = CGRect(origin: CGPoint(), size: self.iconArrowNode.image?.size ?? CGSize())
        
        self.iconArrowContainerNode = ASDisplayNode()
        self.iconArrowContainerNode.addSubnode(self.iconArrowNode)
        
        super.init()
        
        self.isUserInteractionEnabled = false
        
        self.addSubnode(self.iconNode)
        self.addSubnode(self.iconArrowContainerNode)
        self.addSubnode(self.textNode)
        self.countdown.onRefresh = { [weak self] in
            self?.update()
        }
    }

    public override func didEnterHierarchy() {
        super.didEnterHierarchy()
        self.inWindow = true
        self.update()
    }

    public override func didExitHierarchy() {
        super.didExitHierarchy()
        self.inWindow = false
        self.countdown.cancel()
        self.iconArrowNode.layer.removeAnimation(forKey: "rotation")
    }
    
    public func updateTheme(_ theme: PresentationTheme) {
        if self.theme === theme {
            return
        }
        self.theme = theme
        self.iconNode.image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Input/Text/SlowmodeFrame"), color: theme.chat.inputPanel.inputPlaceholderColor)
        self.iconArrowNode.image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Input/Text/SlowmodeArrow"), color: theme.chat.inputPanel.inputPlaceholderColor)
        self.update()
    }
    
    public func updateState(_ slowmodeState: ChatSlowmodeState) {
        if self.slowmodeState != slowmodeState {
            self.slowmodeState = slowmodeState
            self.update()
        }
    }

    private func update() {
        guard let slowmodeState = self.slowmodeState else {
            return
        }
        let isVisible = self.inWindow && !self.isHidden && self.alpha > 0
        let step = self.countdown.update(state: slowmodeState, isVisible: isVisible)
        if isVisible && step.rotates {
            if self.iconArrowNode.layer.animation(forKey: "rotation") == nil {
                let animation = CABasicAnimation(keyPath: "transform.rotation.z")
                animation.duration = 1.0
                animation.fromValue = NSNumber(value: 0.0)
                animation.toValue = NSNumber(value: Double.pi * 2.0)
                animation.repeatCount = Float.infinity
                animation.timingFunction = CAMediaTimingFunction(name: .linear)
                animation.setDecorativeLoopFrameRate()
                self.iconArrowNode.layer.add(animation, forKey: "rotation")
            }
        } else if self.iconArrowNode.isNodeLoaded {
            self.iconArrowNode.layer.removeAnimation(forKey: "rotation")
        }
        self.textNode.attributedText = NSAttributedString(string: stringForDuration(step.seconds), font: Font.regular(17.0), textColor: self.theme.chat.inputPanel.inputPlaceholderColor)
        if let validLayout = self.validLayout {
            self.updateLayout(size: validLayout)
        }
    }
    
    public func updateLayout(size: CGSize) {
        self.validLayout = size
        
        var leftInset: CGFloat = 0.0
        if let image = self.iconNode.image {
            let imageSize = image.size
            leftInset += imageSize.width + 4.0
            let iconArrowFrame = CGRect(origin: CGPoint(x: 0.0, y: 1.0), size: imageSize)
            self.iconNode.frame = iconArrowFrame
            
            if let arrowImage = self.iconArrowNode.image {
                self.iconArrowContainerNode.frame = CGRect(origin: CGPoint(x: iconArrowFrame.minX, y: iconArrowFrame.maxY - arrowImage.size.height), size: arrowImage.size)
            }
        }
        
        let textSize = self.textNode.updateLayout(size)
        self.textNode.frame = CGRect(origin: CGPoint(x: leftInset, y: 0.0), size: textSize)
    }
}
