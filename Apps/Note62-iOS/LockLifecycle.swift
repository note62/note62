import SharedUI
import SwiftUI
import UIKit

/// The automatic locking of the notes on the iPhone and iPad (docs/16): inactivity (``ActivityWatcher``),
/// the app going to the background, the lock of the device, and closing the vault. The cover of the app switcher is
/// ``PrivacyCover``.
struct LockLifecycle: ViewModifier {
    let session: VaultSession
    @AppStorage(LockServices.idleMinutesKey) private var idleMinutes = 5
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppearanceModel.self) private var appearance

    func body(content: Content) -> some View {
        content
            .onChange(of: idleMinutes, initial: true) {
                session.locks.idleTimeout = TimeInterval(max(0, idleMinutes) * 60)
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    session.locks.tick()
                }
            }
            .onChange(of: scenePhase) {
                session.scenePhaseDidChange(to: scenePhase)
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            ) { _ in
                session.lockNotes()
            }
            .onAppear {
                LockActivity.shared.follow(session.locks)
                PrivacyCover.shared.register(for: session, appearance: appearance)
            }
            .onDisappear {
                LockActivity.shared.unfollow(session.locks)
                PrivacyCover.shared.unregister(for: session)
                session.lockNotesOfClosingWindow()
            }
            .journalLockAlert(session: session)
            .lockKeyReplacedAlert(session: session)
            .alert(
                "The notes could not be locked",
                isPresented: Binding(
                    get: { session.locks.lockBlocked }, set: { if !$0 { session.locks.dismissLockBlocked() } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The open note could not be saved, so it stays open. Fix the problem and lock the notes again.")
            }
    }
}

extension View {
    func lockLifecycle(session: VaultSession) -> some View {
        modifier(LockLifecycle(session: session))
    }
}
