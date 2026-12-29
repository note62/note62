import SharedUI
import SwiftUI
import UIKit

/// Hides what is on the screen of the app in the app switcher (docs/16): as soon as a scene is about to stop being
/// active, a window above everything, sheets and alerts included, covers it, and it goes away when the scene is
/// active again. It covers whenever a vault is open (``PrivacyCoverPolicy``), not only while the notes are unlocked:
/// the recovery key and a typed password are on the screen with the session locked.
@MainActor
final class PrivacyCover {
    static let shared = PrivacyCover()

    private let policy = PrivacyCoverPolicy()
    /// The sessions shown, to lock them before a scene is revealed again.
    private var sessions: [ObjectIdentifier: VaultSession] = [:]
    private var windows: [ObjectIdentifier: UIWindow] = [:]
    private var observers: [any NSObjectProtocol] = []
    /// The theme of the app: the window of the cover has no environment of the windows below it.
    private var appearance: AppearanceModel?

    /// Starts watching the scenes. Called once, when the first vault is shown.
    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { note in
                guard let scene = note.object as? UIWindowScene else { return }
                MainActor.assumeIsolated { PrivacyCover.shared.cover(scene) }
            })
        observers.append(
            center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
                guard let scene = note.object as? UIWindowScene else { return }
                MainActor.assumeIsolated { PrivacyCover.shared.reveal(scene) }
            })
    }

    func register(for session: VaultSession, appearance: AppearanceModel) {
        self.appearance = appearance
        sessions[ObjectIdentifier(session)] = session
        policy.register(session)
        installObservers()
    }

    func unregister(for session: VaultSession) {
        sessions[ObjectIdentifier(session)] = nil
        policy.unregister(session)
    }

    var needsCover: Bool { policy.needsCover }

    private func cover(_ scene: UIWindowScene) {
        guard needsCover, windows[ObjectIdentifier(scene)] == nil, let appearance else { return }
        let controller = UIHostingController(rootView: PrivacyCoverView(appearance: appearance))
        controller.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.windowLevel = .alert + 1
        // A mode forced in the app, set before the window is shown: the first frame already has it.
        window.overrideUserInterfaceStyle =
            switch appearance.preferredColorScheme {
            case .light: .light
            case .dark: .dark
            default: .unspecified
            }
        window.isHidden = false
        windows[ObjectIdentifier(scene)] = window
    }

    private func reveal(_ scene: UIWindowScene) {
        // A return after the idle time locks the notes before the screen is shown again.
        for session in sessions.values { session.locks.tick() }
        guard let window = windows.removeValue(forKey: ObjectIdentifier(scene)) else { return }
        window.isHidden = true
    }
}

/// What the app switcher shows instead of the notes: the logo on the background of the theme.
private struct PrivacyCoverView: View {
    let appearance: AppearanceModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            PrivacyCoverPolicy.background(appearance.active(colorScheme, contrast)).ignoresSafeArea()
            // The asset has a variant for each appearance.
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 200)
                .accessibilityHidden(true)
        }
    }
}
