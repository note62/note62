import SharedUI
import SwiftUI

extension View {
    /// What the content of a window asks of its sidebar: a section to show (`revealSidebarSection` in the views,
    /// `VaultSession.requestedListSection` from the menu bar window, also for a window that only now appears).
    func sidebarRequests(_ session: VaultSession, _ reveal: EnvironmentAction<SidebarSection>) -> some View {
        environment(\.revealSidebarSection, reveal)
            .onChange(of: session.requestedListSection, initial: true) { _, requested in
                guard let requested, let section = SidebarSection(rawValue: requested.rawValue) else { return }
                session.requestedListSection = nil
                reveal(section)
            }
    }
}
