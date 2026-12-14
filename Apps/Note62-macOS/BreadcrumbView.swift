import SharedUI
import SwiftUI

/// Path to the open note in the top bar; a click on a folder opens it in the sidebar (the Files section, which is
/// the only one that shows the tree).
struct BreadcrumbView: View {
    let session: VaultSession
    @Environment(\.revealSidebarSection) private var revealSidebarSection
    @Environment(\.chrome) private var chrome

    var body: some View {
        let crumbs = session.breadcrumb
        HStack(spacing: 6) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .chromeFont(9, .semibold)
                        .foregroundStyle(chrome.faint)
                        .accessibilityHidden(true)
                }
                if index == crumbs.count - 1 {
                    Text(LockedNoteName.stem(crumb.name)).fontWeight(.semibold).foregroundStyle(chrome.text)
                } else {
                    Button(crumb.name) {
                        revealSidebarSection(.files)
                        session.revealFolder(crumb.path)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(chrome.muted)
                }
            }
        }
        .chromeFont(13)
        .lineLimit(1)
        .accessibilityElement(children: .contain)
    }
}
