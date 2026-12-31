import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers
import VaultKit

/// Content of the scene: the welcome screen until a vault is open, then the vault (a stack on the phone, three
/// columns on the tablet). Owns the folder picker and the "New Vault" dialog, because the welcome screen and the
/// vault menu both open them.
struct RootView: View {
    @State private var model = AppModelFactory.make()
    /// Here, so that what is being captured keeps its sheet whatever is rebuilt below (also another vault).
    @State private var captures = QuickCaptureHost.ofDevice()
    @State private var isPicking = false
    @State private var isCreatingVault = false
    @State private var isConnectingServer = false
    /// The connection of a server asked for a new vault: its sheet opens when the first one is closed.
    @State private var createsVaultNext = false
    /// The window scene, for the question before unsaved text is discarded.
    @State private var window = WindowHandle()
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    /// This window, for the decisions that depend on all of them (``BackgroundSync``).
    @State private var windowID = UUID()
    /// The window has opened its vault, and brought back its note; links wait for both.
    @State private var hasStarted = false
    @State private var isRestoring = true
    @AppStorage(AttachmentSearchPreference.key) private var searchesAttachments =
        AttachmentSearchPreference.isOnByDefault

    var body: some View {
        let theme = appearance.active(colorScheme, contrast)
        // Not a `Group`: its modifiers go to every case, and the sheets must outlive a change of the case.
        ZStack {
            switch model.phase {
            case .welcome:
                WelcomeView(model: model)
            case .opening:
                ProgressView("Opening vault…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .vault(let session):
                VaultView(session: session, model: model)
            }
        }
        // Every window, also one without a vault: activity in it keeps the notes of the others unlocked.
        .background(ActivityWatcher())
        .quickCapturePresentation(captures)
        .sheet(isPresented: $isCreatingVault) { NewVaultSheet(appModel: model).onDialogPalette() }
        .sheet(isPresented: $isConnectingServer, onDismiss: createVaultIfAsked) {
            ConnectServerVaultSheet(appModel: model) { createsVaultNext = true }.onDialogPalette()
        }
        .environment(captures)
        .background(WindowSceneReader(handle: window))
        .task(id: model.session.map(ObjectIdentifier.init)) {
            if let session = model.session { captures.station(for: session) } else { captures.release() }
        }
        .environment(\.themePalette, ThemePalette(theme))
        .environment(
            \.chooseFolder,
            ChooseFolder(
                connectServer: { isConnectingServer = true },
                action: { create in
                    if create {
                        isCreatingVault = true
                    } else {
                        isPicking = true
                    }
                })
        )
        // The theme: forced light or dark, and the accent color of the app (docs/14).
        .preferredColorScheme(appearance.preferredColorScheme)
        .appIconLines(of: theme, contrast)
        .tint(theme.tint)
        .onChange(of: searchesAttachments) { model.setReadsAttachments(searchesAttachments) }
        // The folder comes with security-scoped access; the model turns it into a bookmark.
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task { await model.open(folder: url) }
            case .failure(let error):
                guard (error as? CocoaError)?.code != .userCancelled else { return }
                model.failure = .other(name: "", message: (error as NSError).localizedDescription)
            }
        }
        .alert(
            OpenFailureText.title(model.failure),
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
            presenting: model.failure
        ) { failure in
            if failure.canRetry {
                Button("Try Again") { Task { await model.retryOpening() } }
            }
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(OpenFailureText.message(failure))
        }
        // Nothing typed is lost: the note is written when the app goes to the background.
        // The synchronization follows the app: a run after the return to the foreground; when the last window leaves
        // it, the changes are sent in the background time, and the next background refresh is asked for.
        .onChange(of: scenePhase, initial: true) { previous, phase in
            if phase != .active { model.session?.saveOpenNote() }
            // Not at the start, when the session opens and starts its own run.
            if phase == .active, previous != phase {
                let sync = model.session?.sync
                sync?.appDidBecomeActive()
                // A vault that waits for its password: the shared key may have arrived meanwhile (ADR 0007).
                Task { await sync?.lookForSharedKey() }
                // Vaults may have been added, renamed or deleted in the Files app.
                model.refreshRecents()
            }
            if phase == .background { SyncBackgroundRefresh.schedule(for: model.session) }
            SystemBackgroundTime.sync.windowChanged(
                windowID, phase: phase,
                vault: BackgroundSceneVault(
                    save: { [model] in model.session?.saveOpenNote() }, sync: { [model] in model.session?.sync }))
        }
        .onDisappear {
            SystemBackgroundTime.sync.windowClosed(windowID)
            // A scan whose question is still open is stored at the next opening of its vault.
            captures.station?.text.keepScanForLater()
        }
        .onReceive(DefaultsChanges.shared.publisher) { _ in
            model.refreshRecents()
            SpotlightService.settingsMayHaveChanged()
        }
        // The notes in Spotlight follow the index of the vault (a change, a lock, a note that is gone).
        .onChange(of: model.session?.indexRevision, initial: true) { SpotlightService.sync(model.session) }
        .task {
            model.confirmDiscard = { [window] in await LeaveQuestion.discards($0, in: window.scene) }
            IntentPlatform.register(model)
            model.vaultsDidBecomeUnavailable = {
                SpotlightService.remove($0)
                WidgetSnapshots.shared.remove(vaultIDs: $0)
                if case .success(let container) = SharedContainer.url() {
                    SharedLeftovers.remove(of: $0, remembered: model.recents.map(\.id), in: container)
                }
            }
            SpotlightService.reconcile(model)
            await start()
            hasStarted = true
        }
        .sceneState(model: model, isRestoring: $isRestoring)
        .modifier(
            HomeScreenModifier(
                model: model, captures: captures, window: window, isReady: hasStarted && !isRestoring)
        )
        .noteLinks(for: model, isReady: hasStarted && !isRestoring)
        .taskNotifications(for: model)
        .appIconBadge(for: model, hasStarted: hasStarted)
        .widgetSnapshot(for: model, hasStarted: hasStarted)
        .modifier(ShareTakeoverModifier(model: model))
        .modifier(TaskCheckTakeoverModifier(model: model))
        .modifier(IntentTakeoverModifier(model: model))
    }

    private func createVaultIfAsked() {
        if createsVaultNext { isCreatingVault = true }
        createsVaultNext = false
    }

    private func start() async {
        #if DEBUG
        // Automation and screenshots: `-N62OpenVault <folder> [-N62OpenNote <path in vault>]`; `-viewMode editor|preview|split` sets the mode.
        let defaults = UserDefaults.standard
        if let folder = defaults.string(forKey: "N62OpenVault") {
            await model.open(folder: URL(fileURLWithPath: folder, isDirectory: true), remember: false)
            if let note = defaults.string(forKey: "N62OpenNote") { model.session?.reveal(note) }
            return
        }
        #endif
        await model.restoreLastVault()
    }
}

/// Opens a folder chosen in the system picker (`create`: the "New Vault" dialog).
struct ChooseFolder {
    /// "Connect a Vault from a Server" (#1214).
    var connectServer: () -> Void = {}
    let action: (_ create: Bool) -> Void

    func callAsFunction(create: Bool) { action(create) }
}

extension EnvironmentValues {
    /// The theme of the scene (appearance and contrast resolved).
    @Entry var chooseFolder = ChooseFolder { _ in }
}
