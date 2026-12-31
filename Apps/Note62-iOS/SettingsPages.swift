import SharedUI
import SwiftUI
import VaultKit

/// Settings › General: the mode a note opens in.
struct GeneralSettingsPage: View {
    @AppStorage(DefaultViewMode.storageKey) private var defaultMode = DefaultViewMode.lastUsed

    /// Side by side is offered only where there can be room for it: the tablet (`NoteLayoutPolicy` shows the editor in
    /// a narrow window).
    private var choices: [DefaultViewMode] {
        DefaultViewMode.allCases.filter {
            $0 != .split || defaultMode == .split || UIDevice.current.userInterfaceIdiom == .pad
        }
    }

    var body: some View {
        CardForm {
            Section {
                Picker("Open Notes In", selection: $defaultMode) {
                    ForEach(choices) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("The mode a note opens in. “Last Used” keeps the mode you chose most recently.")
            }
        }
        .settingsPage("General")
    }
}

extension DefaultViewMode {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .lastUsed: "Last Used"
        case .editor: "Editor"
        case .split: "Side by Side"
        case .preview: "Preview"
        }
    }
}

/// Settings › Editor.
struct EditorSettingsPage: View {
    @AppStorage(EditorPreferences.strictLineBreaksKey) private var strictLineBreaks = false

    var body: some View {
        CardForm {
            Section {
                Toggle("Strict Line Breaks", isOn: $strictLineBreaks)
            } footer: {
                Text("Strict line breaks hint")
            }
        }
        .settingsPage("Editor")
    }
}

/// Settings › About: the name, the version and the build of the app.
struct AboutSettingsPage: View {
    private let info = AboutInfo(infoDictionary: Bundle.main.infoDictionary)

    var body: some View {
        CardForm {
            Section {
                LabeledContent("Name") { Text(verbatim: "Note62") }
                if let version = info.version {
                    LabeledContent("Version") { Text(verbatim: version) }
                }
                if let build = info.build {
                    LabeledContent("Build") { Text(verbatim: build) }
                }
            } footer: {
                Text(verbatim: info.copyright)
            }
        }
        .settingsPage("About")
    }
}

/// Settings › Folders and Roles, the same roles, choices and texts as on the Mac (`FolderRolesModel`).
struct FolderRolesSettingsPage: View {
    @State private var model: FolderRolesModel
    @Environment(\.themePalette) private var palette
    private let session: VaultSession
    @State private var templateFailure: String?

    init(session: VaultSession) {
        self.session = session
        _model = State(
            initialValue: FolderRolesModel(vault: session.vault) { session.folderRolesDidChange() })
    }

    var body: some View {
        CardForm {
            Section {
                ForEach(FolderRole.allCases, id: \.self) { role in picker(role) }
            } header: {
                Text("Folder Roles")
            } footer: {
                Text("Folder roles hint")
            }
            templates
            if model.structureOutdated {
                Section {
                    ActionButton(title: "Update AGENTS.md") { model.refreshStructureBlock() }
                } footer: {
                    Text("Structure block outdated hint")
                }
            }
            Section {
                ActionButton(title: "Create PARA Structure") { model.createParaStructure() }
            } footer: {
                Text("PARA hint")
            }
            if let failure = model.failure {
                Section { Text(failure).foregroundStyle(palette.dangerText) }
            }
        }
        .settingsPage("Folders and Roles")
        .onAppear { model.reload() }
    }

    /// The folder of the templates and the template of the daily notes (docs/03).
    private var templates: some View {
        Section {
            let folder = binding(session.settings.templatesFolder, session.setTemplatesFolder)
            Picker("Templates folder", selection: folder) {
                ForEach(session.templateFolderChoices, id: \.self) { folderLabel($0).tag($0) }
            }
            Picker("Daily note template", selection: binding(session.dailyTemplatePath, session.setDailyTemplate)) {
                Text("None").tag("")
                ForEach(session.templates) { Text(verbatim: $0.name).tag($0.path) }
            }
            if let templateFailure { Text(templateFailure).foregroundStyle(palette.dangerText) }
        } header: {
            Text("Templates")
        }
    }

    private func binding(_ value: String, _ set: @escaping (String) throws -> Void) -> Binding<String> {
        Binding(
            get: { value },
            set: { new in
                do {
                    try set(new)
                    templateFailure = nil
                } catch {
                    templateFailure = error.localizedDescription
                }
            })
    }

    private func picker(_ role: FolderRole) -> some View {
        Picker(
            Self.title(role),
            selection: Binding(get: { model.choice(for: role) }, set: { model.set($0, for: role) })
        ) {
            if model.canBeUnassigned(role) {
                Text("Not assigned").tag(RoleChoice.notAssigned)
                if role == .journal { Text("Don’t use").tag(RoleChoice.dontUse) }
                Divider()
            }
            ForEach(model.folders(for: role), id: \.self) { name in
                folderLabel(name).tag(RoleChoice.folder(name))
            }
        }
    }

    /// A folder in a picker. The value of the picker draws the icon against the text, without any space: an en space
    /// keeps them apart.
    private func folderLabel(_ path: String) -> some View {
        Label("\u{2002}" + path, icon: session.folderIcon(atPath: path))
    }

    private static func title(_ role: FolderRole) -> LocalizedStringKey {
        switch role {
        case .inbox: "Inbox"
        case .projects: "Projects"
        case .areas: "Areas"
        case .resources: "Resources"
        case .archive: "Archive"
        case .journal: "Daily Notes"
        case .newJournals: "Journals"
        }
    }
}
