import IconKit
import VaultKit

extension VaultSession {
    /// The icon of the note at `path` where the app shows `icon` for a note: a template (#1535) and a habit
    /// (#1434) have their own instead of the plain note icon. The lock and the icon of an agent file stay. A folder
    /// has the icon of ``folderIcon(atPath:)``.
    public func noteIcon(of item: TreeItem) -> AppIcon {
        item.isFolder ? folderIcon(atPath: item.id) : noteIcon(item.treeIcon, atPath: item.id)
    }

    /// As ``noteIcon(of:)`` for a place that shows another icon of the note.
    public func noteIcon(_ icon: AppIcon, atPath path: String) -> AppIcon {
        guard icon == .note else { return icon }
        if isInTemplatesFolder(path) { return .template }
        return enrichmentJob.habits.paths.contains(path) ? .target : .note
    }

    /// Whether the label "Template" is over the open note at `path`: also over a locked note or an agent file, not over
    /// a file that is no note.
    func showsTemplateLabel(on path: String) -> Bool {
        isInTemplatesFolder(path) && root.item(at: path)?.kind == .note
    }

    /// As ``TemplatesFolder/contains(_:)``, without reading the disk for every row: the settings of the session have
    /// the folder as the vault spells it. The root is no folder of templates.
    private func isInTemplatesFolder(_ path: String) -> Bool {
        let folder = settings.templatesFolder
        return !folder.isEmpty && VaultPath.isDescendant(path, of: folder)
    }
}
