import UIKit
import QuartzCore

extension CALayer {
    /// Animation targets may be sublayers of a view, or standalone layers in a recording.
    /// Only a window can tell us which display presents the animation.
    public var coreListWindowScreen: UIScreen? {
        var current: CALayer? = self
        while let layer = current {
            if let view = layer.delegate as? UIView, let screen = view.window?.windowScene?.screen {
                return screen
            }
            current = layer.superlayer
        }
        return nil
    }
}

extension CAAnimation {
    /// Request the highest available refresh rate so this animation runs at the display's maximum
    /// (e.g. 120Hz ProMotion) instead of Core Animation's default cap. Applied to the list's
    /// `position.y` slides / `bounds` resizes and the keyframe deceleration — the motion that visibly
    /// benefits. OPACITY fades are intentionally left at the default rate (they don't benefit from a
    /// higher rate). No-op on ≤60Hz displays (including the iOS Simulator), so it changes nothing in
    /// tests and on non-ProMotion hardware.
    func preferHighRefreshRate(on layer: CALayer) {
        if let basic = self as? CABasicAnimation, basic.keyPath == "opacity" { return }
        guard let screen = layer.coreListWindowScreen else { return }
        let maxFps = Float(screen.maximumFramesPerSecond)
        guard maxFps > 61.0 else { return }
        preferredFrameRateRange = CAFrameRateRange(minimum: 30.0, maximum: maxFps, preferred: maxFps)
    }
}
