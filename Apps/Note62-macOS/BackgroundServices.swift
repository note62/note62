import AppKit
import Observation
import SharedUI
import SwiftUI
import TasksKit

/// What a window does for its vault besides showing it, for the vault opened after a start at login (docs/09, "Open at
/// Login"): the reminders, the number of tasks and the MCP server. The synchronization belongs to the session. Ends
/// with the first window, which does the same for the vault it takes over.
@MainActor
final class BackgroundServices {
    static let shared = BackgroundServices()

    private var session: VaultSession?
    private var windows: Set<UUID> = []
    private var switches: [Bool] = []
    private var windowless: WindowlessVault { MenuBarController.shared.windowless }

    /// Whether a dialog of the system for a permission may come up.
    var mayAsk: Bool { QuietStart.shared.mayAsk(hasWindow: !windows.isEmpty) }

    /// Opens the vault used last; a repeated call and one with a window open do nothing.
    func start() async {
        guard session == nil, windows.isEmpty else { return }
        // Before the server starts: it must know the folders hidden from agents.
        McpServerSetup.model.follow(AgentSetup.settings)
        McpServerSetup.model.startIfEnabled()
        guard let opened = await windowless.openAtLogin(isQuiet: QuietStart.shared.isQuiet),
            session == nil, windows.isEmpty
        else { return }
        session = opened
        TaskNotifications.service.attachWithoutWindow(opened)
        McpServerSetup.model.startWithoutWindow()
        follow(opened)
    }

    /// The vault `id` when it is the one opened at login, also while it still opens.
    func vault(_ id: UUID) async -> BackgroundVault? {
        guard windowless.isFromLogin, windowless.model?.lastVaultID == id,
            let session = await windowless.open(quietly: true), session.vault.id == id
        else { return nil }
        // It stays open.
        return BackgroundVault(session: session) {}
    }

    // MARK: Windows

    func windowDidAppear(_ id: UUID) {
        windows.insert(id)
        guard let session else { return }
        self.session = nil
        // The window attaches the vault again, as its own.
        TaskNotifications.service.detach(session, keepingFailures: true)
    }

    func windowDidDisappear(_ id: UUID) {
        windows.remove(id)
        // Only a restored window, closed at the start at login: the vault it may have taken opens again.
        if windows.isEmpty { QuietStart.shared.openVaultSoon() }
    }

    // MARK: The number of tasks

    private func follow(_ session: VaultSession) {
        guard self.session === session else { return }
        withObservationTracking {
            _ = (session.taskCounts, session.indexRevision, session.dayRevision)
            _ = (session.isLoading, session.indexState, session.isStopped)
            // The reminders take room among the pending notifications of the app.
            _ = TaskNotifications.service.scheduled.count
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                if let session { self?.follow(session) }
            }
        }
        if session.isStopped {
            self.session = nil
            TaskNotifications.service.detach(session, keepingFailures: true)
            Task {
                // The vault opens again under the ID of its server; else its folder is gone.
                await start()
                guard self.session == nil, windows.isEmpty else { return }
                DockBadgeController.update(session: nil)
                await DockBadgeController.plan(session: nil)
            }
        } else if !session.isLoading, session.indexState == .ready {
            DockBadgeController.update(session: session)
        }
    }

    /// The switches of the badges in the settings count at once. The badge writes to the defaults too, so only a
    /// switch that changed leads to it.
    func settingsDidChange() {
        let now = [
            TaskBadgeSettings.isDockEnabled(), TaskBadgeSettings.isMenuBarEnabled(), CaptureDesk.isIconEnabled(),
        ]
        guard now != switches else { return }
        switches = now
        if let session { DockBadgeController.update(session: session) }
    }
}

/// One main window: takes over the vault that is open without a window, else makes a model of its own, and shows it in
/// `RootView`. A vault that is taken over is filled (the tabs, the home page) before it is shown.
struct MainWindowRoot: View {
    @State private var id = UUID()
    @State private var model: AppModel?
    @State private var handOver: WindowlessVault.HandOver?
    @Environment(AppearanceModel.self) private var appearance

    var body: some View {
        // Not a `Group`: it would hand the appearing and the task to each of the two contents.
        ZStack {
            if let model {
                RootView(model: model, isStarted: handOver != nil)
            } else {
                ZStack {
                    if handOver?.isOpening == true { ProgressView("Opening vault…") }
                }
                .frame(maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
                .preferredColorScheme(appearance.preferredColorScheme)
            }
        }
        .onAppear {
            BackgroundServices.shared.windowDidAppear(id)
            guard model == nil, handOver == nil else { return }
            handOver = MenuBarController.shared.windowless.handOver()
            guard handOver == nil else { return }
            let own = RootView.makeModel()
            own.vaultWillOpen = { MenuBarController.shared.windowless.windowWillOpen($0) }
            model = own
        }
        .task {
            guard model == nil, let handOver else { return }
            await handOver.start()
            guard !Task.isCancelled else {
                // Closed meanwhile; `RootView` was not there to end the vault.
                handOver.model.shutdown()
                MenuBarController.shared.windowless.windowDidStart(handOver.model)
                return
            }
            model = handOver.model
        }
        .onDisappear { BackgroundServices.shared.windowDidDisappear(id) }
    }
}
