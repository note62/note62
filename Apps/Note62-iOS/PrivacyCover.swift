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

    func register(for session: VaultSession) {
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
        guard needsCover, windows[ObjectIdentifier(scene)] == nil else { return }
        let controller = UIHostingController(rootView: PrivacyCoverView())
        controller.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.windowLevel = .alert + 1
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

/// What the app switcher shows instead of the notes: the background of the app and the lock.
private struct PrivacyCoverView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            (colorScheme == .dark ? Color.black : Color.white).ignoresSafeArea()
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}
