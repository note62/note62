import SharedUI
import UIKit
import VisionKit

/// Takes the items of the menu of the app icon from the system (docs/09): at a launch through the configuration of
/// the new scene, in a running app through the delegate of the scene.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let item = options.shortcutItem, let action = HomeScreenAction(type: item.type) {
            HomeScreenInbox.shared.post(action, to: session.persistentIdentifier)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = ShortcutSceneDelegate.self
        return configuration
    }
}

final class ShortcutSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let action = HomeScreenAction(type: shortcutItem.type)
        if let action { HomeScreenInbox.shared.post(action, to: windowScene.session.persistentIdentifier) }
        completionHandler(action != nil)
    }
}

extension HomeScreenAction {
    /// The item of the menu of the app icon.
    var shortcutItem: UIApplicationShortcutItem {
        let (title, icon) =
            switch self {
            case .scanDocument: (String(localized: "Scan Document"), "shortcut-scan")
            case .newNote: (String(localized: "New Note"), "shortcut-new-note")
            case .newTask: (String(localized: "New Task"), "shortcut-new-task")
            case .today: (String(localized: "Today"), "shortcut-today")
            }
        return UIApplicationShortcutItem(
            type: type, localizedTitle: title, localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(templateImageName: icon))
    }
}

/// The document scanner presented over whatever the window shows: the menu of the app icon asks for it while any
/// sheet may be open, and before the vault is.
@MainActor
enum OutsideScanner {
    /// The delegates of the scanners that are open, one for each: a controller holds its delegate weakly, and two
    /// windows of the iPad can have a scanner each.
    private static var coordinators: [UUID: DocumentScanner.Coordinator] = [:]

    static func present(
        in handle: WindowHandle, onPages: @escaping ([UIImage]) -> Void, onFailure: @escaping (String) -> Void
    ) async {
        guard DocumentScanner.isAvailable else { return }
        // At a launch the window is not there at once.
        var top: UIViewController?
        for _ in 0..<50 where top == nil {
            top = handle.scene?.keyWindow?.rootViewController
            if top == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let top, !(top is VNDocumentCameraViewController) else { return }
        let controller = VNDocumentCameraViewController()
        let id = UUID()
        let scanner = DocumentScanner(
            onPages: onPages, onFailure: onFailure,
            onClose: { [weak controller] in
                controller?.dismiss(animated: true)
                coordinators[id] = nil
            })
        let delegate = scanner.makeCoordinator()
        coordinators[id] = delegate
        controller.delegate = delegate
        controller.modalPresentationStyle = .fullScreen
        top.present(controller, animated: true)
    }
}
