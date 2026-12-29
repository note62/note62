import Foundation
import VaultKit

/// What the agent may see (docs/08 "Soukromí", docs/16). One place decides it, and every tool, every attached
/// note and every proposal asks before a path or a text reaches the model or the disk.
///
/// Invisible to the agent, and not distinguishable from "does not exist": the ignored paths of the vault
/// (`IgnoreRules`), `.note62/`, the trash, the folders the user excluded from agents and the journals closed to them
/// (`JournalAgentAccess`; a mark that cannot be read closes the whole vault). Locked notes
/// (`*.md.n62lock`) are invisible as well: their name is not listed and their content is never read. Locked notes
/// are not in the index either, so search and tasks never contain them.
public struct AgentNoteAccess: Sendable {
    public let vault: Vault
    /// Vault-relative folders excluded from agents.
    public let excludedFolders: [String]
    private let foldedExcluded: [[String]]
    private let journals: JournalAgentAccess?

    /// - Parameter closesJournals: off for the parts of the app that only borrow the rule what a plain note is and hand
    ///   nothing to an agent (widgets, badges).
    public init(vault: Vault, excludedFolders: [String] = [], closesJournals: Bool = true) {
        self.vault = vault
        journals = closesJournals ? JournalAgentAccess(vault: vault) : nil
        self.excludedFolders = excludedFolders.map { VaultPath.components($0).joined(separator: "/") }
            .filter { !$0.isEmpty }
        foldedExcluded = self.excludedFolders.map(Self.folded)
    }

    /// The journals closed to agents now.
    public var closedJournals: [String] { journals?.closed().folders ?? [] }

    /// Throws what the model is told while the marks of the journals cannot be read: an answer such as "nothing found"
    /// would say that the vault is empty.
    func requireReadableJournals() throws {
        if journals?.closed().isWholeVault == true { throw ToolError(JournalAgentAccess.unreadableMessage) }
    }

    public static func isLocked(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".n62lock")
    }

    static func isMarkdown(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md")
    }

    /// Ignored, internal or excluded from agents.
    public func isHidden(_ path: String, isDirectory: Bool = false) -> Bool {
        if vault.isExcluded(path, isDirectory: isDirectory) || journals?.isClosed(path) == true { return true }
        // Case-insensitive volumes open `secret/` and `Secret/` as one folder, so the comparison folds the case
        // (and the Unicode form) on every platform. Stricter than needed on a case-sensitive volume, never looser.
        let parts = Self.folded(path)
        let onList = foldedExcluded.contains { excluded in
            excluded.count <= parts.count && zip(excluded, parts).allSatisfy { $0 == $1 }
        }
        // Also a folder of the list that was renamed or moved outside the app.
        return onList || ExcludedFolderMemory.covers(path, root: vault.rootURL, listed: excludedFolders)
    }

    private static func folded(_ path: String) -> [String] {
        VaultPath.components(path).map { VaultPath.folded($0) }
    }

    /// True when the plaintext file of an indexed note is still there. The index follows the disk with a delay, so
    /// a note that was just locked or removed must not be served from the cached text.
    func isPresent(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }

    /// True when `path` is a plaintext note on the disk now: a regular file that carries no locked payload (a `.md`
    /// overwritten in place with the locked format, also behind a BOM) and has no `.n62lock` twin. Everything that
    /// returns text from the index (search, tasks, selections) asks this, because the index lags behind the disk
    /// and would hand out the old readable text of a note that was locked meanwhile. The same rule as
    /// `MCPKit.MCPNoteAccess.canReveal`, repeated here because `AgentKit` does not depend on `MCPKit`.
    func isPlainNote(_ path: String) -> Bool {
        guard isPresent(path), let url = try? vault.url(for: path) else { return false }
        if isPresent(path + Vault.lockedSuffix) { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var head = (try? handle.read(upToCount: 8 + Self.byteOrderMark.count)) ?? Data()
        if head.starts(with: Self.byteOrderMark) { head = head.dropFirst(Self.byteOrderMark.count) }
        return !head.starts(with: Data("N62LOCK ".utf8))
    }

    /// The plain file of a note is there (not locked as a twin) but cannot be opened.
    func isUnreadable(_ path: String) -> Bool {
        guard isPresent(path), !isPresent(path + Vault.lockedSuffix), let url = try? vault.url(for: path) else {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        try? handle.close()
        return false
    }

    private static let byteOrderMark = Data([0xEF, 0xBB, 0xBF])

    /// A Markdown note the agent may read and propose changes to.
    public func canUse(_ path: String) -> Bool {
        !path.isEmpty && !Self.isLocked(path) && Self.isMarkdown(path) && !isHidden(path)
    }

    /// A note the agent may see whose plaintext file exists now (a note locked after its text was captured does not).
    public func canUseNow(_ path: String) -> Bool { canUse(path) && isPlainNote(path) }

    /// The text of a note that was written by this client, `nil` when it is gone, too large or not text.
    func writtenText(_ path: String, maxBytes: Int) -> String? { try? vault.readNote(at: path, maxBytes: maxBytes) }

    /// Normalizes an argument that is a path: no `.` or `..`, no leading or trailing slash.
    func normalizedPath(_ argument: String) throws -> String {
        let parts = VaultPath.components(argument)
        if parts.contains(".") || parts.contains("..") {
            throw ToolError("Invalid path: '.' and '..' are not allowed.")
        }
        return parts.joined(separator: "/")
    }

    /// Reads a note the agent may see. Everything the agent must not see (hidden, locked, unreadable) is reported as
    /// "not found", except the text that says why a locked note is missing.
    func readText(_ path: String, maxBytes: Int) throws -> String {
        let notFound = ToolError("Note not found: \(path)")
        guard !path.isEmpty, !isHidden(path) else { throw notFound }
        if Self.isLocked(path) { throw ToolError(Self.lockedMessage) }
        guard Self.isMarkdown(path) else { throw ToolError("Only Markdown notes (.md) can be read.") }
        do {
            let text = try vault.readNote(at: path, maxBytes: maxBytes)
            if text.utf8.count > maxBytes {
                throw ToolError("The note is larger than \(maxBytes) bytes and is not read.")
            }
            // A locked payload saved under a `.md` name.
            if text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") { throw ToolError(Self.lockedMessage) }
            return text
        } catch let error as ToolError {
            throw error
        } catch VaultError.fileTooLarge {
            throw ToolError("The note is larger than \(maxBytes) bytes and is not read.")
        } catch VaultError.notUTF8 {
            throw ToolError("The note is not valid UTF-8 text.")
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw notFound
        } catch {
            throw ToolError("The note cannot be read.")
        }
    }

    static let lockedMessage = "This note is locked. Its content is not available to the agent."
}

/// An error a tool reports to the model (`is_error` tool result). The text is for the model, keep it short.
public struct ToolError: Error, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}
