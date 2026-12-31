import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Settings › Folders and Roles (the vault of the window the user was in last).
struct FolderRolesSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let vault = active.service?.vault, let session = active.session {
            VaultRolesForm(vault: vault, session: session).id(vault.id)
        } else {
            SettingsForm {
                Text("Open a vault to set the roles of its folders.").foregroundStyle(.secondary)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// Settings › Home Page.
struct HomePageSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        SettingsForm {
            if let session = active.session {
                HomePageSection(session: session).id(session.vault.id)
            } else {
                Text("Open a vault to set its home page.").foregroundStyle(.secondary)
            }
        }
        .safeAreaPadding(.vertical, 4)
    }
}

/// Settings › Search.
struct SearchSettingsForm: View {
    @AppStorage(SearchSettings.enrichmentKey) private var enrichmentOn = true

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Search by meaning", isOn: $enrichmentOn)
            } footer: {
                Text("Search by meaning hint")
            }
        }
        .safeAreaPadding(.vertical, 4)
    }
}

/// The settings of the search that the app and the settings window share.
enum SearchSettings {
    /// On by default: the key is stored only once the user changes it.
    static let enrichmentKey = "searchByMeaning"

    /// On by default too (Settings › Attachments, #907, ``AttachmentSearchPreference``).
    static let attachmentsKey = AttachmentSearchPreference.key

    /// Whether the index also gets the vectors of the semantic search (docs/17). Read when a vault is opened and again
    /// when the setting changes (the open vault follows at once).
    static var enrichment: IndexEnrichment {
        (UserDefaults.standard.object(forKey: enrichmentKey) as? Bool ?? true) ? .system : .none
    }

    /// Whether the index also gets the text of images and PDFs (docs/17), read like enrichment.
    static var readsAttachments: Bool { AttachmentSearchPreference.isOn() }
}

private struct VaultRolesForm: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var model: FolderRolesModel

    init(vault: Vault, session: VaultSession) {
        self.session = session
        _model = State(initialValue: FolderRolesModel(vault: vault) { session.folderRolesDidChange() })
    }

    var body: some View {
        SettingsForm {
            Section {
                ForEach(FolderRole.allCases, id: \.self) { role in
                    LabeledContent(Self.title(role)) {
                        RoleFolderPopup(
                            folders: model.folders(for: role), allowsNone: model.canBeUnassigned(role),
                            allowsDontUse: role == .journal,
                            icon: session.folderIcon, selection: binding(for: role))
                    }
                }
            } header: {
                Text("Folder Roles")
            } footer: {
                Text("Folder roles hint")
            }
            TemplateSettingsSection(session: session)
            if model.structureOutdated {
                Section {
                    HStack {
                        Button("Update AGENTS.md") { model.refreshStructureBlock() }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        Spacer()
                    }
                } footer: {
                    Text("Structure block outdated hint")
                }
            }
            Section {
                HStack {
                    Button("Create PARA Structure") { model.createParaStructure() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    Spacer()
                }
            } footer: {
                Text("PARA hint")
            }
            if let failure = model.failure {
                Section { Text(failure).foregroundStyle(chrome.dangerText) }
            }
        }
        .safeAreaPadding(.vertical, 4)
        .onAppear { model.reload() }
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

    private func binding(for role: FolderRole) -> Binding<RoleChoice> {
        Binding(get: { model.choice(for: role) }, set: { model.set($0, for: role) })
    }
}

/// The choice of the folder of a role as a button with a menu in the one style of the app (`AppButtonStyle`): the
/// choices that are not folders ("Not assigned", "Don't use") come first, set apart by a line from the folders,
/// which have the icon of the tree.
struct RoleFolderPopup: View {
    let folders: [String]
    let allowsNone: Bool
    let allowsDontUse: Bool
    let icon: @MainActor (String) -> AppIcon
    @Binding var selection: RoleChoice
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            if allowsNone { choice(.notAssigned) { Text("Not assigned").italic() } }
            if allowsDontUse { choice(.dontUse) { Text("Don’t use").italic() } }
            if allowsNone || allowsDontUse { Divider() }
            ForEach(folders, id: \.self) { name in
                choice(.folder(name)) { Label(name, icon: icon(name)) }
            }
        } label: {
            HStack(spacing: 6) {
                current.lineLimit(1)
                AppIconView(.chevronsUpDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .fixedSize()
    }

    /// An item of the menu: a toggle, so the system draws the check in the column all the items share (as `AppPopup`).
    private func choice<Content: View>(_ value: RoleChoice, @ViewBuilder label: () -> Content) -> some View {
        Toggle(isOn: Binding(get: { selection == value }, set: { _ in selection = value }), label: label)
    }

    @ViewBuilder private var current: some View {
        switch selection {
        case .notAssigned: Text("Not assigned").italic().foregroundStyle(chrome.muted)
        case .dontUse: Text("Don’t use").italic().foregroundStyle(chrome.muted)
        case .folder(let name): Label(name, icon: icon(name))
        }
    }
}

/// The folder of the templates and the template of the daily notes (docs/03).
private struct TemplateSettingsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var failure: String?

    var body: some View {
        Section {
            LabeledContent("Templates folder") {
                AppPopup(
                    options: session.templateFolderChoices.map { ($0, Text(verbatim: $0)) },
                    selection: binding(session.settings.templatesFolder, session.setTemplatesFolder))
            }
            LabeledContent("Daily note template") {
                AppPopup(
                    options: [("", Text("None"))] + session.templates.map { ($0.path, Text(verbatim: $0.name)) },
                    selection: binding(session.dailyTemplatePath, session.setDailyTemplate))
            }
            if let failure { Text(failure).foregroundStyle(chrome.dangerText) }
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
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            })
    }
}
