import Foundation

/// Which files and folders a vault ignores (tree, watching, trash).
///
/// Pattern syntax (a small subset of `.gitignore`, no negation):
/// - a pattern without `/` matches the **name** of any file or folder at any depth (`.DS_Store`, `*.tmp`),
/// - a pattern with a `/` in the middle or at the start matches the whole **relative path** (`Drafts/old`),
/// - a trailing `/` restricts the pattern to folders,
/// - `*` and `?` do not cross `/`, `**` does.
///
/// Matching is done on NFC scalars and is case-sensitive.
public struct IgnoreRules: Sendable, Equatable {
    /// Always ignored: VCS metadata, Finder litter, the trash and VaultKit's own temporary files.
    public static let builtInPatterns = [".git", ".DS_Store", ".trash", TemporaryFile.prefix + "*"]

    /// The user's extra patterns (from `.note62/settings.json`, key `ignore`).
    public let patterns: [String]

    private let compiled: [Pattern]

    public init(patterns: [String] = []) {
        self.patterns = patterns
        // Built-in names are matched regardless of letter case (`.GIT`, `.ds_store` on case-insensitive
        // volumes); the user's own patterns stay case-sensitive.
        compiled =
            Self.builtInPatterns.compactMap { Pattern($0, caseInsensitive: true) }
            + patterns.compactMap { Pattern($0, caseInsensitive: false) }
    }

    /// Default rules: only the built-in patterns.
    public static let `default` = IgnoreRules()

    public static func == (lhs: IgnoreRules, rhs: IgnoreRules) -> Bool { lhs.patterns == rhs.patterns }

    /// True when the item at `path` (relative, `/`-separated) should be ignored.
    /// Only the item itself is checked; ignored folders prune their subtree, so callers walking a tree
    /// never ask about descendants of an ignored folder. For a path given from outside (e.g. from an
    /// event) use ``isIgnoredWithAncestors(_:isDirectory:)``.
    public func isIgnored(_ path: String, isDirectory: Bool) -> Bool {
        var subject = Subject(path: VaultPath.normalized(path))
        return compiled.contains { $0.matches(&subject, isDirectory: isDirectory) }
    }

    /// Like ``isIgnored(_:isDirectory:)``, but also true when any parent folder is ignored.
    public func isIgnoredWithAncestors(_ path: String, isDirectory: Bool) -> Bool {
        let parts = VaultPath.components(path)
        var current = ""
        for (index, part) in parts.enumerated() {
            current = VaultPath.join(current, part)
            let isLast = index == parts.count - 1
            if isIgnored(current, isDirectory: isLast ? isDirectory : true) { return true }
        }
        return false
    }

    private struct Pattern: Sendable {
        let scalars: [Unicode.Scalar]
        let directoryOnly: Bool
        let matchesFullPath: Bool
        let caseInsensitive: Bool

        init?(_ raw: String, caseInsensitive: Bool) {
            var text = Array(VaultPath.normalized(raw.trimmingCharacters(in: .whitespaces)).unicodeScalars)
            guard !text.isEmpty, text.first != "#" else { return nil }
            directoryOnly = text.last == "/"
            if directoryOnly { text.removeLast() }
            // A leading `/` anchors the pattern at the vault root, so it is matched against the whole path.
            let anchored = text.first == "/"
            if anchored { text.removeFirst() }
            guard !text.isEmpty else { return nil }
            matchesFullPath = anchored || text.contains("/")
            self.caseInsensitive = caseInsensitive
            if caseInsensitive {
                scalars = Array(VaultPath.folded(String(String.UnicodeScalarView(text))).unicodeScalars)
            } else {
                scalars = text
            }
        }

        func matches(_ subject: inout Subject, isDirectory: Bool) -> Bool {
            if directoryOnly && !isDirectory { return false }
            return Glob.match(scalars, subject.scalars(fullPath: matchesFullPath, folded: caseInsensitive))
        }
    }

    /// The path being tested in the four forms patterns need (name or whole path, as is or case folded), each
    /// built only when a pattern asks for it and then shared by all patterns: a scan asks about every item.
    private struct Subject {
        let path: String
        private var name: [Unicode.Scalar]?
        private var full: [Unicode.Scalar]?
        private var foldedName: [Unicode.Scalar]?
        private var foldedFull: [Unicode.Scalar]?

        init(path: String) { self.path = path }

        mutating func scalars(fullPath: Bool, folded: Bool) -> [Unicode.Scalar] {
            let path = path
            func text() -> String { fullPath ? path : VaultPath.name(of: path) }
            switch (fullPath, folded) {
            case (false, false): return cached(&name) { text() }
            case (true, false): return cached(&full) { text() }
            case (false, true): return cached(&foldedName) { VaultPath.folded(text()) }
            case (true, true): return cached(&foldedFull) { VaultPath.folded(text()) }
            }
        }

        private func cached(_ slot: inout [Unicode.Scalar]?, _ make: () -> String) -> [Unicode.Scalar] {
            if let slot { return slot }
            let value = Array(make().unicodeScalars)
            slot = value
            return value
        }
    }
}

/// Minimal glob matcher: `*` and `?` stay inside one path component, `**` crosses `/`.
enum Glob {
    static func match(_ pattern: [Unicode.Scalar], _ text: [Unicode.Scalar]) -> Bool {
        match(pattern[...], text[...])
    }

    private static func match(_ pattern: ArraySlice<Unicode.Scalar>, _ text: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let first = pattern.first else { return text.isEmpty }
        switch first {
        case "*":
            var rest = pattern.dropFirst()
            let crossesSlash = rest.first == "*"
            if crossesSlash { rest = rest.dropFirst() }
            var index = text.startIndex
            while true {
                if match(rest, text[index...]) { return true }
                guard index < text.endIndex, crossesSlash || text[index] != "/" else { return false }
                index += 1
            }
        case "?":
            guard let next = text.first, next != "/" else { return false }
            return match(pattern.dropFirst(), text.dropFirst())
        default:
            guard text.first == first else { return false }
            return match(pattern.dropFirst(), text.dropFirst())
        }
    }
}
