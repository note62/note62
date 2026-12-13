import SharedUI
import SwiftUI

/// Keeps what the window shows (the vault and the note) with the scene, so a restart brings back every window with
/// its own note, and picks up the note a new window was opened for (`NoteWindows.open`). The decisions are
/// `SceneRestoration`. Every window has a session of its own, the same as the windows of the Mac, so a closed window
/// stops its session.
struct SceneState: ViewModifier {
    let model: AppModel
    @SceneStorage("scene.vault") private var storedVault = ""
    @SceneStorage("scene.note") private var storedNote = ""
    @State private var pending: SceneRestoration?
    @State private var loaded = false
    @State private var switched = false

    /// Everything the next step depends on.
    private struct Progress: Equatable {
        var session: ObjectIdentifier?
        var isLoading: Bool
        var isOpening: Bool
        var pending: SceneRestoration?
    }

    private var progress: Progress {
        let session = model.session
        let opening: Bool
        if case .opening = model.phase { opening = true } else { opening = false }
        return Progress(
            session: session.map(ObjectIdentifier.init), isLoading: session?.isLoading ?? false, isOpening: opening,
            pending: pending)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !loaded else { return }
                loaded = true
                // The window of a new activity has no stored state yet; the activity may also arrive first.
                if pending == nil { pending = SceneRestoration(storedVault: storedVault, storedNote: storedNote) }
            }
            .onContinueUserActivity(SceneRestoration.activityType) { activity in
                switched = false
                pending = SceneRestoration(userInfo: activity.userInfo)
            }
            .onChange(of: progress, initial: true) { advance() }
            .onChange(of: model.session?.openNotePath) { record() }
            .onChange(of: model.session.map(ObjectIdentifier.init)) { record() }
            .onDisappear { model.shutdown() }
    }

    private func advance() {
        guard let wanted = pending else { return }
        let session = model.session
        let step = wanted.step(
            openVault: session?.vault.id, isOpening: progress.isOpening || progress.isLoading,
            knownVaults: Set(model.recents.map(\.id)), alreadySwitched: switched,
            noteExists: { session?.root.item(at: $0)?.kind == .note })
        switch step {
        case .wait:
            break
        case .done:
            pending = nil
            record()
        case .openNote(let path):
            pending = nil
            session?.open(path)
            record()
        case .switchVault(let id):
            switched = true
            if let recent = model.recents.first(where: { $0.id == id }) { Task { await model.open(recent: recent) } }
        }
    }

    /// The state the window is in now; nothing is stored while the stored state still has to be restored.
    private func record() {
        guard pending == nil, loaded else { return }
        guard let session = model.session else {
            storedVault = ""
            storedNote = ""
            return
        }
        let stored = SceneRestoration(vaultID: session.vault.id, notePath: session.openNotePath).stored
        storedVault = stored.vault
        storedNote = stored.note
    }
}

extension View {
    func sceneState(model: AppModel) -> some View { modifier(SceneState(model: model)) }
}
