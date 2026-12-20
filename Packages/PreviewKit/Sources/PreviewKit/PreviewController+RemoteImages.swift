extension PreviewController {
    /// "Show" of the remote images is for one note (#967): when another note comes, they are blocked again. The CSP
    /// comes with the page, so the page is loaded again and draws the document (`lastText`) when it is ready.
    /// Returns `true` when the page is being loaded again, which then takes care of the document.
    func blockRemoteImagesAgain() -> Bool {
        guard schemeHandler.allowsRemoteImages else { return false }
        schemeHandler.allowsRemoteImages = false
        pendingText = nil
        hide()
        reloadPage()
        return true
    }
}
