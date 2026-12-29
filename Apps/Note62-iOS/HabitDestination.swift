import SharedUI
import SwiftUI

extension View {
    /// Shows the detail of the habit over the note whose strip asked for it (#1436).
    func habitDetailDestination(session: VaultSession) -> some View {
        modifier(HabitDetailDestination(session: session))
    }
}

private struct HabitDetailDestination: ViewModifier {
    let session: VaultSession
    @State private var habit: String?

    func body(content: Content) -> some View {
        content
            .environment(\.openHabitDetail) { habit = $0 }
            .navigationDestination(
                isPresented: Binding(get: { habit != nil }, set: { if !$0 { habit = nil } })
            ) {
                if let shown = habit {
                    HabitDetailView(session: session, path: shown) { path in
                        habit = nil
                        if path != session.openNotePath { session.open(path) }
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .flatBar()
                    .flatBack()
                }
            }
    }
}
