import Observation
import SharedUI
import SwiftUI
import UIKit

/// What the menu of the hardware keyboard (⌘ held on the iPad) asks of the window the user is in: which shortcuts
/// work now and what they do. The vault view of the window publishes it as a focused scene value.
struct TabletScene {
    let context: TabletShortcutContext
    let perform: (TabletShortcut) -> Void
    /// The templates of the vault, offered next to "New Note".
    let templates: [TemplateItem]
    let newFromTemplate: (TemplateItem) -> Void
    /// Whether the open note is a favorite: the menu then offers to remove it.
    let isFavorite: Bool
    /// Whether the column beside the note is hidden: the menu then offers to show it.
    let isColumnHidden: Bool
}

extension FocusedValues {
    @Entry var tabletScene: TabletScene?
}

/// The shortcuts of the iPad, in the menu that ⌘ shows. The list of keys is `TabletShortcut` (the Mac's keys); the
/// formatting shortcuts come from the editor itself.
struct TabletCommands: Commands {
    @FocusedValue(\.tabletScene) private var scene

    var body: some Commands {
        CommandGroup(replacing: .appSettings) { items(.app) }
        CommandGroup(replacing: .newItem) {
            items(.file)
            TemplateMenu(templates: scene?.templates ?? []) { scene?.newFromTemplate($0) }
        }
        CommandGroup(after: .toolbar) { items(.view) }
        CommandMenu("Go") { items(.go) }
    }

    @ViewBuilder private func items(_ group: TabletShortcut.Group) -> some View {
        ForEach(TabletShortcut.allCases.filter { $0.group == group }) { shortcut in
            Button(title(of: shortcut)) { scene?.perform(shortcut) }
                .keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
                .disabled(scene?.context.isEnabled(shortcut) != true)
        }
    }

    private func title(of shortcut: TabletShortcut) -> LocalizedStringKey {
        if shortcut == .favorite && scene?.isFavorite == true { return "Remove from Favorites" }
        if shortcut == .toggleSidebar && scene?.isColumnHidden == true { return "Show Sidebar" }
        return shortcut.title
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
        case .previousDay: "Previous Day"
        case .nextDay: "Next Day"
        case .openVault: "Open Vault…"
        case .favorite: "Add to Favorites"
        case .archive: "Move to Archive"
        case .lockAll: "Lock Notes"
        case .agent: "Agent"
        case .settings: "Settings…"
        case .print: "Print…"
        case .attachment: "Attachment…"
        case .outline: "Outline"
        case .links: "Links"
        case .properties: "Properties and Information…"
        case .toggleSidebar: "Hide Sidebar"
        }
    }

    var keyEquivalent: KeyEquivalent {
        switch chord.key {
        case "left": .leftArrow
        case "right": .rightArrow
        default: KeyEquivalent(chord.key.first ?? " ")
        }
    }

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

    /// Closes the window `handle` belongs to: the one a command was given in, not just any active one (two windows
    /// side by side are both active).
    static func close(_ handle: WindowHandle) {
        guard let session = handle.scene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
    }
}

/// The window scene of a window, found from its own view hierarchy (`WindowSceneReader`).
/// Observable: what waits for the window of a scene looks again when the view has found it.
@MainActor
@Observable
final class WindowHandle {
    weak var scene: UIWindowScene?
}

/// Records the window scene that its view is in.
struct WindowSceneReader: UIViewRepresentable {
    let handle: WindowHandle

    func makeUIView(context: Context) -> SceneView {
        let view = SceneView()
        view.isUserInteractionEnabled = false
        view.handle = handle
        return view
    }

    func updateUIView(_ view: SceneView, context: Context) { view.handle = handle }

    final class SceneView: UIView {
        var handle: WindowHandle?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            handle?.scene = window?.windowScene
        }
    }
}
