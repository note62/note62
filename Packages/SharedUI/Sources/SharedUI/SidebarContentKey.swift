import Foundation

/// What the middle column shows, for the sidebar: its layer closes and the panel follows when it changes.
public struct SidebarContentKey: Equatable, Sendable {
    let tab: UUID?
    let path: String?
    let view: ViewTarget?
    let attachment: String?
    /// The card of a file from outside the vault (it lies over the tab, so the fields above do not change).
    let externalFile: UUID?
}

extension VaultSession {
    /// The item the middle column shows; it changes when a note, a view or an attachment is opened (not when only
    /// the caret line of the note changes).
    public var sidebarContentKey: SidebarContentKey {
        let tab = activeTab
        return SidebarContentKey(
            tab: activeTabID, path: tab?.path, view: tab?.view, attachment: openAttachmentPath,
            externalFile: externalFile?.id)
    }

    /// Runs the part of a move to the trash that lets go of the item. When something else is shown after it (a
    /// neighboring tab, the tab under an attachment), nobody opened that, so the left panel does not follow it (#1754).
    func showingWhatIsLeft(_ letGo: () -> Void) {
        let before = sidebarContentKey
        letGo()
        if sidebarContentKey != before { items.contentLeftByTrash = sidebarContentKey }
    }

    /// Whether the trash, not the user, brought what is shown now. It is the answer for one change of the content.
    fileprivate func takeContentLeftByTrash() -> Bool {
        defer { items.contentLeftByTrash = nil }
        return items.contentLeftByTrash == sidebarContentKey
    }
}

extension SidebarFollow {
    /// The area the panel moves to after ``VaultSession/sidebarContentKey`` changed; `nil` keeps the panel as it is.
    /// Ask once for each change.
    @MainActor public func areaAfterContentChange(
        in session: VaultSession, current: SidebarArea?, at time: Date
    ) -> SidebarArea? {
        let area = areaAfterContentChange(session.activeContent, current: current, at: time)
        // The panel that shows the area already may still select the row of the content.
        return session.takeContentLeftByTrash() && area != current ? nil : area
    }
}
