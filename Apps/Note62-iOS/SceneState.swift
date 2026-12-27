import CoreSpotlight
import SharedUI
import SwiftUI

/// Keeps what the window shows (the vault and the note) with the scene, so a restart brings back every window with
/// its own note, and picks up the note a new window was opened for (`NoteWindows.open`). The decisions are
/// `SceneRestoration`. Every window has a session of its own, the same as the windows of the Mac, so a closed window
/// stops its session.
struct SceneState: ViewModifier {
    let model: AppModel
    /// Whether the window still has a note to bring back.
    @Binding var isRestoring: Bool
    @SceneStorage("scene.vault") private var storedVault = ""
    @SceneStorage("scene.note") private var storedNote = ""
    /// Written by `VaultView`, which knows the place on screen.
    @SceneStorage("scene.place") private var storedPlace = ""
    @State private var pending: SceneRestoration?
    @State private var loaded = false
    @State private var switched = false
    @Environment(TaskNotificationService.self) private var notifications
    @Environment(\.scenePhase) private var scenePhase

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
                if pending == nil {
                    pending = SceneRestoration(
                        storedVault: storedVault, storedNote: storedNote, storedPlace: storedPlace)
                }
                isRestoring = pending != nil
            }
            .onContinueUserActivity(SceneRestoration.activityType) { activity in
                switched = false
                pending = SceneRestoration(userInfo: activity.userInfo)
            }
            // A tap on a note in Spotlight: the same path as a restored window (the vault is switched when needed).
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                    let target = SpotlightIdentifier.parse(id)
                else { return }
                switched = false
                pending = SceneRestoration(vaultID: target.vault, notePath: target.path)
            }
            .onChange(of: progress, initial: true) { advance() }
            // A note that something else opened (a click on a notification) is not replaced by the restored one.
            .onReceive(NotificationCenter.default.publisher(for: SceneOpenedNotes.notification)) { opened in
                if let session = model.session, opened.object as? VaultSession === session { pending = nil }
            }
            .onChange(of: pending == nil) { isRestoring = pending != nil }
            .onChange(of: model.session?.openNotePath) { record() }
            .onChange(of: model.session.map(ObjectIdentifier.init)) {
                // Another vault starts at Notes; a restored window keeps what it was told.
                if pending == nil { storedPlace = "" }
                record()
            }
            .onDisappear {
                model.shutdown()
                SpotlightService.windowClosed()
            }
    }

    private func advance() {
        guard let wanted = pending else { return }
        // The window on the screen is the one that shows the note of a notification: it restores nothing over it.
        if scenePhase == .active, notifications.hasWaitingOpen {
            pending = nil
            return
        }
        let session = model.session
        let step = wanted.step(
            openVault: session?.vault.id, isOpening: progress.isOpening || progress.isLoading,
            knownVaults: Set(model.recents.map(\.id)), alreadySwitched: switched,
            noteExists: { session?.root.item(at: $0)?.opensInEditor == true })
        switch step {
        case .wait:
            break
        case .done:
            pending = nil
            if let session, let place = wanted.place, session.vault.id == wanted.vaultID {
                SceneOpenedNotes.announce(session, place: place)
            }
            record()
        case .openNote(let path):
            pending = nil
            session?.open(path)
            if let session { SceneOpenedNotes.announce(session, place: wanted.place) }
            record()
        case .switchVault(let id):
            switched = true
            if let recent = model.recents.first(where: { $0.id == id }) {
                Task {
                    await model.open(recent: recent)
                    // A switch the person declined (unsaved text) changes nothing that would call `advance()`: the
                    // restoration ends here.
                    if model.session != nil, model.session?.vault.id != id, !model.isOpening, pending?.vaultID == id {
                        pending = nil
                        record()
                    }
                }
            }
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
    func sceneState(model: AppModel, isRestoring: Binding<Bool>) -> some View {
        modifier(SceneState(model: model, isRestoring: isRestoring))
    }
}

/// A note the window opened by itself (a restored window, a window opened for a note): in a narrow window the
/// navigation has to show the note, not the list of folders. `VaultView` takes the announcement (it may not exist
/// yet when the note is opened, so it is also kept until it is taken).
@MainActor
enum SceneOpenedNotes {
    private static var pending: Set<ObjectIdentifier> = []

    static let notification = Notification.Name("com.note62.app.sceneOpenedNote")

    private static var places: [ObjectIdentifier: AppPlace] = [:]

    /// - Parameter place: the place a restored window was in; the narrow window shows it instead of the note.
    static func announce(_ session: VaultSession, place: AppPlace? = nil) {
        places[ObjectIdentifier(session)] = place
        pending.insert(ObjectIdentifier(session))
        NotificationCenter.default.post(name: notification, object: session)
    }

    static func takePlace(_ session: VaultSession) -> AppPlace? {
        places.removeValue(forKey: ObjectIdentifier(session))
    }

    /// Whether a note was opened for the session since the last call.
    static func take(_ session: VaultSession) -> Bool {
        pending.remove(ObjectIdentifier(session)) != nil
    }
}
