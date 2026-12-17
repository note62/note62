import Foundation

/// What a `.gitignore` of a vault that lives in a Git repository should say (docs/02, issue 592).
///
/// Versioned: notes, attachments and what a person chose in the vault (`vault.json` with the folder roles,
/// `settings.json`, `favorites.json`, `views/`, `themes/`). Not versioned: what only this device needs or what is
/// secret or temporary (the trash, temporary files of writes, lock files, pending lock transitions, key files).
/// The index and the synchronization state are outside the vault (Application Support), so they need no line.
///
/// The file is only ever offered as an action. An existing `.gitignore` is never rewritten: only the missing lines
/// are appended.
public enum GitIgnoreRecommendation {
    /// The recommended lines, in the order they are written.
    public static let lines = [
        ".n62tmp-*",
        ".DS_Store",
        ".trash/",
        ".note62/*.lock",
        ".note62/*.tmp",
        ".note62/lock-keys/",
        ".note62/lock-pending/",
        ".note62/lock-journal/",
        ".note62/lock-erased/",
        ".note62/locked.json",
        ".note62/locked-folders/",
        ".note62/encryption-required",
    ]

    /// The comment that opens the block the app adds.
    public static let header = "# Note62: local state, temporary files and keys (not versioned)"

    /// The lines of `existing` that are not in the recommendation yet. A line counts as present when it is the same
    /// pattern after trimming trailing spaces (leading ones count); a trailing `/` is not distinguished (`.trash` is `.trash/`), a leading `/`
    /// anchors the pattern and makes it another one.
    public static func missingLines(in existing: String) -> [String] {
        let present = Set(existing.split(whereSeparator: \.isNewline).map { canonical(String($0)) })
        return lines.filter { !present.contains(canonical($0)) }
    }

    /// `existing` with the missing lines appended, in the line ending the file already uses. Returns `nil` when
    /// nothing is missing. The text that was there is not touched, only added to.
    public static func appending(to existing: String) -> String? {
        let missing = missingLines(in: existing)
        guard !missing.isEmpty else { return nil }
        let ending = existing.contains("\r\n") ? "\r\n" : "\n"
        var result = existing
        if !result.isEmpty {
            // On scalars: `"\r\n"` is one character, which is not `"\n"`.
            if result.unicodeScalars.last != "\n" && result.unicodeScalars.last != "\r" { result += ending }
            result += ending
        }
        let hasHeader = existing.split(whereSeparator: \.isNewline).contains { $0 == Substring(header) }
        let block = (hasHeader ? [] : [header]) + missing
        return result + block.joined(separator: ending) + ending
    }

    private static func canonical(_ line: String) -> String {
        // Git strips trailing spaces only; leading ones belong to the pattern (`  .trash/` is another pattern).
        var text = String(line.reversed().drop { $0 == " " }.reversed())
        // A leading `/` anchors the pattern to this folder, so `/.n62tmp-*` is not `.n62tmp-*` and stays different.
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

extension Vault {
    /// The state of the `.gitignore` at the root of the vault, compared with ``GitIgnoreRecommendation``.
    public enum GitIgnoreState: Sendable, Equatable {
        /// There is no `.gitignore`: the action creates it.
        case absent
        /// It exists and lacks these lines: the action appends them.
        case incomplete(missing: [String])
        /// It has every recommended line: nothing to offer.
        case complete
        /// It cannot be read as text (a link, a folder, too large, not UTF-8): the action is not offered.
        case unreadable
    }

    private static let gitIgnoreName = ".gitignore"
    private static let gitIgnoreMaxBytes = 1_000_000

    public func gitIgnoreState() -> GitIgnoreState {
        do {
            let data = try readFileData(
                components: [Self.gitIgnoreName], path: Self.gitIgnoreName, maxBytes: Self.gitIgnoreMaxBytes)
            guard let text = String(data: data, encoding: .utf8) else { return .unreadable }
            let missing = GitIgnoreRecommendation.missingLines(in: text)
            return missing.isEmpty ? .complete : .incomplete(missing: missing)
        } catch VaultError.notFound {
            return .absent
        } catch {
            return .unreadable
        }
    }

    /// Creates the recommended `.gitignore`, or appends the missing lines to the one that is there. Never replaces
    /// what a person wrote: a `.gitignore` that changed meanwhile is a ``VaultError/conflict(_:)``.
    /// - Returns: The state before the call; ``GitIgnoreState/complete`` and ``GitIgnoreState/unreadable`` change
    ///   nothing.
    @discardableResult
    public func applyRecommendedGitIgnore() throws -> GitIgnoreState {
        let before = gitIgnoreState()
        switch before {
        case .complete, .unreadable:
            return before
        case .absent:
            let text = GitIgnoreRecommendation.appending(to: "") ?? ""
            do {
                try createFile(Data(text.utf8), at: Self.gitIgnoreName)
                return before
            } catch VaultError.alreadyExists {
                throw VaultError.conflict(Self.gitIgnoreName)  // created by somebody else a moment ago
            }
        case .incomplete:
            let old = try readFileData(
                components: [Self.gitIgnoreName], path: Self.gitIgnoreName, maxBytes: Self.gitIgnoreMaxBytes)
            guard let text = String(data: old, encoding: .utf8) else { return .unreadable }
            guard let new = GitIgnoreRecommendation.appending(to: text) else { return .complete }
            try replaceFile(Data(new.utf8), at: Self.gitIgnoreName, ifBytesUnchangedFrom: old)
            return before
        }
    }
}
