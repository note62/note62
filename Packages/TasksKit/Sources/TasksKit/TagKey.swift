import Foundation

/// How tags are compared (docs/07, docs/09): without the leading `#`, in NFC and without regard to case, so `#Home`,
/// `#home` and `#HOME` are one tag. Nested tags (`a/b`) are compared whole: `a/b` is not `a`. Accents are kept
/// (`café` is not `cafe`). The one place that decides this: the filters of tasks, the list of tags and its counts
/// use it, so a number next to a tag is what the view of the tag then shows.
public enum TagKey {
    /// The key of a tag name (a leading `#` is dropped).
    public static func of(_ name: String) -> String {
        let bare = name.hasPrefix("#") ? String(name.dropFirst()) : name
        return bare.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Whether `tags` hold the tag `name`.
    public static func contains(_ tags: [String], _ name: String) -> Bool {
        let wanted = of(name)
        return tags.contains { of($0) == wanted }
    }
}
