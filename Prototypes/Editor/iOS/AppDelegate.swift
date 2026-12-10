import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    var controller: EditorViewController!

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)
        controller = EditorViewController()
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = controller
        w.makeKeyAndVisible()
        window = w
        return true
    }
}
