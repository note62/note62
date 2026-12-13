import SharedUI
import SwiftUI
import UIKit

/// What the menu of the hardware keyboard (⌘ held on the iPad) asks of the window the user is in: which shortcuts
/// work now and what they do. The vault view of the window publishes it as a focused scene value.
struct TabletScene {
    let context: TabletShortcutContext
    let perform: (TabletShortcut) -> Void
}

extension FocusedValues {
    @Entry var tabletScene: TabletScene?
}

/// The shortcuts of the iPad, in the menu that ⌘ shows. The list of keys is `TabletShortcut` (the Mac's keys); the
/// formatting shortcuts come from the editor itself.
struct TabletCommands: Commands {
    @FocusedValue(\.tabletScene) private var scene

    var body: some Commands {
        CommandGroup(replacing: .newItem) { items(.file) }
        CommandGroup(after: .toolbar) { items(.view) }
        CommandMenu("Go") { items(.go) }
    }

    @ViewBuilder private func items(_ group: TabletShortcut.Group) -> some View {
        ForEach(TabletShortcut.allCases.filter { $0.group == group }) { shortcut in
            Button(shortcut.title) { scene?.perform(shortcut) }
                .keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
                .disabled(scene?.context.isEnabled(shortcut) != true)
        }
    }
}

extension TabletShortcut {
    var title: LocalizedStringKey {
        switch self {
        case .newNote: "New Note"
        case .newWindow: "New Window"
        case .openNoteInNewWindow: "Open Note in New Window"
        case .quickOpen: "Quick Open…"
        case .search: "Search in Vault…"
        case .closeWindow: "Close Window"
        case .editorPreview: "Editor / Preview"
        case .sideBySide: "Editor / Side by Side"
        case .back: "Back"
        case .forward: "Forward"
        case .today: "Today"
        }
    }

    var keyEquivalent: KeyEquivalent { KeyEquivalent(chord.key.first ?? " ") }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if chord.modifiers.contains(.command) { result.insert(.command) }
        if chord.modifiers.contains(.shift) { result.insert(.shift) }
        if chord.modifiers.contains(.option) { result.insert(.option) }
        if chord.modifiers.contains(.control) { result.insert(.control) }
        return result
    }
}

/// The windows (scenes) of the app: every window shows one note of a vault.
@MainActor
enum NoteWindows {
    /// Whether the device has windows of its own (the iPad; the phone has one).
    static var isAvailable: Bool { UIApplication.shared.supportsMultipleScenes }

    static var count: Int { UIApplication.shared.openSessions.count }

    /// Opens a new window with `state` (the vault and the note), which the window picks up as the activity.
    static func open(_ state: SceneRestoration) {
        guard isAvailable else { return }
        let activity = NSUserActivity(activityType: SceneRestoration.activityType)
        activity.userInfo = state.userInfo
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil) { _ in }
    }

    /// Closes the window the user is in.
    static func closeCurrent() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil, errorHandler: nil)
    }
}
