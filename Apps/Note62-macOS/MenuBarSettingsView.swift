import SharedUI
import SwiftUI
import ThemeKit

/// Settings › Menu Bar: the start at login and everything about the icon in the menu bar (docs/09). With the icon off the parts that need it
/// are disabled, not hidden.
struct MenuBarSettingsView: View {
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    @Environment(ActiveSync.self) private var active
    @AppStorage(CaptureDesk.iconEnabledKey) private var iconEnabled = CaptureDesk.iconEnabledByDefault
    @AppStorage(TaskBadgeSettings.menuBarKey) private var badge = TaskBadgeSettings.menuBarByDefault
    @AppStorage(CaptureDesk.targetKey) private var captureTarget = CaptureDesk.Target.capture.rawValue

    var body: some View {
        // Daily notes can be off (the folder role "Journal" is unused): then the desk keeps the quick note.
        let dailyNotes = MenuBarController.shared.dailyNotesAvailable
        SettingsForm {
            LoginItemSection(model: LoginItem.model)
                .environment(\.themePalette, chrome)
            Section {
                Toggle("Show Icon in the Menu Bar", isOn: $iconEnabled)
                marks
                Toggle("Badge on the menu bar icon", isOn: $badge)
                    .disabled(!iconEnabled)
                if dailyNotes {
                    LabeledContent("Menu Bar Window Writes To") {
                        AppPopup(
                            options: [
                                (CaptureDesk.Target.capture.rawValue, Text("Quick Note")),
                                (CaptureDesk.Target.dailyNote.rawValue, Text("Today’s Note")),
                            ], selection: $captureTarget)
                    }
                    .disabled(!iconEnabled)
                }
            } header: {
                Text("Menu Bar Icon")
            } footer: {
                Text(
                    """
                    The icon opens a small window for quick notes. While it is on, Note62 keeps running after the last \
                    window is closed.
                    """)
            }
            Section {
                MenuWindowPartToggle(part: .search, title: "Search")
                MenuWindowPartToggle(part: .note, title: "Note")
                MenuWindowPartToggle(part: .tasks, title: "Tasks for Today")
                MenuWindowPartToggle(part: .favorites, title: "Favorites")
                MenuWindowPartToggle(part: .recents, title: "Recent Notes")
            } header: {
                Text("Parts of the Window")
            }
            .disabled(!iconEnabled)
            quickNote
            Section {
                ShortcutRecorder(action: .quickNote, title: "Open Quick Note Window")
                ShortcutRecorder(action: .newTask, title: "New Task")
                ShortcutRecorder(action: .newNote, title: "New Note")
                ShortcutRecorder(action: .today, title: "Today’s Note")
                    .disabled(!dailyNotes)
                ShortcutRecorder(action: .search, title: "Search")
                if !dailyNotes {
                    Text("Daily notes are off in this vault.").foregroundStyle(chrome.muted)
                }
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("These shortcuts work from any app while the icon is shown.")
            }
            .disabled(!iconEnabled)
        }
        .safeAreaPadding(.vertical, 4)
    }

    /// The mark of the icon (#927), a template image.
    private var marks: some View {
        LazyVGrid(
            columns: SelectionCardGrid.columns(SelectionCardGrid.menuBarIcon, spacing: 12), alignment: .leading,
            spacing: 12
        ) {
            ForEach(MenuBarIconStyle.gridOrder) { style in
                SelectionCard(
                    title: nil,
                    isSelected: iconEnabled && appearance.isSelected(menuBarIcon: style),
                    previewHeight: SelectionCardGrid.menuBarIcon.previewHeight,
                    width: SelectionCardGrid.menuBarIcon.width
                ) {
                    appearance.setMenuBarIcon(style)
                } preview: {
                    Image(nsImage: MenuBarIcon.image(style))
                        .renderingMode(.template)
                        .foregroundStyle(chrome.text)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(chrome.background)
                }
                .help(Text(style.title))
                .accessibilityLabel(Text(style.title))
            }
        }
        .disabled(!iconEnabled)
        .opacity(iconEnabled ? 1 : 0.5)
    }

    /// The quick note is a setting of the vault, so the section names it.
    @ViewBuilder private var quickNote: some View {
        if let session = active.session {
            QuickNoteSection(session: session, header: Text("Quick Note in the Vault “\(session.vault.name)”"))
                .id(session.vault.id)
                .disabled(!iconEnabled)
        } else {
            Section {
                Text("Open a vault to choose its quick note.").foregroundStyle(chrome.muted)
            } header: {
                Text("Quick Note")
            }
        }
    }
}

/// The switch of one part of the window of the icon (#1303).
private struct MenuWindowPartToggle: View {
    let title: LocalizedStringKey
    @AppStorage private var isOn: Bool

    init(part: MenuWindow.Part, title: LocalizedStringKey) {
        self.title = title
        _isOn = AppStorage(wrappedValue: MenuWindow.Part.isEnabledByDefault, part.storageKey)
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
    }
}
