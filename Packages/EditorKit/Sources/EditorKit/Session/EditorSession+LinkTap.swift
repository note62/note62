// What a tap on a link needs of the session (docs/03, "Tapping in the editor").

extension EditorSession {
    /// ⌘-click at the insertion point `index`: opens the link or the tag there. `true` when there was one and the
    /// app opened it.
    @discardableResult
    public func openLink(at index: Int, inNewTab: Bool) -> Bool {
        if let link = EditorLinks.link(at: index, in: EditorLinks.links(in: text)) {
            return linkOpener?(link, inNewTab) ?? false
        }
        guard let tag = tag(atInsertionPoint: index) else { return false }
        open(tag)
        return true
    }

    /// Opens a link of this note (found in ``text``); `true` when the app opened it.
    @discardableResult
    public func open(_ link: EditorLink) -> Bool {
        linkOpener?(link, false) ?? false
    }

    /// Whether there is something to open behind `link`: a link that points nowhere is not opened by a tap.
    func canOpen(_ link: EditorLink) -> Bool {
        linkOpener != nil && linkStateProvider?(link) != .unresolved
    }
}
