import Foundation

/// Folder names of the PARA template (docs/01). The app chooses them in the language of the interface and passes
/// them in, so VaultKit has no localization of its own.
public struct ParaFolderNames: Sendable, Equatable {
    public var inbox: String
    public var projects: String
    public var areas: String
    public var resources: String
    public var archive: String
    public var journal: String

    public init(
        inbox: String, projects: String, areas: String, resources: String, archive: String,
        journal: String = "Daily Notes"
    ) {
        self.inbox = inbox
        self.projects = projects
        self.areas = areas
        self.resources = resources
        self.archive = archive
        self.journal = journal
    }

    /// The names for a language of the app (Czech, otherwise English). They are used once, when the folders are made: `vault.json` then holds the
    /// paths of the roles, so another language never renames a folder.
    public init(language: TextLanguage) {
        self.init(
            inbox: language.vaultName(en: "Inbox", cs: "Inbox"),
            projects: language.vaultName(en: "Projects", cs: "Projekty"),
            areas: language.vaultName(en: "Areas", cs: "Oblasti"),
            resources: language.vaultName(en: "Resources", cs: "Zdroje"),
            archive: language.vaultName(en: "Archive", cs: "Archiv"),
            journal: language.vaultName(en: "Daily Notes", cs: "Denní poznámky"))
    }

    public static let english = ParaFolderNames(language: .english)
    public static let czech = ParaFolderNames(language: .czech)

    /// `nil` for a role the template has no folder for.
    public func name(for role: FolderRole) -> String? {
        switch role {
        case .inbox: inbox
        case .projects: projects
        case .areas: areas
        case .resources: resources
        case .archive: archive
        case .journal: journal
        case .newJournals: nil
        }
    }
}

extension Vault {
    /// Creates the folders of the PARA template at the vault root and gives them their roles, in one write of
    /// `vault.json`. A folder that exists already is used as it is (nothing in it is touched); a role that had
    /// another folder moves to the new one (not the journal: it keeps its folder, or "Don't use", and otherwise
    /// takes the folder of the daily notes when it exists).
    ///
    /// - Throws: ``VaultError/invalidPath(_:)`` for a name that is not a single usable folder name, that two
    ///   roles share (compared without regard to letter case), or that is taken by a file. Nothing is created in
    ///   that case.
    /// - Returns: the roles after the change.
    @discardableResult
    public func applyParaTemplate(names: ParaFolderNames) throws -> FolderRoles {
        var seen = Set<String>()
        var paths: [(FolderRole, String)] = []
        for role in FolderRole.allCases {
            guard let name = names.name(for: role)?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            guard let path = FolderRoles.usable(name), VaultPath.components(path).count == 1,
                seen.insert(VaultPath.folded(path)).inserted
            else { throw VaultError.invalidPath(name) }
            switch FileKind.of(path: try url(for: path).path) {
            case .missing, .directory: break
            default: throw VaultError.invalidPath(path)
            }
            paths.append((role, path))
        }
        // Creating the folders and assigning the roles is one step under the lock of the roles, so a move that
        // runs meanwhile cannot take a folder away between the two.
        try updateFolderRoles { roles in
            for (role, path) in paths {
                var target = path
                if role == .journal {
                    // The template never overrides the choice of the user for the journal: "Don't use" stays and a
                    // folder the role has stays. Without either, the folder the daily notes already go to (the
                    // `dailyFolder` of the settings, `Journal` by default) is adopted instead of a new, empty one.
                    if roles.isUnused(.journal) || roles[.journal] != nil { continue }
                    let existing = VaultSettings.load(from: self).dailyFolder
                    let isFolder = (try? url(for: existing)).map { FileKind.of(path: $0.path) == .directory } ?? false
                    if isFolder, roles.role(of: actualSpelling(of: existing)) == nil { target = existing }
                }
                // The template repairs mixed-up PARA roles (it takes a folder from another of them), but it never takes
                // the folder of the journal: the daily notes would go elsewhere. The role of that name is then left
                // out (nothing is created, nothing is assigned), which is safer than a second folder with another name.
                // The same goes for the folder chosen for new journals.
                let owner = roles.role(of: actualSpelling(of: target))
                if owner == .newJournals || (role != .journal && owner == .journal) { continue }
                try createDirectory(at: target)
                try roles.assign(role, replacingOwnerOf: actualSpelling(of: target))
            }
        }
        return folderRoles
    }
}
