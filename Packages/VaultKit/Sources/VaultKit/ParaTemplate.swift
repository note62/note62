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
        journal: String = "Journal"
    ) {
        self.inbox = inbox
        self.projects = projects
        self.areas = areas
        self.resources = resources
        self.archive = archive
        self.journal = journal
    }

    public static let english = ParaFolderNames(
        inbox: "Inbox", projects: "Projects", areas: "Areas", resources: "Resources", archive: "Archive",
        journal: "Journal")
    public static let czech = ParaFolderNames(
        inbox: "Inbox", projects: "Projekty", areas: "Oblasti", resources: "Zdroje", archive: "Archiv",
        journal: "Deník")

    public func name(for role: FolderRole) -> String {
        switch role {
        case .inbox: inbox
        case .projects: projects
        case .areas: areas
        case .resources: resources
        case .archive: archive
        case .journal: journal
        }
    }
}

extension Vault {
    /// Creates the folders of the PARA template at the vault root and gives them their roles, in one write of
    /// `vault.json`. A folder that exists already is used as it is (nothing in it is touched); a role that had
    /// another folder moves to the new one.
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
            let name = names.name(for: role).trimmingCharacters(in: .whitespacesAndNewlines)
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
                try createDirectory(at: path)
                try roles.assign(role, replacingOwnerOf: actualSpelling(of: path))
            }
        }
        return folderRoles
    }
}
