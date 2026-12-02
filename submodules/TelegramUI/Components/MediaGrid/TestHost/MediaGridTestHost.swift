import UIKit
import MediaGrid

// A bare app hosting `MediaGridAccessibilityTests`: the grid's views need a window, and a window in a logic test (no app)
// traps when the process exits. Class names match `//Tests/Common:Main`'s
// `UIApplicationMain(…, @"Application", @"AppDelegate")`. MediaGrid is imported so the host links it and the test
// bundle uses the host's copy.

private let linkMediaGrid: Any.Type = MediaGridView.self

@objc(Application)
final class Application: UIApplication {
}

/// Scene-based: an app built with the iOS 27 SDK that does not adopt the scene lifecycle traps at launch
/// (`_UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption`), as `DisplayAccessibilityTestHost` does.
@objc(AppDelegate)
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

@objc(SceneDelegate)
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else {
            return
        }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}
