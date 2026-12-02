import UIKit
import CoreList
import ProfileModel

// A bare app hosting `ProfilePageScrollerTests`: real controls (`UISwitch`, `UISlider`, `UIButton`) in a logic test (no
// app) leave UIKit a commit handler that traps when the process exits. Class names match `//Tests/Common:Main`'s
// `UIApplicationMain(…, @"Application", @"AppDelegate")`. CoreList and ProfileModel are imported so the host links
// them and the test bundle uses the host's copies.

private let linkCoreList: Any.Type = PhysicsScrollEngine.self
private let linkProfileModel: Any.Type = ProfileScrollVelocity.self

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
