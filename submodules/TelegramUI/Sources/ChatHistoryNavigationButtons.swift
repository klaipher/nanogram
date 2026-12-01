import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramPresentationData
import WallpaperBackgroundNode
import ComponentFlow
import GlassBackgroundComponent
import TelegramCore

final class ChatHistoryNavigationButtons: ASDisplayNode {
    struct ButtonState: Equatable {
        var isEnabled: Bool
        
        init(isEnabled: Bool) {
            self.isEnabled = isEnabled
        }
    }
    
    struct DirectionState: Equatable {
        var up: ButtonState?
        var down: ButtonState?
        
        init(up: ButtonState?, down: ButtonState?) {
            self.up = up
            self.down = down
        }
    }
    
    private var theme: PresentationTheme
    private var strings: PresentationStrings
    private var preferClearGlass: Bool
    private var dateTimeFormat: PresentationDateTimeFormat
    private let isChatRotated: Bool
    
    /// The buttons' glass in one container (Apple: nearby glass belongs in one `UIGlassContainerEffect`, which samples the
    /// group once and gives its members one adaptive appearance). The buttons are 12 pt apart, the container merges shapes
    /// closer than its spacing, so at rest they stay separate.
    private let glassContainer: GlassBackgroundContainerView
    /// A plain view in the container's content view at the origin of this node's coordinate space, so the buttons keep the
    /// positions `updateLayout` gives them.
    private let glassStackView: UIView
    private static let glassHostGeometry: GlassStackHostGeometry = {
        // Five 40 pt buttons 52 pt apart reach 4 * 52 = 208 pt beyond the node's 40 x 88 pt frame: up (the chat's rotated
        // list: from y = 88 - 40 - 208) or down (to y = 208 + 40). 24 pt of margin takes the scale-up of an appearing button
        // and the badges (7 pt above a button).
        let top: CGFloat = 88.0 - 40.0 - 208.0
        let bottom: CGFloat = 208.0 + 40.0
        return GlassStackHostGeometry(contentFrame: CGRect(x: 0.0, y: top, width: 40.0, height: bottom - top), margin: 24.0)
    }()
    
    let reactionsButton: ChatHistoryNavigationButtonNode
    let pollVotesButton: ChatHistoryNavigationButtonNode
    let mentionsButton: ChatHistoryNavigationButtonNode
    let downButton: ChatHistoryNavigationButtonNode
    let upButton: ChatHistoryNavigationButtonNode
    
    var downPressed: (() -> Void)? {
        didSet {
            self.downButton.tapped = self.downPressed
        }
    }
    
    var upPressed: (() -> Void)? {
        didSet {
            self.upButton.tapped = self.upPressed
        }
    }
    
    var reactionsPressed: (() -> Void)?
    var pollVotesPressed: (() -> Void)?
    var mentionsPressed: (() -> Void)?
    
    var directionButtonState: DirectionState = DirectionState(up: nil, down: nil) {
        didSet {
            if oldValue != self.directionButtonState {
                self.updateAccessibility()
                let _ = self.updateLayout(transition: .animated(duration: 0.3, curve: .spring))
            }
        }
    }
    
    var unreadCount: Int32 = 0 {
        didSet {
            if self.unreadCount != 0 {
                self.downButton.badge = compactNumericCountString(Int(self.unreadCount), decimalSeparator: self.dateTimeFormat.decimalSeparator)
            } else {
                self.downButton.badge = ""
            }
            self.updateAccessibility()
        }
    }
    
    var mentionCount: Int32 = 0 {
        didSet {
            if self.mentionCount != 0 {
                self.mentionsButton.badge = compactNumericCountString(Int(self.mentionCount), decimalSeparator: self.dateTimeFormat.decimalSeparator)
            } else {
                self.mentionsButton.badge = ""
            }
            self.updateAccessibility()
            
            if (oldValue != 0) != (self.mentionCount != 0) {
                let _ = self.updateLayout(transition: .animated(duration: 0.3, curve: .spring))
            }
        }
    }
    
    var reactionsCount: Int32 = 0 {
        didSet {
            if self.reactionsCount != 0 {
                self.reactionsButton.badge = compactNumericCountString(Int(self.reactionsCount), decimalSeparator: self.dateTimeFormat.decimalSeparator)
            } else {
                self.reactionsButton.badge = ""
            }
            self.updateAccessibility()
            
            if (oldValue != 0) != (self.reactionsCount != 0) {
                let _ = self.updateLayout(transition: .animated(duration: 0.3, curve: .spring))
            }
        }
    }
    
    var pollVotesCount: Int32 = 0 {
        didSet {
            if self.pollVotesCount != 0 {
                self.pollVotesButton.badge = compactNumericCountString(Int(self.pollVotesCount), decimalSeparator: self.dateTimeFormat.decimalSeparator)
            } else {
                self.pollVotesButton.badge = ""
            }
            self.updateAccessibility()
            
            if (oldValue != 0) != (self.pollVotesCount != 0) {
                let _ = self.updateLayout(transition: .animated(duration: 0.3, curve: .spring))
            }
        }
    }
    
    init(theme: PresentationTheme, strings: PresentationStrings, preferClearGlass: Bool, dateTimeFormat: PresentationDateTimeFormat, backgroundNode: WallpaperBackgroundNode, isChatRotated: Bool) {
        self.isChatRotated = isChatRotated
        self.theme = theme
        self.strings = strings
        self.preferClearGlass = preferClearGlass
        self.dateTimeFormat = dateTimeFormat
        
        self.glassContainer = GlassBackgroundContainerView()
        self.glassStackView = UIView()
        
        self.mentionsButton = ChatHistoryNavigationButtonNode(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode, type: .mentions)
        self.mentionsButton.alpha = 0.0
        self.mentionsButton.isHidden = true
        
        self.reactionsButton = ChatHistoryNavigationButtonNode(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode, type: .reactions)
        self.reactionsButton.alpha = 0.0
        self.reactionsButton.isHidden = true
        
        self.pollVotesButton = ChatHistoryNavigationButtonNode(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode, type: .pollVotes)
        self.pollVotesButton.alpha = 0.0
        self.pollVotesButton.isHidden = true
        
        self.downButton = ChatHistoryNavigationButtonNode(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode, type: isChatRotated ? .down : .up)
        self.downButton.alpha = 0.0
        self.downButton.isHidden = true
        
        self.upButton = ChatHistoryNavigationButtonNode(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode, type: isChatRotated ? .up : .down)
        self.upButton.alpha = 0.0
        self.upButton.isHidden = true
        
        super.init()
        
        self.reactionsButton.tapped = { [weak self] in
            self?.reactionsPressed?()
        }
        
        self.pollVotesButton.tapped = { [weak self] in
            self?.pollVotesPressed?()
        }
        
        self.mentionsButton.tapped = { [weak self] in
            self?.mentionsPressed?()
        }
        
        self.downButton.isGestureEnabled = false
        self.upButton.isGestureEnabled = false
        
        self.updateAccessibility()
    }
    
    override func didLoad() {
        super.didLoad()
        
        let geometry = ChatHistoryNavigationButtons.glassHostGeometry
        self.glassContainer.frame = geometry.hostFrame
        self.glassContainer.update(size: geometry.hostFrame.size, isDark: self.theme.overallDarkAppearance, transition: .immediate)
        self.view.addSubview(self.glassContainer)
        self.glassContainer.isHidden = true
        
        self.glassStackView.frame = CGRect(origin: geometry.stackOrigin, size: geometry.hostFrame.size)
        self.glassContainer.contentView.addSubview(self.glassStackView)
        
        // Like the input panel does with its buttons: the views, not the nodes, go into the container.
        for button in self.buttons {
            self.glassStackView.addSubview(button.view)
        }
    }
    
    /// In z-order; `hitTest` asks them in this order too.
    private var buttons: [ChatHistoryNavigationButtonNode] {
        return [self.reactionsButton, self.pollVotesButton, self.mentionsButton, self.downButton, self.upButton]
    }
    
    func update(theme: PresentationTheme, strings: PresentationStrings, preferClearGlass: Bool, dateTimeFormat: PresentationDateTimeFormat, backgroundNode: WallpaperBackgroundNode) {
        self.theme = theme
        let stringsUpdated = self.strings !== strings
        self.strings = strings
        self.preferClearGlass = preferClearGlass
        self.dateTimeFormat = dateTimeFormat
        
        if self.isNodeLoaded {
            self.glassContainer.update(size: self.glassContainer.bounds.size, isDark: theme.overallDarkAppearance, transition: .immediate)
        }
        
        self.reactionsButton.updateTheme(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode)
        self.pollVotesButton.updateTheme(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode)
        self.mentionsButton.updateTheme(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode)
        self.downButton.updateTheme(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode)
        self.upButton.updateTheme(theme: theme, preferClearGlass: preferClearGlass, backgroundNode: backgroundNode)
        
        if stringsUpdated {
            self.updateAccessibility()
        }
    }
    
    // Each button is one VoiceOver button named by what it does, its badge (the unread count) as the value. While search
    // results are shown, up and down step through them.
    private func updateAccessibility() {
        if self.directionButtonState.up != nil {
            self.downButton.accessibilityLabel = self.strings.VoiceOver_Chat_NextResult
        } else {
            self.downButton.accessibilityLabel = self.strings.VoiceOver_Chat_GoToBottom
        }
        self.downButton.accessibilityValue = self.unreadCount != 0 ? self.strings.VoiceOver_Chat_UnreadMessages(self.unreadCount) : nil
        self.upButton.accessibilityLabel = self.strings.VoiceOver_Chat_PreviousResult
        self.mentionsButton.accessibilityLabel = self.strings.VoiceOver_Chat_NextMention
        self.mentionsButton.accessibilityValue = self.mentionsButton.badge.isEmpty ? nil : self.mentionsButton.badge
        self.reactionsButton.accessibilityLabel = self.strings.VoiceOver_Chat_NextReaction
        self.reactionsButton.accessibilityValue = self.reactionsButton.badge.isEmpty ? nil : self.reactionsButton.badge
        self.pollVotesButton.accessibilityLabel = self.strings.VoiceOver_Chat_NextPollVote
        self.pollVotesButton.accessibilityValue = self.pollVotesButton.badge.isEmpty ? nil : self.pollVotesButton.badge
    }
    
    private var absoluteRect: (CGRect, CGSize)?
    func update(rect: CGRect, within containerSize: CGSize, transition: ContainedViewLayoutTransition) {
        self.absoluteRect = (rect, containerSize)
        
        var reactionsFrame = self.reactionsButton.frame
        reactionsFrame.origin.x += rect.minX
        reactionsFrame.origin.y += rect.minY
        self.reactionsButton.update(rect: reactionsFrame, within: containerSize, transition: transition)
        
        var pollVotesFrame = self.pollVotesButton.frame
        pollVotesFrame.origin.x += rect.minX
        pollVotesFrame.origin.y += rect.minY
        self.pollVotesButton.update(rect: pollVotesFrame, within: containerSize, transition: transition)
        
        var mentionsFrame = self.mentionsButton.frame
        mentionsFrame.origin.x += rect.minX
        mentionsFrame.origin.y += rect.minY
        self.mentionsButton.update(rect: mentionsFrame, within: containerSize, transition: transition)
        
        var upFrame = self.upButton.frame
        upFrame.origin.x += rect.minX
        upFrame.origin.y += rect.minY
        self.upButton.update(rect: upFrame, within: containerSize, transition: transition)
        
        var downFrame = self.downButton.frame
        downFrame.origin.x += rect.minX
        downFrame.origin.y += rect.minY
        self.downButton.update(rect: downFrame, within: containerSize, transition: transition)
    }
    
    /// The glass container (88 x 456 pt) samples its backdrop even when empty: hide it while no button is visible.
    private func updateGlassContainerVisibility() {
        let anyVisible = GlassMemberVisibility.containerIsVisible(memberIsHidden: self.buttons.map { $0.isHidden })
        self.glassContainer.isHidden = !anyVisible
        self.logStuckMembers(trigger: "container-visibility")
    }
    
    /// Shows or hides one button. The glass goes first on both paths: off as the hide starts and on before the show starts,
    /// because the shared container draws a member that is merely faded or scaled down (the dot that merged with the chevron).
    /// The hide keeps its fade and scale; `isHidden` is committed only by a completed hide that is still wanted.
    private func updateVisibility(of button: ChatHistoryNavigationButtonNode, name: String, shown: Bool, transition: ContainedViewLayoutTransition) {
        button.setGlassShown(shown, transition: transition)
        if shown {
            button.isHidden = false
            transition.updateAlpha(node: button, alpha: 1.0)
            transition.updateTransformScale(node: button, scale: 1.0)
        } else {
            transition.updateAlpha(node: button, alpha: 0.0, completion: { [weak self, weak button] completed in
                guard let strongSelf = self, let button else {
                    return
                }
                if !completed {
                    strongSelf.logMember(name: name, button: button, trigger: "hide-cancelled")
                }
                guard button.glassVisibility.mayCommitHidden(animationCompleted: completed) else {
                    return
                }
                button.isHidden = true
                strongSelf.updateGlassContainerVisibility()
            })
            transition.updateTransformScale(node: button, scale: 0.2)
        }
    }
    
    /// Diagnostics for the floating-button dot: the state of one member, numbers and flags only.
    private func logMember(name: String, button: ChatHistoryNavigationButtonNode, trigger: String) {
        let presentationOpacity = button.layer.presentation()?.opacity ?? -1.0
        Logger.shared.log("ChatHistoryButtons", "member \(name) trigger=\(trigger) shown=\(button.glassVisibility.isShown) isHidden=\(button.isHidden) opacity=\(button.layer.opacity) presentationOpacity=\(presentationOpacity) scale=\(button.layer.transform.m11) containerHidden=\(self.glassContainer.isHidden)")
    }
    
    /// A member that is faded out but not hidden and has no fade running will not be hidden by a completion that is not coming:
    /// the container keeps it, so it is logged (once per layout pass that finds it).
    private func logStuckMembers(trigger: String) {
        let named: [(String, ChatHistoryNavigationButtonNode)] = [("down", self.downButton), ("up", self.upButton), ("mentions", self.mentionsButton), ("reactions", self.reactionsButton), ("pollVotes", self.pollVotesButton)]
        for (name, button) in named {
            let stuck = GlassMemberVisibility.isStuckMember(layerOpacity: button.layer.opacity, isHidden: button.isHidden, hasRunningOpacityAnimation: button.layer.animation(forKey: "opacity") != nil, isShown: button.glassVisibility.isShown)
            if stuck {
                self.logMember(name: name, button: button, trigger: trigger)
            }
        }
    }
    
    func updateLayout(transition: ContainedViewLayoutTransition) -> CGSize {
        let buttonSize = CGSize(width: 40.0, height: 40.0)
        let completeSize = CGSize(width: buttonSize.width, height: buttonSize.height * 2.0 + 8.0)
        var upOffset: CGFloat = 0.0
        var mentionsOffset: CGFloat = 0.0
        var reactionsOffset: CGFloat = 0.0
        var pollVotesOffset: CGFloat = 0.0
        
        if let down = self.directionButtonState.down {
            self.downButton.imageView.alpha = down.isEnabled ? 1.0 : 0.5
            self.downButton.isEnabled = down.isEnabled
            
            mentionsOffset += buttonSize.height + 12.0
            upOffset += buttonSize.height + 12.0
        }
        self.updateVisibility(of: self.downButton, name: "down", shown: self.directionButtonState.down != nil, transition: transition)
        
        if let up = self.directionButtonState.up {
            self.upButton.imageView.alpha = up.isEnabled ? 1.0 : 0.5
            self.upButton.isEnabled = up.isEnabled
            
            mentionsOffset += buttonSize.height + 12.0
        }
        self.updateVisibility(of: self.upButton, name: "up", shown: self.directionButtonState.up != nil, transition: transition)
        
        if self.mentionCount != 0 {
            reactionsOffset += buttonSize.height + 12.0
        }
        self.updateVisibility(of: self.mentionsButton, name: "mentions", shown: self.mentionCount != 0, transition: transition)
        
        if self.reactionsCount != 0 {
            pollVotesOffset += buttonSize.height + 12.0
        }
        self.updateVisibility(of: self.reactionsButton, name: "reactions", shown: self.reactionsCount != 0, transition: transition)
        
        self.updateVisibility(of: self.pollVotesButton, name: "pollVotes", shown: self.pollVotesCount != 0, transition: transition)
        
        self.updateGlassContainerVisibility()
        
        if self.isChatRotated {
            transition.updatePosition(node: self.downButton, position: CGRect(origin: CGPoint(x: 0.0, y: completeSize.height - buttonSize.height), size: buttonSize).center)
            transition.updatePosition(node: self.upButton, position: CGRect(origin: CGPoint(x: 0.0, y: completeSize.height - buttonSize.height - upOffset), size: buttonSize).center)
            transition.updatePosition(node: self.mentionsButton, position: CGRect(origin: CGPoint(x: 0.0, y: completeSize.height - buttonSize.height - mentionsOffset), size: buttonSize).center)
            transition.updatePosition(node: self.reactionsButton, position: CGRect(origin: CGPoint(x: 0.0, y: completeSize.height - buttonSize.height - mentionsOffset - reactionsOffset), size: buttonSize).center)
            transition.updatePosition(node: self.pollVotesButton, position: CGRect(origin: CGPoint(x: 0.0, y: completeSize.height - buttonSize.height - mentionsOffset - reactionsOffset - pollVotesOffset), size: buttonSize).center)
        } else {
            transition.updatePosition(node: self.downButton, position: CGRect(origin: CGPoint(x: 0.0, y: 0.0), size: buttonSize).center)
            transition.updatePosition(node: self.upButton, position: CGRect(origin: CGPoint(x: 0.0, y: upOffset), size: buttonSize).center)
            transition.updatePosition(node: self.mentionsButton, position: CGRect(origin: CGPoint(x: 0.0, y: mentionsOffset), size: buttonSize).center)
            transition.updatePosition(node: self.reactionsButton, position: CGRect(origin: CGPoint(x: 0.0, y: mentionsOffset + reactionsOffset), size: buttonSize).center)
            transition.updatePosition(node: self.pollVotesButton, position: CGRect(origin: CGPoint(x: 0.0, y: mentionsOffset + reactionsOffset + pollVotesOffset), size: buttonSize).center)
        }
        
        if let (rect, containerSize) = self.absoluteRect {
            self.update(rect: rect, within: containerSize, transition: transition)
        }
        
        return completeSize
    }
    
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for button in self.buttons {
            if !button.isUserInteractionEnabled {
                continue
            }
            if let result = button.hitTest(point.offsetBy(dx: -button.frame.minX, dy: -button.frame.minY), with: event) {
                return result
            }
        }
        return nil
    }

    final class SnapshotState {
        fileprivate let downButtonSnapshotView: UIView?

        fileprivate init(
            downButtonSnapshotView: UIView?
        ) {
            self.downButtonSnapshotView = downButtonSnapshotView
        }
    }

    func prepareSnapshotState() -> SnapshotState {
        var downButtonSnapshotView: UIView?
        if !self.downButton.isHidden {
            downButtonSnapshotView = self.downButton.view.snapshotView(afterScreenUpdates: false)!
        }
        return SnapshotState(
            downButtonSnapshotView: downButtonSnapshotView
        )
    }

    func animateFromSnapshot(_ snapshotState: SnapshotState) {
        if self.downButton.isHidden != (snapshotState.downButtonSnapshotView == nil) {
            if self.downButton.isHidden {
            } else {
                self.downButton.layer.animateAlpha(from: 0.0, to: self.downButton.alpha, duration: 0.3)
                self.downButton.layer.animateScale(from: 0.1, to: 1.0, duration: 0.5, timingFunction: kCAMediaTimingFunctionSpring, removeOnCompletion: true)
            }
        }
    }
}
