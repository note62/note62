import AppKit
import EditorKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Folder picker for opening vaults and the entry to the dialog for creating one. A folder chosen in
/// `NSOpenPanel` comes with security-scoped access, which the app turns into a bookmark.
@MainActor
enum VaultActions {
    static func openExistingFolder(in model: AppModel) {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose a folder with your notes")
        panel.prompt = String(localized: "Open")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.open(folder: url) }
    }

    /// Reveals a vault folder in Finder. A folder that no longer exists is left alone (nothing is created).
    static func showInFinder(_ folder: URL?) {
        guard let folder = folder.flatMap(VaultLocation.existingFolder) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// Shows the "New Vault" dialog of the window (`NewVaultSheet`).
    static func createNewVault(in model: AppModel) {
        model.isCreatingVault = true
    }
}

extension FocusedValues {
    @Entry var sidebarVisible: Binding<Bool>?
    @Entry var appModel: AppModel?
    @Entry var agentPanelVisible: Binding<Bool>?
    /// Opens the browser of the trash of the vault of the window.
    @Entry var showTrash: Binding<Bool>?
    /// The search in the text of the open note (⌘F).
    @Entry var editorFind: EditorFind?
}

struct Note62Commands: Commands {
    let appearance: AppearanceModel
    let activeSync: ActiveSync
    @FocusedValue(\.appModel) private var model
    @FocusedValue(\.agentPanelVisible) private var agentPanelVisible
    @FocusedValue(\.sidebarVisible) private var sidebarVisible
    @FocusedValue(\.showTrash) private var showTrash
    @FocusedValue(\.editorFind) private var editorFind
    @FocusedValue(\.viewMode) private var viewMode
    @FocusedValue(\.overlay) private var overlay
    @FocusedValue(\.inspectorTab) private var inspectorTab
    @FocusedValue(\.noteActions) private var noteActions
    @FocusedValue(\.shownJournalExport) private var journalExport
    @FocusedValue(\.printCommand) private var printCommand
    @FocusedValue(\.lockFlow) private var lockFlow
    @FocusedValue(\.newItem) private var newItem
    @FocusedValue(\.treeItemActions) private var treeActions
    @FocusedValue(\.openNoteActions) private var openNoteActions
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    @Environment(\.openWindow) private var openWindow

    /// What the protection items of the File menu act on: the selected folder, otherwise the open note.
    private struct LockTarget {
        let path: String
        let isFolder: Bool
        let isProtected: Bool
    }

    private var lockTarget: LockTarget? {
        guard lockFlow != nil, let session = model?.session else { return nil }
        if let selection = session.selection, !selection.isEmpty, session.root.item(at: selection)?.isFolder == true {
            return LockTarget(path: selection, isFolder: true, isProtected: false)
        }
        guard let path = session.openNotePath else { return nil }
        return LockTarget(path: path, isFolder: false, isProtected: LockedNoteName.isLocked(VaultPath.name(of: path)))
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                if let session = model?.session { newItem?.wrappedValue = session.newItemModel(.note) }
            }
            .keyboardShortcut("n")
            .disabled(model?.session == nil)
            Button("New Habit…") {
                if let session = model?.session { newItem?.wrappedValue = session.newItemModel(.habit) }
            }
            .disabled(model?.session == nil)
            Menu("New Note from Template") {
                let templates = model?.session?.templates ?? []
                ForEach(templates) { template in
                    Button(template.name) {
                        guard let session = model?.session else { return }
                        newItem?.wrappedValue = session.newItemModel(.template(template.path))
                    }
                }
                if templates.isEmpty { Text("No templates in the Templates folder") }
            }
            .disabled(model?.session == nil)
            Button("New Template…") {
                if let session = model?.session { newItem?.wrappedValue = session.newTemplateModel() }
            }
            .disabled(model?.session == nil)
            Button("Save as Template…") {
                if let session = model?.session, let path = session.openNotePath {
                    newItem?.wrappedValue = session.saveAsTemplateModel(for: path)
                }
            }
            .disabled(model?.session.map { s in s.openNotePath.map(s.canSaveAsTemplate) != true } ?? true)
            Menu("New Diagram") {
                if let session = model?.session {
                    NewDiagramButtons(session: session, newItem: newItem) { session.newNoteFolder }
                }
            }
            .disabled(model?.session == nil)
            Button("New Window") { openWindow(id: WindowID.main) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("New Vault…") {
                if let model { VaultActions.createNewVault(in: model) }
            }
            .disabled(model == nil)
            Button("Open Vault…") {
                if let model { VaultActions.openExistingFolder(in: model) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(model == nil)
            Button("Show Vault in Finder") { VaultActions.showInFinder(model?.session?.vault.rootURL) }
                .disabled(model?.session.map { VaultLocation.existingFolder($0.vault.rootURL) == nil } ?? true)
            Divider()
            Button("Quick Open…") { overlay?.wrappedValue = .quickOpen }
                .keyboardShortcut("o")
                .disabled(overlay == nil)
            Button("Search in Vault…") { overlay?.wrappedValue = .search }
                .keyboardShortcut("k")
                .disabled(overlay == nil)
            Button("Command Palette…") { overlay?.wrappedValue = .commands }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(overlay == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") {
                if let session = model?.session, !session.tabs.isEmpty {
                    session.closeActiveTab()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
            Button("Save") { model?.session?.openNote?.saveNow() }
                .keyboardShortcut("s")
                .disabled(model?.session?.openNote == nil)
            Divider()
            Button("Sync Conflicts…") {
                if let session = model?.session {
                    activeSync.conflictsSession = session
                    openWindow(id: WindowID.conflicts)
                }
            }
            .disabled(model?.session?.sync?.isEnabled != true)
            Button("Trash…") { showTrash?.wrappedValue = true }
                .disabled(showTrash == nil)
            Divider()
            Button("Export as HTML…") { noteActions?.exportHTML() }
                .disabled(noteActions == nil)
            Button("Export as PDF…") { (noteActions?.exportPDF ?? journalExport?.run)?() }
                .disabled(noteActions == nil && journalExport == nil)
            Button("Export as Word…") { noteActions?.exportDOCX() }
                .disabled(noteActions == nil)
            Divider()
            // Archive and Move to Trash for the item selected in the tree (⌘⌫ only there), otherwise the open note (no shortcut: in the editor ⌘⌫ deletes text). Last, in a group of their own.
            let trashActions = (treeActions ?? openNoteActions ?? []).filter { $0.places.contains(.fileMenu) }
            if trashActions.isEmpty {
                Button("Move to Archive") {}.disabled(true)
                Button("Move to Trash") {}.disabled(true)
            } else {
                NoteActionButtons(actions: trashActions, place: .fileMenu)
            }
        }
        CommandGroup(after: .saveItem) {
            Divider()
            if let target = lockTarget {
                if target.isFolder {
                    Button("Protect Folder with Password…") {
                        lockFlow?.wrappedValue = .lock(path: target.path, isFolder: true)
                    }
                    Button("Remove Folder Password Protection…") {
                        lockFlow?.wrappedValue = .unlockForGood(path: target.path, isFolder: true)
                    }
                    .disabled(model?.session?.locks.state != .unlocked)
                } else if target.isProtected {
                    Button("Remove Password Protection…") {
                        lockFlow?.wrappedValue = .unlockForGood(path: target.path, isFolder: false)
                    }
                    .disabled(model?.session?.locks.state != .unlocked)
                } else {
                    Button("Protect with Password…") {
                        lockFlow?.wrappedValue = .lock(path: target.path, isFolder: false)
                    }
                }
            } else {
                Button("Protect with Password…") {}.disabled(true)
            }
            Button("Lock All") { model?.session?.lockNotes() }
                .keyboardShortcut("l")
                .disabled(model?.session?.locks.state != .unlocked)
            Button("Unlock All…") { lockFlow?.wrappedValue = .unlockAll }
                .disabled(model?.session?.locks.state != .locked)
        }
        CommandGroup(after: .textEditing) {
            // What the preview has selected, as its Markdown source; in the editor the selection is Markdown already.
            Button("Copy as Markdown") {
                if noteActions?.copyAsMarkdown() != true {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(noteActions == nil)
            Button("Format JSON") { JSONFormatAction.run(model?.session?.openNote) }
                .disabled(model?.session?.openNote?.canFormatJSON != true)
            Menu("Find") {
                Button("Find…") { editorFind?.open() }
                    .keyboardShortcut("f")
                Button("Find and Replace…") { editorFind?.open(replace: true) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(editorFind?.canReplace != true)
                Button("Find Next") { editorFind?.next() }
                    .keyboardShortcut("g")
                Button("Find Previous") { editorFind?.previous() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .disabled(editorFind == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { printCommand?.run() }
                .keyboardShortcut("p")
                .disabled(printCommand == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Editor / Preview") { viewMode?.wrappedValue = viewMode?.wrappedValue.toggled ?? .editor }
                .keyboardShortcut("e")
                .disabled(viewMode == nil)
            Button("Editor / Side by Side") {
                viewMode?.wrappedValue = viewMode?.wrappedValue.splitToggled ?? .editor
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(viewMode == nil)
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Increase Text Size") { TextSizeControl.apply(.increase) }
                .keyboardShortcut("+")
                .disabled(TextSize.clamped(fontSize) >= TextSize.range.upperBound)
            Button("Decrease Text Size") { TextSizeControl.apply(.decrease) }
                .keyboardShortcut("-")
                .disabled(TextSize.clamped(fontSize) <= TextSize.range.lowerBound)
            Button("Default Text Size") { TextSizeControl.apply(.reset) }
                .keyboardShortcut("0")
                .disabled(TextSize.clamped(fontSize) == TextSize.default)
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Picker(
                "Appearance",
                selection: Binding(get: { appearance.settings.mode }, set: { appearance.setMode($0) })
            ) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            }
        }
        CommandGroup(after: .sidebar) {
            Button(sidebarVisible?.wrappedValue == false ? "Show Sidebar" : "Hide Sidebar") {
                sidebarVisible?.wrappedValue.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(sidebarVisible == nil)
            Button(
                agentPanelVisible?.wrappedValue == true && inspectorTab?.wrappedValue == .agent
                    ? "Hide Agent Panel" : "Show Agent Panel"
            ) {
                if let agentPanelVisible, let inspectorTab {
                    InspectorTab.agent.toggle(visible: agentPanelVisible, current: inspectorTab)
                }
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(agentPanelVisible == nil || inspectorTab == nil)
            Button(
                agentPanelVisible?.wrappedValue == true && inspectorTab?.wrappedValue == .links
                    ? "Hide Links" : "Show Links"
            ) {
                if let agentPanelVisible, let inspectorTab {
                    InspectorTab.links.toggle(visible: agentPanelVisible, current: inspectorTab)
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .disabled(agentPanelVisible == nil || inspectorTab == nil || model?.session?.openNote == nil)
            Button(
                agentPanelVisible?.wrappedValue == true && inspectorTab?.wrappedValue == .outline
                    ? "Hide Outline" : "Show Outline"
            ) {
                if let agentPanelVisible, let inspectorTab {
                    InspectorTab.outline.toggle(visible: agentPanelVisible, current: inspectorTab)
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(agentPanelVisible == nil || inspectorTab == nil || model?.session?.openNote == nil)
            Button(
                agentPanelVisible?.wrappedValue == true && inspectorTab?.wrappedValue == .attachments
                    ? "Hide Attachments" : "Show Attachments"
            ) {
                if let agentPanelVisible, let inspectorTab {
                    InspectorTab.attachments.toggle(visible: agentPanelVisible, current: inspectorTab)
                }
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(agentPanelVisible == nil || inspectorTab == nil || model?.session?.openNote == nil)
            Button(
                agentPanelVisible?.wrappedValue == true && inspectorTab?.wrappedValue == .note
                    ? "Hide Note Details" : "Show Note Details"
            ) {
                if let agentPanelVisible, let inspectorTab {
                    InspectorTab.note.toggle(visible: agentPanelVisible, current: inspectorTab)
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(agentPanelVisible == nil || inspectorTab == nil || model?.session?.openNote == nil)
        }
        insertAndGoMenus
    }

    /// The Insert and Go menus: one value, because a `Commands` body takes at most 10 elements.
    @CommandsBuilder private var insertAndGoMenus: some Commands {
        CommandMenu("Insert") {
            // ⇧⌘U (⇧⌘A is the right panel); only where the editor is shown, not in the preview or a plain text file.
            Button("Attachment…") { model?.session?.openNote?.editor.requestAttachmentPicker() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!AttachmentPicker.isAvailable(in: model?.session, viewMode: viewMode?.wrappedValue))
            Menu("Template") {
                ForEach(model?.session?.templates ?? []) { template in
                    Button(template.name) { model?.session?.openNote?.editor.insertTemplate(template.path) }
                }
                if model?.session?.templates.isEmpty != false { Text("No templates in the Templates folder") }
            }
            .disabled(!AttachmentPicker.isAvailable(in: model?.session, viewMode: viewMode?.wrappedValue))
        }
        CommandMenu("Go") {
            // Without daily notes (the role Journal is "Don't use") the commands and their shortcuts are gone.
            if model?.session?.dailyNoteCommands.isEmpty != true {
                Button("Today") {
                    if let session = model?.session {
                        Task { await DailyNoteCommand.today.performAndReveal(in: session) }
                    }
                }
                .keyboardShortcut("d")
                .disabled(model?.session == nil)
                Button("Previous Day") {
                    if let session = model?.session {
                        Task { await DailyNoteCommand.previousDay.performAndReveal(in: session) }
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(model?.session == nil)
                Button("Next Day") {
                    if let session = model?.session {
                        Task { await DailyNoteCommand.nextDay.performAndReveal(in: session) }
                    }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(model?.session == nil)
                Divider()
            }
            Button("Back") { model?.session?.goBack() }
                .keyboardShortcut("[")
                .disabled(model?.session?.canGoBack != true)
            Button("Forward") { model?.session?.goForward() }
                .keyboardShortcut("]")
                .disabled(model?.session?.canGoForward != true)
            Divider()
            Button("Next Tab") { model?.session?.nextTab() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled((model?.session?.tabs.count ?? 0) < 2)
            Button("Previous Tab") { model?.session?.previousTab() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled((model?.session?.tabs.count ?? 0) < 2)
        }
    }
}
