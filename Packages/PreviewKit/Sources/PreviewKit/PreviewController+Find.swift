import WebKit

#if canImport(AppKit)
import AppKit
#endif

extension PreviewController {
    /// Looks for `query` in the shown text, from the current match (the web view selects it and scrolls to it);
    /// wraps around at the end. Returns whether something was found. The web view reports no count.
    public func find(_ query: String, caseSensitive: Bool, backwards: Bool) async -> Bool {
        guard !query.isEmpty else { return false }
        // What was just typed is on the page first.
        await waitUntilRendered()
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

    /// Makes the web view the first responder (the search bar of the preview was closed).
    public func focus() {
        #if canImport(AppKit)
        webView.window?.makeFirstResponder(webView)
        #endif
    }
}
