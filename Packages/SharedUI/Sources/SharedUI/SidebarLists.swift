import Foundation
import IconKit

/// What the section "Favorites" of a list shows (docs/09).
public enum FavoritesSectionContent: Equatable, Sendable {
    /// There is nothing to show: no favorite and no problem.
    case hidden
    /// The file of favorites cannot be read.
    case unreadable
    /// The favorites in the order of the file; `writeFailed` adds the text that the list could not be saved (also
    /// when it is empty: the removal of the last favorite may be the change that failed).
    case list(paths: [String], writeFailed: Bool)

    public init(paths: [String], problem: FavoritesProblem?) {
        switch problem {
        case .unreadable: self = .unreadable
        case .writeFailed: self = .list(paths: paths, writeFailed: true)
        case nil: self = paths.isEmpty ? .hidden : .list(paths: paths, writeFailed: false)
        }
    }
}

extension VaultSession {
    public var favoritesSectionContent: FavoritesSectionContent {
        FavoritesSectionContent(paths: favoritePaths, problem: favoritesProblem)
    }

    /// Moves a row of the list in the user's order, with the offsets of SwiftUI's `onMove`: `destination` is the
    /// place in `shown` before the move, and `shown.count` is the end.
    public func moveFavorite(in shown: [String], from source: Int, to destination: Int) {
        guard shown.indices.contains(source), (0...shown.count).contains(destination) else { return }
        // Onto itself or just behind itself: nothing moves.
        guard destination != source, destination != source + 1 else { return }
        moveFavorite(shown[source], before: destination < shown.count ? shown[destination] : nil)
    }
}

extension TreeItem {
    /// Icon of the kind of a file that can be a favorite.
    public var favoriteIcon: AppIcon {
        if kind == .note { return noteIcon }
        if isDiagram { return .diagram }
        if isCSV { return .table }
        return switch dataFile {
        case .json: .fileJson
        case .yaml: .fileCode
        case .xml: .codeXml
        case .html: .globe
        case nil: .file
        }
    }
}

/// The search that shows the notes with a tag, the same on every platform.
public enum TagSearch {
    public static func query(for tag: String) -> String { "tag:\(tag)" }
}
