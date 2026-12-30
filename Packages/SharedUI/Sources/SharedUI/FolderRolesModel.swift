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
    /// The folder of new journals as it is now, the choice or the default.
    private var newJournals = Vault.defaultNewJournalsFolder
    /// The journals, by ``VaultSession/journalKey(_:)``.
    private var journals: Set<String> = []
    @ObservationIgnored private let vault: Vault
    /// Called after the roles changed: the session follows (the daily folder, the daily note commands).
    @ObservationIgnored private let didChange: () -> Void

    public init(vault: Vault, didChange: @escaping () -> Void) {
        self.vault = vault
        self.didChange = didChange
        roles = vault.folderRoles
        topLevel = RoleFolderChoices.topLevelFolders(of: vault)
        read()
    }

    /// Reads what changed since the model was made (another window, a synchronization).
    public func reload() {
        read()
        topLevel = RoleFolderChoices.topLevelFolders(of: vault)
        updateStructureOffer()
    }

    /// The folders of the top level that can have a role (and the folder the role has now, wherever it is). For new
    /// journals not the journals, and the default also before it exists.
    public func folders(for role: FolderRole) -> [String] {
        var names = topLevel
        if role == .newJournals {
            names.removeAll { journals.contains(VaultSession.journalKey($0)) }
            let usual = vault.usualNewJournalsFolder
            for folder in [newJournals] + (topLevel.contains(usual) ? [] : [usual]) where !names.contains(folder) {
                names.append(folder)
            }
            return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        if let current = roles[role], !names.contains(current) { names.append(current) }
        return names
    }

    /// Whether the role can be without a folder. The one of new journals always has one, `Journals` by default.
    public func canBeUnassigned(_ role: FolderRole) -> Bool { role != .newJournals }

    public func choice(for role: FolderRole) -> RoleChoice {
        if role == .newJournals { return .folder(newJournals) }
        return roles.isUnused(role) ? .dontUse : (roles[role].map { .folder($0) } ?? .notAssigned)
    }

    public func set(_ choice: RoleChoice, for role: FolderRole) {
        do {
            switch choice {
            case .notAssigned:
                try vault.setFolderRole(role, unused: false)
                try vault.setFolderRole(role, to: nil)
            case .dontUse: try vault.setFolderRole(role, unused: true)
            case .folder(let path) where role == .newJournals: try setNewJournals(path)
            case .folder(let path): try vault.setFolderRole(role, to: path)
            }
            failure = nil
        } catch VaultError.alreadyExists {
            failure = String(localized: "That folder already has another role.")
        } catch JournalError.folderInJournal {
            failure = String(localized: "That folder is a journal or lies in one.")
        } catch {
            failure = String(localized: "The role could not be set: \(error.localizedDescription)")
        }
        read()
        updateStructureOffer()
        didChange()
    }

    private func setNewJournals(_ path: String) throws {
        guard JournalStore(vault: vault).settings(containing: path) == nil else {
            throw JournalError.folderInJournal(path)
        }
        try vault.setNewJournalsFolder(path)
    }

    private func read() {
        roles = vault.folderRoles
        newJournals = vault.newJournalsFolder
        journals = Set(JournalStore(vault: vault).marks().journals.map { VaultSession.journalKey($0.path) })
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
