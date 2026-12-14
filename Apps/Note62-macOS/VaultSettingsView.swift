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

/// Settings › Vault: split into parts (`VaultSettingsSection`) behind a switch, so that each part fits the window.
/// The part shown last is remembered.
struct VaultSettingsView: View {
    @Environment(ActiveSync.self) private var active
    @AppStorage(VaultSettingsSection.storageKey) private var storedSection = VaultSettingsSection.default.rawValue

    private var section: Binding<VaultSettingsSection> {
        Binding(
            get: { VaultSettingsSection(stored: storedSection) },
            set: { storedSection = $0.rawValue })
    }

    var body: some View {
        VStack(spacing: 0) {
            AppSegmentedControl(
                options: VaultSettingsSection.allCases.map { ($0, Text($0.title)) },
                selection: section
            )
            .padding(.top, 12)
            .padding(.bottom, 4)
            switch section.wrappedValue {
            case .roles: rolesPart
            case .search: SearchSettingsForm()
            }
        }
    }

    @ViewBuilder private var rolesPart: some View {
        if let vault = active.service?.vault, let session = active.session {
            VaultRolesForm(vault: vault, session: session) { session.folderRolesDidChange() }.id(vault.id)
        } else {
            Form {
                Text("Open a vault to set the roles of its folders.").foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .frame(maxHeight: .infinity)
        }
    }
}

extension VaultSettingsSection {
    /// The name of the part on the switch.
    var title: LocalizedStringKey {
        switch self {
        case .roles: "Folder Roles"
        case .search: "Search"
        }
    }
}

/// The search part of Settings › Vault.
private struct SearchSettingsForm: View {
    @AppStorage(SearchSettings.enrichmentKey) private var enrichmentOn = true

    var body: some View {
        Form {
            Section {
                Toggle("Search by meaning and in images and PDFs", isOn: $enrichmentOn)
            } footer: {
                Text("Search by meaning hint")
            }
        }
        .formStyle(.grouped)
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

    init(vault: Vault, session: VaultSession, didChange: @escaping () -> Void) {
        self.vault = vault
        self.session = session
        self.didChange = didChange
        _roles = State(initialValue: vault.folderRoles)
        _folders = State(initialValue: Self.topLevelFolders(of: vault))
    }

    var body: some View {
        Form {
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
            HomePageSection(session: session)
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
        .formStyle(.grouped)
        .padding(.vertical, 4)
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
            Picker("", selection: $selection) {
                Text("Not assigned").italic().tag(RoleChoice.notAssigned)
                if allowsDontUse { Text("Don’t use").italic().tag(RoleChoice.dontUse) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Picker("", selection: $selection) {
                ForEach(folders, id: \.self) { name in
                    Label(name, systemImage: "folder").tag(RoleChoice.folder(name))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                current.lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .fixedSize()
    }

    @ViewBuilder private var current: some View {
        switch selection {
        case .notAssigned: Text("Not assigned").italic().foregroundStyle(chrome.muted)
        case .dontUse: Text("Don’t use").italic().foregroundStyle(chrome.muted)
        case .folder(let name): Label(name, systemImage: "folder")
        }
    }
}
