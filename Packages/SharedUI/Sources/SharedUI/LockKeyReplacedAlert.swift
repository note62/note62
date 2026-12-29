import SwiftUI

extension SyncService {
    /// Takes over from the engine that a password changed here gave way to one changed on another device, whatever the
    /// run ended with.
    func noteReplacedLockKey() async {
        if await engine?.lockKeyWasReplaced == true { lockKeyReplaced = true }
    }

    /// The person was told. The engine forgets it when no run is going on; should that fail, they are told again.
    @discardableResult
    public func dismissLockKeyReplaced() -> Task<Void, Never> {
        lockKeyReplaced = false
        return Task { try? await withConflictEngine { try await $0.forgetReplacedLockKey() } }
    }
}

extension View {
    /// Says that the password was changed on two devices at once and that the one of the other device is valid (docs/16).
    public func lockKeyReplacedAlert(session: VaultSession) -> some View {
        alert(
            "The password was changed on two devices",
            isPresented: Binding(
                get: { session.sync?.lockKeyReplaced == true },
                set: { if !$0 { session.sync?.dismissLockKeyReplaced() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(
                """
                The password of the protected notes was changed on another device at the same time, and that password \
                is valid now. A password or a recovery key set on this device meanwhile was not used. Set it again in \
                the settings if you need it.
                """
            )
        }
        .onChange(of: session.sync?.lockKeyReplaced) { session.locks.refresh() }
    }
}
