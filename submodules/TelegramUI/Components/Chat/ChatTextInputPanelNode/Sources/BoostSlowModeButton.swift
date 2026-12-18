import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramPresentationData
import ChatTextInputSlowmodePlaceholderNode
import ChatPresentationInterfaceState
import AnimatedCountLabelNode
import TelegramStringFormatting

private func generateClearImage(color: UIColor) -> UIImage? {
    return generateImage(CGSize(width: 17.0, height: 17.0), rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: CGRect(origin: CGPoint(), size: size))
        context.setBlendMode(.copy)
        context.setStrokeColor(UIColor.clear.cgColor)
        context.setLineCap(.round)
        context.setLineWidth(1.66)
        context.move(to: CGPoint(x: 6.0, y: 6.0))
        context.addLine(to: CGPoint(x: 11.0, y: 11.0))
        context.strokePath()
        context.move(to: CGPoint(x: size.width - 6.0, y: 6.0))
        context.addLine(to: CGPoint(x: size.width - 11.0, y: 11.0))
        context.strokePath()
    })
}


final class BoostSlowModeButton: HighlightTrackingButtonNode {
    let containerNode: ASDisplayNode
    let backgroundNode: ASImageNode
    let textNode: ImmediateAnimatedCountLabelNode
    let iconNode: ASImageNode
    
    private let countdown = SlowmodeCountdown(style: .boost)
    private var slowmodeState: ChatSlowmodeState?
    private var inWindow = false
    private var displayedSeconds: Int32?
    private var labelSize: CGSize = .zero
    
    var requestUpdate: () -> Void = {}
    
    override init(pointerStyle: PointerStyle? = nil) {
        self.containerNode = ASDisplayNode()
        
        self.backgroundNode = ASImageNode()
        self.backgroundNode.displaysAsynchronously = false
        self.backgroundNode.clipsToBounds = true
        self.backgroundNode.image = generateGradientImage(size: CGSize(width: 100.0, height: 2.0), scale: 1.0, colors: [UIColor(rgb: 0x9076ff), UIColor(rgb: 0xbc6de8)], locations: [0.0, 1.0], direction: .horizontal)
        
        self.iconNode = ASImageNode()
        self.iconNode.displaysAsynchronously = false
        self.iconNode.image = generateClearImage(color: .white)
        
        self.textNode = ImmediateAnimatedCountLabelNode()
        self.textNode.alwaysOneDirection = true
        self.textNode.isUserInteractionEnabled = false
        
        super.init(pointerStyle: pointerStyle)
        
        self.addSubnode(self.containerNode)
        self.containerNode.addSubnode(self.backgroundNode)
        self.containerNode.addSubnode(self.iconNode)
        self.containerNode.addSubnode(self.textNode)
        
        self.countdown.onRefresh = { [weak self] in
            self?.refreshCountdown()
        }
        self.highligthedChanged = { [weak self] highlighted in
            if let self {
                if highlighted {
                    self.containerNode.layer.animateScale(from: 1.0, to: 0.75, duration: 0.4, removeOnCompletion: false)
                } else if let presentationLayer = self.containerNode.layer.presentation() {
                    self.containerNode.layer.animateScale(from: CGFloat((presentationLayer.value(forKeyPath: "transform.scale.y") as? NSNumber)?.floatValue ?? 1.0), to: 1.0, duration: 0.25, removeOnCompletion: false)
                }
            }
        }
    }
        
    override var alpha: CGFloat {
        didSet {
            if (self.alpha > 0) != (oldValue > 0) {
                self.refreshCountdown()
            }
        }
    }

    override func didEnterHierarchy() {
        super.didEnterHierarchy()
        self.inWindow = true
        self.refreshCountdown()
    }

    override func didExitHierarchy() {
        super.didExitHierarchy()
        self.inWindow = false
        self.countdown.cancel()
    }

    func stopCountdown() {
        if self.slowmodeState != nil {
            self.slowmodeState = nil
            self.countdown.cancel()
        }
    }

    private func refreshCountdown() {
        guard let state = self.slowmodeState else {
            return
        }
        let oldSize = self.labelSize
        if self.update(state: state) != oldSize {
            self.requestUpdate()
        }
    }

    func update(state: ChatSlowmodeState) -> CGSize {
        self.slowmodeState = state
        let step = self.countdown.update(state: state, isVisible: self.inWindow && self.alpha > 0)
        if step.seconds == self.displayedSeconds {
            return self.labelSize
        }
        self.displayedSeconds = step.seconds
        let text = stringForDuration(step.seconds)
        let font = Font.with(size: 15.0, design: .round, weight: .semibold, traits: [.monospacedNumbers])
        let textColor = UIColor.white
        
        var segments: [AnimatedCountLabelNode.Segment] = []
        var textCount = 0
        
        for char in text {
            if let intValue = Int(String(char)) {
                segments.append(.number(intValue, NSAttributedString(string: String(char), font: font, textColor: textColor)))
            } else {
                segments.append(.text(textCount, NSAttributedString(string: String(char), font: font, textColor: textColor)))
                textCount += 1
            }
        }
        self.textNode.segments = segments
        
        let textSize = self.textNode.updateLayout(size: CGSize(width: 200.0, height: 100.0), animated: true)
        let totalSize = CGSize(width: textSize.width > 0.0 ? textSize.width + 38.0 : 40.0, height: 40.0)
        
        self.containerNode.bounds = CGRect(origin: .zero, size: totalSize)
        self.containerNode.position = CGPoint(x: totalSize.width / 2.0, y: totalSize.height / 2.0)
        self.backgroundNode.frame = CGRect(origin: .zero, size: totalSize)
        self.backgroundNode.cornerRadius = totalSize.height / 2.0
        self.textNode.frame = CGRect(origin: CGPoint(x: 9.0, y: floorToScreenPixels((totalSize.height - textSize.height) / 2.0)), size: textSize)
        if let icon = self.iconNode.image {
            self.iconNode.frame = CGRect(origin: CGPoint(x: totalSize.width - icon.size.width - 7.0, y: floorToScreenPixels((totalSize.height - icon.size.height) / 2.0)), size: icon.size)
        }
        self.labelSize = totalSize
        return totalSize
    }
}
