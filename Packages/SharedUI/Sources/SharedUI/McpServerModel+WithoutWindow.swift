import Foundation
import Observation
import VaultKit

/// The server while no window is open (docs/08, "Without a window").
extension McpServerModel {
    /// The app runs without a window (docs/09, "Open at Login"): the server starts when it is switched on, and serves the
    /// vault that is open.
    public func startWithoutWindow() {
        startIfEnabled()
        windowsDidChange()
    }

    /// A window closed or the server was turned on: while no window is open, the server works on the vault opened last.
    /// A vault the user closed is not that vault any more (``AppModel/closeVault()``), so it is not served.
    func windowsDidChange() {
        guard isEnabled, attached?.session.value == nil, let modelWithoutWindow else { return }
        let request = UUID()
        windowlessRequest = request
        Task { [weak self] in
            guard let model = await modelWithoutWindow(), let session = model.session else { return }
            await session.waitForIndex()
            guard let self, windowlessRequest == request, isEnabled, session.index != nil,
                Self.isServable(session, of: model)
            else { return }
            attach(session: session, owner: model)
            servesWithoutWindow = true
            followWithoutWindow(model, session)
        }
    }

    private static func isServable(_ session: VaultSession, of model: AppModel) -> Bool {
        model.session === session && !session.isStopped && model.lastVaultID == session.vault.id
    }

    /// The window `owner` closed and its vault stays open: when it is the served one, it is served on. `false`: it is not.
    func goesOnWithoutWindow(_ owner: AnyObject) -> Bool {
        guard isEnabled, attached?.owner == ObjectIdentifier(owner), let model = owner as? AppModel,
            let session = attached?.session.value, Self.isServable(session, of: model)
        else { return false }
        servesWithoutWindow = true
        applyVault()
        followWithoutWindow(model, session)
        return true
    }

    /// The vault may end while it is served (its folder is gone, the host stops it): then nothing is served.
    private func followWithoutWindow(_ model: AppModel, _ session: VaultSession) {
        withObservationTracking {
            _ = model.session
            _ = session.isStopped
        } onChange: { [weak self, weak model, weak session] in
            Task { @MainActor [weak self, weak model, weak session] in
                guard let self, servesWithoutWindow, attached?.session.value === session else { return }
                if let model, let session, Self.isServable(session, of: model) {
                    return followWithoutWindow(model, session)
                }
                endServingWithoutWindow()
                applyVault()
            }
        }
    }

    func endServingWithoutWindow() {
        windowlessRequest = nil
        if servesWithoutWindow { attached = nil }
        servesWithoutWindow = false
    }
}
