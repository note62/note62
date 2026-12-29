import IconKit

extension VaultSession {
    /// The icon of the note at `path` where the app shows `icon` for a note: a habit has `target` instead of the
    /// plain note icon (#1434). The lock and the icon of an agent file stay.
    public func noteIcon(of item: TreeItem) -> AppIcon { noteIcon(item.treeIcon, atPath: item.id) }

    /// As ``noteIcon(of:)`` for a place that shows another icon of the note.
    public func noteIcon(_ icon: AppIcon, atPath path: String) -> AppIcon {
        icon == .note && enrichmentJob.habits.paths.contains(path) ? .target : icon
    }
}
