import Foundation

/// A `.note62theme` archive that cannot be exported or imported. `description` is a readable English text;
/// `localizedDescription(languages:)` uses the translations of the package (cs, en).
public enum ThemePackageError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The file is not a readable zip archive.
    case unreadableArchive
    /// The archive file is larger than `ThemePackage.maxArchiveSize`.
    case archiveTooLarge
    /// The archive has more entries than `ThemePackage.maxEntryCount`.
    case tooManyEntries
    /// An entry has an absolute path, `..`, a backslash or another path that could leave the theme folder.
    case unsafePath(String)
    /// An entry is a symbolic link.
    case symbolicLink(String)
    /// An entry that a theme does not contain (only `theme.json` and `preview.css` are allowed).
    case unexpectedFile(String)
    /// Two entries with the same path.
    case duplicateEntry(String)
    /// An entry is larger than its limit (declared or found while unpacking).
    case fileTooLarge(String)
    /// The unpacked archive would exceed `ThemePackage.maxUnpackedSize`.
    case unpackedTooLarge
    /// An entry that is compressed suspiciously well (a zip bomb).
    case suspiciousCompression(String)
    /// The unpacked content of an entry does not match its stored CRC32 checksum (a corrupted archive).
    case corruptedEntry(String)
    /// The archive has no `theme.json`.
    case missingThemeFile
    /// `theme.json` or `preview.css` is not valid; the issues are listed.
    case invalidTheme(ThemeValidationError)
    /// A theme with this id is already installed and replacing it was not requested.
    case idCollision(String)
    /// The id is used by a built-in theme.
    case reservedID(String)
    /// A file could not be read or written.
    case fileSystem(String)

    public var description: String { localizedDescription(languages: ["en"]) }

    // swiftlint:disable cyclomatic_complexity
    /// The message in the first of `languages` the package is translated into, otherwise English.
    public func localizedDescription(languages: [String] = Locale.preferredLanguages) -> String {
        func text(_ key: String, _ arguments: [String] = []) -> String {
            let format = ThemeText.lookup("package.error." + key, languages: languages)
            return arguments.isEmpty ? format : String(format: format, arguments: arguments.map { quoted($0) })
        }
        switch self {
        case .unreadableArchive: return text("unreadable")
        case .corruptedEntry(let path): return text("corrupted", [path])
        case .archiveTooLarge: return text("archiveTooLarge")
        case .tooManyEntries: return text("tooManyEntries")
        case .unsafePath(let path): return text("unsafePath", [path])
        case .symbolicLink(let path): return text("symbolicLink", [path])
        case .unexpectedFile(let path): return text("unexpectedFile", [path])
        case .duplicateEntry(let path): return text("duplicateEntry", [path])
        case .fileTooLarge(let path): return text("fileTooLarge", [path])
        case .unpackedTooLarge: return text("unpackedTooLarge")
        case .suspiciousCompression(let path): return text("suspiciousCompression", [path])
        case .missingThemeFile: return text("missingThemeFile")
        case .invalidTheme(let error):
            let lines = error.localizedLines(languages: languages)
            return ((error.needsNewerApp ? [] : [text("invalidTheme")]) + lines).joined(separator: "\n")
        case .idCollision(let id): return text("idCollision", [id])
        case .reservedID(let id): return text("reservedID", [id])
        case .fileSystem(let detail): return text("fileSystem") + " " + detail
        }
    }
    // swiftlint:enable cyclomatic_complexity
}

extension ThemePackageError: LocalizedError {
    public var errorDescription: String? { localizedDescription() }
}
