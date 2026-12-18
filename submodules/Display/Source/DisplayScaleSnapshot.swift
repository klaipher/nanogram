import Foundation
import Synchronization

/// Texture can create nodes off the main thread before they have a view. Publish only
/// the registered window's numeric trait. Never retain a UIKit object or wait for main.
final class DisplayScaleSnapshot: Sendable {
    private struct State: Sendable {
        var owner: ObjectIdentifier?
        var scale: CGFloat?
    }

    private let state = Mutex(State())

    private static func valid(_ value: CGFloat) -> CGFloat? {
        return value.isFinite && value > 0 ? value : nil
    }

    static func resolve(_ value: CGFloat, fallback: @autoclosure () -> CGFloat) -> CGFloat {
        return valid(value) ?? fallback()
    }

    var current: CGFloat? {
        return self.state.withLock { $0.scale }
    }

    func register(_ window: AnyObject, scale: CGFloat) {
        let owner = ObjectIdentifier(window)
        self.state.withLock { $0 = State(owner: owner, scale: Self.valid(scale)) }
    }

    func update(_ window: AnyObject, scale: CGFloat) {
        let owner = ObjectIdentifier(window)
        self.state.withLock { state in
            if state.owner == owner {
                state.scale = Self.valid(scale)
            }
        }
    }

    func clear(_ window: AnyObject) {
        let owner = ObjectIdentifier(window)
        self.state.withLock { state in
            if state.owner == owner {
                state = State()
            }
        }
    }
}
