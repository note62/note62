import SharedUI
import SwiftUI
import UIKit

/// The automatic locking of the notes on the iPhone and iPad (docs/16): inactivity (a touch or an edit postpones it),
/// the app going to the background, the lock of the device, and closing the vault. The cover of the app switcher is
/// ``PrivacyCover``.
struct LockLifecycle: ViewModifier {
    let session: VaultSession
    @AppStorage(LockServices.idleMinutesKey) private var idleMinutes = 5
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // A touch anywhere postpones the locking; it does not take the touch from what it lands on.
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in session.locks.noteActivity() })
            // Typing with a hardware keyboard or dictation is activity as well.
            .onChange(of: session.openNote?.status) { session.locks.noteActivity() }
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
                switch scenePhase {
                case .background: session.lockNotes()
                case .active: session.locks.tick()
                default: break
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            ) { _ in
                session.lockNotes()
            }
            .onAppear { PrivacyCover.shared.register(for: session) }
            .onDisappear {
                PrivacyCover.shared.unregister(for: session)
                session.lockNotes()
            }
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
