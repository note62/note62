import Foundation

/// Why an `!include` of a PlantUML diagram cannot be answered. The message is what the diagram shows in place of the
/// picture (localised, docs/04).
enum PlantUMLIncludeFailure: Error, Equatable {
    /// An address that is not part of the bundled library.
    case remote(String)
    /// `<library/file>` that the app does not carry.
    case libraryMissing(String)
    case notFound(String)
    /// An absolute path, a path above the root of the vault or into a hidden folder.
    case outsideVault(String)
    case cycle(String)
    case tooDeep
    case tooLarge(String)
    /// The file is in a locked folder and the notes are locked.
    case locked(String)
    case unreadable(String)
    /// `!includesub` and `file!selector`.
    case unsupported(String)

    /// What the include would have pulled in is not known (as opposed to a file that is not there, or a name that
    /// leads nowhere).
    var leavesFilesUnknown: Bool {
        switch self {
        case .tooDeep, .tooLarge, .locked, .unreadable, .unsupported: true
        case .remote, .libraryMissing, .notFound, .outsideVault, .cycle: false
        }
    }

    var message: String {
        switch self {
        case .remote(let value): Self.format("include.remote", value)
        case .libraryMissing(let value): Self.format("include.library", value)
        case .notFound(let value): Self.format("include.notFound", value)
        case .outsideVault(let value): Self.format("include.outside", value)
        case .cycle(let value): Self.format("include.cycle", value)
        case .tooDeep: Self.format("include.depth", String(PlantUMLIncludeResolver.maxDepth))
        case .tooLarge(let value): Self.format("include.tooLarge", value)
        case .locked(let value): Self.format("include.locked", value)
        case .unreadable(let value): Self.format("include.unreadable", value)
        case .unsupported(let value): Self.format("include.unsupported", value)
        }
    }

    private static func format(_ key: String, _ argument: String) -> String {
        String(
            format: NSLocalizedString(key, bundle: .module, comment: "Error of an !include in a PlantUML diagram"),
            argument)
    }
}
