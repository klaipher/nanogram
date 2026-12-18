import UIKit

struct WindowDisplayGeometry: Equatable, Sendable {
    let bounds: CGRect
    let nativeSize: CGSize
    let scale: CGFloat
    let maximumFramesPerSecond: Int

    static let empty = WindowDisplayGeometry(screen: nil, hostBounds: .zero, scale: 1)

    init(screen: UIScreen?, hostBounds: CGRect, scale: CGFloat) {
        let validScale = DisplayScaleSnapshot.resolve(scale, fallback: 1)
        self.bounds = screen?.bounds ?? hostBounds
        self.scale = screen?.scale ?? validScale
        self.nativeSize = screen?.nativeBounds.size ?? CGSize(width: hostBounds.width * validScale, height: hostBounds.height * validScale)
        self.maximumFramesPerSecond = max(1, screen?.maximumFramesPerSecond ?? 60)
    }

    init(window: UIWindow) {
        self.init(screen: window.windowScene?.screen ?? window.screen, hostBounds: window.bounds, scale: window.traitCollection.displayScale)
    }
}

weak var registeredMainWindow: UIWindow?
private weak var embeddedWindowHost: UIView?

func registerMainWindowForScreenBounds(_ window: UIWindow) {
    registeredMainWindow = window
    let metrics = WindowDisplayGeometry(window: window)
    mainWindowScaleSnapshot.register(window, scale: metrics.scale, geometry: metrics)
}

func publishWindowGeometry(_ window: UIWindow) {
    guard registeredMainWindow === window else { return }
    let metrics = WindowDisplayGeometry(window: window)
    mainWindowScaleSnapshot.update(window, scale: metrics.scale, geometry: metrics)
}

func registerEmbeddedWindowHost(_ host: UIView) {
    guard registeredMainWindow == nil else { return }
    embeddedWindowHost = host
    let metrics = WindowDisplayGeometry(screen: host.window?.windowScene?.screen ?? host.window?.screen, hostBounds: host.bounds, scale: host.traitCollection.displayScale)
    mainWindowScaleSnapshot.register(host, scale: metrics.scale, geometry: metrics)
}

/// The actual hosting display. There is no screen to manipulate before the host is installed.
public var mainWindowScreen: UIScreen? {
    guard Thread.isMainThread else { return nil }
    let window = registeredMainWindow ?? embeddedWindowHost?.window
    return window?.windowScene?.screen ?? window?.screen
}

/// Background layout uses a numeric snapshot, without retaining the scene.
public var mainWindowScreenBounds: CGRect {
    return mainWindowScreen?.bounds ?? mainWindowScaleSnapshot.geometry.bounds
}

public var mainWindowNativeSize: CGSize {
    return mainWindowScreen?.nativeBounds.size ?? mainWindowScaleSnapshot.geometry.nativeSize
}

public var mainWindowMaximumFramesPerSecond: Int {
    return mainWindowScreen?.maximumFramesPerSecond ?? mainWindowScaleSnapshot.geometry.maximumFramesPerSecond
}

let mainWindowScaleSnapshot = DisplayScaleSnapshot()

/// Initial scale for nodes created during asynchronous layout, before they have a view.
public var mainWindowDisplayScale: CGFloat {
    return mainWindowScaleSnapshot.current ?? UIScreenScale
}

public extension UIView {
    /// The host's scale takes precedence over the process default, including on other displays.
    var nanogramDisplayScale: CGFloat {
        return DisplayScaleSnapshot.resolve(self.traitCollection.displayScale, fallback: self.window?.windowScene?.screen.scale ?? mainWindowDisplayScale)
    }
}
