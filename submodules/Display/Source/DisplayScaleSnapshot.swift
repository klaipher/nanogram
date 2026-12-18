import Foundation
import Synchronization

/// Texture can create nodes off the main thread before they have a view. Publish only
/// the registered window's numeric trait. Never retain a UIKit object or wait for main.
final class DisplayScaleSnapshot: Sendable {
    private struct State: Sendable {
        var owner: ObjectIdentifier?
        var scale: CGFloat?
        var geometry: WindowDisplayGeometry = .empty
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

    var geometry: WindowDisplayGeometry {
        return self.state.withLock { $0.geometry }
    }

    func register(_ window: AnyObject, scale: CGFloat, geometry: WindowDisplayGeometry = .empty) {
        let owner = ObjectIdentifier(window)
        self.state.withLock { $0 = State(owner: owner, scale: Self.valid(scale), geometry: geometry) }
    }

    func update(_ window: AnyObject, scale: CGFloat, geometry: WindowDisplayGeometry? = nil) {
        let owner = ObjectIdentifier(window)
        self.state.withLock { state in
            if state.owner == owner {
                state.scale = Self.valid(scale)
                if let geometry {
                    state.geometry = geometry
                }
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
