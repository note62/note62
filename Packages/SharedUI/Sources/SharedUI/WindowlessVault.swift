#if os(macOS)
import Foundation
import VaultKit

/// The one owner of the vault that is open while no window shows it (docs/09, "Open at Login" and the window of the
/// icon): opened at the start at login, for the window under the icon or for the MCP server, or left by the last window
/// that closed (``keep(_:isLastWindow:appKeepsRunning:)``). The first window that
/// starts takes the model over (``handOver(defaults:)``), also while it still opens the vault, so the vault has one
/// session, one index and one synchronization.
@MainActor
public final class WindowlessVault {
    /// The model without a window; `nil` when nothing was opened or a window took it.
    public private(set) var model: AppModel?
    /// The vault was opened at login or left by the last window: everything that runs with a window runs for it.
    public private(set) var isInBackground = false
    private var opening: Task<Void, Never>?
    /// What a window took and has not finished starting with.
    private var starting: HandOver?
    private let make: @MainActor () -> AppModel

    /// What a window gets: the model, maybe still opening the vault.
    @MainActor
    public final class HandOver {
        public let model: AppModel
        fileprivate let opening: Task<Void, Never>?

        fileprivate init(model: AppModel, opening: Task<Void, Never>?) {
            self.model = model
            self.opening = opening
        }

        /// The vault is not open or not read yet: the window says so.
        public var isOpening: Bool { model.isOpening || model.session?.isLoading == true }

        /// Waits for the vault and fills the window (the tabs, the home page) as its start would. A vault that did not
        /// open quietly is tried again the usual way, so the window shows why. The window shows the model after that:
        /// what waits for a vault (the click on a notification) must not come before the tabs.
        public func start(defaults: UserDefaults = .standard) async {
            await opening?.value
            guard !Task.isCancelled else { return }
            await model.startWindow(defaults: defaults)
        }
    }

    /// - Parameter make: a model like the one of a window, which it may become.
    public init(make: @escaping @MainActor () -> AppModel) {
        self.make = make
    }

    public var session: VaultSession? { model?.session }

    /// The session of the vault used last, opened when it is not.
    /// - Parameter quietly: nothing may ask the user for anything (a disk that would have to be connected).
    public func open(quietly: Bool = false) async -> VaultSession? {
        while true {
            if let starting {
                await starting.opening?.value
                let session = starting.model.session
                return session?.isStopped == false ? session : nil
            }
            // The vault is opened again under the ID of its server.
            if opening == nil, let model, model.isOpening { await model.waitWhileOpening() }
            if let session { return session }
            guard let opening else { break }
            await opening.value
            // What did not open quietly is tried again for the user.
            if quietly, session == nil, starting == nil { return nil }
        }
        let task = begin(quietly: quietly)
        await task.value
        return session ?? starting?.model.session
    }

    /// Opens the vault used last after a quiet start at login, when there is one that can be opened
    /// (``LoginStart/vaultToOpen(isQuiet:lastVault:recents:canOpen:)``). Nothing is asked, shown or created. A vault that
    /// is in the background already is given after any start.
    public func openInBackground(isQuiet: Bool) async -> VaultSession? {
        if model == nil {
            let model = make()
            model.opensQuietly = true
            let vault = LoginStart.vaultToOpen(
                isQuiet: isQuiet, lastVault: model.lastVaultID, recents: model.recents,
                canOpen: { model.isFolderAvailable(of: $0) })
            guard vault != nil else { return nil }
            self.model = model
        } else if !isQuiet, !isInBackground {
            return nil
        }
        isInBackground = true
        let session = await open(quietly: true)
        // A window took it meanwhile, or it did not open.
        guard isInBackground, let session, session === self.session else {
            if self.session == nil { isInBackground = false }
            return nil
        }
        return session
    }

    private func begin(quietly: Bool) -> Task<Void, Never> {
        let model = model ?? make()
        self.model = model
        model.opensQuietly = quietly
        model.refreshRecents()
        let task = Task { [weak self] in
            await model.restoreLastVault(start: .withoutWindow)
            // Nobody saw the attempt: a window that took the model tries again and shows its own failure.
            if quietly, model.session == nil { model.failure = nil }
            model.opensQuietly = false
            if let self, self.model === model { opening = nil }
        }
        opening = task
        return task
    }

    // MARK: Windows

    /// Whether the vault of a window that closes stays open in the background: only the one of the last window, when
    /// the app goes on without windows (the icon in the menu bar). A vault that is not in the list of vaults could not
    /// be opened again by the next window, so it closes.
    public nonisolated static func staysOpen(
        _ vault: UUID?, isLastWindow: Bool, appKeepsRunning: Bool, remembered: [UUID]
    ) -> Bool {
        guard let vault else { return false }
        return isLastWindow && appKeepsRunning && remembered.contains(vault)
    }

    /// Takes the open vault of a window that closes. Nothing is closed and opened again: the session writes what was
    /// typed, locks its notes and goes on without the window. `false`: the vault does not stay
    /// (``staysOpen(_:isLastWindow:appKeepsRunning:remembered:)``), the window shuts its model down. A repeated call
    /// gives the same answer.
    public func keep(_ model: AppModel, isLastWindow: Bool, appKeepsRunning: Bool) -> Bool {
        if self.model === model { return true }
        guard let session = model.session, !session.isStopped,
            Self.staysOpen(
                session.vault.id, isLastWindow: isLastWindow, appKeepsRunning: appKeepsRunning,
                remembered: model.store.recents.map(\.id))
        else { return false }
        windowDidStart(model)
        // Another one that was opened for the desk: one vault at a time.
        close()
        session.leaveWindow()
        model.windowDidClose(leaving: session)
        self.model = model
        isInBackground = true
        return true
    }

    /// Gives the model to a window that starts. `nil`: the window makes its own, because nothing is open, another vault
    /// was opened last since, or the window is to start empty (Settings › General).
    public func handOver(defaults: UserDefaults = .standard) -> HandOver? {
        guard let model, StartupBehavior(stored: defaults.string(forKey: StartupBehavior.storageKey)).restoresLastVault
        else { return nil }
        var opening = opening
        if opening == nil, model.isOpening {
            opening = Task { await model.waitWhileOpening() }
        }
        if opening == nil {
            guard let session, !session.isStopped, session.vault.id == model.lastVaultID else { return nil }
        }
        let handOver = HandOver(model: model, opening: opening)
        starting = handOver
        forget()
        return handOver
    }

    /// The window is ready (or gone): from now on it is asked for its vault like any other window.
    public func windowDidStart(_ model: AppModel) {
        if starting?.model === model { starting = nil }
    }

    /// A window is about to make a session of the vault `id` (one that started empty): the one in the background ends
    /// first, so the vault is not open twice.
    public func windowWillOpen(_ id: UUID) {
        guard isInBackground, let model, model.isOpening || model.session?.vault.id == id else { return }
        close()
    }

    /// Stops the vault; the next ``open(quietly:)`` opens the one used last then.
    public func close() {
        let model = model
        forget()
        model?.shutdown()
    }

    private func forget() {
        model = nil
        opening = nil
        isInBackground = false
    }
}
#endif
