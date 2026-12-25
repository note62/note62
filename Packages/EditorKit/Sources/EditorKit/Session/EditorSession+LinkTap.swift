// What a tap on a link needs of the session (docs/03, "Tapping in the editor").

extension EditorSession {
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
