import Foundation
import LockKit
import VaultKit

// The journals of a vault for the UI (ADR 0015): listing, creating and settings. Nothing here reads the content of an
// entry; what shows it goes through the lock of the journal.

extension VaultSession {
    // MARK: - Listing

    /// The journals of the vault, read from the marks now. A mark whose folder is not there (it was renamed or deleted
    /// outside Note62) is no journal.
    public func journalList() async -> JournalList {
        let vault = vault
        return await OffMain.job {
            let marks = JournalStore(vault: vault).marks()
            let locked = FolderProtection(vault: vault).marks().resolved(among: marks.journals.map(\.path)).folders
            let journals = marks.journals.map(\.path).filter { Self.isFolder($0, in: vault) }.map {
                Journal(path: $0, isProtected: LockedFolderStorage.isLocked(folder: $0, among: locked))
            }
            return JournalList(
                journals: journals.sorted {
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
                }, isDamaged: marks.isDamaged)
        }.value
    }

    /// The entries of a journal, the newest first: the names of the files in its folder and below it, nothing else.
    public func journalEntries(of journal: String) async throws -> [JournalEntry] {
        let vault = vault
        do {
            return try await OffMain.job { try Self.entries(of: journal, in: vault) }.value
        } catch {
            throw JournalError(error)
        }
    }

    nonisolated static func entries(of journal: String, in vault: Vault) throws -> [JournalEntry] {
        let depth = VaultPath.components(journal).count
        let tree = try vault.scan(subtree: journal)
        guard tree.root != nil else { throw JournalError.notFound(journal) }
        return tree.files.compactMap { file in
            let inside = VaultPath.components(file.path).dropFirst(depth).joined(separator: "/")
            return JournalEntryName.entry(at: inside).map { JournalEntry(path: file.path, name: $0) }
        }
        .sorted { $0.name == $1.name ? $0.path > $1.path : $0.name > $1.name }
    }

    nonisolated static func isFolder(_ path: String, in vault: Vault) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    // MARK: - Creating and settings

    /// The folder where new journals are created: the choice in Folders and Roles, else `Journals` (#1547). It may not
    /// exist yet.
    public var newJournalsFolder: String { items.specialFolders.newJournals }

    /// Why no journal can be created in ``newJournalsFolder`` now, as far as the tree tells.
    public var newJournalsProblem: JournalError? {
        let folder = Self.journalKey(newJournalsFolder)
        let isInJournal = items.specialFolders.journals.contains { VaultPath.isDescendant(folder, of: $0) }
        guard isInJournal, root.item(at: newJournalsFolder)?.isFolder == true else { return nil }
        return .folderInJournal(newJournalsFolder)
    }

    /// Creates a journal called `name`: a new folder in ``newJournalsFolder``, which is made when it is not there, and
    /// its mark. The path in `settings` is not used. Protecting it is the next step of the caller, the protection of the
    /// folder with its dialog (docs/16). Returns the path.
    @discardableResult
    public func createJournal(named name: String, settings: JournalSettings) async throws -> String {
        let folderName = Self.fileName(forTitle: name)
        guard !folderName.isEmpty else { throw JournalError.invalidName }
        // Another window or device may have changed the choice.
        folderRolesDidChange()
        let parent = newJournalsFolder
        let path = VaultPath.join(parent, folderName)
        guard !isHeldByMove(path) else { throw JournalError.busy }
        guard !isReservedForJournals(path) else { throw JournalError.reservedFolder(path) }
        let vault = vault
        let reserved = foldersNotForJournals
        var settings = settings
        settings.path = path
        do {
            try await OffMain.job { [settings] in
                let store = JournalStore(vault: vault)
                let isNewParent = !Self.isFolder(parent, in: vault)
                if let journal = store.settings(containing: parent)?.path {
                    guard !Self.isFolder(journal, in: vault) else { throw JournalError.folderInJournal(parent) }
                    // The mark of a folder that was deleted outside Note62.
                    try store.remove(journal)
                }
                try vault.createDirectory(at: parent)
                let url = try vault.url(for: path)
                do {
                    // Exclusively: a folder that is there already, also since a moment ago, never becomes a journal.
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                } catch CocoaError.fileWriteFileExists {
                    throw JournalError.alreadyExists(path)
                }
                do {
                    // The mark of a folder that was deleted outside Note62.
                    try store.remove(path)
                    // Agents never read a journal that is protected with the folder it is in.
                    let protection = FolderProtection(vault: vault).marks().resolved(among: [path])
                    var settings = settings
                    settings.agents =
                        settings.agents && !protection.isUnclear
                        && !LockedFolderStorage.isLocked(folder: path, among: protection.folders)
                    try store.create(settings, forbidding: reserved)
                } catch {
                    // Only while they are empty.
                    rmdir(url.path)
                    if isNewParent { rmdir(url.deletingLastPathComponent().path) }
                    throw error
                }
            }.value
        } catch {
            throw JournalError(error)
        }
        // The choice for a journal of the same name that is gone does not count for the new one.
        setOffersInShortcuts(false, path)
        await reload()
        return path
    }

    /// The settings of a journal as they are on the disk now.
    public func journalSettings(of journal: String) async -> JournalSettings? {
        let vault = vault
        return await OffMain.job { JournalStore(vault: vault).settings(of: journal) }.value
    }

    /// Writes the settings of a journal. Only of a folder that is one: a journal that went away meanwhile is not made
    /// again. Agents never read a protected journal, so its switch is written as off.
    public func saveJournalSettings(_ settings: JournalSettings) async throws {
        guard busyError(for: settings.path) == nil else { throw JournalError.busy }
        let vault = vault
        do {
            try await OffMain.job {
                let store = JournalStore(vault: vault)
                guard var current = store.settings(of: settings.path), Self.isFolder(current.path, in: vault) else {
                    throw JournalError.notFound(settings.path)
                }
                let protection = FolderProtection(vault: vault).marks().resolved(among: [current.path])
                current.lockAfter = settings.lockAfter
                current.suggestions = settings.suggestions
                current.recordPlace = settings.recordPlace
                current.agents =
                    settings.agents && !protection.isUnclear
                    && !LockedFolderStorage.isLocked(folder: current.path, among: protection.folders)
                try store.save(current)
            }.value
        } catch {
            throw JournalError(error)
        }
    }
}
