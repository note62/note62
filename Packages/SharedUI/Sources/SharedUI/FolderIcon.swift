import IconKit
import VaultKit

/// The folders the app does something with, as the tree and the pickers show them (#1536). Their role, the setting or
/// the mark of the journal decides, never the name. Observed, so a change shows at once.
struct SpecialFolders: Equatable {
    /// The folders of the roles and of the settings, by their normalized path.
    var icons: [String: AppIcon] = [:]
    /// The journals, by the path ``JournalStore`` compares.
    var journals: Set<String> = []
    /// The folder of the role Archive.
    var archive: String?
    /// The folder where new journals are created. It may not exist yet.
    var newJournals = Vault.defaultNewJournalsFolder
}

extension VaultSession {
    /// The icon of the folder at `path` wherever the app shows the icon of a folder: the folders of the roles Inbox,
    /// Archive, Daily Notes and Journals, the folder of the templates and the journals have their own. Reads no disk, a list asks
    /// for every row.
    public func folderIcon(atPath path: String) -> AppIcon {
        if VaultPath.name(of: path) == AttachmentNaming.folderName { return .attachment }
        let special = items.specialFolders
        if let icon = special.icons[VaultPath.normalized(path)] { return icon }
        return special.journals.contains(Self.journalKey(path)) ? .journal : .folder
    }

    /// How the tree styles its rows with these settings: the archive is dimmed like the folders chosen by hand.
    public func folderStyle(_ settings: AppearanceSettings) -> TreeFolderStyle {
        TreeFolderStyle(settings: settings, archiveFolder: items.specialFolders.archive)
    }

    /// After the roles or the settings were read (``applyFolderRoles(to:)``).
    func followFolderRoles() {
        let roles = vault.folderRoles
        var special = items.specialFolders
        special.archive = roles[.archive]
        special.newJournals = vault.newJournalsFolder
        special.icons = [:]
        // A role wins over the default of the new journals and over the setting of the templates, should both name one
        // folder.
        let folders: [(String?, AppIcon)] = [
            (special.newJournals, .journal),
            (settings.templatesFolder, .template), (dailyNotesEnabled ? settings.dailyFolder : nil, .dailyNotes),
            (roles[.inbox], .inbox), (special.archive, .archive),
        ]
        for case (let folder?, let icon) in folders where !folder.isEmpty {
            special.icons[VaultPath.normalized(folder)] = icon
        }
        if special != items.specialFolders { items.specialFolders = special }
    }

    /// After the marks of the journals were read. While one of them cannot be read, the journals known so far stay.
    func followJournals(_ marks: JournalMarks) {
        var journals = Set(marks.journals.map { Self.journalKey($0.path) })
        if marks.isDamaged { journals.formUnion(items.specialFolders.journals) }
        if journals != items.specialFolders.journals { items.specialFolders.journals = journals }
    }
}
