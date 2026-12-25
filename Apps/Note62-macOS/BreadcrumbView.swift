import AppKit
import SharedUI
import SwiftUI

/// Path to the open note in the top bar; a click on a folder opens it in the sidebar (the Files section, which is
/// the only one that shows the tree).
struct BreadcrumbView: View {
    let session: VaultSession
    @Environment(\.revealSidebarSection) private var revealSidebarSection
    @Environment(\.chrome) private var chrome
    @Environment(\.itemActions) private var itemActions

    var body: some View {
        let crumbs = session.breadcrumb
        HStack(spacing: 6) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                if index > 0 {
                    AppIconView(.chevronRight, size: 10)
                        .foregroundStyle(chrome.faint)
                        .accessibilityHidden(true)
                }
                if index == crumbs.count - 1 {
                    name(of: crumb)
                } else {
                    Button(crumb.name) {
                        revealSidebarSection(.files)
                        session.revealFolder(crumb.path)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(chrome.parts.noteBarText)
                }
            }
        }
        .chromeFont(13)
        .lineLimit(1)
        .accessibilityElement(children: .contain)
    }

    /// The name above the note: a double-click turns it into a field.
    @ViewBuilder private func name(of crumb: (name: String, path: String)) -> some View {
        if let model = itemActions.inline.model(for: crumb.path, at: .title, in: session) {
            InlineNameField(model: model, actions: itemActions)
                .frame(width: 240)
        } else {
            // A button, not a tap gesture (docs/09, controls): only the second click of a double-click renames; a
            // press from the keyboard is not a mouse event and renames at once.
            Button {
                let event = NSApp.currentEvent
                let clicks = event?.type == .leftMouseUp ? event?.clickCount ?? 2 : 2
                let renames = InlineRenameModel.startsRename(
                    clickCount: clicks, extendsSelection: NSEvent.modifierFlags.extendsSelection)
                if renames { itemActions.beginRename(crumb.path, .title) }
            } label: {
                Text(LockedNoteName.stem(crumb.name)).fontWeight(.semibold).foregroundStyle(chrome.text)
            }
            .buttonStyle(.plain)
            .accessibilityAction(named: Text("Rename…")) { itemActions.beginRename(crumb.path, .title) }
        }
    }
}
