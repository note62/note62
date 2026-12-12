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

/// Settings › Vault: the role of the folders of the open vault (docs/01, "Role složek") and the PARA structure.
struct VaultSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let vault = active.service?.vault {
            VaultRolesForm(vault: vault).id(vault.id)
        } else {
            Form {
                Text("Open a vault to set the roles of its folders.").foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .frame(height: 300)
        }
    }
}

private struct VaultRolesForm: View {
    let vault: Vault
    @Environment(\.chrome) private var chrome
    @State private var roles: FolderRoles
    @State private var folders: [String]
    @State private var failure: String?

    init(vault: Vault) {
        self.vault = vault
        _roles = State(initialValue: vault.folderRoles)
        _folders = State(initialValue: Self.topLevelFolders(of: vault))
    }

    var body: some View {
        Form {
            Section {
                ForEach(FolderRole.allCases, id: \.self) { role in
                    LabeledContent(Self.title(role)) {
                        AppPopup(options: options(for: role), selection: binding(for: role))
                    }
                }
            } header: {
                Text("Folder Roles")
            } footer: {
                Text("Folder roles hint")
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
        }
    }

    /// "None" and the folders of the top level (and the folder the role has now, wherever it is).
    private func options(for role: FolderRole) -> [(value: String?, title: Text)] {
        var names = folders
        if let current = roles[role], !names.contains(current) { names.append(current) }
        return [(nil, Text("None"))] + names.map { ($0, Text(verbatim: $0)) }
    }

    private func binding(for role: FolderRole) -> Binding<String?> {
        Binding(
            get: { roles[role] },
            set: { choice in
                do {
                    try vault.setFolderRole(role, to: choice)
                    failure = nil
                } catch VaultError.alreadyExists {
                    failure = String(localized: "That folder already has another role.")
                } catch {
                    failure = String(localized: "The role could not be set: \(error.localizedDescription)")
                }
                roles = vault.folderRoles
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
    }

    /// The folders at the root of the vault: no hidden ones and no links.
    private static func topLevelFolders(of vault: Vault) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: vault.rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.filter {
            let values = try? $0.resourceValues(forKeys: Set(keys))
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
        .map(\.lastPathComponent)
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
