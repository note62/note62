import Foundation

/// A page that does not load and a call that is never answered must end in an error, not in a wait for ever: a
/// slow or overloaded machine can start the web content process late, lose it, or drop a navigation.
extension PreviewController {
    static let defaultCallTimeout: TimeInterval = 60
    static let defaultLoadTimeout: TimeInterval = 20
    /// How many times a page that does not become ready is loaded again before the attempts stop.
    static let maxLoadRetries = 3

    /// Fails every call that waits for an answer of the page that is gone (or about to be loaded again).
    func failPendingCalls() {
        let waiters = resultWaiters
        resultWaiters = [:]
        for (_, waiter) in waiters { waiter.resume(throwing: URLError(.networkConnectionLost)) }
    }

    /// Fails one call that has not been answered in `callTimeout` seconds; cancelled when the call ends.
    func startCallTimeout(id: Int) -> Task<Void, Never> {
        let seconds = callTimeout
        return Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let waiter = self?.resultWaiters.removeValue(forKey: id) else { return }
            waiter.resume(throwing: URLError(.timedOut))
        }
    }

    /// Loads the page again when it is not ready after `loadTimeout` seconds (a lost navigation, a web content
    /// process that never started), up to `maxLoadRetries` times.
    func startLoadWatchdog() {
        loadWatchdog?.cancel()
        let seconds = loadTimeout
        loadWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.isReady else { return }
            self.retryLoad(reason: "the page was not ready after \(Int(seconds)) s")
        }
    }

    /// The navigation of the page failed.
    func pageLoadFailed(_ error: any Error) {
        guard !isReady else { return }
        retryLoad(reason: "the page did not load: \(error.localizedDescription)")
    }

    private func retryLoad(reason: String) {
        guard loadRetries < Self.maxLoadRetries else {
            loadWatchdog?.cancel()
            log.error("giving up on loading the preview: \(reason, privacy: .public)")
            return
        }
        loadRetries += 1
        log.error("loading the preview again (\(self.loadRetries)): \(reason, privacy: .public)")
        load()
    }

    /// Drops what the page has rendered and shows the document again: protected attachments that were shown while
    /// the vault was unlocked (decrypted images and PDFs) must not stay on the screen after it was locked.
    /// The page is hidden first, synchronously: reloading waits for an answer of the page (the line at the top), and
    /// a page that is busy or does not answer must not keep showing the decrypted content meanwhile.
    public func discardRenderedResources() {
        // Renders that are on their way began before the lock: they must not show the page again.
        discardGeneration += 1
        logDiscard()
        hide()
        reloadPage()
    }

    /// Decrypts protected attachments (`photo.jpg.n62lock`) for the page; set by the host.
    public var protectedResourceLoader: ProtectedResourceLoader? {
        get { schemeHandler.protectedResourceLoader }
        set { schemeHandler.protectedResourceLoader = newValue }
    }
}
