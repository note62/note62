import WebKit

#if canImport(AppKit)
import AppKit
#endif

extension PreviewController {
    /// Looks for `query` in the shown text, from the current match (the web view selects it and scrolls to it);
    /// wraps around at the end. With `notePath` it searches only while that note is the one shown. Returns whether something was found. The web view reports no count.
    public func find(
        _ query: String, caseSensitive: Bool, backwards: Bool, inNote notePath: String? = nil
    ) async -> Bool {
        guard !query.isEmpty else { return false }
        // What was just typed is on the page first.
        await waitUntilRendered()
        // The web view is shared by the notes: a search that waited while another note was opened stops here.
        guard !Task.isCancelled, notePath == nil || notePath == documentNote else { return false }
        let configuration = WKFindConfiguration()
        configuration.caseSensitive = caseSensitive
        configuration.backwards = backwards
        configuration.wraps = true
        return (try? await webView.find(query, configuration: configuration))?.matchFound ?? false
    }

    /// Returns when the text last given to `setDocument` is on the page: an update that waits out `updateDelay`
    /// is made now, one that is running is waited for.
    public func waitUntilRendered() async {
        if pendingText != nil, !isUpdating {
            debounce?.cancel()
            flush()
        }
        guard isUpdating || pendingText != nil else { return }
        await withCheckedContinuation { renderWaiters.append($0) }
    }

    /// Wakes the callers of `waitUntilRendered()`: no update is pending or running.
    func resumeRenderWaiters() {
        let waiters = renderWaiters
        renderWaiters = []
        waiters.forEach { $0.resume() }
    }

    #if !canImport(AppKit)
    /// Shows the find panel of the system over the preview (searching only). Waits for what was just typed.
    public func presentFind() {
        afterRender { [weak self] in self?.webView.findInteraction?.presentFindNavigator(showingReplace: false) }
    }
    #endif

    /// Runs `present` when what was just typed is on the page, unless the search was dismissed meanwhile (the
    /// preview was left, another note shown).
    func afterRender(_ present: @escaping @MainActor () -> Void) {
        pendingFind?.cancel()
        pendingFind = Task { @MainActor [weak self] in
            await self?.waitUntilRendered()
            if !Task.isCancelled { present() }
        }
    }

    /// The panel of the search belongs to the note it was opened for. The Mac has a bar of its own.
    public func dismissFind() {
        pendingFind?.cancel()
        #if !canImport(AppKit)
        webView.findInteraction?.dismissFindNavigator()
        #endif
    }

    /// Makes the web view the first responder (the search bar of the preview was closed).
    public func focus() {
        #if canImport(AppKit)
        webView.window?.makeFirstResponder(webView)
        #endif
    }
}
