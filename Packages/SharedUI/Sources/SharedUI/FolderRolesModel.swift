import AgentKit
import Foundation
import Observation
import VaultKit

extension ParaFolderNames {
    /// The names of the PARA folders in the language the app runs in (Czech, else English; docs/01).
    public static var forApp: ParaFolderNames {
        Bundle.main.preferredLocalizations.first == "cs" ? .czech : .english
    }
}

/// What a role can be set to: nothing yet (the default applies), "Don't use" (Journal only) or a folder.
public enum RoleChoice: Hashable, Sendable {
    case notAssigned
    case dontUse
    case folder(String)
}

/// Settings › Folders and Roles of one vault, shared by the Mac and the iOS app: what each role is set to, the folders
/// it can be given, saving a role, "Create PARA Structure" and the offer to rewrite the structure block of `AGENTS.md`.
/// Every failure (a vault whose settings cannot be written, too) is a text for the person.
@MainActor
@Observable
public final class FolderRolesModel {
    public private(set) var roles: FolderRoles
    public private(set) var failure: String?
    /// True when the structure block of AGENTS.md no longer matches the roles (#901): an offer, nothing is written alone.
    public private(set) var structureOutdated = false
    private var topLevel: [String]
    @ObservationIgnored private let vault: Vault
    /// Called after the roles changed: the session follows (the daily folder, the daily note commands).
    @ObservationIgnored private let didChange: () -> Void

    public init(vault: Vault, didChange: @escaping () -> Void) {
        self.vault = vault
        self.didChange = didChange
        roles = vault.folderRoles
        topLevel = RoleFolderChoices.topLevelFolders(of: vault)
    }

    /// Reads what changed since the model was made (another window, a synchronization).
    public func reload() {
        roles = vault.folderRoles
        topLevel = RoleFolderChoices.topLevelFolders(of: vault)
        updateStructureOffer()
    }

    /// The folders of the top level that can have a role (and the folder the role has now, wherever it is).
    public func folders(for role: FolderRole) -> [String] {
        var names = topLevel
        if let current = roles[role], !names.contains(current) { names.append(current) }
        return names
    }

    public func choice(for role: FolderRole) -> RoleChoice {
        roles.isUnused(role) ? .dontUse : (roles[role].map { .folder($0) } ?? .notAssigned)
    }

    public func set(_ choice: RoleChoice, for role: FolderRole) {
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
        updateStructureOffer()
        didChange()
    }

    public func createParaStructure(names: ParaFolderNames = .forApp) {
        do {
            try vault.applyParaTemplate(names: names)
            failure = nil
        } catch {
            failure = String(localized: "The structure could not be created: \(error.localizedDescription)")
        }
        reload()
        didChange()
    }

    /// Rewrites the structure block after the owner agreed by pressing the button.
    public func refreshStructureBlock() {
        do {
            try AgentVaultStructure.refresh(in: vault)
            failure = nil
        } catch {
            failure = String(localized: "AGENTS.md could not be updated: \(error.localizedDescription)")
        }
        updateStructureOffer()
    }

    private func updateStructureOffer() {
        structureOutdated = AgentVaultStructure.status(in: vault) == .outdated
    }
}
