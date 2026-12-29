import SwiftUI

extension View {
    /// Says that a journal stayed open because what was typed in it could not be saved.
    public func journalLockAlert(session: VaultSession) -> some View {
        alert(
            "The journal could not be locked",
            isPresented: Binding(
                get: { session.journalNotClosed }, set: { if !$0 { session.journalNotClosed = false } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(
                """
                The text of an entry could not be saved, so the journal stays open. \
                Fix the problem and lock the notes again.
                """
            )
        }
    }
}
