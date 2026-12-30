import Foundation

// The folder where new journals are created (#1547, ADR 0015).

extension Vault {
    /// The folder of ``FolderRole/newJournals`` without a choice of the user.
    public static let defaultNewJournalsFolder = "Journals"

    /// The default as the vault spells it: a volume that ignores letter case takes the folder `journals` for it.
    public var usualNewJournalsFolder: String { actualSpelling(of: Self.defaultNewJournalsFolder) }

    /// The folder where new journals are created: the one of the role ``FolderRole/newJournals``, else the default. It
    /// may not exist, the first journal creates it.
    public var newJournalsFolder: String { folderRoles[.newJournals] ?? usualNewJournalsFolder }

    /// Sets the folder where new journals are created. The default is not written, so it need not exist.
    /// - Throws: what ``setFolderRole(_:to:)`` throws, ``VaultError/alreadyExists(_:)`` also for the default.
    public func setNewJournalsFolder(_ path: String) throws {
        if let owner = folderRoles.role(of: path), owner != .newJournals { throw VaultError.alreadyExists(path) }
        let isUsual = VaultPath.normalized(path) == VaultPath.normalized(usualNewJournalsFolder)
        try setFolderRole(.newJournals, to: isUsual ? nil : path)
    }

    /// Whether the item at `source`, spelled as the directory has it, is the folder of new journals only by default. No
    /// role would follow its move then, so the move gives it one.
    func isDefaultNewJournalsFolder(_ source: String) -> Bool {
        guard folderRoles[.newJournals] == nil, folderRoles.role(of: source) == nil,
            VaultPath.normalized(source) == VaultPath.normalized(newJournalsFolder)
        else { return false }
        return FileKind.of(path: rootURL.path + "/" + source) == .directory
    }
}
