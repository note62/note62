import SharedUI
import SwiftUI

/// The menu of the app icon for one window (docs/09): what it offers, the scan it starts and the moment the vault is
/// ready for the other items (`VaultView` carries those out).
struct HomeScreenModifier: ViewModifier {
    let model: AppModel
    let captures: QuickCaptureHost
    let window: WindowHandle
    /// The window has opened its vault and brought back its note.
    let isReady: Bool

    @State private var kept = KeptScans()
    /// The pages in memory only have been said to be so.
    @State private var saidStuck = false
    @State private var failure: String?
    @Environment(\.scenePhase) private var scenePhase
    private let inbox = HomeScreenInbox.shared

    private var windowID: String { window.scene?.session.persistentIdentifier ?? "" }

    private var offered: [HomeScreenAction]? {
        guard let session = model.session, !session.isLoading else { return nil }
        return HomeScreenAction.offered(
            canScan: DocumentScanner.isAvailable, dailyNotes: session.dailyNotesEnabled)
    }

    /// Everything the next step depends on.
    private struct Progress: Equatable {
        var waiting: HomeScreenAction?
        var session: ObjectIdentifier?
        var isLoading: Bool
        var isOpening: Bool
        var isReady: Bool
        var kept: Int
        var captures: QuickCaptureHost.ScanReadiness
        var phase: ScenePhase
    }

    private var progress: Progress {
        Progress(
            waiting: inbox.waiting(for: windowID), session: model.session.map(ObjectIdentifier.init),
            isLoading: model.session?.isLoading ?? false, isOpening: model.isOpening, isReady: isReady,
            kept: kept.count,
            captures: captures.scanReadiness, phase: scenePhase)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: offered, initial: true) {
                // Without a vault the menu stays as the last one left it.
                if let offered { UIApplication.shared.shortcutItems = offered.map(\.shortcutItem) }
            }
            .onChange(of: progress, initial: true) { advance() }
            .alert(
                "Could not save the capture",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: failure ?? "")
            }
    }

    private func advance() {
        if inbox.waiting(for: windowID) == .scanDocument {
            inbox.finish(for: windowID)
            scan()
        }
        // While another vault is being opened there is no session: what waits, waits on.
        guard isReady, !model.isOpening, model.session?.isLoading != true else { return }
        ask()
        if inbox.waiting(for: windowID) != nil {
            if model.session == nil { inbox.finish(for: windowID) } else { inbox.makeReady(for: windowID) }
        }
    }

    /// Opens the scanner at once, for the vault of the window or the one used last.
    private func scan() {
        guard let vaultID = model.session?.vault.id ?? model.lastVaultID else { return }
        Task {
            await OutsideScanner.present(
                in: window,
                onPages: { pages in Task { await keep(pages, for: vaultID) } },
                onFailure: { failure = $0 })
        }
    }

    private func keep(_ pages: [UIImage], for vaultID: UUID) async {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        guard let data = await JPEG.encode(pages, quality: 0.85),
            let scan = await KeptScan.keep(data, vaultID: vaultID, applicationSupport: support)
        else {
            failure = String(localized: "The scanned pages could not be read.")
            return
        }
        kept.add(scan)
    }

    private func ask() {
        guard !kept.isEmpty else { return }
        let station = model.session.map { captures.station(for: $0) }
        // Work in progress keeps the station of its own vault, and an open question its own pages.
        let isFree = station.map { $0.session === model.session && $0.text.pendingScan == nil } ?? false
        // The scanner of the app asks its own question when it closes.
        let canAsk = isFree && !captures.isScanning
        switch kept.next(vaultID: model.session?.vault.id, canAsk: canAsk) {
        case .ask(let scan): station?.text.ask(scan, fromOutside: true)
        case .leftForLater: failure = String(localized: "The scan will be saved when its vault opens.")
        case .stuck:
            if !saidStuck { failure = String(localized: "The scanned pages could not be saved. Open their vault.") }
            saidStuck = true
        case .wait: break
        }
    }
}
