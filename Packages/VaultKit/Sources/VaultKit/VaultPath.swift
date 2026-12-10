import Foundation

/// Helpers for vault-relative paths.
///
/// A vault path is a `/`-separated string relative to the vault root, without leading or trailing slash. The
/// empty string is the root. Paths reported by VaultKit keep the spelling the file system uses (so they can
/// always be opened); comparisons must go through this type, which compares by **Unicode scalars after NFC**,
/// never by grapheme clusters, so that `"é"` composed or decomposed is the same name, while `"e"` is never a
/// prefix of `"é"`.
public enum VaultPath {
    /// NFC form of a path, used as the canonical key for comparisons.
    public static func normalized(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping
    }

    /// Case-folded NFC form, for names that must match regardless of letter case (reserved folders, built-in
    /// ignored names). Case-insensitive volumes (default APFS, HFS+, FAT) treat `.NOTE62` and `.note62` as
    /// one folder, so reserved names are compared this way on every platform.
    public static func folded(_ name: String) -> String {
        normalized(name).lowercased()
    }

    /// Components of a path (empty components dropped).
    public static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Joins a parent path and a name.
    public static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    /// Parent directory of a path (`""` for top-level items and for the root).
    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// Last component.
    public static func name(of path: String) -> String {
        components(path).last ?? ""
    }

    /// True when `path` equals `ancestor` or lies below it. Compared per path component by NFC scalars,
    /// so `"a"` is not an ancestor of `"ab"` and the root (`""`) is an ancestor of everything.
    public static func isDescendant(_ path: String, of ancestor: String) -> Bool {
        let a = components(normalized(ancestor)).map { Array($0.unicodeScalars) }
        let below = components(normalized(path)).map { Array($0.unicodeScalars) }
        guard a.count <= below.count else { return false }
        return zip(a, below).allSatisfy { $0 == $1 }
    }

    /// Validates a relative path given by a caller and returns its components.
    /// Rejects empty paths, absolute paths, `.`/`..` components and NUL characters.
    static func validatedComponents(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { throw VaultError.invalidPath(path) }
        var result: [String] = []
        for (index, part) in parts.enumerated() {
            if part.isEmpty && index == parts.count - 1 { continue }  // tolerate one trailing slash
            guard !part.isEmpty, part != ".", part != ".." else { throw VaultError.invalidPath(path) }
            result.append(part)
        }
        return result
    }
}
