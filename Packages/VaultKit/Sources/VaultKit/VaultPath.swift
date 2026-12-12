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
        // ASCII is already in NFC; skipping Foundation's mapping is the common (and much cheaper) case.
        if path.utf8.allSatisfy({ $0 < 0x80 }) { return path }
        return path.precomposedStringWithCanonicalMapping
    }

    /// Case-folded NFC form, for names that must match regardless of letter case (reserved folders, built-in
    /// ignored names). Case-insensitive volumes (default APFS, HFS+, FAT) treat `.NOTE62` and `.note62` as
    /// one folder, so reserved names are compared this way on every platform.
    public static func folded(_ name: String) -> String {
        // ASCII contains none of the ignored code points, and its case folding is plain lower casing.
        if name.utf8.allSatisfy({ $0 < 0x80 }) { return name.lowercased() }
        var scalars = String.UnicodeScalarView()
        for scalar in normalized(name).unicodeScalars where !ignoredByFileSystems.contains(scalar.value) {
            scalars.append(scalar)
        }
        // `lowercased` first, then Unicode case folding (`ſ` -> `s`), as case-insensitive volumes do.
        return String(scalars).lowercased().folding(options: .caseInsensitive, locale: nil)
    }

    /// Code points HFS+ ignores in names (`.note\u{200C}62` is `.note62` there): zero-width and bidi controls.
    private static let ignoredByFileSystems: Set<UInt32> =
        Set(0x200C...0x200F).union(0x202A...0x202E).union(0x206A...0x206F).union([0xFEFF])

    /// Splits at `/` **by Unicode scalar**. Swift's `String.split` works on grapheme clusters, where a `/`
    /// followed by a combining mark (`"/\u{301}"`) is one `Character` and would not be a separator, although
    /// the file system sees the byte 0x2F. Every path split in VaultKit goes through here.
    static func split(_ path: String, keepingEmpty: Bool) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if scalar == "/" {
                if keepingEmpty || !current.isEmpty { parts.append(String(current)) }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        if keepingEmpty || !current.isEmpty { parts.append(String(current)) }
        return parts
    }

    /// Components of a path (empty components dropped).
    public static func components(_ path: String) -> [String] {
        split(path, keepingEmpty: false)
    }

    /// Joins a parent path and a name.
    public static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    /// Parent directory of a path (`""` for top-level items and for the root).
    public static func parent(of path: String) -> String {
        let parts = components(path)
        return parts.dropLast().joined(separator: "/")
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
        let parts = split(path, keepingEmpty: true)
        let scalars = path.unicodeScalars
        guard let first = scalars.first, first != "/", !scalars.contains("\0") else {
            throw VaultError.invalidPath(path)
        }
        var result: [String] = []
        for (index, part) in parts.enumerated() {
            if part.isEmpty && index == parts.count - 1 { continue }  // tolerate one trailing slash
            guard !part.isEmpty, part != ".", part != ".." else { throw VaultError.invalidPath(path) }
            result.append(part)
        }
        return result
    }
}
