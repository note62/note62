import Foundation
import SyncKit

/// The names the server holds that the last listings left out, grouped by what is wrong with them: what the sync
/// popover shows (``SyncService/listingIssues``). The views only choose the words for a ``Kind``.
public struct ListingIssueGroup: Identifiable, Equatable, Sendable {
    public typealias Kind = ListingIssue.Kind

    public var kind: Kind
    /// How many names there are in all.
    public var count: Int
    /// The first names, sorted; at most ``shownNames`` of them.
    public var names: [String]
    /// For the names of ``names`` that collide with a synchronized file after normalization: that file's name.
    public var collisions: [String: String] = [:]

    public var id: Kind { kind }
    /// How many names are not in ``names``.
    public var hiddenCount: Int { count - names.count }

    /// How many names a group lists.
    public static let shownNames = 5

    /// The notes of this kind are not synchronized (or nothing is deleted locally while it is there), so the vault is
    /// not fully synchronized. A foreign file in an encrypted store only is not ours: nothing is lost by it.
    public var affectsSynchronization: Bool { kind != .foreignName }

    /// The local deletions that follow a remote deletion are paused while a name of this kind is on the server:
    /// the listing cannot be trusted to say what is gone.
    public var pausesDeletions: Bool { kind == .unopenableName }

    /// The groups of `issues` in the order the views show them: what hurts most first.
    public static func groups(of issues: [ListingIssue]) -> [ListingIssueGroup] {
        let order: [Kind] = [.unopenableName, .nameNotNFC, .duplicateName, .foreignName]
        return order.compactMap { kind in
            let names = Set(issues.filter { $0.kind == kind }.map(\.name)).sorted()
            guard !names.isEmpty else { return nil }
            let shown = Array(names.prefix(shownNames))
            var collisions: [String: String] = [:]
            for issue in issues where issue.kind == kind && shown.contains(issue.name) {
                if let partner = issue.collidesWith { collisions[issue.name] = partner }
            }
            return ListingIssueGroup(kind: kind, count: names.count, names: shown, collisions: collisions)
        }
    }
}

extension SyncService {
    /// ``listingIssues`` grouped for display.
    public var listingIssueGroups: [ListingIssueGroup] { ListingIssueGroup.groups(of: listingIssues) }
}
