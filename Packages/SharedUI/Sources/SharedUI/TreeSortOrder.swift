import Foundation

/// How the tree of the sidebar is ordered. Folders always come first.
public enum TreeSortOrder: String, CaseIterable, Sendable {
    case nameAscending
    case nameDescending

    func apply(to items: [TreeItem]) -> [TreeItem] {
        switch self {
        case .nameAscending:
            return items
        case .nameDescending:
            return items.sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame { return order == .orderedDescending }
                return lhs.id > rhs.id
            }
        }
    }
}
