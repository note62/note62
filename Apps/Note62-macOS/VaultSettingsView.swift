import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

extension ParaFolderNames {
    /// The names of the PARA folders in the language the app runs in (Czech, else English; docs/01).
    static var forApp: ParaFolderNames {
        Bundle.main.preferredLocalizations.first == "cs" ? .czech : .english
    }
}

/// Settings › Folders and Roles (the vault of the window the user was in last).
struct FolderRolesSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let vault = active.service?.vault, let session = active.session {
            VaultRolesForm(vault: vault, session: session) { session.folderRolesDidChange() }.id(vault.id)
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
        .padding(.vertical, 4)
    }
}

/// Settings › Search.
struct SearchSettingsForm: View {
    @AppStorage(SearchSettings.enrichmentKey) private var enrichmentOn = true

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Search by meaning and in images and PDFs", isOn: $enrichmentOn)
            } footer: {
                Text("Search by meaning hint")
            }
        }
        .padding(.vertical, 4)
    }
}

/// The settings of the search that the app and the settings window share.
enum SearchSettings {
    /// On by default: the key is stored only once the user changes it.
    static let enrichmentKey = "searchByMeaning"

    /// Whether the index also gets the vectors of the semantic search and the text of images and PDFs (docs/17). Read
    /// when a vault is opened and again when the setting changes (the open vault follows at once).
    static var enrichment: IndexEnrichment {
        (UserDefaults.standard.object(forKey: enrichmentKey) as? Bool ?? true) ? .system : .none
    }
}

private struct VaultRolesForm: View {
    let vault: Vault
    let session: VaultSession
    /// Called after a role changed: the session follows (the daily folder, the daily note commands).
    let didChange: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var roles: FolderRoles
    @State private var folders: [String]
    @State private var failure: String?
    /// True when the structure block of AGENTS.md no longer matches the roles (#901): an offer, nothing is written alone.
    @State private var structureOutdated = false

    init(vault: Vault, session: VaultSession, didChange: @escaping () -> Void) {
        self.vault = vault
        self.session = session
        self.didChange = didChange
        _roles = State(initialValue: vault.folderRoles)
        _folders = State(initialValue: Self.topLevelFolders(of: vault))
    }

    var body: some View {
        SettingsForm {
            Section {
                ForEach(FolderRole.allCases, id: \.self) { role in
                    LabeledContent(Self.title(role)) {
                        RoleFolderPopup(
                            folders: folders(for: role), allowsDontUse: role == .journal,
                            selection: binding(for: role))
                    }
                }
            } header: {
                Text("Folder Roles")
            } footer: {
                Text("Folder roles hint")
            }
            if structureOutdated {
                Section {
                    HStack {
                        Button("Update AGENTS.md") { refreshStructureBlock() }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        Spacer()
                    }
                } footer: {
                    Text("Structure block outdated hint")
                }
            }
            QuickNoteSection(session: session)
            Section {
                Toggle(
                    "Show attachment folders in the tree",
                    isOn: Binding(get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 })
                )
            } footer: {
                Text("Attachment folders hint")
            }
            Section {
                HStack {
                    Button("Create PARA Structure") { applyTemplate() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    Spacer()
                }
            } footer: {
                Text("PARA hint")
            }
            if let failure {
                Section { Text(failure).foregroundStyle(chrome.dangerText) }
            }
        }
        .padding(.vertical, 4)
        .onAppear { structureOutdated = AgentVaultStructure.status(in: vault) == .outdated }
    }

    /// Rewrites the structure block after the owner agreed by pressing the button.
    private func refreshStructureBlock() {
        do {
            try AgentVaultStructure.refresh(in: vault)
            failure = nil
        } catch {
            failure = String(localized: "AGENTS.md could not be updated: \(error.localizedDescription)")
        }
        structureOutdated = AgentVaultStructure.status(in: vault) == .outdated
    }

    private static func title(_ role: FolderRole) -> LocalizedStringKey {
        switch role {
        case .inbox: "Inbox"
        case .projects: "Projects"
        case .areas: "Areas"
        case .resources: "Resources"
        case .archive: "Archive"
        case .journal: "Journal"
        }
    }

    /// The folders of the top level that can have a role (and the folder the role has now, wherever it is).
    private func folders(for role: FolderRole) -> [String] {
        var names = folders
        if let current = roles[role], !names.contains(current) { names.append(current) }
        return names
    }

    private func binding(for role: FolderRole) -> Binding<RoleChoice> {
        Binding(
            get: { roles.isUnused(role) ? .dontUse : (roles[role].map { .folder($0) } ?? .notAssigned) },
            set: { choice in
                do {
                    switch choice {
                    case .notAssigned:
                        try vault.setFolderRole(role, unused: false)
                        try vault.setFolderRole(role, to: nil)
                    case .dontUse: try vault.setFolderRole(role, unused: true)
                    case .folder(let path): try vault.setFolderRole(role, to: path)
                    }
                    failure = nil
                } catch VaultError.alreadyExists {
                    failure = String(localized: "That folder already has another role.")
                } catch {
                    failure = String(localized: "The role could not be set: \(error.localizedDescription)")
                }
                roles = vault.folderRoles
                structureOutdated = AgentVaultStructure.status(in: vault) == .outdated
                didChange()
            })
    }

    private func applyTemplate() {
        do {
            try vault.applyParaTemplate(names: .forApp)
            failure = nil
        } catch {
            failure = String(localized: "The structure could not be created: \(error.localizedDescription)")
        }
        roles = vault.folderRoles
        folders = Self.topLevelFolders(of: vault)
        structureOutdated = AgentVaultStructure.status(in: vault) == .outdated
        didChange()
    }

    private static func topLevelFolders(of vault: Vault) -> [String] { RoleFolderChoices.topLevelFolders(of: vault) }
}

/// What a role can be set to: nothing yet (the default applies), "Don't use" (Journal only) or a folder.
enum RoleChoice: Hashable {
    case notAssigned
    case dontUse
    case folder(String)
}

/// The choice of the folder of a role as a button with a menu in the one style of the app (`AppButtonStyle`): the
/// choices that are not folders ("Not assigned", "Don't use") come first, set apart by a line from the folders,
/// which have the icon of a folder.
struct RoleFolderPopup: View {
    let folders: [String]
    let allowsDontUse: Bool
    @Binding var selection: RoleChoice
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            choice(.notAssigned) { Text("Not assigned").italic() }
            if allowsDontUse { choice(.dontUse) { Text("Don’t use").italic() } }
            Divider()
            ForEach(folders, id: \.self) { name in
                choice(.folder(name)) { Label(name, icon: .folder) }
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
        case .folder(let name): Label(name, icon: .folder)
        }
    }
}
